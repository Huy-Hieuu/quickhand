import Foundation

public struct Reply: Codable, Equatable {
    public var ok: Bool
    public var text: String
    /// Only when the request asked for them.
    public var times: Times?
    /// Only from `look`.
    public var image: Picture?
    /// The first word of what happened: `ok`, an error code of spec 3.7, the verdict of the last step, or what became of a message.
    public var code: String?
    /// Why a message was not sent, as such a word.
    public var why: String?
    /// How many steps of `act` ended in `ok`.
    public var done: Int?
    public init(ok: Bool, text: String, code: String? = nil, why: String? = nil, done: Int? = nil) { self.ok = ok; self.text = text; self.code = code; self.why = why; self.done = done }
}

/// One error line: a code from the closed list of spec 3.7, a plain reason, then the next useful call (R30).
struct Failure: Error {
    enum Code: String { case no_permission, screen_locked, out_of_scope, refused, not_found, ambiguous, stale, timeout, app_not_responding, no_tree, bad_request }
    var code: Code, reason: String
    init(_ code: Code, _ reason: String) { self.code = code; self.reason = reason }
}

/// Answers requests, one at a time. Holds the refs and what each client was last shown.
public final class Session<T: Tree, D: Desktop> where T.Handle == D.Handle {
    static var keptWindows: Int { 32 }
    let tree: T, desktop: D, reader: Reader<T>, policy: () throws -> Policy, log: (Record) throws -> Void, meter: Meter
    /// Routes that brought an app to the front once, as pid and route (R28).
    var spoiled = Set<String>()
    /// Messages that may have been sent, as digests. None of them is sent again without a finger.
    var unsettled = Set<String>()
    var shown: [String: [T.Handle: [Line]]] = [:]
    /// Always there, and of no use while the policy does not let sensitive steps ask: see `asking`.
    let approvals: Approvals
    /// Leave to send ahead of time. Only `send` asks here.
    let grants: Grants
    /// Without one there are no images.
    public var camera: (any Camera)?
    /// The request that is answered now came from a script, so nobody is asked for anything.
    var headless = false
    /// How long a step without a visible effect is watched for one that comes late or outside its window, in milliseconds.
    var patience = 500
    /// Without one no file can be attached.
    public var clipboard: (any Clipboard)?
    private var lastApps: [String: (App, UInt64)] = [:]

    /// The policy is asked for on every request, so a change to it counts at once. Without one nothing can be operated.
    public init(tree: T, desktop: D, policy: @escaping () throws -> Policy = { Policy() }, log: @escaping (Record) throws -> Void = { _ in }, meter: Meter = Meter()) {
        approvals = Approvals({ try EnclavePresence() })
        grants = Grants({ try EnclavePresence() }, now: Approvals.clock)
        self.tree = tree; self.desktop = desktop; self.policy = policy; self.log = log; self.meter = meter
        reader = Reader(tree)
    }

    /// With another kind of proof than the finger. Not public, so only the tests can come this way.
    init(tree: T, desktop: D, policy: @escaping () throws -> Policy, log: @escaping (Record) throws -> Void, approvals: Approvals) {
        grants = approvals.grants()
        self.tree = tree; self.desktop = desktop; self.policy = policy; self.log = log; self.approvals = approvals
        meter = Meter()
        reader = Reader(tree)
    }

    public func answer(_ args: [String], client: String, times: Bool = false, headless: Bool = false) -> Reply {
        self.headless = headless
        meter.reset()
        var reply = meter.clock(\.total) { answer(args, client) }
        if times { reply.times = meter.times }
        return reply
    }

    private func answer(_ args: [String], _ client: String) -> Reply {
        do {
            let args = try Arguments(args)
            if headless, !Headless.verbs.contains(args.verb) { throw Failure(.bad_request, "\(quote(args.verb)) is not there without a person, headless has: " + Headless.verbs.sorted().joined(separator: ", ")) }
            if args.verb == "approve" { return Reply(ok: true, text: try approve(args, client)) }
            if args.verb == "grant" { return Reply(ok: true, text: try grant(args, client)) }
            if args.verb == "grants" { try args.only(0, []); return Reply(ok: true, text: listGrants()) }
            if args.verb == "revoke" { return Reply(ok: true, text: try revoke(args, client)) }
            if args.verb == "look" { return try look(args, client) }
            if args.verb == "send" { return try send(args.words, client) }
            return args.verb == "act" ? try act(args.words, client) : args.verb == "wait" ? try wait(args, client) : Reply(ok: true, text: try run(args, client))
        }
        catch let error as Failure { return Reply(ok: false, text: "\(error.code.rawValue) \(error.reason)", code: error.code.rawValue) }
        catch { return Reply(ok: false, text: "bad_request", code: "bad_request") }
    }

