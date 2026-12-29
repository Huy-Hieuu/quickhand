import Testing
@testable import Engine

private extension Chat {
    func grant(_ minutes: String = "60", _ count: String = "2") -> Reply { ask("grant", ref(field), "to", ref(name), "--minutes", minutes, "--count", count, as: "person") }
}

@Test func aGrantSendsSoManyAndNoMore() {
    let c = Chat(), made = c.grant()
    #expect(made.ok && made.text.contains(" send texts to \"Ada\" in \"Chatter\", 2 of 2 left, until "), "\(made.text)")
    #expect(c.finger.asked.count == 1 && c.finger.asked[0].hasPrefix("let software send up to 2 messages with any text to \"Ada\" in \"Chatter\", without asking again, until "))
    #expect(c.t.did.isEmpty)
    // Any client, any text, also one the sheet could not have shown, and no further finger.
    #expect(c.send("one", as: "x").ok && c.ask("grants").text.contains("1 of 2 left"))
    #expect(c.send(String(repeating: "long ", count: 60) + "end", as: "y").ok)
    #expect(c.send("three").text.contains("needs_permission") && c.presses == 2 && c.finger.asked.count == 1)
    #expect(c.ask("grants").text == "(no grants)")
    let words = c.log.map { "\($0.step) \($0.decision)" }
    #expect(words[0] == "grant asked" && words[1].hasPrefix("grant granted send count=2 until="))
    #expect(words.contains { $0.hasPrefix("send grant=") && $0.hasSuffix(" left=1") } && words.contains { $0.hasSuffix(" left=0") })
}

@Test func aGrantEnds() {
    for end in [{ $0.now += 3600 }, { _ = $0.ask("revoke") }, { $0.policy = "allow org.example.chatter" }, { $0.policy = "sensitive touchid" }, { $0.t.nodes[$0.name]!.facts.title = "Ben"; _ = $0.ask("see", "--app", "chatter") },
                { $0.t.nodes[$0.name]!.facts.identifier = "other"; _ = $0.ask("see", "--app", "chatter") }] as [(Chat) -> Void] {
        let c = Chat()
        #expect(c.grant().ok)
        end(c)
        // Not only unsent: nothing is typed into a conversation that the grant is not for.
        #expect(!c.send("hi").ok && c.t.did.isEmpty)
    }
    let c = Chat(), id = String(c.grant().text.split(separator: " ")[1])
    #expect(c.ask("revoke", "00000000").text.hasPrefix("not_found") && c.ask("grants").text.contains(id))
    c.desktop.locked = true
    c.policy = ""
    #expect(c.ask("revoke", id).text == "revoked \(id)" && c.log.last!.decision == "revoked left=2")
    #expect(c.ask("revoke").text.hasPrefix("not_found"))
}

@Test func aGrantIsForOneRecipient() {
    let c = Chat()
    #expect(c.grant().ok)
    c.t.nodes[c.name]!.facts.title = "Ben"
    let reply = c.session.answer(["send", "--app", "Chatter", "hi", "to", "Ben", "--limit", "1"], client: "s", headless: true)
    #expect(reply.text.contains("there is no grant for this recipient") && Headless.exit(reply) == 4 && c.t.did.isEmpty, "\(reply.text)")
    #expect(c.ask("grants").text.contains("2 of 2 left"))
}

/// A grant that ends between the check and the press sends nothing.
@Test func aGrantIsAskedAgainBeforeThePress() {
    let c = Chat()
    #expect(c.grant().ok)
    c.t.onWrite = { [c] h, v in c.t.nodes[h]!.value = v; c.now += 3600 }
    #expect(c.send("hi").text.hasPrefix("not_sent refused the grant ended") && c.presses == 0)
}

@Test func aGrantIsForSendingOnly() {
    let c = Chat()
    let odd = ["Delete", "Pay", "Go", "", "Send payment"].map { c.t.add("AXButton", $0) }
    let secret = c.t.add("AXTextField", "Passcode", value: .text(""), subrole: "AXSecureTextField")
    c.t.nodes[c.window]!.children += odd + [secret]
    _ = c.ask("see", "--app", "chatter", "--all")
    #expect(c.grant("60", "50").ok)
    // "Go" is no sensitive word, which D12 names as the limit of the list. As a Send button it does not count either.
    for handle in odd + [c.button] where c.t.nodes[handle]!.facts.title != "Go" { #expect(c.ask("act", "press", c.ref(handle)).text.contains("needs_permission")) }
    #expect(c.ask("act", "set", c.ref(secret), "x").text.contains("needs_permission") && c.ask("act", "key", c.ref(c.field), "return").text.contains("needs_permission"))
    for handle in odd { #expect(c.send("hi", to: nil, "--button", c.ref(handle)).text.hasPrefix("not_sent refused")) }
    #expect(c.ask("send", c.ref(secret), "hi", "to", c.ref(c.name)).text.hasPrefix("not_sent refused"))
    #expect(!c.t.did.contains { $0.hasPrefix("press") } && c.ask("grants").text.contains("50 of 50 left"))
}

@Test func whatMayHaveBeenSentIsNotRepeatedOnAGrant() {
    let c = Chat()
    #expect(c.grant("60", "5").ok)
    c.t.onPress[c.button] = {}
    #expect(c.send("hi").text.hasPrefix("unknown ") && c.ask("grants").text.contains("4 of 5 left"))
    c.t.nodes[c.field]!.value = .text("")
    #expect(c.send("hi").text.contains("AGAIN") && c.presses == 1)
}

@Test func noGrantWithoutAFingerOrWithoutLimits() {
    let c = Chat()
    for (minutes, count) in [("0", "1"), ("721", "1"), ("60", "0"), ("60", "51"), ("x", "1")] { #expect(c.grant(minutes, count).text.hasPrefix("bad_request grant FIELD")) }
    #expect(c.ask("grant", c.ref(c.field), "to", c.ref(c.name)).text.hasPrefix("bad_request"))
    #expect(c.ask("grant", c.ref(c.field), "to", c.ref(c.chat), "--minutes", "5", "--count", "1").text.contains("stands in a list"))
    #expect(c.finger.asked.isEmpty)
    c.finger.agrees = false
    #expect(c.grant().text.hasPrefix("refused no grant: not approved") && c.log.last!.decision == "not granted")
    c.finger.agrees = true
    c.policy = "allow org.example.chatter"
    #expect(c.grant().text.hasPrefix("refused sensitive actions are off") && c.finger.asked.count == 1)
    c.policy += "\nsensitive touchid"
    #expect(c.ask("grants").text == "(no grants)" && c.send("hi").text.contains("needs_permission"))
}
