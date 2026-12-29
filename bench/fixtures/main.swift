import AppKit

// App:    fixture [form|list|user|triple|chat] --log PATH [--selftest]   (a bundle names its kind in Info.plist)
// Typist: fixture type --log PATH --pid USER_PID --seconds N
// Check:  fixture preflight                          (permissions of the calling terminal, never prompts)
// Signals to an app: SIGUSR1 makes one visible change, SIGUSR2 resets the window, SIGWINCH makes the next of many kinds of change.

final class AppDelegate: NSObject, NSApplicationDelegate {
    let fixture: Fixture
    private var signals: [DispatchSourceSignal] = []

    init(kind: String) {
        switch kind {
        case "form": fixture = FormFixture()
        case "list": fixture = ListFixture()
        case "triple": fixture = TripleFixture()
        case "chat": fixture = ChatFixture()
        case "user": fixture = UserFixture()
        default: fatalError("unknown fixture \(kind)")
        }
    }

    func applicationDidFinishLaunching(_ note: Notification) {
        let bar = NSMenu()
        for title in ["App", "File"] {
            let item = NSMenuItem()
            let menu = NSMenu(title: title)
            if title == "App" { menu.addItem(withTitle: "Quit", action: #selector(NSApplication.terminate), keyEquivalent: "q") }
            else {
                menu.addItem(withTitle: "Export", action: #selector(export), keyEquivalent: "").target = self
                menu.addItem(withTitle: "New window", action: #selector(another), keyEquivalent: "").target = self
            }
            item.submenu = menu
            bar.addItem(item)
        }
        let edit = NSMenuItem(), menu = NSMenu(title: "Edit")
        menu.addItem(withTitle: "Paste", action: #selector(NSText.paste), keyEquivalent: "v")
        edit.submenu = menu
        bar.addItem(edit)
        NSApp.mainMenu = bar
        handle(SIGUSR1) { $0.change() }
        handle(SIGUSR2) { $0.reset() }
        handle(SIGWINCH) { $0.vary() }
        if CommandLine.arguments.contains("--selftest") {
            fixture.window.orderBack(nil)
            let children = (fixture.window.accessibilityChildren() ?? []).compactMap { $0 as? NSAccessibilityProtocol }
            Log.write("exposed", ["labels": children.compactMap { $0.accessibilityLabel() }, "ids": children.compactMap { $0.accessibilityIdentifier() }])
            fixture.selfTest()
            fixture.change()
            for _ in 0..<24 { fixture.vary() }
            fixture.reset()
            bar.item(at: 1)!.submenu!.performActionForItem(at: 0)
            exit(0)
        }
        fixture.show()
        Log.write("ready", ["pid": Int(getpid()), "window": fixture.window.title])
    }

    func applicationDidBecomeActive(_ note: Notification) { Log.write("app_active") }
    func applicationDidResignActive(_ note: Notification) { Log.write("app_resign") }
    func applicationShouldTerminateAfterLastWindowClosed(_ app: NSApplication) -> Bool { true }
    @objc private func export() { fixture.menuItem() }
    @objc private func another() { fixture.openAnother() }

    private func handle(_ number: Int32, _ body: @escaping (Fixture) -> Void) {
        signal(number, SIG_IGN)
        let source = DispatchSource.makeSignalSource(signal: number, queue: .main)
        source.setEventHandler { [fixture] in body(fixture) }
        source.resume()
        signals.append(source)
    }
}

switch CommandLine.arguments.dropFirst().first {
case "type": runTypist()
case "preflight":
    let session = CGSessionCopyCurrentDictionary() as? [String: Any]
    let state = ["accessibility": AXIsProcessTrusted(), "post_events": CGPreflightPostEventAccess(),
                 "screen_recording": CGPreflightScreenCaptureAccess(), "screen_locked": session?["CGSSessionScreenIsLocked"] as? Bool ?? false]
    print(String(decoding: try! JSONSerialization.data(withJSONObject: state, options: .sortedKeys), as: UTF8.self))
    exit(0)
default: break
}

let kind = Bundle.main.object(forInfoDictionaryKey: "QHFixture") as? String ?? CommandLine.arguments.dropFirst().first ?? "form"
let app = NSApplication.shared
app.setActivationPolicy(CommandLine.arguments.contains("--selftest") ? .prohibited : .regular)
let delegate = AppDelegate(kind: kind)
app.delegate = delegate
app.run()