    /// The approvals, or nil while sensitive actions are off, and then nothing can be asked for or approved (R34).
    func asking() throws -> Approvals? { try policy().asks ? approvals : nil }

    /// Asks the person at the Mac about one step that waits. It delivers nothing: the caller sends the step again (R36).
    // shortcut: other clients wait while the sheet is open, 60 seconds at most
    private func approve(_ args: Arguments, _ client: String) throws -> String {
        guard let approvals = try asking() else { throw Failure(.refused, "sensitive actions are off, so there is nothing to approve") }
        try args.only(1, [])
        guard let id = args.words.first else { throw Failure(.bad_request, "approve needs the id from needs_permission") }
        try permitted()
        var record = Record(time: Date().timeIntervalSince1970, client: client, step: "approve", ref: id, app: "", window: "", role: "", label: "", decision: "asked")
        do { try log(record) } catch { throw Failure(.refused, "no approval without a log: \(error)") }
        do {
            let would = try approvals.approve(id)
            record.decision = "approved"
            try? log(record)
            return "approved \(id), once and for this step only: \(would)\nSend the same step again."
        } catch {
            record.decision = "not approved"
            try? log(record)
            throw error
        }
    }

    private func run(_ args: Arguments, _ client: String) throws -> String {
        switch args.verb {
        case "apps": try args.only(0, []); return try apps()
        case "see":
            try args.only(1, ["app", "window", "all", "full", "controls"])
            if let ref = args.words.first { return try see(ref: ref, full: args["full"] != nil) }
            guard args["app"] != nil else { return try apps() }
            return try see(args, client)
        case "find":
            try args.only(1, ["app", "window", "role"])
            guard let query = args.words.first, !query.isEmpty else { throw Failure(.bad_request, "find needs a text") }
            let (window, note) = try target(args)
            let reading = try read(window, changedOnly: true)
            let all = meter.clock(\.text) { Engine.find(query, role: args["role"], in: reading) }, lines = all.prefix(8)
            // "Not there" is only true of a whole window.
            if lines.isEmpty, reading.stopped != nil { throw Failure(.timeout, "no match so far, and it may still exist: \(reading.early!). Find it again, or see REF for one part of the window") }
            // All matches of a whole window need no word about it.
            let count = all.isEmpty ? ["no match"] : all.count > lines.count ? ["\(lines.count) of \(all.count) matches"] : []
            let notes = count + (reading.early.map { [$0] } ?? [])
            let more = all.isEmpty && reading.rowsHidden + reading.offScreen > 0 ? ["Only what is on screen was searched, act scroll shows more."] : []
            return (lines.map { $0.text() } + (notes.isEmpty ? [] : ["(\(notes.joined(separator: ", ")))"]) + more + (note.map { [$0] } ?? [])).joined(separator: "\n")
        default: throw Failure(.bad_request, "unknown verb, use apps, see, find, act, send, wait or look")
        }
    }

    private func apps() throws -> String {
        let apps = try desktop.apps().filter(policy().reads)
        return apps.isEmpty ? "(no apps: none that may be read has a window)" : apps.map { "app \(quote($0.name)) \(quote($0.bundle)) pid=\($0.pid)" }.joined(separator: "\n")
    }

    private func see(_ args: Arguments, _ client: String) throws -> String {
        let (window, note) = try target(args)
        let reading = try read(window, changedOnly: args["all"] == nil && args["controls"] == nil)
        let before = shown[client]?[window]
        // shortcut: past 64 clients the others get one full block again, evict by age if that ever shows
        if shown[client] == nil && shown.count >= 64 { shown = [:] }
        shown[client, default: [:]][window] = reading.lines
        var text = meter.clock(\.text) { args["controls"] != nil ? block(reading, controls: true) : before == nil || args["all"] != nil ? block(reading) : diff(from: before!, to: reading) }
        if reading.lines.count == 1, reading.stopped == nil { text += "\nNothing in this window can be read as text, look gives an image." }
        return note.map { $0 + "\n" + text } ?? text
    }

