import AppKit
import CryptoKit

// Counts what a person would notice: which apps came to the front, whether the pointer moved, whether the clipboard is another one.
// A line on stdin ends one round: it prints the round as JSON and starts the next. Needs no permission. Of the clipboard only a digest is compared, in memory.
var fronts: [String] = [], pointer = NSEvent.mouseLocation, started = clipboard()
func clipboard() -> String {
    var hash = SHA256()
    for item in NSPasteboard.general.pasteboardItems ?? [] { for type in item.types { hash.update(data: Data(type.rawValue.utf8) + (item.data(forType: type) ?? Data())) } }
    return hash.finalize().description
}
let app = NSApplication.shared
app.setActivationPolicy(.prohibited)
NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) {
    fronts.append(($0.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.bundleIdentifier ?? "unknown")
}
DispatchQueue.global().async {
    while readLine() != nil {
        DispatchQueue.main.async {
            let now = NSEvent.mouseLocation, board = clipboard()
            let round: [String: Any] = ["front_changes": fronts.count, "came_to_front": fronts, "pointer_moved": now != pointer, "clipboard_same": board == started]
            print(String(decoding: try! JSONSerialization.data(withJSONObject: round, options: .sortedKeys), as: UTF8.self))
            fflush(stdout)
            (fronts, pointer, started) = ([], now, board)
        }
    }
    DispatchQueue.main.async { exit(0) }
}
app.run()
