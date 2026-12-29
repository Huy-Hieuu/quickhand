import Foundation
import Testing
@testable import Engine

private extension Chat {
    func script(_ args: String...) -> Reply { session.answer(args, client: "script", headless: true) }
    func byName(_ text: String, _ name: String = "Ada", _ more: String...) -> Reply { session.answer(["send", "--app", "Chatter", text, "to", name, "--limit", "1"] + more, client: "script", headless: true) }
}

@Test func withoutAGrantAScriptSendsNothingAndAsksNobody() {
    let c = Chat(), reply = c.byName("hi")
    #expect(reply.text.hasPrefix("not_sent refused class=send\nwould send \"hi\" to \"Ada\" in \"Chatter\", and there is no grant for this recipient"), "\(reply.text)")
    #expect(reply.code == "not_sent" && reply.why == "needs_permission" && Headless.exit(reply) == 4)
    let press = c.script("act", "press", c.ref(c.button))
    #expect(press.text.contains("nobody is there to approve it") && Headless.exit(press) == 4)
    for verb in ["approve", "grant", "serve", "x"] { #expect(Headless.exit(c.script(verb, "1")) == 2) }
    #expect(c.finger.asked.isEmpty && c.t.did.isEmpty)
    #expect(!reply.text.contains("id="))
}

@Test func withAGrantAScriptSendsByName() {
    let c = Chat()
    #expect(c.ask("grant", "to", "Ada", "--app", "Chatter", "--minutes", "60", "--count", "3").ok)
    let sent = c.byName("hi")
    #expect(sent.ok && sent.code == "sent" && Headless.exit(sent) == 0, "\(sent.text)")
    #expect(Headless.json(sent) == #"{"code":"sent","exit":0,"ok":true,"text":"sent the conversation with \"Ada\" shows it"}"#)
    // Another chat is open now, or a name that only stands in the list.
    #expect(c.byName("hi", "Ben").text.hasPrefix("not_sent not_found no conversation with \"Ben\" is open: the recipient stands in a list"))
    #expect(c.byName("hi", "ada").text.contains("is not shown in the window"))
    c.t.nodes[c.name]!.facts.title = "Ben"
    #expect(c.byName("hi").text.hasPrefix("not_sent not_found"))
    c.t.nodes[c.name]!.facts.title = "Ada"
    c.t.onPress[c.button] = {}
    let lost = c.byName("ho")
    #expect(lost.code == "unknown" && Headless.exit(lost) == 3 && c.presses == 2)
    c.t.nodes[c.field]!.value = .text("")
    #expect(c.byName("ho").text.contains("takes a person who has looked") && c.presses == 2)
    c.desktop.locked = true
    #expect(Headless.exit(c.byName("hi")) == 5)
}

/// Marks that nobody sees, and a hint that looks like a text.
@Test func whatAPersonCannotSeeDoesNotStopASend() {
    let c = Chat()
    c.t.nodes[c.name]!.facts.title = "\u{200E}Ada\u{200F}"
    c.t.nodes[c.field]!.value = .text("Type a message")
    #expect(c.ask("grant", "to", "Ada", "--app", "Chatter", "--minutes", "60", "--count", "3").ok)
    #expect(c.byName("hi").text.contains("the field holds a text already"))
    c.t.hints[c.field] = "Type a message"
    #expect(c.byName("hi").ok && c.presses == 1)
    #expect(c.byName("hi", "Ad").text.contains("is not shown") && Session<FakeTree, FakeDesktop>.typed("👩\u{200D}🚀") == "👩\u{200D}🚀")
}

@Test func aNameNeverPicksOneOfSeveral() {
    let c = Chat()
    #expect(c.ask("grant", "to", "Ada", "--app", "Chatter", "--minutes", "60", "--count", "3").ok)
    let other = c.t.add("AXWindow", "Second", [])
    c.desktop.open[7]!.append(other)
    #expect(c.byName("hi").text.hasPrefix("not_sent ambiguous name the window"))
    #expect(c.byName("hi", "Ada", "--window", "Chatter").ok)
    c.desktop.open[7]!.removeLast()
    c.t.nodes[c.window]!.children.append(c.t.add("AXTextArea", "Note", value: .text(""), frame: c.t.nodes[c.field]!.facts.frame))
    #expect(c.byName("hi").text.hasPrefix("not_sent ambiguous 2 fields"))
    c.desktop.running.append(App(pid: 8, name: "Chatter", bundle: "org.example.other"))
    #expect(c.byName("hi").text.hasPrefix("not_sent ambiguous 2 apps match") && c.presses == 1)
}

@Test func theExitCodeSaysWhatAScriptMayDoNext() {
    let o = Office(), amount = o.ref("Amount")
    func code(_ args: String...) -> Int32 { Headless.exit(o.session.answer(args, client: "a", headless: true)) }
    #expect(code("act", "set", amount, "1") == 0 && code("act", "press", "e999") == 1 && code("act", "press") == 2 && code("see", "--app", "x") == 1)
    #expect(code("act", "press", o.ref("Details")) == 3)                        // delivered, and nothing was seen
    o.i.t.answer = .unknown
    #expect(code("act", "set", amount, "2") == 3)
    #expect(code("act", "set", o.ref("Passcode"), "x") == 4)                    // sensitive actions are off
    o.i.t.answer = .done
    let part = o.session.answer(["act", "set", amount, "3", "then", "key", amount, "return"], client: "a", headless: true)
    #expect(part.done == 1 && part.code == "needs_permission" && Headless.exit(part) == 4)
    o.policy = "allow x"
    #expect(code("see", amount) == 4)
    o.desktop.trusted = false
    #expect(code("act", "set", amount, "2") == 4)
}
