import Foundation

/// The words of one `send`: FIELD TEXT to RECIPIENT, then --button REF, --via event and --limit MS.
struct Sending {
    var field: String, text: String, to: String, button: String?, via: Via?, limit = 5000
    /// Set, `to` is a name and the field is looked for.
    var app: String?, window: String?
    var file: String?, foreground = false

    static let usage = "send FIELD TEXT to RECIPIENT, or send --app NAME TEXT to RECIPIENT with the name as it stands above the conversation. In the first form all but the text are refs. RECIPIENT is the element that shows who gets it, such as the name above the conversation"

    init(_ words: [String]) throws {
        var words = words
        if words.first == "--app", words.count > 1 { app = words[1]; words.replaceSubrange(0...1, with: [""]) }
        guard words.count >= 4, words[2] == "to" else { throw Failure(.bad_request, Self.usage) }
        (field, text, to) = (words[0], words[1], words[3])
        if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { throw Failure(.bad_request, "there is no text to send") }
        var rest = words[4...]
        while let word = rest.popFirst() {
            if word == "--foreground" { foreground = true; continue }
            guard let value = rest.popFirst() else { throw Failure(.bad_request, "\(quote(word)) needs a value, or is not understood: " + Self.usage) }
            switch word {
            case "--button": button = value
            case "--file": file = value
            case "--window" where app != nil: window = value
            case "--via" where value == "event": via = .event
            case "--limit":
                guard let ms = Int(value), 1...10_000 ~= ms else { throw Failure(.bad_request, "--limit is 1 to 10000 milliseconds") }
                limit = ms
            default: throw Failure(.bad_request, "\(quote(word)) is not understood: " + Self.usage)
            }
        }
        if foreground, file == nil { throw Failure(.bad_request, "--foreground is for --file only") }
    }
}

/// What became of a message. `unknown` is never followed by a second try.
enum Outcome: String { case sent, not_sent, unknown }

extension Session {
    /// Puts a text into an empty field, presses Send once and reads the conversation (R48 to R51).
    func send(_ words: [String], _ client: String) throws -> Reply {
        let it = try Sending(words)
        // All that `deliver` throws, it throws before the app was touched.
        do { return try deliver(it, client) } catch let failure as Failure {
            return Reply(ok: false, text: "\(Outcome.not_sent) \(failure.code) \(failure.reason)", code: Outcome.not_sent.rawValue, why: failure.code.rawValue)
        }
    }

