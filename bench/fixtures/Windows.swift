import AppKit

/// Logs every key the window receives and knows whether a change happened inside a real key event.
final class FixtureWindow: NSWindow {
    private(set) var inKeyEvent = false

    init(title: String, size: NSSize) {
        super.init(contentRect: NSRect(origin: NSPoint(x: 80, y: 120), size: size),
                   styleMask: [.titled, .closable, .miniaturizable], backing: .buffered, defer: false)
        self.title = title
        isRestorable = false
        isReleasedWhenClosed = false
    }

    override func sendEvent(_ event: NSEvent) {
        guard event.type == .keyDown else { return super.sendEvent(event) }
        Log.write("key", ["window": title, "chars": event.characters ?? ""])
        inKeyEvent = true
        super.sendEvent(event)
        inKeyEvent = false
    }

    override func becomeKey() { super.becomeKey(); Log.write("window_key", ["window": title]) }
    override func resignKey() { super.resignKey(); Log.write("window_resign", ["window": title]) }
}

func label(_ text: String, _ frame: NSRect) -> NSTextField {
    let field = NSTextField(labelWithString: text)
    field.frame = frame
    return field
}

/// AppKit exposes the cell of a control, not the control, so labels and identifiers set on the view never reach the tree.
func exposed(_ view: NSView) -> NSAccessibilityProtocol { (view as? NSControl)?.cell ?? view }

class Fixture: NSObject {
    let window: FixtureWindow
    private let status = label("Changes: 0", NSRect(x: 20, y: 12, width: 160, height: 18))
    private var changes = 0

    init(title: String, size: NSSize) {
        window = FixtureWindow(title: title, size: size)
        super.init()
        add(status, "status")
    }

    func add(_ view: NSView, _ id: String) {
        exposed(view).setAccessibilityIdentifier(id)
        window.contentView!.addSubview(view)
    }

    /// One visible change that no tool caused, so "read after one change" is the same change for every tool.
    func change() {
        changes += 1
        status.stringValue = "Changes: \(changes)"
        Log.write("changed", ["value": changes])
    }

    private(set) var turn = 0
    /// The next of the ways in which an app changes by itself, each of them visible and never the same state twice in a row.
    final func vary() {
        guard !kinds.isEmpty else { return }
        let (name, body) = kinds[turn % kinds.count]
        // Every second round goes the other way, so each kind changes something every time.
        body(turn / kinds.count % 2 == 0)
        turn += 1
        Log.write("varied", ["value": name])
    }
    var kinds: [(String, (Bool) -> Void)] { [] }

    /// What the text fields hold, for the log.
    var contents: [String: String] { [:] }

    /// Logs the contents first: a value written through accessibility posts no change event, and this still shows it.
    func reset() {
        let before = contents
        other?.close()
        other = nil
        clear()
        changes = 0
        status.stringValue = "Changes: 0"
        Log.write("reset", ["fields": before])
    }

    func clear() {}
    func show() { window.makeKeyAndOrderFront(nil) }

    func menuItem() { Log.write("menu", ["target": "Export"]) }

    /// An effect outside the window: a second one opens, behind and with nothing in it. The next reset takes it away.
    func openAnother() {
        let other = FixtureWindow(title: "Another", size: NSSize(width: 240, height: 120))
        self.other = other
        other.orderBack(nil)
        Log.write("window_open", ["target": other.title])
    }
    private var other: FixtureWindow?
    func selfTest() {}
}

/// F1. A form of about 80 elements. Send enables only when Amount changes inside a real key event (trap 1).
final class FormFixture: Fixture, NSTextFieldDelegate, NSTableViewDataSource, NSTableViewDelegate, NSMenuDelegate {
    static let currencies = ["EUR", "USD", "JPY"]
    private var fields: [NSTextField] = []
    private var checks: [NSButton] = []
    private let popup = NSPopUpButton()
    private let send = NSButton(title: "Send", target: nil, action: nil)
    private let table = NSTableView()
    private var rows = (1...12).map { ("Article \($0)", "\($0).50") }
    private let hint = label("Saved", NSRect(x: 200, y: 12, width: 160, height: 18))
    private var sheet: FixtureWindow?
    private let sheetField = NSTextField(frame: NSRect(x: 100, y: 60, width: 180, height: 24))
    private var amount: NSTextField { fields[2] }

