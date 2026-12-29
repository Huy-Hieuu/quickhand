import Foundation

/// What became of one call that should change something in an app.
public enum Delivery: Equatable {
    case done
    /// Certain that nothing reached the element.
    case refused(String)
    /// No answer or an unclear one, so it may have happened. Never followed by a second try (R26).
    case unknown
}

enum Verdict: String { case ok, no_change, failed, unverified, needs_permission, refused, stale }

/// Ends a step before anything was delivered.
struct Stopped: Error { var verdict: Verdict, reason: String
    /// A sensitive step that was refused needs a person, whatever the reason was.
    var code: String { verdict == .refused && reason.hasPrefix("class=") ? Verdict.needs_permission.rawValue : verdict.rawValue }
}

enum Route { case press, select, write(Value), insert(String), keys([Key]), scroll, paste, context, nothing }

struct Target<Handle> { var handle: Handle, line: Line, route: Route, window: Handle?, app: App, title: String
    /// Why the step is sensitive and what it would do. Set, it may only be delivered with an approval.
    var risk: (what: String, would: String)?
}

/// What one call has seen and touched so far.
struct Course<Handle: Hashable> {
    /// The windows of the steps, in order, with the lines the closing diff starts from.
    var windows: [(handle: Handle, title: String, lines: [Line])] = []
    /// The ones that something reached. Only they are read again at the end.
    var touched = Set<Handle>()
    /// Read since the last delivery, so still what is on the screen.
    var fresh: [Handle: Reading] = [:]
    /// Where a step did its work outside the window, so "no change" there is no news and would read as a failure.
    var outside = Set<Handle>()
}

extension Session {
    /// Up to 16 steps in order. It stops at the first that does not end in `ok`, and always says what the ones before it did (R22, R25).
    func act(_ words: [String], _ client: String) throws -> Reply {
        if words.first == "send" { return try send(Array(words.dropFirst()), client) }
        let steps = try Step.parse(words)
        var course = Course<T.Handle>(), out: [String] = [], good = true, code = "ok", done = 0
        for (i, step) in steps.enumerated() {
            let name = "step \(i + 1) "
            do {
                let (verdict, text) = try perform(step, client, &course)
                out.append(name + text)
                good = verdict == .ok
                code = verdict.rawValue
                if good { done += 1 }
            } catch let stop as Stopped {
                out.append(name + "\(stop.verdict) \(stop.reason)")
                code = stop.code
                good = false
            } catch let failure as Failure {
                if course.touched.isEmpty && i == 0 { throw failure }
                out.append(name + "\(failure.code) \(failure.reason)")
                code = failure.code.rawValue
                good = false
            }
            if !good {
                if i + 1 < steps.count { out.append("(\(steps.count - i - 1) more not run)") }
                break
            }
        }
        // Steps that simply worked are one line.
        let plain = out.prefix { $0.hasSuffix(" ok") }.count
        if plain > 1 { out.replaceSubrange(0..<plain, with: ["steps 1-\(plain) ok"]) }
        for (window, title, lines) in course.windows where course.touched.contains(window) {
            if course.touched.count > 1 { out.append("in \(quote(title)):") }
            if let now = course.fresh[window] ?? (try? read(window)) {
                let changes = meter.clock(\.text) { diff(from: lines, to: now) }
                if !(course.outside.contains(window) && changes.hasPrefix("(no change")) { out.append(changes) }
                if shown[client]?[window] != nil { shown[client]![window] = now.lines }
            } else if desktop.locked { out.append("the screen is locked, so the window cannot be read") }
            else if case .dead = tree.look(window) { out.append("- \(quote(title)) is gone") }
            else { out.append("the window cannot be read now") }
        }
        return Reply(ok: good, text: out.joined(separator: "\n"), code: code, done: done)
    }

