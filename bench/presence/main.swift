import AppKit
import ApplicationServices
import Engine

// The manual check of docs/design.md D12, with the same code that the engine is to use. It needs a person, and shows three Touch ID sheets.
// Usage: presence [RESULT.json]. The signatures are made with a key that ends with this program, so they approve nothing.
func fail(_ text: String) -> Never { FileHandle.standardError.write(Data((text + "\n").utf8)); exit(2) }
func ask(_ text: String) -> String {
    print(text, terminator: " ")
    fflush(stdout)
    guard let line = readLine() else { fail("\nthis needs a person at the keyboard") }
    return line.trimmingCharacters(in: .whitespaces)
}

/// The system programs that are known to show the sheet. No other program is touched, whatever it opens meanwhile.
let sheetOwners: Set = ["coreautha", "coreauthd", "SecurityAgent", "LocalAuthenticationRemoteService", "UserNotificationCenter"]
struct Window: Hashable { var id: Int, pid: pid_t, owner: String }
func windows() -> Set<Window> {
    let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
    return Set(list.compactMap {
        guard let id = $0[kCGWindowNumber as String] as? Int, let pid = $0[kCGWindowOwnerPID as String] as? pid_t else { return nil }
        return Window(id: id, pid: pid, owner: $0[kCGWindowOwnerName as String] as? String ?? "")
    })
}

func buttons(_ element: AXUIElement, _ depth: Int = 0) -> [AXUIElement] {
    func value(_ name: String) -> CFTypeRef? { var v: CFTypeRef?; AXUIElementCopyAttributeValue(element, name as CFString, &v); return v }
    if value(kAXRoleAttribute) as? String == kAXButtonRole { return [element] }
    guard depth < 12 else { return [] }
    let below = (value(kAXChildrenAttribute) as? [AXUIElement] ?? []) + (depth == 0 ? value(kAXWindowsAttribute) as? [AXUIElement] ?? [] : [])
    return below.flatMap { buttons($0, depth + 1) }
}

let presence: EnclavePresence
do { presence = try EnclavePresence() } catch { fail("\(error)") }
guard AXIsProcessTrusted(), CGPreflightPostEventAccess() else { fail("this terminal needs the Accessibility permission, to try to press the sheet by software") }

print("""
    Three Touch ID sheets follow. Read each line here before you go on.

    1. Approve the first one with your usual finger. It names an amount: remember it.
    """)
_ = ask("Press Return to start.")
let amount = "\(Int.random(in: 1000...9999)).00"
func step(_ amount: String) -> Data { Data("press|Fixture|Invoice 0042|Send|\(amount)".utf8) }
func reason(_ amount: String) -> String { "press button \"Send\" in window \"Invoice 0042\" of Fixture, amount \(amount)" }
var shown: [String: Bool] = [:]

let signature = try? presence.sign(step(amount), reason: reason(amount))
shown["a finger approves"] = signature.map { presence.verifies($0, for: step(amount)) } ?? false
shown["a signature for one step is refused for another"] = signature.map { !presence.verifies($0, for: step("1.00")) } ?? false
// At once after a match, and without a sheet: an approval must not carry over.
shown["an approval does not carry over to the next step"] = signature != nil && (try? presence.sign(step("2.00"), reason: reason("2.00"), mayAsk: false)) == nil
shown["the sheet names the exact step"] = ask("Which amount did the sheet name? (Return when it named none)") == amount
    && ask("Did it also name the button \"Send\", the window \"Invoice 0042\" and the app Fixture? (y/n)") == "y"

print("\n2. Touch the sensor ONCE with a finger that is not enrolled, then press Cancel in the sheet.")
_ = ask("Press Return to start.")
let wrong = try? presence.sign(step("3.00"), reason: reason("3.00"))
shown["a finger that is not enrolled is refused"] = wrong == nil && ask("Did you touch it with a finger that is not enrolled? (y/n)") == "y"

print("\n3. Do NOT touch anything. This program tries to press the sheet by itself, and closes it after 12 seconds.")
_ = ask("Press Return to start, then hands off.")
let before = windows()
let done = DispatchSemaphore(value: 0)
var forced: Data?
let began = Date()
DispatchQueue.global().async { forced = try? presence.sign(step("4.00"), reason: reason("4.00"), seconds: 12); done.signal() }
Thread.sleep(forTimeInterval: 3)
let sheet = windows().subtracting(before).filter { sheetOwners.contains($0.owner) }
var pressed = 0, posted = 0
for pid in Set(sheet.map(\.pid)) {
    let source = CGEventSource(stateID: .combinedSessionState)
    for key: CGKeyCode in [36, 76, 49] {        // return, enter, space: to that process and never to the one in use
        for down in [true, false] { CGEvent(keyboardEventSource: source, virtualKey: key, keyDown: down)?.postToPid(pid); posted += 1 }
        Thread.sleep(forTimeInterval: 0.2)
    }
    for button in buttons(AXUIElementCreateApplication(pid)) where AXUIElementPerformAction(button, kAXPressAction as CFString) == .success { pressed += 1 }
}
done.wait()
let took = Date().timeIntervalSince(began)
shown["no finger refuses"] = forced == nil
// Without a sheet that was found and tried, nothing is shown about it.
shown["posted events do not complete the sheet"] = forced == nil && posted > 0
shown["accessibility actions do not complete the sheet"] = forced == nil && pressed > 0

let result: [String: Any] = [
    "shown": shown, "all": shown.values.allSatisfy { $0 }, "macos": ProcessInfo.processInfo.operatingSystemVersionString,
    "date": ISO8601DateFormatter().string(from: Date()), "sheet_by": Set(sheet.map(\.owner)).sorted(),
    "events_posted": posted, "buttons_pressed": pressed, "third_sheet_seconds": (took * 10).rounded() / 10,
]
let json = try JSONSerialization.data(withJSONObject: result, options: [.prettyPrinted, .sortedKeys]) + Data("\n".utf8)
print("\n" + String(decoding: json, as: UTF8.self))
if let path = CommandLine.arguments.dropFirst().first { try json.write(to: URL(fileURLWithPath: path)) }
exit(shown.values.allSatisfy { $0 } ? 0 : 1)
