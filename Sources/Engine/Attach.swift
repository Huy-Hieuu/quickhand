import AppKit
import CryptoKit

/// A copy of a file, made when a step names it, so that what was approved is what gets pasted (R60).
struct Staged: Equatable {
    var path: String, copy: URL, name: String, size: Int, hash: String

    static let largest = 100 << 20

    /// The file that the words name. A digest goes over the copy, and the copy is what an app is given.
    init(_ path: String) throws {
        func no(_ reason: String) -> Failure { Failure(.bad_request, reason) }
        guard path.hasPrefix("/") else { throw no("a file is named by its whole path, from / on") }
        var info = stat()
        guard stat(path, &info) == 0 else { throw Failure(.not_found, "there is no file at \(quote(path))") }
        guard info.st_mode & S_IFMT == S_IFREG else { throw no("\(quote(path)) is not a file") }
        guard info.st_size > 0, info.st_size <= Self.largest else { throw no("a file has 1 byte to \(Self.largest >> 20) MB") }
        Self.sweep()
        let folder = Self.root.appendingPathComponent(UUID().uuidString)
        self.path = path
        name = (path as NSString).lastPathComponent
        copy = folder.appendingPathComponent(name)
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            // Through the link if it is one, so the copy is the file itself.
            try FileManager.default.copyItem(at: URL(fileURLWithPath: path).resolvingSymlinksInPath(), to: copy)
            let data = try Data(contentsOf: copy, options: .mappedIfSafe)
            (size, hash) = (data.count, SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined())
        } catch { throw no("\(quote(path)) cannot be read") }
    }

    /// In the temporary folder of this user, which no other user can open.
    private static var root: URL { FileManager.default.temporaryDirectory.appendingPathComponent("quickhand-files") }

    /// An app may read a pasted file a little later, so copies stay for an hour.
    static func sweep() {
        let old = Date().addingTimeInterval(-3600)
        for folder in (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: [.creationDateKey])) ?? [] {
            if let made = try? folder.resourceValues(forKeys: [.creationDateKey]).creationDate, made < old { try? FileManager.default.removeItem(at: folder) }
        }
    }

    /// For the sheet and the reply.
    var words: String { "the file \(quote(path)) (\(size) bytes)" }
    var digest: [String] { [name, hash] }
}

/// The clipboard for the moment of a paste. The tests have one in memory.
public protocol Clipboard: AnyObject {
    /// Why it cannot be used without macOS asking the person, or nil.
    var closed: String? { get }
    /// Keeps what is there and puts a file in its place. False when that failed, and then what was there is back.
    func hold(_ file: URL) -> Bool
    /// Puts back what was there, unless somebody copied something meanwhile. Says so when it is not back.
    func putBack() -> String?
}

public final class SystemClipboard: Clipboard {
    private let board: NSPasteboard
    private var kept: [[(type: NSPasteboard.PasteboardType, data: Data)]] = [], mine = -1

    public init(_ board: NSPasteboard = .general) { self.board = board }

    public var closed: String? {
        if #available(macOS 15.4, *), board.accessBehavior == .ask || board.accessBehavior == .alwaysDeny {
            return "macOS would ask before the clipboard can be kept and put back. A person can allow it: System Settings > Privacy & Security > Paste from Other Apps > Quickhand"
        }
        return nil
    }

    public func hold(_ file: URL) -> Bool {
        kept = (board.pasteboardItems ?? []).map { item in item.types.compactMap { type in item.data(forType: type).map { (type, $0) } } }
        board.clearContents()
        guard board.writeObjects([file as NSURL]) else { mine = board.changeCount; _ = putBack(); return false }
        // What clipboard managers agreed on for "do not keep this".
        let marks = ["org.nspasteboard.TransientType", "org.nspasteboard.ConcealedType"].map { NSPasteboard.PasteboardType($0) }
        board.addTypes(marks, owner: nil)
        marks.forEach { board.setData(Data(), forType: $0) }
        mine = board.changeCount
        return true
    }

    public func putBack() -> String? {
        defer { kept = [] }
        guard board.changeCount == mine else { return "The clipboard was changed by somebody else meanwhile and was left alone." }
        board.clearContents()
        let items = kept.filter { !$0.isEmpty }.map { entries in
            let item = NSPasteboardItem()
            entries.forEach { item.setData($0.data, forType: $0.type) }
            return item
        }
        return items.isEmpty || board.writeObjects(items) ? nil : "What was in the clipboard could not be put back."
    }
}

extension Session {
    /// The Paste item of an app, known by its shortcut and so in any language. The menu does not open.
    func pasteItem(of app: App) -> T.Handle? {
        guard let bar = desktop.menuBar(of: app) else { return nil }
        for menu in tree.children(bar, role: "AXMenuBar").shown.dropFirst() {
            for list in tree.children(menu, role: "AXMenuBarItem").shown {
                if let item = tree.children(list, role: "AXMenu").shown.first(where: { tree.shortcut($0) == "V" }) { return item }
            }
        }
        return nil
    }

    /// The field that takes the text once a file is attached: the same one, or the only new and empty one of a preview that opened.
    func captionField(_ field: String, _ window: T.Handle, known: Set<String>) throws -> String {
        let end = DispatchTime.now().uptimeNanoseconds + 2_000_000_000
        while true {
            let lines = try read(window).lines
            if lines.contains(where: { $0.ref == field }) { return field }
            let new = lines.filter { $0.kind == .field && !known.contains($0.ref) && $0.value == .text("") && !$0.flags.contains("secure") && !$0.flags.contains("disabled") }
            if new.count == 1 { return new[0].ref }
            if DispatchTime.now().uptimeNanoseconds >= end { throw Stopped(verdict: .refused, reason: "\(new.count) fields could take the text that goes with the file") }
            usleep(100_000)
        }
    }
}
