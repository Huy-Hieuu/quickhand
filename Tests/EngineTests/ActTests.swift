import Foundation
import Testing
@testable import Engine

/// The invoice window, with a policy and a log that a test can look at.
final class Office {
    let i = Invoice(), desktop = FakeDesktop(), details: Int, close: Int
    var policy = "allow org.example.ledger", log: [Record] = [], logBroken = false
    lazy var session = Session(tree: i.t, desktop: desktop, policy: { [unowned self] in try Policy(policy) }, log: { [unowned self] in
        if logBroken { throw SocketError("disk full") }
        log.append($0)
    })

    init() {
        details = i.t.add("AXButton", "Details")
        close = i.t.add("AXPopUpButton", "Currency", value: .text("EUR"))
        i.t.nodes[i.window]!.children += [details, close]
        desktop.running = [App(pid: 7, name: "Ledger", bundle: "org.example.ledger")]
        desktop.open = [7: [i.window]]
        session.patience = 0
        _ = ask("see", "--app", "ledger")
    }
    func ask(_ args: String...) -> Reply { session.answer(args, client: "a") }
    /// The ref a label has now.
    func ref(_ label: String) -> String {
        String(ask("find", label, "--app", "ledger").text.split(separator: " ")[0])
    }
}

@Test func setWritesOnceAndAnswersWithTheDiff() {
    let o = Office(), amount = o.ref("Amount")
    let reply = o.ask("act", "set", amount, "12.50")
    #expect(reply.ok)
    #expect(stable(reply.text) == "step 1 ok via=ax\n~ \(amount) field \"Amount\" =\"12.50\"\n(1 changed, 0 added, 0 removed, 10 elements, 238 rows not shown)")
    #expect(o.i.t.did == ["write \(o.i.amount)"])
    // The reply was the look at it, so nothing is new now, and the same step again does nothing.
    #expect(o.ask("see", "--app", "ledger").text.hasPrefix("(no change"))
    #expect(o.ask("act", "set", amount, "12.50").text.contains("nothing was delivered"))
    #expect(o.i.t.did.count == 1)
}

@Test func pressSaysWhatItSaw() {
    let o = Office(), ref = o.ref("Details")
    // Nothing visible: not a success, and not tried again.
    #expect(o.ask("act", "press", ref).text.hasPrefix("step 1 no_change via=ax the app took it, and no effect is seen in or outside this window\n(no change"))
    // A focus that moved is no effect.
    o.i.t.onPress[o.details] = { [i = o.i] in i.t.nodes[i.amount]!.facts.focused = true }
    #expect(o.ask("act", "press", ref).text.hasPrefix("step 1 no_change"))
    o.i.t.onPress[o.details] = { [i = o.i] in i.t.nodes[i.window]!.children.append(i.t.add("AXSheet", "Details", [i.t.add("AXButton", "Done")])) }
    let opened = o.ask("act", "press", ref)
    #expect(opened.ok && opened.text.contains("+ ") && opened.text.contains("sheet \"Details\""))
    let extra = o.i.t.add("AXWindow", "Second", [])
    o.i.t.onPress[o.details] = { [o] in o.desktop.open[7]!.append(extra) }
    let second = o.ask("act", "press", ref)
    #expect(second.ok && second.text.hasPrefix("step 1 ok via=ax outside this window: a new window opened\n+ ") && second.text.hasSuffix("window \"Second\""), "\(second.text)")
    o.i.t.onPress[o.details] = { [i = o.i] in i.t.nodes[i.window] = nil }
    let gone = o.ask("act", "press", ref)
    #expect(gone.ok && gone.text.hasSuffix("- \"Invoice 0042\" is gone"))
    #expect(o.i.t.did == Array(repeating: "press \(o.details)", count: 5))
}

