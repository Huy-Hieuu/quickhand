import Testing
@testable import Engine

@Test func typeInsertsAndClimbsOnlyWhenNothingWasDelivered() {
    let o = Office(), amount = o.ref("Amount"), t = o.i.t, h = o.i.amount
    #expect(o.ask("act", "type", amount, "12").text.hasPrefix("step 1 ok via=ax\n~ \(amount) field \"Amount\" =\"12\""))
    #expect(o.ask("act", "type", amount, "5").text.contains("=\"125\""))
    #expect(t.did == ["insert \(h)", "insert \(h)"])
    // An unclear answer is not a refusal: no second route.
    t.did = []; t.answer = .unknown
    #expect(o.ask("act", "type", amount, "6").text.hasPrefix("step 1 unverified via=ax"))
    #expect(t.did == ["insert \(h)"])
    t.did = []; t.answer = .done; t.canInsert = false
    #expect(o.ask("act", "type", amount, "ab").text.hasPrefix("step 1 ok via=event"))
    #expect(t.did == ["focus \(h)", "keys"] && t.typed.map(\.text) == ["a", "b"])
    // The rung the caller named is the only one.
    t.did = []
    #expect(o.ask("act", "type", amount, "x", "--via", "ax").text == "step 1 refused no text can be inserted")
    #expect(t.did.isEmpty)
    t.canInsert = true
    #expect(o.ask("act", "type", amount, "y", "--via", "event").text.hasPrefix("step 1 ok via=event"))
    #expect(t.did == ["keys"])      // it had the focus already
    t.keepsKeys = false
    #expect(o.ask("act", "type", amount, "z", "--via", "event").text.hasPrefix("step 1 no_change via=event"))
    #expect(t.did == ["keys", "keys"])
}

@Test func keysNeedTheFocusTheMainWindowAndThePermission() {
    let o = Office(), amount = o.ref("Amount"), t = o.i.t
    t.takesFocus = false
    #expect(o.ask("act", "type", amount, "1", "--via", "event").text.hasPrefix("step 1 refused it did not take the focus, nothing was typed\n(no change"))
    #expect(!t.did.contains("keys"))
    t.takesFocus = true
    let other = t.add("AXWindow", "Other", [])
    o.desktop.open[7] = [other, o.i.window]
    #expect(o.ask("act", "key", amount, "tab").text.hasPrefix("step 1 refused keys only reach the main window"))
    o.desktop.open[7] = [o.i.window]
    t.canPost = false
    #expect(o.ask("act", "key", amount, "tab").text.hasPrefix("no_permission "))
    #expect(!t.did.contains("keys"))
}

@Test func anAppThatComesToTheFrontIsSentBackAndTheRouteIsNotUsedAgain() {
    let o = Office(), amount = o.ref("Amount"), details = o.ref("Details"), t = o.i.t
    // Trap 2: the focus alone raises the app. Nothing may be typed then.
    t.onFocus = { [o] in o.desktop.front = 7 }
    let reply = o.ask("act", "type", amount, "1", "--via", "event")
    #expect(reply.text.hasPrefix("step 1 refused disrupted: the app came to the front, and the one before it was put back, nothing was typed\n"))
    #expect(o.desktop.front == 1 && !t.did.contains("keys"))
    t.did = []
    #expect(o.ask("act", "key", amount, "tab").text.hasPrefix("step 1 refused via=event brought this app to the front before"))
    #expect(t.did.isEmpty)
    // The other route is still there, until it does the same.
    t.onPress[o.details] = { [o] in o.desktop.front = 7 }
    #expect(o.ask("act", "press", details).text.hasPrefix("step 1 no_change via=ax the app took it, and no effect is seen in or outside this window\ndisrupted: the app came to the front, and the one before it was put back\n"))
    #expect(o.desktop.back == [1, 1])
    #expect(o.ask("act", "press", details).text.hasPrefix("step 1 refused via=ax brought"))
}

@Test func aPersonWhoWorksInTheAppIsNotSentAway() {
    let o = Office()
    o.desktop.front = 7
    #expect(o.ask("act", "type", o.ref("Amount"), "1", "--via", "event").text.hasPrefix("step 1 ok via=event\n~"))
    #expect(o.desktop.back.isEmpty)
}

@Test func keysThatCouldSendOrDeleteAreRefused() {
    let o = Office(), window = o.ref("Invoice 0042"), amount = o.ref("Amount"), paid = o.ref("Paid"), send = o.ref("Send"), list = o.ref("Lines"), pass = o.ref("Passcode")
    let refused = [(amount, "return"), (window, "enter"), (window, "cmd+return"), (window, "delete"), (list, "cmd+backspace"), (window, "cmd+shift+d"), (window, "cmd+q"),
                   (window, "ctrl+a"), (window, "e"), (window, "#"), (window, "space"), (list, "space"), (send, "space"), (pass, "a"), (amount, "cmd+v"), (amount, "ctrl+delete")]
    for (ref, chord) in refused {
        let reply = o.ask("act", "key", ref, chord)
        #expect(reply.text.hasPrefix("step 1 refused class="), "\(chord): \(reply.text)")
    }
    #expect(o.ask("act", "key", o.ref("Currency"), "down").text == "step 1 refused its menu would open on the screen")
    #expect(o.ask("act", "type", amount, "1\n2").text.contains("class=line-break\nwould type \"1\\n2\" into field \"Amount\""))
    #expect(o.ask("act", "type", amount, "1\t2").text.hasPrefix("step 1 refused only a text without control characters"))
    #expect(!o.ask("act", "type", pass, "hunter22").text.contains("hunter22"))
    #expect(o.ask("act", "type", o.ref("Details"), "x").text == "step 1 refused only a field takes a text")
    #expect(o.i.t.did.isEmpty)
    for (ref, chord) in [(window, "escape"), (window, "cmd+s"), (amount, "cmd+a"), (amount, "delete"), (list, "down"), (paid, "space"), (amount, "Option+Left")] {
        o.i.t.did = []
        #expect(!o.ask("act", "key", ref, chord).text.contains("refused"), "\(chord)")
        #expect(o.i.t.did.filter { $0 == "keys" }.count == 1)
    }
    #expect(o.i.t.typed.last == Key(code: 123, flags: 0x80000))
}

@Test func aTabIsSeenByTheFocusItMoves() {
    let o = Office(), amount = o.ref("Amount"), t = o.i.t
    #expect(o.ask("act", "key", amount, "tab").text.hasPrefix("step 1 no_change via=event"))
    #expect(o.log.suffix(2).map(\.decision) == ["run", "no_change"])
    t.onKeys = { t.nodes[o.i.amount]!.facts.focused = false; t.nodes[o.i.send]!.facts.focused = true }
    #expect(o.ask("act", "key", amount, "tab").text.hasPrefix("step 1 ok via=event"))
}
