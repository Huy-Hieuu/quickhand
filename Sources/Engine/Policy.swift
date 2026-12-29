import Foundation

/// The gate (spec 4): which apps may be read and operated, and which steps are sensitive.
/// Nothing in here is ever read from a window, and no request can change it.
public struct Policy {
    /// Bundle ids. Empty means: read any app that is not denied, operate none.
    private var allowed = Set<String>()
    private var denied = Policy.never
    /// Whether a sensitive step may ask for a finger. It lets nothing through by itself: without this line no one is asked, and with it nothing runs without one.
    private(set) var asks = false
    /// All that a Send button may be called, for `send`. A longer label such as "Send payment" is another button.
    private var sending: Set = ["send", "sendmessage"]
    private var verbs = ["send", "submit", "post", "publish", "delete", "remove", "erase", "pay", "buy", "purchase", "order", "transfer", "confirm", "signin"]

    public init() {}

    /// Lines of `allow BUNDLE_ID`, `deny BUNDLE_ID`, `verb WORD`, `send LABEL` and `sensitive touchid`, and `#` for a comment. A line it does not know closes everything.
    public init(_ text: String) throws {
        for (n, line) in text.split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
            let line = line.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("#") { continue }
            let parts = line.split(maxSplits: 1, whereSeparator: \.isWhitespace).map(String.init)
            let bad = Failure(.out_of_scope, "nothing is allowed while line \(n + 1) of policy.txt is not understood")
            guard parts.count == 2 else { throw bad }
            switch parts[0] {
            case "allow": allowed.insert(parts[1].lowercased())
            case "deny": denied.append(parts[1].lowercased())
            case "verb" where !Self.letters(parts[1]).isEmpty: verbs.append(Self.letters(parts[1]))
            case "send" where !Self.letters(parts[1]).isEmpty:
                sending.insert(Self.letters(parts[1]))
                verbs.append(Self.letters(parts[1]))        // what sends is sensitive everywhere
            case "sensitive" where parts[1].lowercased() == "touchid": asks = true
            default: throw bad
            }
        }
    }

    /// The file in the engine's own directory. None means the default.
    public static func load(_ directory: String) throws -> Policy {
        let path = directory + "/policy.txt"
        var info = stat()
        if lstat(path, &info) != 0 && errno == ENOENT { return Policy() }
        guard let text = try? String(contentsOfFile: path, encoding: .utf8) else { throw Failure(.out_of_scope, "nothing is allowed while policy.txt cannot be read") }
        return try Policy(text)
    }

    /// Starts of bundle ids and of names (R32). System Settings as a whole, because its panes can only be told apart by their text.
    // shortcut: known products only, a password manager missing here needs a `deny` line
    private static let never = [
        "com.apple.keychainaccess", "com.apple.passwords", "com.apple.securityagent", "com.apple.localauthentication", "com.apple.coreservicesuiagent",
        "com.apple.usernotificationcenter", "com.apple.systempreferences", "com.apple.systemsettings", "com.1password", "com.agilebits", "com.bitwarden",
        "com.lastpass", "com.dashlane", "org.keepassxc", "com.keepersecurity", "in.sinew.enpass", "com.nordpass", "me.proton.pass", "com.markmcguill.strongbox",
        "keychain access", "passwords", "1password", "bitwarden", "lastpass", "dashlane", "keepass", "keeper password", "enpass", "nordpass", "proton pass",
        "strongbox", "system settings", "system preferences",
    ]

    var summary: String {
        allowed.isEmpty ? "any may be read, none operated. To allow one: a line `allow BUNDLE_ID` in policy.txt" : "only these may be read and operated: " + allowed.sorted().joined(separator: ", ")
    }

    func denies(_ app: App) -> Bool { denied.contains { app.bundle.lowercased().hasPrefix($0) || app.name.lowercased().hasPrefix($0) } }
    func reads(_ app: App) -> Bool { !denies(app) && (allowed.isEmpty || allowed.contains(app.bundle.lowercased())) }
    func operates(_ app: App) -> Bool { !denies(app) && allowed.contains(app.bundle.lowercased()) }

    /// Why a step is sensitive (R33), or nil. A label can only ever make a step sensitive, never allowed.
    func sensitive(_ step: Step, _ line: Line, _ facts: Facts) -> String? {
        if facts.subrole == "AXSecureTextField" { return "secure" }
        // Some apps upload what is pasted, without a further button.
        if step.verb == .attach { return "file" }
        // What is chosen counts and not what the menu belongs to: opening it changes nothing.
        if step.verb == .context {
            guard let title = step.path.first else { return nil }
            var item = Facts(role: "AXMenuItem")
            item.title = title
            return sensitive(menu: step.path, item)
        }
        // It shows more and changes nothing, and most lists have no label.
        if step.verb == .scroll { return nil }
        if step.verb == .key, let why = step.chord!.sensitive(on: line.kind) { return why }
        // The title of a window names a document and not what a key does.
        if step.verb == .key && line.kind == .window { return nil }
        // A label of signs only is an icon, which says nothing about what it does.
        if Self.letters(line.label).isEmpty { return "unlabeled" }
        var names = [line.label, facts.title, facts.description, facts.identifier]
        if line.kind == .popup, let value = step.value { names.append(value) }
        // Inside a word too, so "Resend", "btnSend" and "sign-in" count. The price is that "Reorder" and "Postal code" do as well.
        if let verb = verbs.first(where: { verb in names.contains { Self.letters($0).contains(verb) } }) { return verb }
        if step.verb == .set || step.verb == .type, line.kind == .field, step.value!.contains(where: \.isNewline) { return "line-break" }
        return nil
    }

    /// Whether a button sends and does nothing else: its label is one of the known ones, and nothing about it speaks of paying, deleting and the like.
    func sends(_ line: Line, _ facts: Facts) -> Bool {
        guard line.kind == .button, sending.contains(Self.letters(line.label)) else { return false }
        let names = [facts.title, facts.description, facts.identifier].map(Self.letters)
        return !verbs.contains { verb in !sending.contains(verb) && names.contains { $0.contains(verb) } }
    }

    /// `sensitive` for a menu item, whose whole path counts, and which can also be destructive in ways a button rarely is.
    func sensitive(menu path: [String], _ facts: Facts) -> String? {
        let destructive = ["trash", "empty", "discard", "clear", "reset", "revert", "quit", "logout", "restart", "shutdown", "services"]
        let names = path + [facts.title, facts.description, facts.identifier]
        if Self.letters(facts.title).isEmpty { return "unlabeled" }
        return (verbs + destructive).first { verb in names.contains { Self.letters($0).contains(verb) } }
    }

    /// Small letters and digits alone: no space, no sign, and nothing invisible that could split a word.
    private static func letters(_ text: String) -> String {
        String(String.UnicodeScalarView(text.precomposedStringWithCompatibilityMapping.lowercased().unicodeScalars.filter {
            CharacterSet.alphanumerics.contains($0)
        }))
    }
}

/// One line of the action log (R38). It has no place for a typed text or a field value.
public struct Record: Codable, Equatable {
    public var time: Double, client: String, step: String, ref: String, app: String, window: String, role: String, label: String
    /// `run` before a step is delivered, `refused` with its class, and afterwards the verdict.
    public var decision: String
}

/// Appends to `actions.jsonl` in the engine's directory.
// shortcut: it grows without end, about 300 bytes a line, rotate it when that ever matters
public func append(_ record: Record, _ directory: String) throws {
    var data = try JSONEncoder().encode(record)
    data.append(0x0A)
    errno = 0
    let fd = open(directory + "/actions.jsonl", O_WRONLY | O_APPEND | O_CREAT | O_CLOEXEC | O_NOFOLLOW, 0o600)
    guard fd >= 0 else { throw SocketError("cannot open actions.jsonl") }
    defer { close(fd) }
    guard data.withUnsafeBytes({ write(fd, $0.baseAddress, $0.count) }) == data.count else { throw SocketError("cannot write actions.jsonl") }
}
