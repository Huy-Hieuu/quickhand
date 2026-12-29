import AppKit
import ApplicationServices
import Security

/// What `quickhand doctor` says (R41). Asked for in the engine, because the permissions are the engine's and not the caller's.
public struct Health {
    public var accessibility: Bool, events: Bool, recording: Bool, locked: Bool
    /// Started by the system from its bundle, so that macOS asks about the engine and not about whoever started it (R39).
    public var ownIdentity: Bool
    /// Who signed the app, nil for an ad hoc signature, which is another one after every build (R40).
    public var signer: String?
    public var app: String, policy: String, directory: String
    /// Whether a sensitive step may ask for a finger, and why nobody could give one.
    public var asks = false, noFinger: String?
    public var displayOff = false

    public init(accessibility: Bool, events: Bool, recording: Bool, locked: Bool, ownIdentity: Bool, signer: String?, app: String, policy: String, directory: String) {
        self.accessibility = accessibility; self.events = events; self.recording = recording; self.locked = locked
        self.ownIdentity = ownIdentity; self.signer = signer; self.app = app; self.policy = policy; self.directory = directory
    }

    /// Every call here only asks. None of them can raise a system prompt.
    public static func now(_ directory: String) -> Health {
        let policy: String
        var asks = false
        do { let it = try Policy.load(directory); (policy, asks) = (it.summary, it.asks) } catch { policy = "nothing is allowed: " + ((error as? Failure)?.reason ?? "\(error)") }
        var health = Health(accessibility: AXIsProcessTrusted(), events: CGPreflightPostEventAccess(), recording: CGPreflightScreenCaptureAccess(),
                      locked: (CGSessionCopyCurrentDictionary() as? [String: Any])?["CGSSessionScreenIsLocked"] as? Bool ?? false,
                      ownIdentity: getppid() == 1 && Bundle.main.bundlePath.hasSuffix(".app"), signer: signer(), app: Bundle.main.bundlePath, policy: policy, directory: directory)
        (health.asks, health.noFinger) = (asks, EnclavePresence.missing)
        health.displayOff = CGDisplayIsAsleep(CGMainDisplayID()) != 0
        return health
    }

    /// The name of the certificate this process was signed with.
    private static func signer() -> String? {
        var me: SecCode?, file: SecStaticCode?, info: CFDictionary?
        guard SecCodeCopySelf([], &me) == errSecSuccess, let me, SecCodeCopyStaticCode(me, [], &file) == errSecSuccess, let file,
              SecCodeCopySigningInformation(file, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
              let chain = (info as? [String: Any])?[kSecCodeInfoCertificates as String] as? [SecCertificate], let leaf = chain.first else { return nil }
        return SecCertificateCopySubjectSummary(leaf) as String? ?? "a certificate without a name"
    }

    /// macOS finds no app under /tmp, so one that runs there cannot be added in Accessibility.
    var inTmp: Bool {
        // Foundation takes /private off again when it resolves a path, but only for one that exists.
        let real = URL(fileURLWithPath: app).resolvingSymlinksInPath().path
        return real.hasSuffix(".app") && (real.hasPrefix("/tmp/") || real.hasPrefix("/private/tmp/"))
    }

    private var sensitive: String {
        guard asks else { return "off. To let a step ask for your finger, each time: a line `sensitive touchid` in policy.txt" }
        return noFinger.map { "refused, \($0)" } ?? "each one asks for a finger: quickhand approve ID"
    }

    public var reply: Reply {
        let who = ownIdentity ? "Quickhand" : "the app that the engine was started from, such as your terminal"
        func line(_ name: String, _ granted: Bool, _ why: String, _ pane: String) -> String {
            "\(name): " + (granted ? "granted" : "NOT granted, needed for \(why)\n  switch on: System Settings > Privacy & Security > \(pane) > \(who)"
                + (ownIdentity && !inTmp ? "\n  not in the list yet: + there, then cmd+shift+G, then \(app)" : ""))
        }
        let place = inTmp ? ["location: NOT usable, macOS cannot list an app under /tmp in Accessibility, and this one is \(app)\n  fix: quickhand stop, move or copy the app to ~/Applications or another folder outside /tmp, then add it in Accessibility"] : []
        return Reply(ok: accessibility && events, text: (place + [
            line("accessibility", accessibility, "everything", "Accessibility"),
            line("key events", events, "typing with real keys", "Accessibility"),
            line("screen recording", recording, "look only, which gives images", "Screen & System Audio Recording"),
            "screen: " + (locked ? "locked, no window can be read now" : "unlocked") + (displayOff ? ", and the display is off" : ""),
            "engine: " + (ownIdentity ? "started by the system, with permissions of its own"
                          : "started by another program, so the permissions are that program's. For its own: quickhand stop, then any other command"),
            "signature: " + (signer.map { "\(quote($0)), a rebuild with the same one keeps the permissions" }
                             ?? "ad hoc, so a rebuild loses the permissions. To keep them, see docs/signing.md"),
            "apps: \(policy)", "sensitive actions: " + sensitive, "files: \(directory)",
        ]).joined(separator: "\n"))
    }
}
