import Testing
@testable import Engine

@Test func stepsRunInOrderAndStopAtTheFirstThatIsNotOk() {
    let o = Office(), amount = o.ref("Amount"), send = o.ref("Send"), details = o.ref("Details"), t = o.i.t
    t.onWrite = { [t, s = o.i.send] h, v in t.nodes[h]!.value = v; t.nodes[s]!.facts.enabled = true }
    let reply = o.ask("act", "set", amount, "then", "expect", send, "enabled", "then", "press", send, "then", "press", details)
    #expect(!reply.ok)
    #expect(stable(reply.text) == """
    step 1 ok via=ax
    step 2 refused class=send
    would press button "Send" in "Invoice 0042" ("Ledger"), and sensitive actions are off. A person has to do this step.
    (1 more not run)
    ~ \(amount) field "Amount" ="then"
    ~ \(send) button "Send"
    (2 changed, 0 added, 0 removed, 10 elements, 238 rows not shown)
    """)
    #expect(t.did == ["write \(o.i.amount)"])
    #expect(o.ask("see", "--app", "ledger").text.hasPrefix("(no change"))
}

@Test func nothingIsDeliveredWhenALaterStepCannotBeRead() {
    let o = Office(), amount = o.ref("Amount"), step = ["set", amount, "1"]
    for rest in [["then"], ["then", "fly", amount], ["and", "press", amount], ["expect"], ["expect", amount], ["expect", amount, "shiny"], ["expect", "exists"],
                 ["--limit", "x"], ["--limit", "99999"], ["then", "scroll", amount, "sideways"], ["then", "scroll", amount, "down", "99"], ["then", "menu", "ledger", "File"]] {
        #expect(o.session.answer(["act"] + step + rest, client: "a").text.hasPrefix("bad_request "), "\(rest)")
    }
    let many = Array(repeating: step, count: 17).joined(separator: ["then"])
    #expect(o.session.answer(["act"] + many, client: "a").text == "bad_request at most 16 steps in one call")
    #expect(o.i.t.did.isEmpty)
}

@Test func expectations() {
    let o = Office(), amount = o.ref("Amount"), paid = o.ref("Paid"), details = o.ref("Details"), send = o.ref("Send"), t = o.i.t
    func set(_ value: String, _ expect: String...) -> String { o.session.answer(["act", "set", amount, value, "--limit", "1", "expect"] + expect, client: "a").text }
    #expect(set("1", amount, "value", "1").hasPrefix("step 1 ok"))
    #expect(set("12", amount, "value~", "2").hasPrefix("step 1 ok"))
    #expect(set("13", amount, "value~3").hasPrefix("step 1 ok"))
    #expect(set("2", send, "enabled").hasPrefix("step 1 failed via=ax expected \(send) enabled\n~ "))
    #expect(set("3", paid, "value", "off").hasPrefix("step 1 ok"))
    #expect(set("4", "exists", "button", "details").hasPrefix("step 1 ok"))
    #expect(set("5", "exists", "field", "Details").hasPrefix("step 1 failed via=ax expected exists field Details"))
    #expect(set("6", "exists", "Ink").hasPrefix("step 1 ok"))
    #expect(set("7", "window", "invoice").hasPrefix("step 1 ok"))
    #expect(set("8", "window", "Sent!").hasPrefix("step 1 failed via=ax expected window \"Sent!\""))
    #expect(set("9", o.ref("Passcode"), "value", "x").hasPrefix("step 1 unverified via=ax it cannot be told whether"))
    #expect(set("9", "e999", "gone").hasPrefix("not_found "))
    #expect(t.secureReads == 0)
    // True before the press already, so it proves nothing, and nothing else was seen.
    t.did = []
    #expect(o.ask("act", "press", details, "expect", "exists", "Archive all", "--limit", "1").text.hasPrefix("step 1 failed"))
    #expect(o.ask("act", "press", details, "expect", "exists", "Paid").text.hasPrefix("step 1 no_change via=ax exists Paid was true before already"))
    t.onPress[o.details] = { t.nodes[o.i.window]!.children.removeAll { $0 == o.i.send } }
    #expect(o.ask("act", "press", details, "expect", send, "gone").text.hasPrefix("step 1 ok"))
    #expect(t.did.count == 3)
}

@Test func anExpectationIsWaitedForWithoutASecondDelivery() {
    let o = Office(), details = o.ref("Details"), t = o.i.t
    var looks = 0
    t.onPress[o.details] = { t.onCall = { looks += 1; if looks == 40 { t.nodes[o.i.send]!.facts.enabled = true } } }
    #expect(o.ask("act", "press", details, "expect", o.ref("Send"), "enabled").text.hasPrefix("step 1 ok via=ax\n~ "))
    #expect(t.did == ["press \(o.details)"])
    // An answer that never came is made good by an effect that was not there before.
    t.onCall = {}
    t.answer = .unknown
    t.onPress[o.details] = { t.nodes[o.i.send]!.facts.enabled = false }
    #expect(o.ask("act", "press", details, "expect", o.ref("Send"), "disabled").ok)
}

@Test func stepsInTwoWindowsGetADiffEach() {
    let o = Office(), t = o.i.t, memo = t.add("AXTextField", "Memo", value: .text("")), other = t.add("AXWindow", "Second", [memo])
    o.desktop.open[7] = [o.i.window, other]
    #expect(o.ask("find", "Memo", "--app", "ledger").text.contains("2 windows, this is e1, others: "))
    let ref = String(o.ask("find", "Memo", "--app", "ledger", "--window", "Second").text.split(separator: " ")[0]), amount = o.ref("Amount")
    let reply = o.ask("act", "set", amount, "1", "then", "set", ref, "2")
    #expect(reply.ok && reply.text.contains("in \"Invoice 0042\":\n~ \(amount)") && reply.text.contains("in \"Second\":\n"))
    #expect(reply.text.contains("\(ref) field \"Memo\" =\"2\""))
}

@Test func anErrorAfterAStepStillTellsWhatWasDone() {
    let o = Office(), amount = o.ref("Amount")
    let reply = o.ask("act", "set", amount, "1", "then", "press", "e999", "then", "press", amount)
    #expect(!reply.ok && reply.text.hasPrefix("step 1 ok via=ax\nstep 2 not_found no such ref") && reply.text.contains("(1 more not run)\n~ \(amount)"))
}

@Test func scrolling() {
    let o = Office(), list = o.ref("Lines"), t = o.i.t
    t.onScroll = { t.nodes[o.i.list]!.children = [row(t, "Toner", "3")] }
    let reply = o.ask("act", "scroll", list, "down", "3")
    #expect(reply.ok && reply.text.contains("row \"Toner\" \"3\""))
    #expect(o.ask("act", "scroll", list, "down").text.hasPrefix("step 1 no_change") == false)
    #expect(t.did.first == "scroll \(o.i.list) down 3" && t.did.last == "scroll \(o.i.list) down 1")
    #expect(o.ask("act", "scroll", o.ref("Invoice 0042"), "down").text.hasPrefix("step 1 refused name something inside"))
}

@Test func menuItemsAreFoundByPathAndGated() {
    let o = Office(), t = o.i.t
    func item(_ title: String, _ inside: [Int] = []) -> Int { t.add("AXMenuItem", title, inside.isEmpty ? [] : [t.add("AXMenu", inside)]) }
    func bar(_ title: String, _ items: [Int]) -> Int { t.add("AXMenuBarItem", title, [t.add("AXMenu", items)]) }
    let export = item("Export…"), off = item("Print")
    t.nodes[off]!.facts.enabled = false
    o.desktop.menu = t.add("AXMenuBar", [bar("Apple", [item("Sleep")]), bar("Ledger", [item("Quit Ledger")]),
        bar("File", [export, off, item("Twin"), item("Twin"), item("Recent", [item("Invoice 7")]), item("Move to Trash"), item("Send…"), item("Mail", [item("Send to all")])])])
    t.onPress[export] = { t.nodes[o.i.window]!.children.append(t.add("AXSheet", "Export", [])) }
    #expect(o.ask("act", "menu", "ledger", "file", "Export...", "expect", "window", "Export").text.hasPrefix("step 1 ok via=ax\n+ "))
    #expect(o.log.last!.label == "file > Export..." && o.log.last!.role == "menuitem")
    #expect(o.ask("act", "menu", "7", "File", "Recent", "Invoice 7").text.hasPrefix("step 1 no_change"))
    #expect(t.did.count == 2)
    for (path, start) in [(["Apple", "Sleep"], "step 1 refused the first menu"), (["Ledger", "Quit Ledger"], "step 1 refused class=quit"), (["File", "Print"], "step 1 refused it is disabled"),
                          (["File", "Twin"], "ambiguous 2 items"), (["File", "Recent"], "step 1 refused it is a menu"), (["File", "Move to Trash"], "step 1 refused class=trash"),
                          (["File", "Send..."], "step 1 refused class=send"), (["File", "Mail", "Send to all"], "step 1 refused class=send"), (["File", "Nope"], "not_found 0 items are called \"Nope\", there are: \"Export…\"")] {
        #expect(o.session.answer(["act", "menu", "ledger"] + path, client: "a").text.hasPrefix(start), "\(path)")
    }
    // Two copies of an app: a read may take the first, an action may not.
    o.desktop.running.append(App(pid: 8, name: "Ledger", bundle: "org.example.ledger"))
    #expect(o.ask("act", "menu", "ledger", "File", "Export...").text == "ambiguous 2 apps match, name one by its pid: pid=7 pid=8")
    o.policy = ""
    #expect(o.ask("act", "menu", "7", "File", "Export...").text.hasPrefix("out_of_scope "))
    #expect(t.did.count == 2)
}
