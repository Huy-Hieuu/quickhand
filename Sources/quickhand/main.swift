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
quickhand send FIELD TEXT to RECIPIENT             puts it into the empty field, presses Send once and reads the conversation
  FIELD and RECIPIENT are refs, RECIPIENT is the name above the conversation. The answer starts with sent, not_sent or unknown
  and: --button REF, --via event for an app that ignores a written text, --limit MS for the proof, 5000 when not said
quickhand grant FIELD to RECIPIENT --minutes N --count N
                                                   one finger now, N messages later without one: to this recipient only, any text
quickhand grants | revoke [ID]                     what is granted, and the end of one grant or of all
quickhand wait PREDICATE [--app NAME] [--limit MS]  until it holds: the words after expect, 5000 ms when not said
quickhand look REF | --app NAME --out FILE         an image, for what the text does not say. It writes a new file
quickhand approve ID                               shows the Touch ID sheet for one step that waits for a person
quickhand doctor                                   which permissions the engine has, and what to switch on
quickhand mcp                                      the same for an MCP client, over stdin and stdout
quickhand serve | stop                             the engine process, started by itself when needed
NAME is an app name, a bundle id or a pid. TITLE may also be the window's ref.
An app can only be operated when policy.txt in the engine's directory has a line: allow BUNDLE_ID
Sending, deleting, paying, unlabeled buttons, password fields, return and unknown shortcuts are refused.
With a line `sensitive touchid` in policy.txt each of them waits for a finger instead: approve ID, then the same step again.
QUICKHAND_CLIENT names the caller, so two agents do not share what "the last look" means.
"""

func fail(_ text: String, _ code: Int32 = 1) -> Never {
    FileHandle.standardError.write(Data((text + "\n").utf8))
    exit(code)
}

struct Problem: Error, CustomStringConvertible { var description: String }

/// Through the system launcher, so that macOS asks about the engine and not about the terminal (R3).
func startEngine(_ directory: String) throws -> Connection {
    let bundle = Bundle.main.bundlePath
    guard bundle.hasSuffix(".app") else { throw Problem(description: "no engine is running, start one with: quickhand serve") }
    let open = Process()
    open.executableURL = URL(fileURLWithPath: "/usr/bin/open")
    open.arguments = ["-g", "-n", "--env", "QUICKHAND_DIR=" + directory, bundle, "--args", "serve"]
    // The output of the MCP front belongs to the protocol.
    open.standardInput = FileHandle.nullDevice
    open.standardOutput = FileHandle.nullDevice
    try open.run()
    open.waitUntilExit()
    for _ in 0..<500 {
        if let connection = try Connection.open(directory) { return connection }
        usleep(10_000)
    }
    throw Problem(description: "the engine did not start")
}

/// A connection per request. It costs next to nothing, and one that was kept could turn out to be dead only after a step was sent.
func ask(_ args: [String], as client: String) throws -> Reply {
    let directory = try engineDirectory()
    return try (Connection.open(directory) ?? startEngine(directory)).ask(Request(client: client, args: args))
}

let arguments = Array(CommandLine.arguments.dropFirst())
do {
    switch arguments.first {
    case nil, "help", "--help", "-h": print(usage)
    case _ where arguments.count == 2 && ["--help", "-h"].contains(arguments[1]): print(usage)
    case "--version": print("quickhand " + version)
    case "serve":
        // For measuring only, see X2 in docs/spec.md.
        let tree = AXTree(watching: ProcessInfo.processInfo.environment["QUICKHAND_CHANGED_ONLY"] == "1")
        let directory = try engineDirectory()
        let session = Session(tree: tree, desktop: LiveDesktop(tree), policy: { try Policy.load(directory) }, log: { try append($0, directory) }, meter: tree.meter)
        session.camera = ScreenCamera()
        try serve(directory) {
            $0.args == ["doctor"] ? Health.now(directory).reply : session.answer($0.args, client: $0.client, times: $0.times ?? false)
        }
    case "mcp":
        // Every client of its own has its own "last look".
        let front = MCP { try ask($0, as: "mcp-\(getpid())") }
        while let line = readLine() {
            guard !line.isEmpty, let answer = front.answer(line) else { continue }
            FileHandle.standardOutput.write(Data((answer + "\n").utf8))
        }
    case "stop":
        guard let running = try Connection.open(engineDirectory()) else { fail("no engine is running") }
        print(try running.ask(Request(client: "cli", args: ["stop"])).text)
    case "look":
        // The file is this client's business and not the engine's.
        var words = arguments
        guard let at = words.firstIndex(of: "--out"), at + 1 < words.count else { fail("look needs --out FILE, a new file") }
        let path = words[at + 1]
        words.removeSubrange(at...(at + 1))
        let fd = open(path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { fail("cannot make \(path): \(String(cString: strerror(errno)))") }
        do {
            let reply = try ask(words, as: ProcessInfo.processInfo.environment["QUICKHAND_CLIENT"] ?? "cli")
            guard reply.ok, let image = reply.image else { throw Problem(description: reply.text) }
            try FileHandle(fileDescriptor: fd).write(contentsOf: image.data)
            print(reply.text)
        } catch {
            unlink(path)        // made a moment ago, and empty
            throw error
        }
    default:
        let reply = try ask(arguments, as: ProcessInfo.processInfo.environment["QUICKHAND_CLIENT"] ?? "cli")
        // A report is a report, also when something is missing.
        if arguments == ["doctor"] { print(reply.text); exit(reply.ok ? 0 : 1) }
        if !reply.ok { fail(reply.text) }
        print(reply.text)
    }
} catch { fail("\(error)") }
