import AppKit

/// The simulated user: system-wide key events at a steady rate, as a keyboard would send them.
/// Before each key it checks that a fixture is in front and stops otherwise, so nothing is typed into another app.
func runTypist() -> Never {
    guard CGPreflightPostEventAccess() else {
        FileHandle.standardError.write(Data("no permission to post events\n".utf8))
        exit(2)
    }
    guard let pid = argument("--pid").flatMap(pid_t.init), let seconds = argument("--seconds").flatMap(Double.init) else {
        FileHandle.standardError.write(Data("usage: fixture type --log PATH --pid USER_PID --seconds N\n".utf8))
        exit(64)
    }
    let letters = Array("abcdefghijklmnopqrstuvwxyz".utf16)
    let end = Date().addingTimeInterval(seconds)
    var sent = 0
    while Date() < end {
        // The run loop has to turn for the front app to be current.
        RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        let front = NSWorkspace.shared.frontmostApplication
        if front?.processIdentifier != pid { Log.write("front_lost", ["sent": sent]) }
        guard front?.bundleIdentifier?.hasPrefix("dev.quickhand.fixture.") == true else {
            Log.write("typist_stopped", ["sent": sent])
            exit(3)
        }
        var letter = letters[sent % letters.count]
        for down in [true, false] {
            let event = CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: down)!
            event.flags = []
            event.keyboardSetUnicodeString(stringLength: 1, unicodeString: &letter)
            event.post(tap: .cghidEventTap)
        }
        Log.write("typed", ["value": String(utf16CodeUnits: [letter], count: 1)])
        sent += 1
    }
    Log.write("typist_done", ["sent": sent])
    exit(0)
}
