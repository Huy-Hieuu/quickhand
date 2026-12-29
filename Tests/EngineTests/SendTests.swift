import CoreGraphics
import Testing
@testable import Engine

/// An invented chat window: a list of chats on the left, a name above the conversation, a field and Send below it.
final class Chat {
    let t = FakeTree(), desktop = FakeDesktop(), finger = FakePresence()
    let window: Int, name: Int, aside: Int, chat: Int, talk: Int, field: Int, button: Int
    var policy = "allow org.example.chatter\nsensitive touchid", log: [Record] = [], now = 0.0
    lazy var session = Session(tree: t, desktop: desktop, policy: { [unowned self] in try Policy(policy) }, log: { [unowned self] in log.append($0) },
                               approvals: Approvals({ [finger] in finger }, now: { [unowned self] in now }))

    init() {
        let left = CGRect(x: 0, y: 0, width: 200, height: 600), top = CGRect(x: 300, y: 0, width: 200, height: 40)
        aside = t.add("AXStaticText", value: .text("Archive of Ada"), frame: left)
        chat = t.add("AXStaticText", value: .text("Ben"), frame: left)
        name = t.add("AXHeading", "Ada", frame: top)
        talk = t.add("AXScrollArea", [t.add("AXStaticText", value: .text("hello there"))])
        field = t.add("AXTextArea", "Message", value: .text(""), frame: CGRect(x: 320, y: 560, width: 300, height: 30))
        button = t.add("AXButton", "Send")
        window = t.add("AXWindow", "Chatter", [aside, t.add("AXScrollArea", [t.add("AXGroup", [chat])]), name, talk, field, button])
        desktop.running = [App(pid: 7, name: "Chatter", bundle: "org.example.chatter")]
        desktop.open = [7: [window]]
        t.onPress[button] = { [unowned self] in arrive() }
        _ = ask("see", "--app", "chatter")
    }
    /// What the app does on Send: the text leaves the field and shows in the conversation.
    func arrive() {
        guard case .text(let text)? = t.nodes[field]!.value else { return }
        t.nodes[talk]!.children.append(t.add("AXStaticText", value: .text("You, \(text), 14:02")))
        t.nodes[field]!.value = .text("")
    }
    func ask(_ args: String..., as client: String = "a") -> Reply { session.answer(args, client: client) }
    func ref(_ handle: Int) -> String { (1...60).map { "e\($0)" }.first { if case .found(handle, _, _) = session.reader.resolve($0) { true } else { false } } ?? "none" }
    func send(_ text: String, to: Int? = nil, _ more: String..., as client: String = "a") -> Reply {
        session.answer(["send", ref(field), text, "to", ref(to ?? name), "--limit", "1"] + more, client: client)
    }
    func approve(_ reply: Reply) -> Reply { ask("approve", String((reply.text.components(separatedBy: "id=") + ["none"])[1].prefix(8)), as: "person") }
    var presses: Int { t.did.filter { $0 == "press \(button)" }.count }
}

@Test func aMessageIsSentOnceAndProven() {
    let c = Chat(), first = c.send("See you at 5?")
    #expect(first.text.hasPrefix("not_sent needs_permission id=") && first.text.contains("would send \"See you at 5?\" to \"Ada\" in \"Chatter\"\n"), "\(first.text)")
    #expect(!first.ok && c.t.did.isEmpty)
    #expect(c.approve(first).ok && c.finger.asked == ["send \"See you at 5?\" to \"Ada\" in \"Chatter\""])
    #expect(c.t.did.isEmpty)
    // A message that comes in meanwhile does not end this approval, because it is about the recipient and the text.
    c.t.nodes[c.talk]!.children.append(text(c.t, "are you there"))
    let done = c.send("See you at 5?")
    #expect(done.ok && done.text == "sent the conversation with \"Ada\" shows it", "\(done.text)")
    #expect(c.t.did == ["write \(c.field)", "press \(c.button)"])
    // Once.
    #expect(c.send("See you at 5?").text.hasPrefix("not_sent needs_permission") && c.presses == 1)
    #expect(c.log.filter { $0.step == "send" }.map(\.decision) == ["needs_permission", "sent", "needs_permission"])
    #expect(!"\(c.log)".contains("See you") && c.log.contains { $0.label == "Ada" && $0.role == "recipient" })
}