    private func deliver(_ it: Sending, _ client: String) throws -> Reply {
        try permitted()
        var it = it
        let file = try it.file.map { try Staged($0) }
        if let app = it.app { (it.field, it.to) = try conversation(app: app, window: it.window, with: it.to) }
        guard let window = reader.window(of: it.field) else { throw Failure(.not_found, "no such ref, refs come from see and find") }
        let app = try inScope(window, toOperate: true)
        var record = Record(time: 0, client: client, step: "send", ref: it.field, app: app.bundle, window: reader.name(window: window)?.label ?? "", role: "recipient", label: "", decision: "")
        func log(_ decision: String) throws {
            (record.time, record.decision) = (Date().timeIntervalSince1970, decision)
            do { try self.log(record) } catch { throw Failure(.refused, "no action without a log: \(error)") }
        }
        /// The last word about it. What happened has to be said even when it cannot be logged any more.
        func end(_ outcome: Outcome, _ text: String, _ why: String? = nil) -> Reply {
            try? log(outcome.rawValue)
            return Reply(ok: outcome == .sent, text: "\(outcome) \(text)", code: outcome.rawValue, why: why)
        }
        func not(_ error: Error) -> Reply {
            let (why, text) = switch error {
            case let stop as Stopped: (stop.code, "\(stop.verdict) \(stop.reason)")
            case let failure as Failure: (failure.code.rawValue, "\(failure.code) \(failure.reason)")
            default: ("refused", "\(error)")
            }
            // Another try would attach the file twice.
            return end(.not_sent, text + leftover(box, it.text) + (pasted ? "\nThe file may still be attached there, a person has to look." : "") + notes, pasted ? "attached" : why)
        }

        let to: Recipient
        /// The grant this goes by, nil when a finger approved this very message.
        let grant: String?
        do {
            to = try recipient(it.field, it.to, window, app)
            record.label = String(to.label.prefix(Line.limit))
            guard try empty(it.field) else { throw Stopped(verdict: .refused, reason: "the field holds a text already, and what somebody has begun is not sent") }
            let claim = Claim(verb: "send", app: app.bundle, pid: app.pid, window: reader.name(window: window)?.ref ?? "", title: "", element: it.field, role: "", label: "",
                              path: [it.to, to.kind, to.label, to.identifier] + to.around, via: (it.via?.rawValue ?? "") + (it.foreground ? " foreground" : ""), value: Claim.digest([it.text] + (file?.digest ?? [])), content: "")
            grant = try allowed(claim, it, file, to, app, client)
        } catch let stop as Stopped {
            try log(stop.verdict == .refused ? "refused" : stop.verdict.rawValue)
            // Nothing has reached the app, so this is certain.
            return Reply(ok: false, text: "\(Outcome.not_sent) \(stop.verdict) \(stop.reason)", code: Outcome.not_sent.rawValue, why: stop.code)
        }

        // From here on the app is touched. Whatever goes wrong before the press means that nothing was sent.
        // `box` is the field the text goes to: a preview of a file may bring one of its own.
        var course = Course<T.Handle>(), button = "", typed = false, box = it.field, pasted = false, notes = ""
        /// What a step said besides its verdict: that an app came to the front, or that the clipboard is not back.
        func keep(_ text: String) { notes += text.split(separator: "\n").dropFirst().filter { !$0.hasPrefix("+ ") && !notes.contains($0) }.map { "\n" + $0 }.joined() }
        /// Asked right before each delivery, the last time right before the press.
        func still(_ what: String?, _ handle: T.Handle) throws {
            if what == "file", file == nil || pasted { throw Stopped(verdict: .refused, reason: "there is no file to attach") }
            guard try recipient(box, it.to, window, app) == to else { throw Stopped(verdict: .stale, reason: "the recipient changed") }
            if !typed { return }
            guard holds(box, it.text) else { throw Stopped(verdict: .stale, reason: "the field does not hold the text any more") }
            guard case .found(let known, let line, let facts) = reader.resolve(button), known == handle, try policy().sends(line, facts) else { throw Stopped(verdict: .stale, reason: "the Send button changed") }
        }
        let before: Int
        do {
            if let file {
                let known = Set(try read(window).lines.map(\.ref))
                var attach = try Step.parse(["attach", it.field, file.path])[0]
                (attach.file, attach.foreground, attach.limit) = (file, it.foreground, 3000)
                let (verdict, text) = try perform(attach, client, &course, pass: still)
                pasted = true
                keep(text)
                guard verdict == .ok else { throw Stopped(verdict: verdict, reason: "the file did not arrive: \(text)") }
                box = try captionField(it.field, window, known: known)
            }
            let write = it.via == nil ? ["set", box, it.text] : ["type", box, it.text, "--via", "event"]
            let (verdict, text) = try perform(try Step.parse(write)[0], client, &course, pass: still)
            keep(text)
            guard verdict == .ok, holds(box, it.text) else { throw Stopped(verdict: verdict, reason: "the text did not arrive in the field: \(text)") }
            typed = true
            button = try sendButton(it, window)
            let reading = try read(window)
            if let why = reading.stopped { throw Stopped(verdict: .refused, reason: "the window cannot be read to its end (\(why)), so a send could not be proven") }
            before = Self.count(it.text, in: reading)
        } catch { return not(error) }

        let start = DispatchTime.now().uptimeNanoseconds
        do {
            if let grant {
                guard let now = grants.take(grant, for: to) else { throw Stopped(verdict: .refused, reason: "the grant ended before Send was pressed") }
                try log("grant=\(grant) left=\(now.left)")
            }
            keep(try perform(try Step.parse(["press", button])[0], client, &course, pass: still).1)
        } catch { return not(error) }       // only thrown before the delivery
        while true {
            // Both signs are needed: the text left the field, and the conversation shows it once more than before.
            if let now = try? read(window), now.stopped == nil, !now.lines.contains(where: { $0.kind == .field && $0.value == .text(it.text) }), Self.count(it.text, in: now) > before {
                unsettled.remove(Self.key(app, to, it.text))
                return end(.sent, "the conversation with \(quote(to.label)) shows it" + notes)
            }
            if DispatchTime.now().uptimeNanoseconds >= start + UInt64(it.limit) * 1_000_000 { break }
            usleep(100_000)
        }
        unsettled.insert(Self.key(app, to, it.text))
        return end(.unknown, "Send was pressed once, and the conversation with \(quote(to.label)) does not show the text. It may have been sent.\nDo not send it again. A person has to look." + notes)
    }