/// A press that worked and shows nothing in its own window is not "no change".
@Test func anEffectOutsideTheWindowIsSaid() {
    let o = Office(), ref = o.ref("Details"), d = o.desktop
    let other = o.i.t.add("AXWindow", "Second", [])
    d.running.append(App(pid: 9, name: "Browser", bundle: "org.example.browser"))
    func press(_ effect: @escaping () -> Void) -> Reply {
        d.open[7] = [o.i.window, other]
        d.screen = [1: (7, true), 2: (9, true), 3: (9, false)]
        o.i.t.onPress[o.details] = effect
        return o.ask("act", "press", ref)
    }
    #expect(press { d.screen[4] = (7, true) }.text == "step 1 ok via=ax outside this window: the app opened a sheet or panel")
    // The name of an app is only said when that app may be read.
    #expect(press { d.screen[4] = (9, true) }.text == "step 1 ok via=ax outside this window: another app opened a window right after")
    o.policy += "\nallow org.example.browser"
    #expect(press { d.screen[4] = (9, true) }.text == "step 1 ok via=ax outside this window: \"Browser\" opened a window right after")
    // A window that was there and only came to the front, or one that is not shown, is no effect.
    #expect(press { d.screen[3] = (9, true) }.text.hasPrefix("step 1 no_change"))
    #expect(press { d.screen[4] = (9, false) }.text.hasPrefix("step 1 no_change"))
    // Both: the change in the window speaks for itself.
    let both = press { d.screen[4] = (7, true); o.i.t.nodes[o.i.amount]!.value = .text("5") }
    #expect(both.ok && both.text.hasPrefix("step 1 ok via=ax\n~ "), "\(both.text)")
    #expect(press { d.open[7] = [o.i.window]; o.i.t.nodes[other] = nil }.text == "step 1 ok via=ax outside this window: another window of the app closed")
}

/// Windows open later than the app falls quiet.
@Test func aLateEffectIsWaitedFor() {
    let o = Office(), ref = o.ref("Details"), late = o.i.t.add("AXWindow", "Late", [])
    o.session.patience = 2000
    var looks = 0
    o.i.t.onPress[o.details] = { [o] in o.desktop.onWindows = { looks += 1; if looks == 4 { o.desktop.open[7]!.append(late) } } }
    let reply = o.ask("act", "press", ref)
    #expect(reply.ok && reply.text.contains("a new window opened\n+ ") && o.i.t.did.count == 1, "\(reply.text)")
}

@Test func checkboxesAndRows() {
    let o = Office(), paid = o.ref("Paid"), row = o.ref("Ink")
    let box = o.i.t.nodes.first { $0.value.facts.title == "Paid" }!.key
    #expect(o.ask("act", "set", paid, "off").ok && o.i.t.did.isEmpty)
    #expect(o.ask("act", "set", paid, "on").text.hasPrefix("step 1 no_change"))     // the press was ignored
    o.i.t.onPress[box] = { [i = o.i] in i.t.nodes[box]!.value = .number(1) }
    #expect(o.ask("act", "set", paid, "on").text.hasPrefix("step 1 ok"))
    #expect(o.ask("act", "set", paid, "maybe").text == "step 1 refused its value is on or off")
    #expect(o.ask("act", "select", row).text.contains("~ \(row) row \"Ink\" \"2\" selected"))
    #expect(o.ask("act", "select", paid).text.hasPrefix("step 1 refused "))
    #expect(o.i.t.did.count == 3)
}

@Test func menusAreNotOpenedOnTheScreen() {
    let o = Office()
    #expect(o.ask("act", "press", o.ref("Currency")).text == "step 1 refused its menu would open on the screen, set may work on a web page")
    #expect(o.i.t.did.isEmpty)
}

/// The menu of a row, with an app that shows it only in front, as some do.
@Test func aContextMenuIsOnlyOpenWhenItIsSeen() {
    let o = Office(), t = o.i.t, row = t.nodes[o.i.list]!.children[1], ref = o.ref("Ink")
    let copy = t.add("AXMenuItem", "Copy"), gone = t.add("AXMenuItem", "Delete"), odd = t.add("AXMenuItem", "Archive", id: "deleteLater"), more = t.add("AXMenuItem", "More", [t.add("AXMenu", [])])
    t.nodes[gone]!.facts.enabled = false
    let menu = t.add("AXMenu", [copy, gone, odd, more])
    t.menus[row] = menu
    #expect(o.ask("act", "context", o.ref("Amount")).text == "step 1 refused it has no context menu")

    #expect(o.ask("act", "context", ref).text == "step 1 ok via=ax its menu has: \"Copy\", \"Delete\" disabled, \"Archive\", \"More\"")
    #expect(t.did == ["open \(row)", "close \(menu)"])
    t.onPress[copy] = { [i = o.i] in t.openMenus = []; t.nodes[i.amount]!.value = .text("Ink") }
    let chosen = o.ask("act", "context", ref, "copy")
    #expect(chosen.ok && chosen.text.contains("=\"Ink\"") && t.did.last == "press \(copy)", "\(chosen.text)")
    // What the person did not see chosen: an item that is not there, one that is a menu, and those that need a person.
    for (title, said) in [("Paste", "0 items are called \"Paste\", there are: "), ("More", "is a menu"), ("Archive", "class=delete"), ("Delete", "class=delete\nwould choose \"Delete\" in the menu of row")] {
        let reply = o.ask("act", "context", ref, title)
        #expect(!reply.ok && reply.text.hasPrefix("step 1 refused ") && reply.text.contains(said) && t.openMenus.isEmpty, "\(reply.text)")
    }
    #expect(t.did.filter { $0.hasPrefix("press") } == ["press \(copy)"])

    // The app says yes and shows nothing. That is not a success, not tried again, and the app stays behind.
    t.did = []
    t.showsMenus = { o.desktop.front == 7 }
    let hidden = o.ask("act", "context", ref, "Copy")
    #expect(!hidden.ok && hidden.text.hasPrefix("step 1 no_change via=ax the app said yes and no menu appeared. It may open only in front: --foreground"), "\(hidden.text)")
    #expect(t.did == ["open \(row)"] && o.desktop.back.isEmpty)
    let front = o.ask("act", "context", ref, "Copy", "--foreground")
    #expect(front.text.contains("via=foreground") && front.text.contains("disrupted: the app was in front for this step, as asked, and the one before it was put back"), "\(front.text)")
    #expect(t.did.suffix(2) == ["open \(row)", "press \(copy)"] && o.desktop.front == 1)
    // The log says what was chosen, and not what the row says.
    #expect(!"\(o.log.filter { $0.step == "context" })".contains("Ink"))
}

