import AppKit
import ApplicationServices

/// What `quickhand doctor` says (R41). Asked for in the engine, because the permissions are the engine's and not the caller's.
public struct Health {
    public var accessibility: Bool, events: Bool, recording: Bool, locked: Bool
    /// Started by the system from its bundle, so that macOS asks about the engine and not about whoever started it (R39).
    public var ownIdentity: Bool
    public var policy: String, directory: String

    public init(accessibility: Bool, events: Bool, recording: Bool, locked: Bool, ownIdentity: Bool, policy: String, directory: String) {
        self.accessibility = accessibility; self.events = events; self.recording = recording; self.locked = locked
        self.ownIdentity = ownIdentity; self.policy = policy; self.directory = directory
    }

    /// Every call here only asks. None of them can raise a system prompt.
    public static func now(_ directory: String) -> Health {
        let policy: String
        do { policy = try Policy.load(directory).summary } catch { policy = "nothing is allowed: " + ((error as? Failure)?.reason ?? "\(error)") }
        return Health(accessibility: AXIsProcessTrusted(), events: CGPreflightPostEventAccess(), recording: CGPreflightScreenCaptureAccess(),
                      locked: (CGSessionCopyCurrentDictionary() as? [String: Any])?["CGSSessionScreenIsLocked"] as? Bool ?? false,
                      ownIdentity: getppid() == 1 && Bundle.main.bundlePath.hasSuffix(".app"), policy: policy, directory: directory)
    }

    public var reply: Reply {
        let who = ownIdentity ? "Quickhand" : "the app that the engine was started from, such as your terminal"
        func line(_ name: String, _ granted: Bool, _ why: String, _ pane: String) -> String {
            "\(name): " + (granted ? "granted" : "NOT granted, needed for \(why)\n  switch on: System Settings > Privacy & Security > \(pane) > \(who)")
        }
        return Reply(ok: accessibility && events, text: [
            line("accessibility", accessibility, "everything", "Accessibility"),
            line("key events", events, "typing with real keys", "Accessibility"),
            "screen recording: " + (recording ? "granted, and not used by anything yet" : "not granted, and not needed by anything yet"),
            "screen: " + (locked ? "locked, no window can be read now" : "unlocked"),
            "engine: " + (ownIdentity ? "started by the system, with permissions of its own"
                          : "started by another program, so the permissions are that program's. For its own: quickhand stop, then any other command"),
            "apps: \(policy)", "sensitive actions: off", "files: \(directory)",
        ].joined(separator: "\n"))
    }
}