@Test func theApprovalIsForThisTextAndThisRecipient() {
    for change in [{ $0.t.nodes[$0.name]!.facts.title = "Ben" }, { $0.now = 300 }, { $0.policy = "allow org.example.chatter" }, { $0.t.nodes[$0.field]!.value = .text("half a word") },
                   { $0.t.nodes[$0.window]!.children.removeAll { [name = $0.name] in $0 == name } }, { $0.desktop.locked = true }] as [(Chat) -> Void] {
        let c = Chat()
        let args = ["send", c.ref(c.field), "hi", "to", c.ref(c.name)]
        #expect(c.approve(c.session.answer(args, client: "a")).ok)
        change(c)
        #expect(c.session.answer(args, client: "a").text.hasPrefix("not_sent ") && c.t.did.isEmpty)
    }
    let c = Chat()
    #expect(c.approve(c.send("hi")).ok)
    #expect(c.send("hi", as: "b").text.contains("needs_permission") && c.send("ho").text.contains("is void"))
    #expect(c.t.did.isEmpty)
}

@Test func onlyTheNameAboveTheConversationIsARecipient() {
    let c = Chat()
    #expect(c.send("hi", to: c.chat).text.contains("stands in a list"))
    #expect(c.send("hi", to: c.aside).text.contains("does not stand over the field"))
    #expect(c.send("hi", to: c.window).text.contains("names the app"))
    #expect(c.send("hi", to: c.button).text.contains("does not stand over the field"))
    c.t.nodes[c.window]!.facts.title = "Ada, Chatter"
    _ = c.ask("see", "--app", "chatter")
    #expect(c.send("hi", to: c.window).text.contains("to \"Ada, Chatter\""))
    c.t.nodes[c.field]!.facts.subrole = "AXSecureTextField"
    #expect(c.send("hi").text.hasPrefix("not_sent refused a text can only be sent from an ordinary field") && c.t.secureReads == 0)
    #expect(c.t.did.isEmpty)
}

/// Somebody opens another chat between the check and the press.
@Test func aChatThatChangesUnderwayIsNotSentTo() {
    let c = Chat()
    #expect(c.approve(c.send("hi")).ok)
    c.t.onWrite = { [c] h, v in c.t.nodes[h]!.value = v; c.t.nodes[c.name]!.facts.title = "Ben" }
    let reply = c.send("hi")
    #expect(reply.text.hasPrefix("not_sent stale the recipient") && c.presses == 0, "\(reply.text)")
}

@Test func anUnknownSendIsNotRepeated() {
    let c = Chat()
    c.t.onPress[c.button] = {}
    #expect(c.approve(c.send("hi")).ok)
    let lost = c.send("hi")
    #expect(!lost.ok && lost.text.hasPrefix("unknown Send was pressed once") && lost.text.contains("Do not send it again"))
    #expect(c.presses == 1 && c.t.nodes[c.field]!.value == .text("hi"))      // and nothing is cleaned up, because it may be under way
    c.t.nodes[c.field]!.value = .text("")
    #expect(c.send("hi").text.contains("AGAIN: it is not known") && c.presses == 1)
    // Only one of the two signs is not enough.
    for half in [{ $0.t.nodes[$0.field]!.value = .text("") }, { $0.t.nodes[$0.talk]!.children.append(text($0.t, "hi")) }] as [(Chat) -> Void] {
        let c = Chat()
        c.t.onPress[c.button] = { [c] in half(c) }
        #expect(c.approve(c.send("hi")).ok)
        #expect(c.send("hi").text.hasPrefix("unknown "))
    }
}