    /// Gate, one delivery, settle, verdict (R23 to R26, R31 to R34).
    /// `pass` takes the place of the approval for a caller that has one for the whole of what it does. It gets why the step is sensitive and its target, and throws to stop it.
    /// Whatever this throws, it throws before anything was delivered.
    func perform(_ step: Step, _ client: String, _ course: inout Course<T.Handle>, pass: ((String?, T.Handle) throws -> Void)? = nil) throws -> (Verdict, String) {
        try permitted()
        var step = step
        if step.verb == .attach, step.file == nil { step.file = try Staged(step.value!) }
        if step.foreground, headless { throw Failure(.bad_request, "nothing comes to the front in a headless call") }
        var record = Record(time: 0, client: client, step: step.verb.rawValue, ref: step.ref, app: "", window: "", role: "", label: "", decision: "")
        func log(_ decision: String) throws {
            record.time = Date().timeIntervalSince1970
            record.decision = decision
            do { try self.log(record) } catch { throw Failure(.refused, "no action without a log: \(error)") }
        }
        do {
            var approved: Claim?
            /// The only way to a target. A sensitive one passes with an approval for exactly this step, which is used up here, and has to stay the same after that.
            func gated() throws -> Target<T.Handle> {
                let target = try check(step, &record, asks: pass == nil)
                if let pass { try pass(target.risk?.what, target.handle); return target }
                guard let risk = target.risk else { return target }
                guard let approvals = try asking() else { throw off(risk.what, risk.would) }
                if let approved {
                    guard claim(step, target, content: approved.content) == approved else { throw Stopped(verdict: .stale, reason: "it changed after it was approved, nothing was delivered") }
                    return target
                }
                let content = try target.window.map { Claim.digest(calm(try read($0), step.verb)) } ?? ""
                let claim = claim(step, target, content: content), answer = approvals.use(claim, client)
                guard answer.good else {
                    if headless { throw Stopped(verdict: .refused, reason: "class=\(risk.what)\nwould \(risk.would), and nobody is there to approve it. A grant is for `send` only.") }
                    let id = approvals.ask(claim, risk.would, client)
                    throw Stopped(verdict: .needs_permission, reason: "id=\(id) class=\(risk.what)\nwould \(risk.would)\n" + (answer.void ? "The approval before this is void, because something changed since.\n" : "")
                        + "Only a person at this Mac can approve it, with a finger: quickhand approve \(id)\nThen send this step again, within 5 minutes. Any change in the window ends the approval.")
                }
                approved = claim
                return target
            }
            var target = try gated()
            if let ref = step.expect?.ref {
                guard let window = reader.window(of: ref) else { throw Failure(.not_found, "no such ref to expect something of") }
                _ = try inScope(window)
            }
            let app = target.app
            var via = if case .keys = target.route { Via.event } else { step.foreground ? Via.foreground : .ax }
            func unspoiled() throws {
                if spoiled.contains("\(app.pid) \(via)") { throw Stopped(verdict: .refused, reason: "via=\(via) brought this app to the front before and is not used for it again") }
            }
            try unspoiled()

            /// Remembers where the closing diff of this window starts: at what the client last saw, or right before the first step.
            func open(_ reading: () throws -> Reading) throws {
                guard let window = target.window, !course.windows.contains(where: { $0.handle == window }) else { return }
                course.windows.append((window, target.title, try shown[client]?[window] ?? reading().lines))
            }
            if case .nothing = target.route, step.expect == nil { try log("ok"); return (.ok, "ok, it was so already and nothing was delivered") }
            // Before anything reaches the app, and giving an element the focus is something.
            try log("run")
            approvals.void(app.pid)

            let front = (is: desktop.isFront(app), top: desktop.top())
            /// Whether the step put the app in front of the person, and what was done about it (R28).
            // shortcut: a person who goes to this app during the step looks the same and is sent back once
            func disruption() -> String? {
                if raised || front.is || !desktop.isFront(app) && (desktop.top() != app.pid || front.top == app.pid) { return nil }
                spoiled.insert("\(app.pid) \(via)")
                let back = front.top.map { $0 != app.pid && desktop.bringBack($0) } ?? false
                return "disrupted: the app came to the front, " + (back ? "and the one before it was put back" : "and the one before it could not be put back")
            }
            /// Brings the app to the front because the caller asked for it, and back again however the step ends (R27).
            var raised = false
            func back() -> String {
                raised = false
                return "disrupted: the app was in front for this step, as asked, and the one before it " + (front.top.map(desktop.bringBack) == true ? "was put back" : "could not be put back")
            }
            defer { if raised { _ = back() } }
            if via == .foreground, !front.is {
                raised = true
                _ = desktop.bringBack(app.pid)
                for _ in 0..<20 where !desktop.isFront(app) { usleep(50_000) }
                guard desktop.isFront(app) else { throw Stopped(verdict: .refused, reason: "the app did not come to the front, nothing was delivered") }
            }
            /// Keys go to whatever has the focus, so the target has to have it (R29).
            func aim() throws {
                func no(_ reason: String) -> Stopped { Stopped(verdict: .refused, reason: reason + (step.verb == .attach ? ", nothing was pasted" : ", nothing was typed")) }
                guard via != .event || tree.canPost else { throw Failure(.no_permission, "the engine may not post events: System Settings, Privacy & Security, Accessibility") }
                guard let window = target.window, desktop.isMain(window, of: app) else { throw no((step.verb == .attach ? "a paste" : "keys") + " only reach\(step.verb == .attach ? "es" : "") the main window of an app, and this is another one") }
                if target.line.kind == .window || target.line.flags.contains("focused") { return }
                try open { try read(window) }
                course.fresh = [:]
                let moved = tree.settled(target.handle, late: false, limit: step.limit) { tree.focus(target.handle) }
                if case .refused(let reason) = moved { throw no(reason) }
                course.touched.insert(window)
                if let disrupted = disruption() { throw no(disrupted) }
                target = try gated()
                guard target.line.flags.contains("focused") else { throw no("it did not take the focus") }
                if step.verb == .type, !tree.cursorToEnd(target.handle) { throw no("the cursor cannot be put behind its text") }
            }
            if via == .event || step.verb == .attach { try aim() }
            var paste: T.Handle?, holding = false
            defer { if holding { _ = clipboard?.putBack() } }
            if step.verb == .attach {
                guard let clipboard else { throw Stopped(verdict: .refused, reason: "there is no clipboard here") }
                if let closed = clipboard.closed { throw Failure(.no_permission, closed) }
                paste = pasteItem(of: app)
                if paste == nil { throw Stopped(verdict: .refused, reason: "the app has no menu item for cmd+V, nothing was pasted") }
            }

            let looks = [.press, .key, .scroll, .menu, .context, .attach].contains(step.verb) || step.expect?.needsRead == true
            var before: Reading?
            if let window = target.window, looks || shown[client]?[window] == nil && !course.windows.contains(where: { $0.handle == window }) {
                before = try course.fresh[window] ?? read(window)
                // What is delivered is what was checked last, right before.
                target = try gated()
                if via == .event || step.verb == .attach, target.line.kind != .window, !target.line.flags.contains("focused") { throw Stopped(verdict: .refused, reason: "it lost the focus, nothing was typed or pasted") }
            }
            try open { before! }
            let windows = Set(desktop.windows(of: app) ?? [])
            // What only looks at the window has no effect elsewhere that is worth a word.
            let reaches = [.press, .key, .menu].contains(step.verb) || step.verb == .context && !step.path.isEmpty || step.verb == .select && target.line.kind == .menuitem
            let everywhere = reaches ? desktop.allWindows() : [:]
            // An expectation that is true already proves nothing about the step.
            let heldBefore = step.expect.flatMap { holds($0, app, before) } == true

            /// What came of a context menu: what is in it, or why nothing could be done with it.
            var listed: String?, menuless: (verdict: Verdict, reason: String)?
            /// Opens the menu of the element and chooses in it, or reads it out. A menu that can be reached is never left open.
            func choose() -> Delivery {
                let opening = tree.openMenu(target.handle, limit: step.limit)
                if case .refused = opening.delivery { return opening.delivery }
                guard let menu = opening.menu else {
                    menuless = opening.seen ? (.unverified, "a menu opened and cannot be read, it may still be open")
                        : (opening.delivery == .done ? .no_change : .unverified, (opening.delivery == .done ? "the app said yes and no menu appeared" : "the app did not answer and no menu appeared")
                            + (step.foreground || front.is ? "" : ". It may open only in front: --foreground does that, and the person will see it"))
                    return opening.delivery
                }
                func closed(_ text: String) -> String { tree.closeMenu(menu) ? text : text + "\nThe menu is still open, a person has to close it." }
                let items = tree.children(menu, role: "AXMenu").shown.compactMap { item -> (handle: T.Handle, facts: Facts)? in
                    if case .alive(let facts) = tree.look(item), !facts.title.isEmpty { (item, facts) } else { nil }
                }
                let titles = items.prefix(30).map { quote($0.facts.title) + ($0.facts.enabled ? "" : " disabled") }.joined(separator: ", ") + (items.count > 30 ? " and \(items.count - 30) more" : "")
                guard let name = step.path.first else { listed = closed("its menu has: " + titles); return .done }
                let fitting = items.filter { Self.plain($0.facts.title) == Self.plain(name) }
                guard fitting.count == 1 else { return .refused(closed("\(fitting.count) items are called \(quote(name)), there are: \(titles)")) }
                let item = fitting[0]
                if !item.facts.enabled { return .refused(closed("\(quote(name)) is disabled")) }
                if !tree.children(item.handle, role: "AXMenuItem").shown.isEmpty { return .refused(closed("\(quote(name)) is a menu and not an item")) }
                // The item itself can say more than the title that was asked for.
                do { if target.risk == nil, let what = try policy().sensitive(menu: step.path, item.facts) { return .refused(closed("class=\(what), and a person has to choose \(quote(name))")) } }
                catch { return .refused(closed("the policy cannot be read")) }
                let chosen = tree.press(item.handle)
                if case .refused(let why) = chosen { return .refused(closed(why)) }
                return chosen
            }

            func deliver() -> Delivery {
                course.fresh = [:]
                return tree.settled(target.handle, late: via == .event || step.verb == .attach, limit: step.limit) {
                    switch target.route {
                    case .press: tree.press(target.handle)
                    case .select: tree.select(target.handle)
                    case .write(let value): tree.write(target.handle, value)
                    case .insert(let text): tree.insert(target.handle, text)
                    case .keys(let keys): tree.post(keys, target.handle)
                    case .scroll: tree.scroll(target.handle, step.direction, step.pages)
                    case .paste:
                        if clipboard!.hold(step.file!.copy) { { holding = true; return tree.press(paste!) }() } else { .refused("the clipboard does not take the file") }
                    case .context: choose()
                    case .nothing: .done
                    }
                }
            }
            let start = DispatchTime.now().uptimeNanoseconds
            var delivery = deliver()
            // The only way up the ladder: rung 1 turned it down before anything reached the element (R26).
            if case .refused = delivery, case .insert(let text) = target.route, step.via == nil, disruption() == nil {
                via = .event
                try unspoiled()
                try aim()
                target.route = .keys(Self.keys(text))
                delivery = deliver()
            }
            let disrupted = disruption()
            if case .refused(let reason) = delivery { throw Stopped(verdict: .refused, reason: reason + (disrupted.map { "\n" + $0 } ?? "")) }

            if let window = target.window { course.touched.insert(window) }
            // From here on it may have happened, so nothing may end this step without saying so.
            func look() -> Reading? {
                guard looks, let window = target.window else { return nil }
                course.fresh[window] = try? read(window)
                return course.fresh[window]
            }
            var after = look()
            var held: Bool?? = step.expect.map { holds($0, app, after) }
            // Looking again is free of effects, so an expectation gets its time.
            while let now = held, now != true, DispatchTime.now().uptimeNanoseconds < start + UInt64(step.limit) * 1_000_000 {
                usleep(50_000)
                after = look()
                held = .some(holds(step.expect!, app, after))
            }
            // A paste has no sign of its own but that the window changes, and an app may take its time to read the file.
            while step.verb == .attach, step.expect == nil, let was = before, let now = after, calm(was, step.verb) == calm(now, step.verb), DispatchTime.now().uptimeNanoseconds < start + UInt64(step.limit) * 1_000_000 {
                usleep(50_000)
                after = look()
            }
            var clip: String?
            if holding { holding = false; clip = clipboard?.putBack() }
            // The element was asked after the window was read, so the diff has to be newer than that.
            if step.expect?.needsRead == false { course.fresh = [:] }
            var opened: [T.Handle] = []
            /// What happened outside the window of the step, or nil. It says what was seen, and nothing about a window it may not read.
            // shortcut: a window that another app opens by itself in the same moment looks the same, so it is named as what it is
            func outside() -> String? {
                guard let now = desktop.windows(of: app) else { return nil }
                opened = now.filter { !windows.contains($0) }
                if !opened.isEmpty { return "a new window opened" }
                guard reaches else { return nil }
                if windows.contains(where: { $0 != target.window && !now.contains($0) && { if case .dead = tree.look($0) { true } else { false } }($0) }) { return "another window of the app closed" }
                let new = desktop.allWindows().filter { $0.value.shown && everywhere[$0.key] == nil }.map(\.value.pid)
                if new.contains(app.pid) { return "the app opened a sheet or panel" }
                guard let other = new.min() else { return nil }
                let name = desktop.app(other).flatMap { (try? policy().reads($0)) == true ? quote($0.name) : nil }
                return "\(name ?? "another app") opened a window right after"
            }
            var elsewhere = outside()
            var (verdict, reason) = judge(step, target, before, after, elsewhere != nil)
            if reaches, menuless == nil, step.expect == nil, verdict == .no_change, delivery == .done {
                // Opening a window takes an app longer than the quiet moment that ends a step.
                let end = DispatchTime.now().uptimeNanoseconds + UInt64(min(patience, step.limit)) * 1_000_000
                while elsewhere == nil, DispatchTime.now().uptimeNanoseconds < end { usleep(50_000); elsewhere = outside() }
                after = look()
                (verdict, reason) = judge(step, target, before, after, elsewhere != nil)
                if verdict == .no_change { reason = "the app took it, and no effect is seen in or outside this window" + (step.verb == .menu && !step.foreground && !front.is ? ". If it works only in front: --foreground" : "") }
            }
            if let elsewhere, verdict == .ok {
                let still = before.flatMap { was in after.map { calm(was, step.verb) == calm($0, step.verb) } } ?? false
                if still || target.window == nil { reason = "outside this window: " + elsewhere }
                if still, let window = target.window { course.outside.insert(window) }
            }
            if delivery == .unknown { (verdict, reason) = (.unverified, "the app did not answer in time, the step may have happened") }
            if let expect = step.expect, let held {
                if held == nil { (verdict, reason) = (.unverified, "it cannot be told whether \(expect.words)") }
                else if held == false { (verdict, reason) = (.failed, "expected \(expect.words)" + (elsewhere.map { ", and outside this window: " + $0 } ?? "")) }
                else if !heldBefore { (verdict, reason) = (.ok, "") }
                else if verdict != .ok && reason.isEmpty { reason = "\(expect.words) was true before already" }
            }
            if let menuless { (verdict, reason) = menuless }
            if let listed {
                (verdict, reason) = (.ok, listed)
                if let window = target.window { course.outside.insert(window) }
            }
            if step.verb == .attach, verdict == .no_change, !step.foreground { reason = "the app may take a paste only in front. --foreground does that, and the person will see it" }
            try? log(verdict.rawValue)
            let returned = raised ? [back()] : []
            let lines = ["\(verdict)" + (via == .ax ? "" : " via=\(via)") + (reason.isEmpty ? "" : " " + reason)] + (disrupted.map { [$0] } ?? []) + returned + (clip.map { [$0] } ?? [])
                + opened.compactMap { reader.name(window: $0).map { "+ " + $0.text() } }
            return (verdict, lines.joined(separator: "\n"))
        } catch let stop as Stopped {
            try log(stop.verdict == .refused ? "refused " + (stop.reason.split(separator: "\n").first ?? "") : stop.verdict.rawValue)
            throw stop
        }
    }