@Test func sensitiveStepsAreNeverDelivered() {
    let o = Office(), t = o.i.t
    let odd = ["Re\u{200B}send", "btn", "Delete line", "\u{F1D8}", "", "Sign in…", "Gửi", "ＳＥＮＤ"].map { t.add("AXButton", $0, id: $0 == "btn" ? "btnSubmitNow" : "") }
    let hidden = t.add("AXButton", "Go")
    t.nodes[hidden]!.facts.description = "Send message"
    t.nodes[o.i.window]!.children += odd + [hidden]
    t.nodes[o.i.send]!.facts.enabled = true
    o.policy = "allow org.example.ledger\nverb gửi"
    _ = o.ask("see", "--app", "ledger", "--all")
    let refs = o.session.reader
    for handle in [o.i.send, hidden] + odd {
        let ref = (1...40).map { "e\($0)" }.first { if case .found(handle, _, _) = refs.resolve($0) { true } else { false } }!
        let reply = o.ask("act", "press", ref)
        #expect(!reply.ok && reply.text.hasPrefix("step 1 refused class="), "\(reply.text)")
        #expect(reply.text.hasSuffix(" in \"Invoice 0042\" (\"Ledger\"), and sensitive actions are off. A person has to do this step."))
    }
    let secret = o.ask("act", "set", o.ref("Passcode"), "hunter22")
    #expect(secret.text.contains("class=secure\nwould set field \"Passcode\" to a text of 8 characters in"))
    #expect(o.ask("act", "set", o.ref("Amount"), "1\n").text.contains("class=line-break"))
    #expect(t.did.isEmpty && t.secureReads == 0)
    #expect(o.log.count == odd.count + 4 && o.log.allSatisfy { $0.decision.hasPrefix("refused class=") })
    #expect(!"\(o.log)".contains("hunter22"))
}