@Test func onlyAButtonThatSendsAndNothingMore() {
    for (label, fits) in [("Send", true), ("Send message", true), ("Send payment", false), ("Send all", false), ("Resend", false), ("Go", false), ("", false), ("Gửi", false)] {
        let c = Chat()
        c.t.nodes[c.button]!.facts.title = label
        _ = c.ask("see", "--app", "chatter", "--all")
        let button = c.ref(c.button)
        let args = ["send", c.ref(c.field), "hi", "to", c.ref(c.name), "--limit", "1", "--button", button]
        #expect(c.approve(c.session.answer(args, client: "a")).ok)
        let reply = c.session.answer(args, client: "a")
        #expect(reply.ok == fits && c.presses == (fits ? 1 : 0), "\(label): \(reply.text)")
        // What was not sent does not stay behind as a draft.
        if !fits { #expect(reply.text.hasPrefix("not_sent refused") && reply.text.contains("taken out of the field again") && c.t.nodes[c.field]!.value == .text("")) }
    }
    let c = Chat()
    c.t.nodes[c.button]!.facts.title = "Gửi"
    c.t.nodes[c.button]!.facts.identifier = "deleteAndSend"
    c.policy += "\nsend gửi"
    #expect(c.approve(c.send("hi")).ok)
    #expect(c.send("hi").text.hasPrefix("not_sent "))
    c.t.nodes[c.button]!.facts.identifier = ""
    #expect(c.approve(c.send("hi")).ok)
    #expect(c.send("hi").ok)
}

@Test func aSendSaysWhatThePersonNoticed() {
    let c = Chat()
    c.t.onPress[c.button] = { [c] in c.arrive(); c.desktop.front = 7 }
    #expect(c.approve(c.send("hi")).ok)
    let reply = c.send("hi")
    #expect(reply.ok && reply.text.contains("\ndisrupted: the app came to the front, and the one before it was put back"), "\(reply.text)")
}

@Test func aTextThatDoesNotArriveIsNotSentForSure() {
    let c = Chat()
    c.t.onWrite = { [c] h, _ in c.t.nodes[h]!.value = .text("other") }
    #expect(c.approve(c.send("hi")).ok)
    let reply = c.send("hi")
    #expect(reply.code == "not_sent" && Headless.exit(reply) == 1 && c.presses == 0 && reply.text.contains("still holds a text"), "\(reply.text)")
}

@Test func twoSendButtonsNeedAName() {
    let c = Chat()
    c.t.nodes[c.window]!.children.append(c.t.add("AXButton", "Send"))
    #expect(c.approve(c.send("hi")).ok)
    #expect(c.send("hi").text.contains("2 buttons send here, name one with --button") && c.presses == 0)
}

/// An app that takes a written text at once and brings its button later.
@Test func aSendButtonThatComesLateIsWaitedFor() {
    let c = Chat(), button = c.button
    c.t.nodes[c.window]!.children.removeAll { $0 == button }
    let start = ContinuousClock.now
    c.t.onCall = { [c] in
        if c.t.nodes[c.field]!.value == .text("hi"), start.duration(to: .now) > .milliseconds(1700), !c.t.nodes[c.window]!.children.contains(button) { c.t.nodes[c.window]!.children.append(button) }
    }
    let args = ["send", c.ref(c.field), "hi", "to", c.ref(c.name), "--limit", "4000"]
    #expect(c.approve(c.session.answer(args, client: "a")).ok)
    let reply = c.session.answer(args, client: "a")
    #expect(reply.ok && c.presses == 1, "\(reply.text)")
}

@Test func badSends() {
    let c = Chat()
    for args in [["send"], ["send", "e1", "x"], ["send", "e1", "x", "e2", "e3"], ["send", "e1", " ", "to", "e2"], ["send", "e1", "x", "to", "e2", "--via", "ax"], ["send", "e1", "x", "to", "e2", "--foo", "1"], ["send", "e1", "x", "to", "e2", "--limit"]] {
        #expect(c.session.answer(args, client: "a").text.hasPrefix("bad_request "), "\(args)")
    }
    c.policy = "allow org.example.chatter"
    #expect(c.send("hi").text.contains("sensitive actions are off"))
    #expect(c.ask("act", "send", c.ref(c.field), "hi", "to", c.ref(c.name)).text.hasPrefix("not_sent refused class=send"))
    #expect(c.t.did.isEmpty)
}

@Test func aTextIsCountedWhereItStandsAlone() {
    let t = FakeTree(), w = t.add("AXWindow", "W", ["a book", "ok", "You, ok, 14:02", "ok ok", "see\nyou"].map { text(t, $0) } + [t.add("AXTextField", "f", value: .text("ok"))])
    let reading = Reader(t).read(window: w)
    #expect(Session<FakeTree, FakeDesktop>.count("ok", in: reading) == 3)
    #expect(Session<FakeTree, FakeDesktop>.count("see you", in: reading) == 1)
}
