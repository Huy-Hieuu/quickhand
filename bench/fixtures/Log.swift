import Foundation

func argument(_ name: String) -> String? {
    let args = CommandLine.arguments
    guard let i = args.firstIndex(of: name), i + 1 < args.count else { return nil }
    return args[i + 1]
}

/// One JSON line per real event. Completion is judged from this file, never from what a tool reports.
enum Log {
    private static let handle: FileHandle = {
        let path = argument("--log") ?? NSTemporaryDirectory() + "quickhand-fixture-\(getpid()).jsonl"
        let fd = open(path, O_WRONLY | O_CREAT | O_APPEND, 0o600)
        guard fd >= 0 else { fatalError("cannot open log \(path)") }
        return FileHandle(fileDescriptor: fd)
    }()

    static func write(_ event: String, _ fields: [String: Any] = [:]) {
        var line = fields
        line["event"] = event
        line["t"] = Date().timeIntervalSince1970
        var data = try! JSONSerialization.data(withJSONObject: line, options: [.sortedKeys, .withoutEscapingSlashes])
        data.append(0x0A)
        handle.write(data)
    }
}
