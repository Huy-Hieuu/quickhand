import AppKit

/// F9. A chat window with invented people: a list on the left, a name above the conversation, a message field and Send below it.
/// Like real ones: the window is only called like the app, Send appears with the first character, and a pasted picture waits above the field until it is sent.
final class ChatFixture: Fixture, NSTextViewDelegate, NSTableViewDataSource, NSTableViewDelegate {
    private let people = ["Ada Example (You)", "Ben Example", "Cleo Example"]
    private let list = NSTableView(), name = label("", NSRect(x: 220, y: 440, width: 380, height: 22))
    private let talk = NSStackView(), field = Composer(frame: NSRect(x: 0, y: 0, width: 300, height: 40))
    private let send = NSButton(title: "Send", target: nil, action: nil), waiting = label("", NSRect(x: 220, y: 92, width: 300, height: 18))
    private var file: String?

    init() {
        super.init(title: "QHChat", size: NSSize(width: 620, height: 480))
        list.addTableColumn(NSTableColumn(identifier: .init("name")))
        list.headerView = nil
        (list.dataSource, list.delegate) = (self, self)
        let left = NSScrollView(frame: NSRect(x: 0, y: 40, width: 200, height: 430))
        left.documentView = list
        add(left, "chats")
        add(name, "title")
        talk.orientation = .vertical
        talk.alignment = .leading
        let middle = NSScrollView(frame: NSRect(x: 220, y: 120, width: 380, height: 310))
        middle.documentView = talk
        add(middle, "conversation")
        add(waiting, "waiting")
        field.isRichText = false
        field.delegate = self
        field.took = { [unowned self] url in
            file = url.lastPathComponent
            waiting.stringValue = "1 file waits"
            Log.write("attached", ["file": url.lastPathComponent, "bytes": (try? Data(contentsOf: url))?.count ?? -1])
            show(send: true)
        }
        field.setAccessibilityLabel("Message")
        let box = NSScrollView(frame: NSRect(x: 220, y: 44, width: 300, height: 40))
        box.documentView = field
        add(box, "box")
        send.frame = NSRect(x: 530, y: 48, width: 76, height: 30)
        (send.target, send.action) = (self, #selector(deliver))
        add(send, "send")
        clear()
    }

    private func show(send on: Bool) { send.isHidden = !on }
    func textDidChange(_ note: Notification) { show(send: !field.string.isEmpty || file != nil) }

    private func add(message: String) {
        let line = NSTextField(labelWithString: message)
        talk.addArrangedSubview(line)
        talk.frame.size = NSSize(width: 360, height: max(300, talk.fittingSize.height))
    }

    @objc private func deliver() {
        // Judged from here and never from what a tool says.
        Log.write("sent", ["to": name.stringValue, "text": field.string, "file": file ?? ""])
        add(message: "You: \(file == nil ? "" : "Photo, ")\(field.string), 14:02")
        field.string = ""
        (file, waiting.stringValue) = (nil, "")
        show(send: false)
    }

    func numberOfRows(in table: NSTableView) -> Int { people.count }
    func tableView(_ table: NSTableView, viewFor column: NSTableColumn?, row: Int) -> NSView? { NSTextField(labelWithString: people[row]) }
    func tableViewSelectionDidChange(_ note: Notification) {
        guard people.indices.contains(list.selectedRow) else { return }
        name.stringValue = people[list.selectedRow]
        Log.write("opened", ["value": name.stringValue])
    }

    override var contents: [String: String] { ["Message": field.string] }
    override func clear() {
        list.reloadData()
        list.selectRowIndexes([0], byExtendingSelection: false)
        name.stringValue = people[0]
        talk.arrangedSubviews.forEach { $0.removeFromSuperview() }
        add(message: "Ada Example: hello there")
        field.string = ""
        (file, waiting.stringValue) = (nil, "")
        show(send: false)
    }

    override func selfTest() {
        let board = NSPasteboard(name: .init("dev.quickhand.fixture.\(getpid())")), picture = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("qh-\(getpid()).png")
        defer { board.releaseGlobally(); try? FileManager.default.removeItem(at: picture) }
        // The way an accessibility write arrives.
        field.setAccessibilityValue("see you")
        Log.write("send_shown", ["value": !send.isHidden])
        send.performClick(nil)
        try! Data([1, 2, 3]).write(to: picture)
        board.clearContents()
        board.writeObjects([picture as NSURL])
        field.take(board)
        field.insertText("look", replacementRange: field.selectedRange())
        send.performClick(nil)
        list.selectRowIndexes([1], byExtendingSelection: false)
    }
}

/// A message field that takes a pasted file as an attachment, as chat apps do.
final class Composer: NSTextView {
    var took: (URL) -> Void = { _ in }
    func take(_ board: NSPasteboard) {
        if let url = board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true])?.first as? URL { return took(url) }
        super.paste(nil)
    }
    override func paste(_ sender: Any?) { take(.general) }
    override func validateUserInterfaceItem(_ item: NSValidatedUserInterfaceItem) -> Bool { item.action == #selector(paste) || super.validateUserInterfaceItem(item) }
}
