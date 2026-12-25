import Foundation

/// What became of one call that should change something in an app.
public enum Delivery: Equatable {
    case done
    /// Certain that nothing reached the element.
    case refused(String)
    /// No answer or an unclear one, so it may have happened. Never followed by a second try (R26).
    case unknown
}

struct Step {
    enum Verb: String { case press, set, select, type, key }
    var verb: Verb, ref: String, value: String?, chord: Chord?, via: Via?

    init(_ words: [String], via name: String?) throws {
        guard let verb = words.first.flatMap(Verb.init) else { throw Failure(.bad_request, "a step is press REF, set REF VALUE, select REF, type REF TEXT or key REF CHORD") }
        let hasValue = [.set, .type, .key].contains(verb)
        guard words.count == (hasValue ? 3 : 2) else { throw Failure(.bad_request, hasValue ? "\(verb) needs a ref and one value" : "\(verb) needs one ref") }
        self.verb = verb; ref = words[1]; value = hasValue ? words[2] : nil
        if verb == .key { chord = try Chord(words[2]) }
        if let name {
            via = Via(rawValue: name)
            guard via != nil, verb == .type else { throw Failure(.bad_request, "--via is ax or event, and only for type") }
        }
    }
}

/// The rungs that exist (D9). The third one, the foreground, is not built, so nothing can choose it (R27).
enum Via: String { case ax, event }

enum Verdict: String { case ok, no_change, failed, unverified, refused, stale }

/// Ends a step before anything was delivered.
private struct Stopped: Error { var verdict: Verdict, reason: String }

private enum Route { case press, select, write(Value), insert(String), keys([Key]), nothing }