    // MARK: Before

    /// The element a step names, if it is still the same one, the step passes the gate and a rung can do it.
    private func check(_ step: Step, _ record: inout Record, asks: Bool) throws -> Target<T.Handle> {
        if step.verb == .menu { return try item(step, &record) }
        guard let window = reader.window(of: step.ref) else { throw Failure(.not_found, "no such ref, refs come from see and find") }
        let app = try inScope(window, toOperate: true), title = reader.name(window: window)?.label ?? ""
        record.app = app.bundle
        record.window = title
        switch reader.resolve(step.ref) {
        case .unknown: throw Failure(.not_found, "no such ref, refs come from see and find")
        case .noAnswer: throw Failure(.app_not_responding, "the app did not answer and nothing was delivered, try again")
        case .stale(let lines): throw Stopped(verdict: .stale, reason: staleReason(step.ref, lines))
        case .found(let handle, let line, let facts):
            record.role = line.kind.rawValue
            // A context menu mostly belongs to a message or a row, whose text is nobody's business here.
            record.label = String((step.verb == .context ? step.path.first ?? "" : line.label).prefix(Line.limit))
            // A panel inside a window can belong to another process, such as a password manager's.
            if let owner = desktop.owner(of: handle), try policy().denies(owner) { throw Failure(.out_of_scope, "\(quote(owner.name)) is never read or operated, a person has to do that part") }
            var risk: (what: String, would: String)?
            if let what = try policy().sensitive(step, line, facts) {
                let value = step.value.map { what == "secure" ? "a text of \($0.count) characters" : quote($0) } ?? ""
                let element = "\(line.kind) \(quote(line.label))"
                let would = switch step.verb {
                case .set: "set \(element) to \(value)"
                case .type: "type \(value) into \(element)"
                case .attach: "paste \(step.file!.words) into \(element)" + (step.foreground ? ", with the app in front," : "")
                case .key: "send the key \(value) to \(element)"
                case .context: "choose \(step.path.map { quote($0) }.joined()) in the menu of \(element)" + (step.foreground ? ", with the app in front," : "")
                default: "\(step.verb) \(element)"
                }
                risk = (what, "\(would) in \(quote(title)) (\(quote(app.name)))")
                if asks { try approvable(risk!, [step.value ?? "", step.path.first ?? "", line.label, title, app.name]) }
            }
            if !facts.enabled && step.verb != .scroll { throw Stopped(verdict: .refused, reason: "it is disabled") }
            return Target(handle: handle, line: line, route: try route(step, line), window: window, app: app, title: title, risk: risk)
        }
    }

