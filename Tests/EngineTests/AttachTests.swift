import AppKit
import Testing
@testable import Engine

final class FakeClipboard: Clipboard {
    var closed: String?, held: [URL] = [], back = 0, note: String?, takes = true
    func hold(_ file: URL) -> Bool { if takes { held.append(file) }; return takes }
    func putBack() -> String? { back += 1; return note }
}

/// A chat with an Edit menu. A paste opens a preview with a field of its own, the way chat apps do it.
private final class Album {
    let c = Chat(), board = FakeClipboard(), paste: Int, path: String
    var preview = true

    init(_ content: String = "picture") throws {
        let t = c.t
        path = NSTemporaryDirectory() + "qh-\(UUID().uuidString.prefix(8)).png"
        try content.write(toFile: path, atomically: true, encoding: .utf8)
        paste = t.add("AXMenuItem", "Einsetzen")
        let copy = t.add("AXMenuItem", "Kopieren")
        t.shortcuts = [copy: "C", paste: "V"]
        c.desktop.menu = t.add("AXMenuBar", [t.add("AXMenuBarItem", "Apple"), t.add("AXMenuBarItem", "Bearbeiten", [t.add("AXMenu", [copy, paste])])])
        c.session.clipboard = board
        t.onPress[paste] = { [unowned self] in
            guard preview, board.held.count > board.back else { return }
            t.nodes[c.window]!.children.removeAll { $0 == self.c.field }
            let box = t.add("AXTextArea", "Caption", value: .text(""), frame: t.nodes[c.field]!.facts.frame)
            t.nodes[c.window]!.children.append(box)
            t.onPress[c.button] = {
                guard case .text(let text)? = t.nodes[box]!.value else { return }
                t.nodes[self.c.talk]!.children.append(t.add("AXImage", "Photo, \(text)"))
                t.nodes[self.c.window]!.children.removeAll { $0 == box }
                t.nodes[self.c.window]!.children.append(self.c.field)
            }
        }
    }
    deinit { try? FileManager.default.removeItem(atPath: path) }
    func attach(_ more: String...) -> Reply { c.session.answer(["act", "attach", c.ref(c.field), path, "--limit", "1"] + more, client: "a") }
}

@Test func aFileIsPastedAfterAFingerAndTheClipboardComesBack() throws {
    let a = try Album(), first = a.attach()
    #expect(first.text.contains("class=file\nwould paste the file \"\(a.path)\" (7 bytes) into field \"Message\""), "\(first.text)")
    #expect(a.c.approve(first).ok && a.board.held.isEmpty)
    let done = a.attach()
    #expect(done.ok && done.text.hasPrefix("step 1 ok via=ax"), "\(done.text)")
    #expect(a.c.t.did == ["focus \(a.c.field)", "press \(a.paste)"] && a.board.held.count == 1 && a.board.back == 1)
    #expect(a.board.held[0].path != a.path && a.board.held[0].lastPathComponent == (a.path as NSString).lastPathComponent)
    #expect(try String(contentsOf: a.board.held[0], encoding: .utf8) == "picture")
}

@Test func anotherFileUnderTheSameNameIsNotApproved() throws {
    let a = try Album()
    #expect(a.c.approve(a.attach()).ok)
    try "secrets".write(toFile: a.path, atomically: true, encoding: .utf8)
    #expect(a.attach().text.contains("is void") && a.board.held.isEmpty)
}

@Test func aFileGoesWithAMessage() throws {
    let a = try Album()
    let ask = { a.c.send("look at this", to: nil, "--file", a.path) }
    let first = ask()
    #expect(first.text.contains("would send \"look at this\" with the file \"\(a.path)\" (7 bytes) to \"Ada\""), "\(first.text)")
    #expect(a.c.approve(first).ok)
    let sent = ask()
    #expect(sent.ok && a.c.presses == 1 && a.board.back == 1 && a.c.finger.asked.count == 1, "\(sent.text)")
}

@Test func aGrantCoversFilesOnlyWhenItSaysSo() throws {
    let a = try Album()
    #expect(a.c.ask("grant", "to", "Ada", "--app", "Chatter", "--minutes", "9", "--count", "2").ok)
    let refused = a.c.session.answer(["send", "--app", "Chatter", "x", "to", "Ada", "--file", a.path], client: "s", headless: true)
    #expect(refused.text.contains("no grant for this recipient that covers files") && a.board.held.isEmpty)
    #expect(a.c.ask("grant", "to", "Ada", "--app", "Chatter", "--minutes", "9", "--count", "2", "--files").text.contains("send texts and files to"))
    #expect(a.c.finger.asked[1].contains("with any text AND ANY FILE of this Mac to \"Ada\""))
    #expect(a.c.session.answer(["send", "--app", "Chatter", "x", "to", "Ada", "--file", a.path, "--limit", "1"], client: "s", headless: true).ok)
    // A grant is no leave to attach without sending.
    #expect(a.c.session.answer(["act", "attach", a.c.ref(a.c.field), a.path], client: "s", headless: true).text.contains("nobody is there"))
}