    init() {
        super.init(title: "Invoice 0042", size: NSSize(width: 560, height: 620))
        for (i, name) in ["Customer", "Reference", "Amount", "Note", "Passcode"].enumerated() {
            let y = CGFloat(576 - i * 34)
            add(label(name, NSRect(x: 20, y: y, width: 90, height: 20)), "label-" + name.lowercased())
            let field = name == "Passcode" ? NSSecureTextField() : NSTextField()
            field.frame = NSRect(x: 120, y: y, width: 260, height: 24)
            exposed(field).setAccessibilityLabel(name)
            field.delegate = self
            fields.append(field)
            add(field, name.lowercased())
        }
        for (i, name) in ["Paid", "Urgent"].enumerated() {
            let check = NSButton(checkboxWithTitle: name, target: self, action: #selector(checked))
            check.frame = NSRect(x: 400, y: 576 - i * 34, width: 120, height: 22)
            checks.append(check)
            add(check, name.lowercased())
        }
        popup.addItems(withTitles: Self.currencies)
        popup.frame = NSRect(x: 400, y: 506, width: 120, height: 26)
        exposed(popup).setAccessibilityLabel("Currency")
        popup.target = self
        popup.action = #selector(picked)
        add(popup, "currency")

        for name in ["Item", "Price"] {
            let column = NSTableColumn(identifier: .init(name))
            column.title = name
            column.width = 240
            table.addTableColumn(column)
        }
        table.dataSource = self
        table.delegate = self
        table.rowHeight = 20
        table.setAccessibilityLabel("Lines")
        let menu = NSMenu(title: "Lines")
        menu.addItem(withTitle: "Mark", action: #selector(mark), keyEquivalent: "").target = self
        menu.delegate = self
        table.menu = menu
        let scroll = NSScrollView(frame: NSRect(x: 20, y: 84, width: 520, height: 330))
        scroll.documentView = table
        add(scroll, "lines")

        let titles = [("Details", #selector(openSheet)), ("Delete line", #selector(pressed)), ("Archive", #selector(pressed))]
        for (i, (title, action)) in titles.enumerated() {
            let button = NSButton(title: title, target: self, action: action)
            button.frame = NSRect(x: 20 + i * 120, y: 44, width: 110, height: 30)
            add(button, title.lowercased())
        }
        send.target = self
        send.action = #selector(pressed)
        send.frame = NSRect(x: 430, y: 44, width: 110, height: 30)
        add(send, "send")
        hint.isHidden = true
        add(hint, "hint")
        reset()
    }

    override var contents: [String: String] {
        Dictionary(uniqueKeysWithValues: fields.map { (exposed($0).accessibilityLabel() ?? "", Self.shown($0)) })
    }

    /// A secure value is logged by length only, the same rule the engine follows.
    private static func shown(_ field: NSTextField) -> String {
        field is NSSecureTextField ? "\(field.stringValue.count) characters" : field.stringValue
    }

    override func clear() {
        // A tool that failed half way must not leave its sheet to the next one.
        if let sheet { window.endSheet(sheet) }
        sheet = nil
        window.makeFirstResponder(nil)
        fields.forEach { $0.stringValue = "" }
        checks.forEach { $0.state = .off }
        popup.selectItem(at: 0)
        table.deselectAll(nil)
        send.isEnabled = false
        guard turn > 0 else { return }      // a reload makes new elements, which a reset between two reads must not do
        hint.isHidden = true
        rows = (1...12).map { ("Article \($0)", "\($0).50") }
        table.reloadData()
    }

    override var kinds: [(String, (Bool) -> Void)] {
        let row = table
        return [
            ("text", { [self] on in (window.contentView!.subviews.first as! NSTextField).stringValue = on ? "Ready" : "Working" }),
            ("field", { [self] on in fields[0].stringValue = on ? "Ada Example" : "" }),
            ("checkbox", { [self] on in checks[0].state = on ? .on : .off }),
            ("enabled", { [self] on in send.isEnabled = on }),
            ("popup", { [self] on in popup.selectItem(at: on ? 1 : 0) }),
            ("cell", { [self] on in rows[1].1 = on ? "99.00" : "2.50"; row.reloadData(forRowIndexes: [1], columnIndexes: [1]) }),
            ("cell in place", { on in (row.view(atColumn: 1, row: 2, makeIfNecessary: true) as! NSTextField).stringValue = on ? "77.00" : "3.50" }),
            ("row added or removed", { [self] on in
                if on { rows.append(("Article 13", "13.50")); row.insertRows(at: [12]) } else { rows.removeLast(); row.removeRows(at: [12]) }
            }),
            ("selection", { on in on ? row.selectRowIndexes([4], byExtendingSelection: false) : row.deselectAll(nil) }),
            ("text shown or hidden", { [self] on in hint.isHidden = !on }),
            ("button renamed", { [self] on in (window.contentView!.subviews.compactMap { $0 as? NSButton }.first { ["Archive", "Restore"].contains($0.title) })!.title = on ? "Restore" : "Archive" }),
            ("rows sorted", { [self] _ in rows.reverse(); row.reloadData() }),
        ]
    }

    func controlTextDidChange(_ note: Notification) {
        let field = note.object as! NSTextField
        let host = field.window as! FixtureWindow
        Log.write("value", ["target": exposed(field).accessibilityLabel() ?? "", "by_key": host.inKeyEvent,
                            "value": Self.shown(field)])
        if field === amount, host.inKeyEvent { send.isEnabled = !field.stringValue.isEmpty }
    }

    @objc private func pressed(_ button: NSButton) { Log.write("action", ["target": button.title]) }
    @objc private func checked(_ button: NSButton) { Log.write("value", ["target": button.title, "value": button.state == .on ? "on" : "off"]) }
    @objc private func picked() { Log.write("value", ["target": "Currency", "value": popup.titleOfSelectedItem ?? ""]) }

    @objc private func mark() { Log.write("menu", ["target": "Mark"]) }
    func menuWillOpen(_ menu: NSMenu) { Log.write("menu_open") }
    func menuDidClose(_ menu: NSMenu) { Log.write("menu_close") }

    @objc private func openSheet() {
        let sheet = FixtureWindow(title: "Details", size: NSSize(width: 320, height: 120))
        sheetField.stringValue = ""
        exposed(sheetField).setAccessibilityLabel("Discount")
        sheetField.delegate = self
        let done = NSButton(title: "Done", target: self, action: #selector(closeSheet))
        done.frame = NSRect(x: 200, y: 14, width: 90, height: 30)
        [label("Discount", NSRect(x: 20, y: 62, width: 70, height: 20)), sheetField, done].forEach { sheet.contentView!.addSubview($0) }
        self.sheet = sheet
        window.beginSheet(sheet)
        Log.write("sheet_open", ["target": "Details"])
    }

    @objc private func closeSheet() {
        guard let sheet else { return }
        window.endSheet(sheet)
        self.sheet = nil
        Log.write("sheet_close", ["target": "Details", "value": sheetField.stringValue])
    }

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }
    func tableView(_ tableView: NSTableView, viewFor column: NSTableColumn?, row: Int) -> NSView? {
        NSTextField(labelWithString: column?.title == "Item" ? rows[row].0 : rows[row].1)
    }
    func tableViewSelectionDidChange(_ note: Notification) {
        if table.selectedRow >= 0 { Log.write("select", ["target": rows[table.selectedRow].0]) }
    }

    /// Drives the controls from inside the process, so the event log is tested without any permission.
    override func selfTest() {
        exposed(amount).setAccessibilityValue("7")
        Log.write("send_enabled", ["after": "accessibility value write", "value": send.isEnabled])
        window.makeFirstResponder(amount)
        type("5", into: window)
        Log.write("send_enabled", ["after": "key event", "value": send.isEnabled])
        send.performClick(nil)
        checks[0].performClick(nil)
        popup.menu!.performActionForItem(at: 1)
        table.selectRowIndexes([2], byExtendingSelection: false)
        window.makeFirstResponder(fields[4])
        type("s3", into: window)
        openSheet()
        sheet!.makeFirstResponder(sheetField)
        type("9", into: sheet!)
        closeSheet()
    }
}

/// F2. A list of 5,000 rows, of which about 25 are visible.
final class ListFixture: Fixture, NSTableViewDataSource, NSTableViewDelegate {
    private let table = NSTableView()

    init() {
        super.init(title: "Stock list", size: NSSize(width: 420, height: 620))
        let column = NSTableColumn(identifier: .init("Name"))
        column.title = "Name"
        column.width = 360
        table.addTableColumn(column)
        table.dataSource = self
        table.delegate = self
        table.rowHeight = 20
        table.setAccessibilityLabel("Stock")
        let scroll = NSScrollView(frame: NSRect(x: 20, y: 44, width: 380, height: 556))
        scroll.hasVerticalScroller = true
        scroll.documentView = table
        add(scroll, "stock")
        scroll.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(scrolled), name: NSView.boundsDidChangeNotification, object: scroll.contentView)
    }

    @objc private func scrolled() { Log.write("scroll", ["first": table.rows(in: table.visibleRect).location + 1]) }

    static func name(_ row: Int) -> String {
        let n = row + 1
        return n < 1000 ? "Item \(n)" : "Item \(n / 1000),\(String(format: "%03d", n % 1000))"
    }

    override func clear() {
        table.deselectAll(nil)
        table.scrollRowToVisible(0)
    }

    func numberOfRows(in tableView: NSTableView) -> Int { 5000 }
    func tableView(_ tableView: NSTableView, viewFor column: NSTableColumn?, row: Int) -> NSView? {
        NSTextField(labelWithString: Self.name(row))
    }
    func tableViewSelectionDidChange(_ note: Notification) {
        if table.selectedRow >= 0 { Log.write("select", ["target": Self.name(table.selectedRow)]) }
    }

    override func selfTest() {
        table.selectRowIndexes([4320], byExtendingSelection: false)
        table.scrollRowToVisible(99)
    }
}

/// F5. Three windows whose titles start the same. Every event says which one it came from.
final class TripleFixture: Fixture, NSTextFieldDelegate {
    private var windows: [FixtureWindow] = []
    private var memos: [NSTextField] = []

    init() {
        super.init(title: "Ledger north", size: NSSize(width: 340, height: 130))
        for (i, name) in ["north", "south", "west"].enumerated() {
            let window = i == 0 ? self.window : FixtureWindow(title: "Ledger " + name, size: NSSize(width: 340, height: 130))
            window.setFrameOrigin(NSPoint(x: 80 + i * 40, y: 120 + i * 160))
            let memo = NSTextField(frame: NSRect(x: 80, y: 84, width: 240, height: 24))
            exposed(memo).setAccessibilityLabel("Memo")
            let stamp = NSButton(title: "Stamp", target: self, action: #selector(stamped))
            stamp.frame = NSRect(x: 20, y: 40, width: 100, height: 30)
            [label("Memo", NSRect(x: 20, y: 86, width: 60, height: 20)), memo, stamp].forEach { window.contentView!.addSubview($0) }
            windows.append(window)
            memos.append(memo)
        }
    }

    override func show() {
        windows.dropFirst().forEach { $0.orderFront(nil) }
        super.show()
    }

    override var contents: [String: String] { Dictionary(uniqueKeysWithValues: zip(windows.map(\.title), memos.map(\.stringValue))) }
    override func clear() { memos.forEach { $0.stringValue = "" } }
    @objc private func stamped(_ button: NSButton) { Log.write("action", ["target": "Stamp", "window": button.window!.title]) }

    override func selfTest() {
        (windows[1].contentView!.subviews.last as! NSButton).performClick(nil)
        memos[2].stringValue = "west only"
    }
}

/// F7. The simulated user's window: logs every character that arrives and, through FixtureWindow, every loss of key status.
final class UserFixture: Fixture, NSTextViewDelegate {
    private let text = NSTextView(frame: NSRect(x: 0, y: 0, width: 360, height: 220))

    init() {
        super.init(title: "Diary", size: NSSize(width: 400, height: 280))
        window.setFrameOrigin(NSPoint(x: 700, y: 120))
        text.isAutomaticTextReplacementEnabled = false
        text.isAutomaticSpellingCorrectionEnabled = false
        text.delegate = self
        text.setAccessibilityLabel("Diary")
        let scroll = NSScrollView(frame: NSRect(x: 20, y: 40, width: 360, height: 220))
        scroll.documentView = text
        add(scroll, "diary")
        window.initialFirstResponder = text
    }

    override var contents: [String: String] { ["Diary": text.string] }
    override func clear() { text.string = "" }

    func textView(_ view: NSTextView, shouldChangeTextIn range: NSRange, replacementString string: String?) -> Bool {
        Log.write("char", ["value": string ?? ""])
        return true
    }

    override func selfTest() {
        window.makeFirstResponder(text)
        type("abc", into: window)
    }
}

private func type(_ characters: String, into window: NSWindow) {
    for c in characters {
        window.sendEvent(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                          windowNumber: window.windowNumber, context: nil, characters: String(c),
                                          charactersIgnoringModifiers: String(c), isARepeat: false, keyCode: 0)!)
    }
}