    /// The refusal of a sensitive step, with what would have happened (R34).
    func off(_ what: String, _ would: String) -> Stopped {
        Stopped(verdict: .refused, reason: "class=\(what)\nwould \(would), and sensitive actions are off. A person has to do this step.")
    }

    /// Ends a sensitive step that no one could approve: all of them while that is off, and those the sheet could not show whole.
    private func approvable(_ risk: (what: String, would: String), _ shown: [String]) throws {
        if try asking() == nil { throw off(risk.what, risk.would) }
        if shown.contains(where: { $0.unicodeScalars.count > Line.limit }) {
            throw Stopped(verdict: .refused, reason: "class=\(risk.what)\nwould \(risk.would), and that is too long for a person to see it whole before approving")
        }
    }

    private func claim(_ step: Step, _ target: Target<T.Handle>, content: String) -> Claim {
        Claim(verb: step.verb.rawValue, app: target.app.bundle, pid: target.app.pid, window: target.window.flatMap { reader.name(window: $0)?.ref } ?? "", title: target.title,
              element: step.verb == .menu ? Claim.digest([String(target.app.pid)] + step.path) : step.ref, role: target.line.kind.rawValue, label: target.line.label,
              path: step.path, via: step.via?.rawValue ?? (step.foreground ? Via.foreground.rawValue : ""), value: Claim.digest(step.file?.digest ?? step.value.map { [$0] } ?? []), content: content)
    }