    /// Looks again and again until an expectation holds, and never touches anything.
    // shortcut: other clients wait meanwhile, because the engine answers one request at a time. Ten seconds at most.
    private func wait(_ args: Arguments, _ client: String) throws -> Reply {
        var rest = args.words[...]
        let expect = try Expectation(&rest)
        try args.only(args.words.count, ["app", "window", "limit"])
        if let odd = rest.first { throw Failure(.bad_request, "\(quote(odd)) is not understood after \(expect.words)") }
        guard let limit = Int(args["limit"] ?? "5000"), 1...10_000 ~= limit else { throw Failure(.bad_request, "--limit is 1 to 10000 milliseconds") }
        try permitted()
        let window: T.Handle, note: String?
        if let ref = expect.ref {
            guard let its = reader.window(of: ref) else { throw Failure(.not_found, "no such ref, refs come from see and find") }
            (window, note) = (its, nil)
        } else { (window, note) = try target(args) }
        let app = try inScope(window), end = DispatchTime.now().uptimeNanoseconds + UInt64(limit) * 1_000_000
        var held: Bool?
        while true {
            try permitted()
            held = holds(expect, app, expect.needsRead ? try? read(window) : nil)
            if held == true || DispatchTime.now().uptimeNanoseconds >= end { break }
            usleep(100_000)
        }
        var out = [held == true ? "ok \(expect.words)" : "timeout after \(limit) ms, " + (held == nil ? "it cannot be told whether \(expect.words)" : "expected \(expect.words)")]
        if let note { out.append(note) }
        // What changed is only worth a word for a client that knows the window.
        if let before = shown[client]?[window], let now = try? read(window) {
            shown[client]![window] = now.lines
            out.append(diff(from: before, to: now))
        }
        return Reply(ok: held == true, text: out.joined(separator: "\n"), code: held == true ? "ok" : "timeout")
    }

    private func see(ref: String, full: Bool) throws -> String {
        try permitted()
        if let window = reader.window(of: ref) { _ = try inScope(window) }
        switch reader.resolve(ref) {
        case .found(let handle, let line, _):
            guard line.kind.isContainer, line.kind != .row, !full else { return line.text(full: full) }
            return block(try read(reader.window(of: ref)!, from: handle))
        case .stale(let lines):
            throw Failure(.stale, staleReason(ref, lines))
        case .unknown: throw Failure(.not_found, "no such ref, refs come from see and find")
        case .noAnswer: throw Failure(.app_not_responding, "the app did not answer, try again")
        }
    }

    func staleReason(_ ref: String, _ like: [Line]) -> String {
        "\(ref) is gone or changed, " + (like.isEmpty ? "nothing looks like it now, see the window again" : "these look like it now:\n" + like.prefix(8).map { $0.text() }.joined(separator: "\n"))
            + (like.count > 8 ? "\n(8 of \(like.count), see the window for all)" : "")
    }

    /// Asks the policy about the app a window belongs to, before the window is asked for anything (R31, R32).
    func inScope(_ window: T.Handle, toOperate: Bool = false) throws -> App {
        guard let app = desktop.owner(of: window) else { throw Failure(.not_found, "its app is gone, see with nothing lists the apps") }
        return try inScope(app, toOperate: toOperate)
    }

    @discardableResult
    func inScope(_ app: App, toOperate: Bool = false) throws -> App {
        let policy = try policy()
        if policy.denies(app) { throw Failure(.out_of_scope, "\(quote(app.name)) is never read or operated, a person has to do that part") }
        guard toOperate ? policy.operates(app) : policy.reads(app) else {
            throw Failure(.out_of_scope, "\(quote(app.name)) is not in the scope that the person at this Mac wrote into policy.txt, so ask them")
        }
        return app
    }

    func permitted() throws {
        if !desktop.trusted { throw Failure(.no_permission, "the engine has no Accessibility permission: System Settings, Privacy & Security, Accessibility. Details: quickhand doctor") }
        if desktop.locked { throw Failure(.screen_locked, "no window can be read until the screen is unlocked") }
    }

    /// Asks again afterwards, because the screen can lock during a walk and what was read then is not the window.
    /// `changedOnly` is for looking, never for judging a step.
    func read(_ window: T.Handle, from: T.Handle? = nil, changedOnly: Bool = false) throws -> Reading {
        let reading = changedOnly ? reader.readChanges(window: window) : reader.read(window: window, from: from)
        try permitted()
        if reading.lines.isEmpty { throw reading.stopped == nil ? Failure(.no_tree, "the window gave no elements, look gives an image") : Failure(.app_not_responding, "the app did not answer, try again") }
        return reading
    }

    /// The running apps with that name, bundle id or pid, at least one.
    func apps(_ name: String) throws -> [App] {
        let wanted = name.lowercased()
        let matches = desktop.apps().filter { $0.name.lowercased() == wanted || $0.bundle.lowercased() == wanted || String($0.pid) == wanted }
        if matches.isEmpty { throw Failure(.not_found, "no running app \(quote(name)) with a window, see with nothing lists the apps") }
        return matches
    }