@Test func theFrontIsTakenOnlyWhenAsked() throws {
    let a = try Album()
    a.preview = false
    #expect(a.c.approve(a.attach()).ok)
    let quiet = a.attach()
    #expect(quiet.text.hasPrefix("step 1 no_change via=ax the app may take a paste only in front. --foreground") && a.c.desktop.back.isEmpty && a.board.back == 1, "\(quiet.text)")
    a.preview = true
    #expect(a.c.approve(a.attach("--foreground")).ok)
    let front = a.attach("--foreground")
    #expect(front.ok && front.text.contains("via=foreground\ndisrupted: the app was in front for this step, as asked, and the one before it was put back"), "\(front.text)")
    #expect(a.c.desktop.back == [7, 1] && a.c.desktop.front == 1)
    #expect(a.c.session.answer(["act", "attach", "e1", a.path, "--foreground"], client: "s", headless: true).text.contains("nothing comes to the front in a headless call"))
}

@Test func leaveForTheBackgroundIsNoneForTheFront() throws {
    let a = try Album()
    #expect(a.c.approve(a.attach()).ok)
    let front = a.attach("--foreground")
    #expect(front.text.contains("is void") && front.text.contains(", with the app in front, in \"Chatter\"") && a.board.held.isEmpty && a.c.desktop.back.isEmpty, "\(front.text)")
    #expect(a.c.send("x", to: nil, "--file", a.path, "--foreground").text.contains("in \"Chatter\", which comes to the front for it"))
}

/// Send was not pressed, so a script must not hear that it may have been.
@Test func aFileThatStaysBehindNeedsAPerson() throws {
    for (preview, why) in [(true, "the button"), (false, "the paste")] {
        let a = try Album()
        a.preview = preview
        a.c.t.nodes[a.c.button]!.facts.title = preview ? "Go" : "Send"
        a.board.note = "What was in the clipboard could not be put back."
        #expect(a.c.ask("grant", "to", "Ada", "--app", "Chatter", "--minutes", "9", "--count", "2", "--files").ok)
        let reply = a.c.session.answer(["send", "--app", "Chatter", "x", "to", "Ada", "--file", a.path, "--limit", "1"], client: "s", headless: true)
        #expect(reply.code == "not_sent" && Headless.exit(reply) == 4 && a.c.presses == 0, "\(why): \(reply.text)")
        #expect(reply.text.contains("The file may still be attached") && reply.text.contains("could not be put back"))
        #expect(a.c.ask("grants").text.contains("2 of 2 left"))
    }
}

@Test func whatStopsAPaste() throws {
    for (name, change, says) in [
        ("prompt", { $0.board.closed = "macOS would ask" }, "macOS would ask"), ("no item", { $0.c.t.shortcuts = [:] }, "no menu item for cmd+V"),
        ("full", { $0.board.takes = false }, "does not take the file"), ("focus", { $0.c.t.takesFocus = false }, "did not take the focus, nothing was pasted"),
    ] as [(String, (Album) -> Void, String)] {
        let a = try Album()
        #expect(a.c.approve(a.attach()).ok)
        change(a)
        let reply = a.attach()
        #expect(!reply.ok && reply.text.contains(says) && !a.c.t.did.contains("press \(a.paste)"), "\(name): \(reply.text)")
        #expect(a.board.back == a.board.held.count)
    }
    let a = try Album()
    a.board.note = "The clipboard was changed"
    #expect(a.c.approve(a.attach()).ok)
    #expect(a.attach().text.contains("\nThe clipboard was changed"))
    for path in ["picture.png", "/tmp", "/no/such/file"] { #expect(!a.c.ask("act", "attach", a.c.ref(a.c.field), path).ok) }
    #expect(a.c.ask("act", "attach", a.c.ref(a.c.button), a.path).text.contains("refused"))
}

/// On a clipboard of its own, never on the person's.
@Test func theClipboardIsPutBackWhole() throws {
    let board = NSPasteboard(name: .init("dev.quickhand.test.\(UUID())"))
    defer { board.releaseGlobally() }
    let odd = NSPasteboard.PasteboardType("org.example.odd"), clip = SystemClipboard(board)
    let items = [("one", Data([1, 2])), ("two", Data())].map { text, data in let i = NSPasteboardItem(); i.setString(text, forType: .string); i.setData(data, forType: odd); return i }
    board.clearContents()
    #expect(board.writeObjects(items))
    let file = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("a b.png")
    #expect(clip.hold(file))
    #expect((board.readObjects(forClasses: [NSURL.self])?.first as? URL)?.lastPathComponent == "a b.png")
    #expect(board.types!.contains(.init("org.nspasteboard.TransientType")))
    #expect(clip.putBack() == nil)
    #expect(board.pasteboardItems!.map { $0.string(forType: .string) } == ["one", "two"] && board.pasteboardItems![0].data(forType: odd) == Data([1, 2]))
    // An empty one stays empty, and what somebody copied meanwhile stays.
    board.clearContents()
    #expect(clip.hold(file) && clip.putBack() == nil && board.pasteboardItems!.isEmpty)
    #expect(clip.hold(file))
    board.clearContents()
    board.setString("mine", forType: .string)
    #expect(clip.putBack()!.contains("left alone") && board.string(forType: .string) == "mine")
}