    /// A menu item by its path, found in the tree of the menu bar. No menu opens on the screen.
    private func item(_ step: Step, _ record: inout Record) throws -> Target<T.Handle> {
        let found = try apps(step.ref)
        // An action never picks one of several (R10).
        guard found.count == 1 else { throw Failure(.ambiguous, "\(found.count) apps match, name one by its pid: " + found.map { "pid=\($0.pid)" }.joined(separator: " ")) }
        let app = try inScope(found[0], toOperate: true), window = desktop.windows(of: app)?.first
        let title = window.flatMap { reader.name(window: $0)?.label } ?? ""
        record.app = app.bundle
        record.window = title
        record.role = Kind.menuitem.rawValue
        record.label = String(step.path.joined(separator: " > ").prefix(Line.limit))
        func no(_ reason: String) -> Stopped { Stopped(verdict: .refused, reason: reason) }
        guard var at = desktop.menuBar(of: app) else { throw no("the app has no menu bar") }
        func entries(_ handle: T.Handle, _ role: String) -> [(handle: T.Handle, facts: Facts)] {
            tree.children(handle, role: role).shown.flatMap { child -> [(handle: T.Handle, facts: Facts)] in
                guard case .alive(let facts) = tree.look(child) else { return [] }
                return facts.role == "AXMenu" ? entries(child, facts.role) : [(child, facts)]
            }
        }
        var last = Facts(role: "AXMenuBar")
        for (depth, name) in step.path.enumerated() {
            let all = entries(at, last.role), fitting = all.filter { Self.plain($0.facts.title) == Self.plain(name) }
            guard fitting.count == 1 else {
                let named = all.map(\.facts.title).filter { !$0.isEmpty }
                let titles = named.prefix(30).map { quote($0) }.joined(separator: ", ") + (named.count > 30 ? " and \(named.count - 30) more" : "")
                throw Failure(fitting.isEmpty ? .not_found : .ambiguous, "\(fitting.count) items are called \(quote(name)), there are: \(titles)")
            }
            // Restart, Force Quit and System Settings live there, and none of them is this app's.
            if depth == 0 && fitting[0].handle == all[0].handle { throw no("the first menu belongs to the system and not to the app") }
            (at, last) = fitting[0]
        }
        var risk: (what: String, would: String)?
        if let what = try policy().sensitive(menu: step.path, last) {
            risk = (what, "choose \(step.path.map { quote($0) }.joined(separator: " > ")) in \(quote(title)) (\(quote(app.name)))")
            try approvable(risk!, step.path + [title, app.name])
        }
        if !last.enabled { throw no("it is disabled") }
        if !entries(at, last.role).isEmpty { throw no("it is a menu and not an item") }
        return Target(handle: at, line: Line(kind: .menuitem, label: last.title), route: .press, window: window, app: app, title: title, risk: risk)
    }

