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
    enum Verb: String { case press, set, select }
    var verb: Verb, ref: String, value: String?

    init(_ words: [String]) throws {
        guard let verb = words.first.flatMap(Verb.init) else { throw Failure(.bad_request, "a step is press REF, set REF VALUE or select REF") }
        guard words.count == (verb == .set ? 3 : 2) else { throw Failure(.bad_request, verb == .set ? "set needs a ref and one value" : "\(verb) needs one ref") }
        self.verb = verb; ref = words[1]; value = verb == .set ? words[2] : nil
    }
}

enum Verdict: String { case ok, no_change, failed, unverified, refused, stale }

/// Ends a step before anything was delivered.
private struct Stopped: Error { var verdict: Verdict, reason: String }

private enum Route { case press, select, write(Value), nothing }

extension Session {
    /// Gate, one delivery, settle, verdict, and what changed (R22 to R26, R31 to R34).
    // shortcut: one step per call and no expectation yet, spec R22 comes with them
    func act(_ args: Arguments, _ client: String) throws -> Reply {
        try args.only(3, [])
        let step = try Step(args.words)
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
            let seen = shown[client]?[window]
            var before: Reading?
            if step.verb == .press || seen == nil {
                before = try read(window)
                // What is delivered is what was checked last, right before.
                target = try check(step, title, app, &record)
            }
            if case .nothing = target.route { try log("ok"); return Reply(ok: true, text: "step 1 ok, it was so already and nothing was delivered") }
            let windows = Set(desktop.windows(of: app) ?? [])
            try log("run")
            let delivery = tree.settled(window) {
                switch target.route {
                case .press: tree.press(target.handle)
                case .select: tree.select(target.handle)
                case .write(let value): tree.write(target.handle, value)
                case .nothing: .done
                }
            }
            if case .refused(let reason) = delivery { throw Stopped(verdict: .refused, reason: reason) }

            // From here on it may have happened, so nothing may end this call without saying so.
            let after = try? read(window)
            let opened = (desktop.windows(of: app) ?? []).filter { !windows.contains($0) }
            var (verdict, reason) = judge(step, target.line, before, after, opened.isEmpty)
            if delivery == .unknown { (verdict, reason) = (.unverified, "the app did not answer in time, the step may have happened") }
            try? log(verdict.rawValue)
            var out = ["step 1 \(verdict) via=ax" + (reason.isEmpty ? "" : " " + reason)]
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
                let value = step.value.map { what == "secure" ? " to a text of \($0.count) characters" : " to " + quote($0) } ?? ""
                throw Stopped(verdict: .refused, reason: "class=\(what)\nwould \(step.verb) \(line.kind) \(quote(line.label))\(value) in \(quote(title)) (\(quote(app.name))), and sensitive actions are off")
            }
            if !facts.enabled { throw Stopped(verdict: .refused, reason: "it is disabled") }
            return (handle, line, try route(step, line))
        }
    }

    private func route(_ step: Step, _ line: Line) throws -> Route {
        func no(_ reason: String) -> Stopped { Stopped(verdict: .refused, reason: reason) }
        let menu = "its menu would open on the screen"
        switch (step.verb, line.kind) {
        case (.press, .popup), (.press, .menubutton): throw no(menu)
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
        case .select:
            guard let now else { return (.unverified, "it is gone") }
            if was.kind == .row || was.kind == .radio { return now.flags.contains("selected") || now.value == .number(1) ? (.ok, "") : (.no_change, "") }
            fallthrough
        case .press:
            if !noWindowOpened { return (.ok, "") }
            guard let after, let before else { return tree.isGone(reader.window(of: step.ref)) ? (.ok, "") : (.unverified, "") }
            // A walk that stopped early misses lines, and that must not look like a change.
            if before.stopped != nil || after.stopped != nil { return (.unverified, "the window was not read to its end") }
            return calm(before) == calm(after) ? (.no_change, "") : (.ok, "")
        }
    }

    /// Without the focus, which can move without the step having done anything.
    // shortcut: a change that only happened at the same time, such as a clock, passes for an effect, `expect` will name the real one
    private func calm(_ reading: Reading) -> [String] {
        reading.lines.map { var line = $0; line.flags.removeAll { $0 == "focused" }; return line.text(full: true) }
    }
}

private extension Tree {
    func isGone(_ handle: Handle?) -> Bool {
        guard let handle, case .dead = look(handle) else { return false }
        return true
    }
}