    /// Lets a send through, or says what is missing. Gives the grant when it is one that lets it through.
    private func allowed(_ claim: Claim, _ it: Sending, _ file: Staged?, _ to: Recipient, _ app: App, _ client: String) throws -> String? {
        let again = unsettled.contains(Self.key(app, to, it.text))
        let would = "send \(quote(it.text)) \(file.map { "with \($0.words) " } ?? "")to \(quote(to.label)) in \(quote(app.name))" + (it.foreground ? ", which comes to the front for it" : "") + (again ? ", AGAIN: it is not known whether the last try arrived" : "")
        guard let approvals = try asking() else { throw off("send", would) }
        let answer = approvals.use(claim, client)
        if answer.good { return nil }
        // What may have been sent already is not repeated on a grant: that takes a person who has looked.
        if !again, let grant = grants.fitting(to, file: file != nil) { return grant.terms.id }
        if headless { throw Stopped(verdict: .refused, reason: "class=send\nwould \(would), and " + (again ? "that takes a person who has looked" : "there is no grant for this recipient\(file == nil ? "" : " that covers files"). A person gives one with: quickhand grant")) }
        if [it.text, to.label, app.name, file?.path ?? ""].contains(where: { $0.unicodeScalars.count > Line.limit }) {
            throw Stopped(verdict: .refused, reason: "class=send\nwould \(would), and that is too long for a person to see it whole before approving")
        }
        let id = approvals.ask(claim, would, client)
        throw Stopped(verdict: .needs_permission, reason: "id=\(id) class=send\nwould \(would)\n" + (answer.void ? "The approval before this is void, because it was for something else.\n" : "")
            + "Only a person at this Mac can approve it, with a finger: quickhand approve \(id)\nThen send the same again, within 5 minutes.")
    }

    /// The line that shows who gets it, if it can be trusted to be about the conversation of the field (R49).
    func recipient(_ field: String, _ to: String, _ window: T.Handle, _ app: App) throws -> Recipient {
        func no(_ reason: String) -> Stopped { Stopped(verdict: .refused, reason: reason) }
        guard reader.window(of: to) == window else { throw no("the recipient is not in the window of the field") }
        guard case .found(let its, let box, let boxFacts) = reader.resolve(field) else { throw Stopped(verdict: .stale, reason: "the field is gone or changed, see the window again") }
        guard box.kind == .field, !box.flags.contains("secure") else { throw no("a text can only be sent from an ordinary field") }
        if box.flags.contains("disabled") { throw no("the field is disabled") }
        guard case .found(let handle, let line, let facts) = reader.resolve(to) else { throw Stopped(verdict: .stale, reason: "the recipient is gone or changed, see the window again") }
        var around: [String] = []
        for one in [its, handle] {
            if let owner = desktop.owner(of: one), try policy().denies(owner) { throw Failure(.out_of_scope, "\(quote(owner.name)) is never read or operated, a person has to do that part") }
        }
        if line.label.trimmingCharacters(in: .whitespaces).isEmpty { throw no("the recipient has no name") }
        if line.kind == .window {
            if line.label.lowercased() == app.name.lowercased() { throw no("the title of this window names the app and not who gets it. Name the element that shows the recipient") }
        } else if to != field {
            if line.kind == .field { throw no("a field can hold any name, name the element that shows the recipient") }
            // A chat list says who exists and not who is open.
            guard let roles = tree.around(handle) else { throw no("it cannot be told where the recipient stands") }
            around = roles
            let page = around.prefix { $0 != "AXWebArea" }
            if line.kind == .row || page.contains(where: ["AXList", "AXTable", "AXOutline", "AXGrid", "AXRow", "AXCell", "AXScrollArea"].contains) {
                throw no("the recipient stands in a list, which does not say whose conversation is open. Name the one above the conversation")
            }
            guard let a = facts.frame, let b = boxFacts.frame, a.minX < b.maxX, b.minX < a.maxX else { throw no("the recipient does not stand over the field, so it may belong to another part of the window") }
        }
        // Apps keep some elements after they left the window.
        guard try read(window).lines.contains(where: { $0.ref == to }) else { throw Stopped(verdict: .stale, reason: "the recipient is not shown in the window") }
        return Recipient(app: app.bundle, kind: line.kind.rawValue, label: line.label, identifier: facts.identifier, around: around)
    }