    /// A menu title as a person types it.
    private static func plain(_ title: String) -> String { title.lowercased().replacing("…", with: "...").trimmingCharacters(in: .whitespaces) }

    private static func keys(_ text: String) -> [Key] { text.map { Key(text: String($0)) } }

    private func route(_ step: Step, _ line: Line) throws -> Route {
        func no(_ reason: String) -> Stopped { Stopped(verdict: .refused, reason: reason) }
        let menu = "its menu would open on the screen"
        switch (step.verb, line.kind) {
        case (.scroll, .window), (.scroll, .sheet): throw no("name something inside the part that should scroll")
        case (.scroll, _): return .scroll
        case (.context, _): return .context
        case (.press, .popup): throw no(menu + ", set may work on a web page")
        case (.press, .menubutton), (.key, .popup), (.key, .menubutton): throw no(menu)
        case (.key, _): return .keys([step.chord!.key])
        case (.type, .field):
            // A tab would move the focus, and the rest of the text would land in another element.
            if step.value!.isEmpty || step.value!.unicodeScalars.contains(where: { $0.properties.generalCategory == .control }) { throw no("only a text without control characters can be typed") }
            return step.via == .event ? .keys(Self.keys(step.value!)) : .insert(step.value!)
        case (.type, _): throw no("only a field takes a text")
        case (.attach, .field): return .paste
        case (.attach, _): throw no("only a field takes a file")
        case (.press, _), (.menu, _): return .press
        case (.select, .row): return line.flags.contains("selected") ? .nothing : .select
        case (.select, .radio): return line.value == .number(1) ? .nothing : .press
        case (.select, .menuitem): return .press
        case (.select, _): throw no("select is for a row, a tab or a menu item")
        case (.set, .field), (.set, .popup):
            return line.value == .text(step.value!) ? .nothing : .write(.text(step.value!))
        case (.set, .checkbox), (.set, .radio), (.set, .disclosure):
            guard let on = ["on": 1.0, "off": 0.0][step.value!] else { throw no("its value is on or off") }
            guard case .number(let now)? = line.value else { throw no("its state cannot be read") }
            if now == on { return .nothing }
            if line.kind == .radio && on == 0 { throw no("set another one of the group on instead") }
            return .press
        case (.set, .slider), (.set, .stepper):
            guard let number = Double(step.value!), number.isFinite else { throw no("its value is a number") }
            return line.value == .number(number) ? .nothing : .write(.number(number))
        case (.set, _): throw no("a \(line.kind) has no value to set")
        }
    }

