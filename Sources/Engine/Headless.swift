import Foundation

/// What a script gets from `--headless` (R57 to R59): one line of JSON and an exit code. No sheet is ever shown for such a call.
public enum Headless {
    /// What a script may ask for. Whatever needs a person is left out.
    public static let verbs: Set = ["apps", "see", "find", "act", "send", "wait", "look", "doctor", "grants", "revoke", "stop"]

    /// 0 done, 1 not done, 2 not understood, 3 it may have happened, 4 a person has to do something first, 5 the screen is locked, 6 no engine.
    public static func exit(_ reply: Reply) -> Int32 {
        if reply.ok { return 0 }
        // Send was not pressed, and that is certain, whatever became of the steps before it.
        if reply.code == Outcome.not_sent.rawValue, ["unverified", "failed", "no_change"].contains(reply.why) { return 1 }
        return switch reply.why ?? reply.code ?? "" {
        case "bad_request": 2
        case "unknown", "unverified", "failed", "no_change": 3
        case "needs_permission", "no_permission", "out_of_scope", "attached": 4
        case "screen_locked": 5
        case "no_engine": 6
        default: 1
        }
    }

    public static func json(_ reply: Reply) -> String {
        struct Out: Encodable { var ok: Bool, code: String, why: String?, done: Int?, exit: Int32, text: String }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let out = Out(ok: reply.ok, code: reply.code ?? (reply.ok ? "ok" : "error"), why: reply.why, done: reply.done, exit: exit(reply), text: reply.text)
        return String(decoding: try! encoder.encode(out), as: UTF8.self)
    }
}

extension Session {
    /// A name as a person can type it: apps put marks into it that say in which direction to write and that nobody sees.
    static func typed(_ name: String) -> String {
        String(String.UnicodeScalarView(name.unicodeScalars.filter { $0 == "\u{200D}" || $0.properties.generalCategory != .format })).trimmingCharacters(in: .whitespaces)
    }

    /// The field and the recipient of the one conversation in a window that has this name above it. For a caller without refs.
    func conversation(app name: String, window title: String?, with label: String) throws -> (field: String, to: String) {
        let found = try apps(name)
        guard found.count == 1 else { throw Failure(.ambiguous, "\(found.count) apps match, name one by its pid: " + found.map { "pid=\($0.pid)" }.joined(separator: " ")) }
        let app = try inScope(found[0], toOperate: true)
        let (window, note) = try target(try Arguments(["send", "--app", "\(app.pid)"] + (title.map { ["--window", $0] } ?? []), byPosition: false))
        // An action never picks one of several (R10).
        if let note { throw Failure(.ambiguous, "name the window with --window: " + note) }
        let lines = try read(window).lines
        let fields = lines.filter { $0.kind == .field && !$0.flags.contains("secure") && !$0.flags.contains("disabled") }, names = lines.filter { Self.typed($0.label) == Self.typed(label) && $0.kind != .field }
        if names.isEmpty { throw Failure(.not_found, "\(quote(label)) is not shown in the window, the whole name has to be given as it is written there") }
        guard fields.count * names.count <= 40 else { throw Failure(.ambiguous, "too many fields or names in this window, use refs") }
        var fitting: [(field: String, to: String)] = [], why = "there is no field to write in"
        for field in fields {
            for to in names {
                do { _ = try recipient(field.ref, to.ref, window, app); fitting.append((field.ref, to.ref)); break } catch let stop as Stopped { why = stop.reason }
            }
        }
        guard let one = fitting.first else { throw Failure(.not_found, "no conversation with \(quote(label)) is open: \(why)") }
        guard fitting.count == 1 else { throw Failure(.ambiguous, "\(fitting.count) fields could be meant, use refs: " + fitting.map(\.field).joined(separator: " ")) }
        return one
    }
}