extension Session {
    /// Gate, one delivery, settle, verdict, and what changed (R22 to R26, R31 to R34).
    // shortcut: one step per call and no expectation yet, spec R22 comes with them
    func act(_ args: Arguments, _ client: String) throws -> Reply {
        try args.only(3, ["via"])
        let step = try Step(args.words, via: args["via"])
        try permitted()
        guard let window = reader.window(of: step.ref) else { throw Failure(.not_found, "no such ref, refs come from see and find") }
        let app = try inScope(window, toOperate: true)
        let title = reader.name(window: window)?.label ?? ""
        var record = Record(time: 0, client: client, step: step.verb.rawValue, ref: step.ref, app: app.bundle, window: title, role: "", label: "", decision: "")
        func log(_ decision: String) throws {
            record.time = Date().timeIntervalSince1970
            record.decision = decision
            do { try self.log(record) } catch { throw Failure(.refused, "no action without a log: \(error)") }
        }

        do {
            var target = try check(step, title, app, &record)
            var via = if case .keys = target.route { Via.event } else { Via.ax }
            func unspoiled() throws {
                if spoiled.contains("\(app.pid) \(via)") { throw Stopped(verdict: .refused, reason: "via=\(via) brought this app to the front before and is not used for it again") }
            }
            try unspoiled()
            if case .nothing = target.route { try log("ok"); return Reply(ok: true, text: "step 1 ok, it was so already and nothing was delivered") }
            // Before anything reaches the app, and giving an element the focus is something.
            try log("run")
            let front = (is: desktop.isFront(app), top: desktop.top())
            /// Whether the step put the app in front of the person, and what was done about it (R28).
            // shortcut: a person who goes to this app during the step looks the same and is sent back once
            func disruption() -> String? {
                if front.is || !desktop.isFront(app) && (desktop.top() != app.pid || front.top == app.pid) { return nil }
                spoiled.insert("\(app.pid) \(via)")
                let back = front.top.map { $0 != app.pid && desktop.bringBack($0) } ?? false
                return "disrupted: the app came to the front, " + (back ? "and the one before it was put back" : "and the one before it could not be put back")
            }
            /// Keys go to whatever has the focus, so the target has to have it (R29).
            func aim() throws {
                func no(_ reason: String) -> Stopped { Stopped(verdict: .refused, reason: reason + ", nothing was typed") }
                guard tree.canPost else { throw Failure(.no_permission, "the engine may not post events: System Settings, Privacy & Security, Accessibility") }
                guard desktop.isMain(window, of: app) else { throw no("keys only reach the main window of an app, and this is another one") }
                if target.line.kind == .window || target.line.flags.contains("focused") { return }
                let moved = tree.settled(window, late: false) { tree.focus(target.handle) }
                if let disrupted = disruption() { throw no(disrupted) }
                if case .refused(let reason) = moved { throw no(reason) }
                target = try check(step, title, app, &record)
                guard target.line.flags.contains("focused") else { throw no("it did not take the focus") }
                if step.verb == .type, !tree.cursorToEnd(target.handle) { throw no("the cursor cannot be put behind its text") }
            }
            if via == .event { try aim() }

            let seen = shown[client]?[window]
            var before: Reading?
            if step.verb == .press || step.verb == .key || seen == nil {
                before = try read(window)
                // What is delivered is what was checked last, right before.
                target = try check(step, title, app, &record)
                if via == .event, target.line.kind != .window, !target.line.flags.contains("focused") { throw Stopped(verdict: .refused, reason: "it lost the focus, nothing was typed") }
            }
            let windows = Set(desktop.windows(of: app) ?? [])
            func deliver() -> Delivery {
                tree.settled(window, late: via == .event) {
                    switch target.route {
                    case .press: tree.press(target.handle)
                    case .select: tree.select(target.handle)
                    case .write(let value): tree.write(target.handle, value)
                    case .insert(let text): tree.insert(target.handle, text)
                    case .keys(let keys): tree.post(keys, window)
                    case .nothing: .done
                    }
                }
            }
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

            // From here on it may have happened, so nothing may end this call without saying so.
            let after = try? read(window)
            let opened = (desktop.windows(of: app) ?? []).filter { !windows.contains($0) }
            var (verdict, reason) = judge(step, target.line, before, after, opened.isEmpty)
            if delivery == .unknown { (verdict, reason) = (.unverified, "the app did not answer in time, the step may have happened") }
            try? log(verdict.rawValue)
            var out = ["step 1 \(verdict) via=\(via)" + (reason.isEmpty ? "" : " " + reason)] + (disrupted.map { [$0] } ?? [])
            out += opened.compactMap { reader.name(window: $0).map { "+ " + $0.text() } }
            if let after {
                out.append(diff(from: seen ?? before!.lines, to: after))
                if seen != nil { shown[client]![window] = after.lines }
            } else if desktop.locked { out.append("the screen is locked, so the window cannot be read") }
            else if case .dead = tree.look(window) { out.append("- \(quote(title)) is gone") }
            else { out.append("the window cannot be read now") }
            return Reply(ok: verdict == .ok, text: out.joined(separator: "\n"))
        } catch let stop as Stopped {
            try log(stop.verdict == .refused ? "refused " + (stop.reason.split(separator: "\n").first ?? "") : stop.verdict.rawValue)
            return Reply(ok: false, text: "step 1 \(stop.verdict) \(stop.reason)")
        }
    }

    /// The element behind the ref, if it is still the same one, the step passes the gate and rung 1 can do it.
    private func check(_ step: Step, _ title: String, _ app: App, _ record: inout Record) throws -> (handle: T.Handle, line: Line, route: Route) {
        switch reader.resolve(step.ref) {
        case .unknown: throw Failure(.not_found, "no such ref, refs come from see and find")
        case .noAnswer: throw Failure(.app_not_responding, "nothing was delivered, try again")
        case .stale(let lines): throw Stopped(verdict: .stale, reason: staleReason(step.ref, lines))
        case .found(let handle, let line, let facts):
            record.role = line.kind.rawValue
            record.label = String(line.label.prefix(Line.limit))
            // A panel inside a window can belong to another process, such as a password manager's.
            if let owner = desktop.owner(of: handle), try policy().denies(owner) { throw Failure(.out_of_scope, "\(quote(owner.name)) is never read or operated") }
            if let what = try policy().sensitive(step, line, facts) {
                let value = step.value.map { what == "secure" ? "a text of \($0.count) characters" : quote($0) } ?? ""
                let element = "\(line.kind) \(quote(line.label))"
                let would = switch step.verb {
                case .press, .select: "\(step.verb) \(element)"
                case .set: "set \(element) to \(value)"
                case .type: "type \(value) into \(element)"
                case .key: "send the key \(value) to \(element)"
                }
                throw Stopped(verdict: .refused, reason: "class=\(what)\nwould \(would) in \(quote(title)) (\(quote(app.name))), and sensitive actions are off")
            }
            if !facts.enabled { throw Stopped(verdict: .refused, reason: "it is disabled") }
            return (handle, line, try route(step, line))
        }
    }