    // MARK: After

    /// What was seen, compared with what the step should do. A missing sign is never called a success (D10).
    private func judge(_ step: Step, _ target: Target<T.Handle>, _ before: Reading?, _ after: Reading?, _ opened: Bool) -> (Verdict, String) {
        let was = target.line
        func now() -> Line? { if case .found(_, let line, _) = reader.resolve(step.ref) { line } else { nil } }
        switch step.verb {
        case .set:
            guard let value = now()?.value else { return (.unverified, "its value cannot be read back") }
            let holds = switch value {
            case .text(let text): text == step.value
            case .number(let number): number == (["on": 1, "off": 0][step.value!] ?? Double(step.value!))
            }
            return holds ? (.ok, "") : value == was.value ? (.no_change, "") : (.failed, "it holds another value now")
        case .type:
            guard case .text(let text)? = now()?.value else { return (.unverified, "its text cannot be read back") }
            var old = ""
            if case .text(let before)? = was.value { old = before }
            if text == old { return (.no_change, "") }
            // It has to be there once more than before, or be all there is.
            let times = { (s: String) in s.components(separatedBy: step.value!).count }
            return text == step.value || times(text) > times(old) ? (.ok, "") : (.failed, "it holds another text now")
        case .select where was.kind == .row || was.kind == .radio:
            guard let now = now() else { return (.unverified, "it is gone") }
            return now.flags.contains("selected") || now.value == .number(1) ? (.ok, "") : (.no_change, "")
        case .select, .press, .key, .scroll, .menu, .context, .attach:
            if opened { return (.ok, "") }
            guard let after, let before else {
                guard let window = target.window else { return (.unverified, "the app has no window to look at") }
                if case .dead = tree.look(window) { return (.ok, "") }
                return (.unverified, "the window cannot be read now")
            }
            // A walk that stopped early misses lines, and that must not look like a change.
            if before.stopped != nil || after.stopped != nil { return (.unverified, "the window was not read to its end") }
            // Moving the focus is all that a tab does, and no effect of a press.
            return calm(before, step.verb) == calm(after, step.verb) ? (.no_change, "") : (.ok, "")
        }
    }