@Test func scopeIsCheckedBeforeAnythingIsAsked() {
    let o = Office(), amount = o.ref("Amount")
    for policy in ["", "allow org.example.other", "allow org.example.ledger\ndeny org.example.led", "alow org.example.ledger", "allow"] {
        o.policy = policy
        let calls = o.i.t.calls
        #expect(o.ask("act", "set", amount, "1").text.hasPrefix("out_of_scope "), "\(policy)")
        #expect(o.i.t.calls == calls && o.i.t.did.isEmpty)
    }
    // Without a scope reading is free, with one it holds for reading too.
    o.policy = ""
    #expect(o.ask("see", amount).ok)
    o.policy = "allow org.example.other"
    for args in [["see", amount], ["see", "--app", "ledger"], ["find", "x", "--app", "7"]] { #expect(o.session.answer(args, client: "a").text.hasPrefix("out_of_scope ")) }
    #expect(o.ask("apps").text == "(no apps: none that may be read has a window)")
}

@Test func passwordManagersAreNeverTouched() {
    let o = Office(), amount = o.ref("Amount")
    let vault = App(pid: 9, name: "Vault", bundle: "com.1password.1password")
    o.policy += "\nallow com.1password.1password"
    // A panel of another process inside an allowed window.
    o.desktop.owners[o.i.amount] = vault
    #expect(o.ask("act", "set", amount, "1").text.hasPrefix("out_of_scope "))
    o.desktop.running = [vault]
    o.desktop.open = [9: [o.i.window]]
    #expect(o.ask("see", "--app", "vault").text.hasPrefix("out_of_scope "))
    #expect(o.i.t.did.isEmpty)
}

@Test func anUnclearDeliveryIsNotRepeated() {
    let o = Office(), amount = o.ref("Amount")
    o.i.t.answer = .unknown
    #expect(o.ask("act", "set", amount, "5").text.hasPrefix("step 1 unverified via=ax the app did not answer in time, the step may have happened\n~ "))
    #expect(o.i.t.did.count == 1)
    o.i.t.answer = .done
    o.i.t.onWrite = { [t = o.i.t] h, _ in t.nodes[h]!.value = .text("0") }
    #expect(o.ask("act", "set", amount, "6").text.hasPrefix("step 1 failed via=ax it holds another value now"))
    o.i.t.onWrite = { _, _ in }
    #expect(o.ask("act", "set", amount, "6").text.hasPrefix("step 1 no_change"))
    #expect(o.i.t.did.count == 3)
    o.i.t.answer = .refused("it has no press action")
    #expect(o.ask("act", "press", o.ref("Details")).text == "step 1 refused it has no press action")
    #expect(o.i.t.did.count == 4)
}

@Test func anActionNeverMovesToALookalike() {
    let o = Office(), ref = o.ref("Details")
    o.i.t.nodes[o.details] = nil
    o.i.t.nodes[o.i.window]!.children.append(o.i.t.add("AXButton", "Details"))
    let reply = o.ask("act", "press", ref)
    #expect(!reply.ok && reply.text.hasPrefix("step 1 stale \(ref) is gone or changed, these look like it now:\n"))
    // An element that turns into another one between the check and the delivery is caught too.
    let paid = o.ref("Paid"), box = o.i.t.nodes.first { $0.value.facts.title == "Paid" }!.key
    var looks = 0
    o.i.t.onCall = { [t = o.i.t] in looks += 1; if looks == 8 { t.nodes[box]!.facts.title = "Archive all" } }
    #expect(o.ask("act", "press", paid).text.hasPrefix("step 1 stale "))
    #expect(o.i.t.did.isEmpty)
}

@Test func noLogNoAction() {
    let o = Office(), amount = o.ref("Amount")
    o.logBroken = true
    #expect(o.ask("act", "set", amount, "1").text.hasPrefix("refused no action without a log"))
    #expect(o.i.t.did.isEmpty)
    o.logBroken = false
    _ = o.ask("act", "set", amount, "topsecret")
    #expect(o.log.map(\.decision) == ["run", "ok"])
    #expect(o.log[0].label == "Amount" && o.log[0].role == "field" && o.log[0].window == "Invoice 0042")
    #expect(!"\(o.log)".contains("topsecret"))
}

@Test func badSteps() {
    let o = Office(), amount = o.ref("Amount")
    for args in [["act"], ["act", "press"], ["act", "set", amount], ["act", "press", amount, "x"], ["act", "type", amount], ["act", "press", amount, "--via", "ax"], ["act", "type", amount, "x", "--via", "foreground"], ["act", "key", amount, "hyper+a"], ["act", "key", amount, "cmd+"], ["act", "press", amount, "--foreground", "x"]] {
        #expect(o.session.answer(args, client: "a").text.hasPrefix("bad_request "), "\(args)")
    }
    #expect(o.ask("act", "press", "e999").text.hasPrefix("not_found "))
    o.i.t.nodes[o.i.amount]!.facts.enabled = false
    #expect(o.ask("act", "set", amount, "1").text == "step 1 refused it is disabled")
    o.desktop.locked = true
    #expect(o.ask("act", "set", amount, "1").text.hasPrefix("screen_locked "))
    #expect(o.i.t.did.isEmpty)
}

@Test func theLogFileOnlyGrows() throws {
    let directory = NSTemporaryDirectory() + "qh-\(UUID())"
    try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(atPath: directory) }
    #expect(try Policy.load(directory).operates(App(pid: 1, name: "A", bundle: "a")) == false)
    try "# mine\nallow Org.Example.A\n".write(toFile: directory + "/policy.txt", atomically: true, encoding: .utf8)
    #expect(try Policy.load(directory).operates(App(pid: 1, name: "A", bundle: "org.example.a")))
    let record = Record(time: 1, client: "c\n{", step: "press", ref: "e1", app: "a", window: "w", role: "button", label: "L", decision: "run")
    for _ in 0..<2 { try append(record, directory) }
    let lines = try String(contentsOfFile: directory + "/actions.jsonl", encoding: .utf8).split(separator: "\n")
    #expect(lines.count == 2)
    #expect(try JSONDecoder().decode(Record.self, from: Data(lines[1].utf8)) == record)
    #expect(try FileManager.default.attributesOfItem(atPath: directory + "/actions.jsonl")[.posixPermissions] as? Int == 0o600)
}