    /// The same for a read, without the list of every app where one that was found before still is what was asked for.
    /// A second copy that was started since is noticed after at most 30 s. An action never goes this way (R10).
    private func appsToRead(_ name: String) throws -> [App] {
        if let pid = pid_t(name) { return try desktop.app(pid).map { [$0] } ?? apps(name) }
        let now = DispatchTime.now().uptimeNanoseconds
        if let (known, at) = lastApps[name], now - at < 30_000_000_000, desktop.app(known.pid) == known { return [known] }
        let matches = try apps(name)
        lastApps = lastApps.count < 64 ? lastApps : [:]
        lastApps[name] = matches.count == 1 ? (matches[0], now) : nil
        return matches
    }

    /// The window a read is about. A read never fails because there are several (R9), it says which one it took.
    func target(_ args: Arguments) throws -> (T.Handle, String?) {
        guard let name = args["app"] else { throw Failure(.bad_request, "the app is missing, see with nothing lists the apps") }
        try permitted()
        let matches = try appsToRead(name), app = matches[0]
        try inScope(app)
        guard let windows = desktop.windows(of: app) else { throw Failure(.app_not_responding, "the app did not answer, try again") }
        prune()
        var notes: [String] = []
        if matches.count > 1 { notes.append("\(matches.count) apps match, this is pid=\(app.pid), others: " + matches.dropFirst().map { "pid=\($0.pid)" }.joined(separator: " ")) }
        guard !windows.isEmpty else { throw Failure(.not_found, "the app has no window, a menu item may open one") }
        guard args["window"] != nil || windows.count > 1 else { return (windows[0], notes.first) }

        let named = windows.compactMap { handle in reader.name(window: handle).map { (handle, $0) } }
        let list = { (some: [(T.Handle, Line)]) in some.map { "\($0.1.ref) \(quote($0.1.label))" }.joined(separator: ", ") }
        var fitting = named
        if let title = args["window"] {
            fitting = named.filter { $0.1.ref == title }
            if fitting.isEmpty { fitting = named.filter { $0.1.label.lowercased() == title.lowercased() } }
            if fitting.isEmpty { fitting = named.filter { $0.1.label.lowercased().contains(title.lowercased()) } }
        }
        guard let first = fitting.first else {
            throw Failure(named.isEmpty ? .app_not_responding : .not_found, "no such window, the app has: \(list(named))")
        }
        if fitting.count > 1 { notes.append("\(fitting.count) windows, this is \(first.1.ref), others: \(list(Array(fitting.dropFirst())))") }
        return (first.0, notes.isEmpty ? nil : notes.joined(separator: "\n"))
    }

    /// Forgets windows that closed, once enough are kept to matter: asking one of an app that hangs costs a timeout.
    /// A window on another Space is missing from its app's list and still answers.
    private func prune() {
        let known = reader.windows
        guard known.count > Self.keptWindows else { return }
        for window in known {
            let answer = tree.look(window)
            if case .noAnswer = answer { return }       // one wait is enough, the next request goes on
            guard case .dead = answer else { continue }
            reader.forget(window: window)
            for client in shown.keys { shown[client]![window] = nil }
        }
    }
}

struct Arguments {
    var verb = "", words: [String] = []
    private var options: [String: String] = [:]
    private static let flags: Set = ["all", "full", "files", "controls"]

    /// `byPosition` false: the options of a `send` are read as options.
    init(_ args: [String], byPosition: Bool = true) throws {
        var rest = args[...]
        verb = rest.popFirst() ?? ""
        // The steps of `act` are read by position, so nothing in them is taken for an option too early. So is the text of `send`.
        if byPosition, verb == "act" || verb == "send" { words = Array(rest); return }
        while let arg = rest.popFirst() {
            // After "--" everything is a word, so a text to find may start with dashes.
            if arg == "--" { words += rest; break }
            guard arg.hasPrefix("--") else { words.append(arg); continue }
            let name = String(arg.dropFirst(2))
            if Self.flags.contains(name) { options[name] = "" } else if let value = rest.popFirst() { options[name] = value }
            else { throw Failure(.bad_request, "\(quote(arg)) needs a value") }
        }
    }

    subscript(name: String) -> String? { options[name] }

    func only(_ count: Int, _ names: Set<String>) throws {
        if words.count > count { throw Failure(.bad_request, "too many words, quote a text with spaces") }
        if let odd = options.keys.first(where: { !names.contains($0) }) { throw Failure(.bad_request, "\(verb) has no option \(quote("--" + odd)), it has: " + (names.isEmpty ? "none" : names.sorted().map { "--" + $0 }.joined(separator: ", "))) }
    }
}