    private func empty(_ field: String) throws -> Bool {
        guard case .found(let handle, let line, _) = reader.resolve(field) else { throw Stopped(verdict: .stale, reason: "the field is gone or changed, see the window again") }
        guard case .text(let text)? = line.value else { throw Stopped(verdict: .refused, reason: "the text of the field cannot be read") }
        // Some apps give the gray hint of an empty field as its text.
        return text.isEmpty || tree.hint(handle) == text
    }

    private func holds(_ field: String, _ text: String) -> Bool {
        if case .found(_, let line, _) = reader.resolve(field) { line.value == .text(text) } else { false }
    }

    /// The one button that sends and does nothing else.
    private func sendButton(_ it: Sending, _ window: T.Handle) throws -> String {
        let policy = try policy()
        func sends(_ ref: String) -> Bool { if case .found(_, let line, let facts) = reader.resolve(ref) { facts.enabled && policy.sends(line, facts) } else { false } }
        if let button = it.button {
            guard reader.window(of: button) == window, sends(button) else { throw Stopped(verdict: .refused, reason: "\(button) is not an enabled button of this window that is called Send and nothing more") }
            return button
        }
        // Written through accessibility, a text can stand in the field for seconds before the app brings its button.
        let wait = max(1500, it.limit), end = DispatchTime.now().uptimeNanoseconds + UInt64(wait) * 1_000_000
        while true {
            // Some apps only show it once there is a text.
            let found = try read(window).lines.filter { $0.kind == .button && sends($0.ref) }
            if found.count == 1 { return found[0].ref }
            if found.count > 1 { throw Stopped(verdict: .refused, reason: "\(found.count) buttons send here, name one with --button: " + found.map(\.ref).joined(separator: " ")) }
            if DispatchTime.now().uptimeNanoseconds >= end { throw Stopped(verdict: .refused, reason: "no enabled button called Send came within \(wait) ms. If it is called something else, the person can add a line `send WORD` to policy.txt. If the app ignored the text: --via event") }
            usleep(100_000)
        }
    }

    /// Takes the text out again when it was not sent, and says what is in the field.
    private func leftover(_ field: String, _ text: String) -> String {
        guard case .found(let handle, let line, _) = reader.resolve(field), case .text(let now)? = line.value else { return "\nWhat the field holds now cannot be read." }
        if now.isEmpty { return "\nThe field is empty." }
        if now == text, !desktop.locked, tree.write(handle, .text("")) == .done, (try? empty(field)) == true { return "\nThe text was taken out of the field again." }
        return "\nThe field still holds a text, a person or a set step has to empty it."
    }

    private static func key(_ app: App, _ to: Recipient, _ text: String) -> String { Claim.digest([app.bundle, to.label, text]) }

    /// How many elements show a text, fields left out. It has to stand by itself there: "ok" is not in "book".
    static func count(_ text: String, in reading: Reading) -> Int {
        let wanted = plain(text)
        return reading.lines.filter { line in
            line.kind != .field && ([line.label] + line.cells).contains { label in
                let label = plain(label)
                var from = label.startIndex
                while let at = label.range(of: wanted, range: from..<label.endIndex) {
                    let left = at.lowerBound == label.startIndex || !label[label.index(before: at.lowerBound)].isLetterOrNumber || !wanted.first!.isLetterOrNumber
                    let right = at.upperBound == label.endIndex || !label[at.upperBound].isLetterOrNumber || !wanted.last!.isLetterOrNumber
                    if left && right { return true }
                    from = label.index(after: at.lowerBound)
                }
                return false
            }
        }.count
    }

    /// Spaces and line breaks as one space, because apps show them their own way.
    private static func plain(_ text: String) -> String { text.split(whereSeparator: \.isWhitespace).joined(separator: " ") }
}

private extension Character {
    var isLetterOrNumber: Bool { isLetter || isNumber }
}
