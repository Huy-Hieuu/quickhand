import ApplicationServices

/// One key going down and up.
public struct Key: Equatable {
    /// Nil for a character, whose key depends on the keyboard layout of the moment.
    public var code: UInt16?
    public var text = ""
    public var flags: UInt64 = 0
}

/// A chord such as `cmd+shift+z`, `tab` or `down`.
struct Chord: Equatable {
    var modifiers: Set<String> = [], name: String

    private static let codes: [String: UInt16] = [
        "tab": 48, "escape": 53, "left": 123, "right": 124, "down": 125, "up": 126, "pageup": 116, "pagedown": 121, "home": 115, "end": 119,
        "delete": 51, "forwarddelete": 117, "space": 49, "return": 36, "enter": 76,
    ]
    private static let flags: [String: CGEventFlags] = ["cmd": .maskCommand, "shift": .maskShift, "alt": .maskAlternate, "ctrl": .maskControl]
    private static let aliases = ["command": "cmd", "option": "alt", "opt": "alt", "control": "ctrl", "esc": "escape", "backspace": "delete"]

    init(_ text: String) throws {
        var parts = text.lowercased().split(separator: "+", omittingEmptySubsequences: false).map { Self.aliases[String($0)] ?? String($0) }
        name = parts.removeLast()
        modifiers = Set(parts)
        guard modifiers.allSatisfy({ Self.flags[$0] != nil }), modifiers.count == parts.count,
              Self.codes[name] != nil || name.count == 1 && name != " " else {
            throw Failure(.bad_request, "a key is a character or one of \(Self.codes.keys.sorted().joined(separator: ", ")), with cmd+, shift+, alt+ or ctrl+ before it")
        }
    }

    var key: Key {
        Key(code: Self.codes[name], text: Self.codes[name] == nil ? name : "", flags: modifiers.reduce(0) { $0 | Self.flags[$1]!.rawValue })
    }

    /// Why this chord is not sent to that kind of element, or nil.
    /// A shortcut has no label to look at: cmd+shift+d sends in one app and does nothing in the next. So only chords with one known meaning pass.
    func sensitive(on kind: Kind) -> String? {
        let arrows: Set = ["left", "right", "up", "down"]
        // Return presses the default button, which may be Send.
        if ["return", "enter"].contains(name) { return "return" }
        if ["delete", "forwarddelete"].contains(name) { return kind == .field && modifiers.isSubset(of: ["alt", "cmd"]) ? nil : "delete" }
        if modifiers.contains("ctrl") { return "shortcut" }
        if modifiers.contains("cmd") {
            let known = arrows.contains(name) || (modifiers == ["cmd"] && ["a", "z", "s", "f", "g"].contains(name)) || (modifiers == ["cmd", "shift"] && ["z", "g"].contains(name))
            return known ? nil : "shortcut"
        }
        // On a control, space is a press of it, and its label has been checked. Anywhere else a character can be a shortcut.
        if name == "space" { return kind.isContainer ? "shortcut" : nil }
        return Self.codes[name] != nil || kind == .field ? nil : "shortcut"
    }
}

extension AXTree {
    public var canPost: Bool { CGPreflightPostEventAccess() }

    /// Rung 2: key events to one process. The pointer, the front app and what the person types are not involved (R26, R27).
    public func post(_ keys: [Key], _ window: AXUIElement) -> Delivery {
        var pid = pid_t()
        // A state of its own, so a modifier the person holds down is not mixed in.
        guard AXUIElementGetPid(window, &pid) == .success, let source = CGEventSource(stateID: .privateState) else { return .refused("its process cannot be told") }
        var codes: [String: UInt16] = [:]
        for code in (0..<128 as Range<UInt16>).reversed() {
            guard let event = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: true) else { continue }
            var units = [UniChar](repeating: 0, count: 4), count = 0
            event.keyboardGetUnicodeString(maxStringLength: 4, actualStringLength: &count, unicodeString: &units)
            codes[String(decoding: units[..<count], as: UTF16.self)] = code
        }
        var events: [CGEvent] = []
        for key in keys {
            let shortcut = key.flags != 0
            guard let code = key.code ?? codes[key.text.lowercased()] ?? (shortcut ? nil : 0) else { return .refused("this keyboard layout has no such key") }
            for down in [true, false] {
                guard let event = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: down) else { return .refused("no event could be made") }
                event.flags = CGEventFlags(rawValue: key.flags)
                if !key.text.isEmpty && !shortcut { let units = Array(key.text.utf16); event.keyboardSetUnicodeString(stringLength: units.count, unicodeString: units) }
                events.append(event)
            }
        }
        // Everything was made before the first one leaves, so a refusal above means that nothing was typed.
        events.forEach { $0.postToPid(pid) }
        return .done
    }
}
