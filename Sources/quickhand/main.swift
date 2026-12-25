import Engine
import Foundation

let usage = """
quickhand apps                                     running apps
quickhand see --app NAME [--window TITLE] [--all]  a window, or what changed since the last look
quickhand see REF [--full]                         one element, or everything inside a container
quickhand find TEXT --app NAME [--role ROLE]       the best matches
quickhand act press REF                            the element's default action
quickhand act set REF VALUE                        a field's text, on or off, or a number
quickhand act select REF                           a row, a tab or a menu item
quickhand act type REF TEXT [--via event]          text at the cursor, with real key events if asked
quickhand act key REF CHORD                        tab, escape, down, cmd+a, ...
quickhand act scroll REF up|down|left|right [N]    N pages of the area around REF
quickhand act menu APP "File" "Export..."          a menu item, without opening the menu
  up to 16 steps in one call: STEP then STEP, it stops at the first that is not ok
  after a step: expect REF enabled|disabled|gone|value TEXT|value~ TEXT, expect exists [ROLE] TEXT, expect window TITLE
  and: --limit MS, how long that may take, 1500 when not said
quickhand serve | stop                             the engine process, started by itself when needed
NAME is an app name, a bundle id or a pid. TITLE may also be the window's ref.
An app can only be operated when policy.txt in the engine's directory has a line: allow BUNDLE_ID
Sending, deleting, paying, unlabeled buttons, password fields, return and unknown shortcuts are refused, and nothing turns them on yet.
QUICKHAND_CLIENT names the caller, so two agents do not share what "the last look" means.
"""

func fail(_ text: String, _ code: Int32 = 1) -> Never {
    FileHandle.standardError.write(Data((text + "\n").utf8))
    exit(code)
}

/// Through the system launcher, so that macOS asks about the engine and not about the terminal (R3).
func startEngine(_ directory: String) throws -> Connection {
    let bundle = Bundle.main.bundlePath
    guard bundle.hasSuffix(".app") else { fail("no engine is running, start one with: quickhand serve") }
    let open = Process()
    open.executableURL = URL(fileURLWithPath: "/usr/bin/open")
    open.arguments = ["-g", "-n", "--env", "QUICKHAND_DIR=" + directory, bundle, "--args", "serve"]
    try open.run()
    open.waitUntilExit()
    for _ in 0..<500 {
        if let connection = try Connection.open(directory) { return connection }
        usleep(10_000)
    }
    fail("the engine did not start")
}

let arguments = Array(CommandLine.arguments.dropFirst())
do {
    switch arguments.first {
    case nil, "help", "--help", "-h": print(usage)
    case "--version": print("quickhand 0.1.0")
    case "serve":
        // For measuring only, see X2 in docs/spec.md.
        let tree = AXTree(watching: ProcessInfo.processInfo.environment["QUICKHAND_CHANGED_ONLY"] == "1")
        let directory = try engineDirectory()
        let session = Session(tree: tree, desktop: LiveDesktop(tree), policy: { try Policy.load(directory) }, log: { try append($0, directory) }, meter: tree.meter)
        try serve(directory) { session.answer($0.args, client: $0.client, times: $0.times ?? false) }
    default:
        let directory = try engineDirectory()
        let running = try Connection.open(directory)
        if running == nil && arguments == ["stop"] { fail("no engine is running") }
        let client = ProcessInfo.processInfo.environment["QUICKHAND_CLIENT"] ?? "cli"
        let reply = try (running ?? startEngine(directory)).ask(Request(client: client, args: arguments))
        if !reply.ok { fail(reply.text) }
        print(reply.text)
    }
} catch { fail("\(error)") }