    private static func keys(_ text: String) -> [Key] { text.map { Key(text: String($0)) } }

    private func route(_ step: Step, _ line: Line) throws -> Route {
        func no(_ reason: String) -> Stopped { Stopped(verdict: .refused, reason: reason) }
        let menu = "its menu would open on the screen"
        switch (step.verb, line.kind) {
        case (.press, .popup), (.press, .menubutton), (.key, .popup), (.key, .menubutton): throw no(menu)
        case (.key, _): return .keys([step.chord!.key])
        case (.type, .field):
            // A tab would move the focus, and the rest of the text would land in another element.
            if step.value!.isEmpty || step.value!.unicodeScalars.contains(where: { $0.properties.generalCategory == .control }) { throw no("only a text without control characters can be typed") }
            return step.via == .event ? .keys(Self.keys(step.value!)) : .insert(step.value!)
        case (.type, _): throw no("only a field takes a text")
        case (.press, _): return .press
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

    /// What was seen, compared with what the step should do. A missing sign is never called a success (D10).
    private func judge(_ step: Step, _ was: Line, _ before: Reading?, _ after: Reading?, _ noWindowOpened: Bool) -> (Verdict, String) {
        var now: Line?
        if case .found(_, let line, _) = reader.resolve(step.ref) { now = line }
        switch step.verb {
        case .set:
            guard let value = now?.value else { return (.unverified, "its value cannot be read back") }
            let holds = switch value {
            case .text(let text): text == step.value
            case .number(let number): number == (["on": 1, "off": 0][step.value!] ?? Double(step.value!))
            }
            return holds ? (.ok, "") : value == was.value ? (.no_change, "") : (.failed, "it holds another value now")
        case .type:
            guard case .text(let text)? = now?.value else { return (.unverified, "its text cannot be read back") }
            guard now!.value != was.value else { return (.no_change, "") }
            var old = ""
            if case .text(let before)? = was.value { old = before }
            // It has to be there once more than before, or be all there is.
            let times = { (s: String) in s.components(separatedBy: step.value!).count }
            return text == step.value || times(text) > times(old) ? (.ok, "") : (.failed, "it holds another text now")
        case .select:
            guard let now else { return (.unverified, "it is gone") }
            if was.kind == .row || was.kind == .radio { return now.flags.contains("selected") || now.value == .number(1) ? (.ok, "") : (.no_change, "") }
            fallthrough
        case .press, .key:
            if !noWindowOpened { return (.ok, "") }
            guard let after, let before else { return tree.isGone(reader.window(of: step.ref)) ? (.ok, "") : (.unverified, "") }
            // A walk that stopped early misses lines, and that must not look like a change.
            if before.stopped != nil || after.stopped != nil { return (.unverified, "the window was not read to its end") }
            // Moving the focus is all that a tab does, and no effect of a press.
            return calm(before, step.verb) == calm(after, step.verb) ? (.no_change, "") : (.ok, "")
        }
    }

    /// The lines, without the focus where that can move without the step having done anything.
    // shortcut: a change that only happened at the same time, such as a clock, passes for an effect, `expect` will name the real one
    private func calm(_ reading: Reading, _ verb: Step.Verb) -> [String] {
        reading.lines.map { var line = $0; if verb != .key { line.flags.removeAll { $0 == "focused" } }; return line.text(full: true) }
    }
}

private extension Tree {
    func isGone(_ handle: Handle?) -> Bool {
        guard let handle, case .dead = look(handle) else { return false }
        return true
    }
}