    /// The lines, without the focus where that can move without the step having done anything.
    // shortcut: a change that only happened at the same time, such as a clock, passes for an effect, `expect` names the real one
    private func calm(_ reading: Reading, _ verb: Step.Verb) -> [String] {
        reading.lines.map { var line = $0; if verb != .key { line.flags.removeAll { $0 == "focused" } }; return line.text(full: true) }
    }

    /// True, false, or nil when it cannot be told.
    func holds(_ expect: Expectation, _ app: App, _ reading: Reading?) -> Bool? {
        /// A line that is missing from a walk that stopped early may still be there.
        func among(_ match: (Line) -> Bool) -> Bool? {
            guard let reading else { return nil }
            return reading.lines.contains(where: match) ? true : reading.stopped == nil ? false : nil
        }
        func line() -> Line? { if case .found(_, let line, _) = reader.resolve(expect.ref!) { line } else { nil } }
        switch expect.what {
        case .enabled(let on): return line().map { $0.flags.contains("disabled") != on }
        case .value(let text, let whole):
            guard let line = line() else { return nil }
            let value: String
            switch line.value {
            case .text(let text): value = text
            case .number(let number): value = [.checkbox, .radio].contains(line.kind) ? ["off", "on"][safe: Int(number)] ?? "mixed" : number == number.rounded() && abs(number) < 1e15 ? "\(Int(number))" : "\(number)"
            case nil: return nil
            }
            return whole ? value == text : value.contains(text)
        case .gone:
            if case .stale = reader.resolve(expect.ref!), reader.isDead(expect.ref!) { return true }
            // Apps keep some elements after they left the window.
            return among { $0.ref == expect.ref }.map { !$0 }
        case .exists(let kind, let text):
            return among { line in (kind == nil || line.kind == kind) && ([line.label] + line.cells).contains { $0.lowercased() == text.lowercased() } }
        case .window(let title):
            func fits(_ line: Line) -> Bool { line.label.lowercased().contains(title.lowercased()) }
            guard let windows = desktop.windows(of: app) else { return nil }
            if windows.contains(where: { reader.name(window: $0).map(fits) ?? false }) { return true }
            return reading == nil ? false : among { $0.kind == .sheet && fits($0) }
        }
    }
}

private extension Array {
    subscript(safe i: Int) -> Element? { indices.contains(i) ? self[i] : nil }
}
