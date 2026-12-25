import Testing
@testable import Engine

final class FakeDesktop: Desktop {
    var trusted = true, running: [App] = [], open: [Int32: [Int]] = [:]
    func apps() -> [App] { running }
    func windows(of app: App) -> [Int]? { open[app.pid] }
}

struct Desk {
    let i = Invoice(), desktop = FakeDesktop(), session: Session<FakeTree, FakeDesktop>
    init() {
        desktop.running = [App(pid: 7, name: "Ledger", bundle: "org.example.ledger")]
        desktop.open = [7: [i.window]]
        session = Session(tree: i.t, desktop: desktop)
    }
    func ask(_ args: String..., client: String = "a") -> Reply { session.answer(args, client: client) }
}

@Test func seeThenDiffPerClient() {
    let d = Desk()
    #expect(d.ask("see", "--app", "ledger").text.hasPrefix("e1 window \"Invoice 0042\"\n"))
    #expect(d.ask("see", "--app", "org.example.ledger").text.hasPrefix("(no change"))
    #expect(d.ask("see", "--app", "7", client: "b").text.hasPrefix("e1 window"))
    #expect(d.ask("see", "--app", "ledger", "--all").text.hasPrefix("e1 window"))
}

@Test func seeOneRef() {
    let d = Desk()
    _ = d.ask("see", "--app", "ledger")
    d.i.t.nodes[d.i.amount]!.value = .text(String(repeating: "9", count: 200))
    #expect(d.ask("see", "e2").text.hasSuffix("...(200 characters)"))
    #expect(d.ask("see", "e2", "--full").text.count > 200)
    #expect(stable(d.ask("see", "e6").text).hasPrefix("e6 list \"Lines\" 2 of 240 rows shown\n e7 row"))
    #expect(d.ask("see", "e4", "--full").text == "e4 field \"Passcode\" secure")
    #expect(d.i.t.secureReads == 0)
    d.i.t.nodes[d.i.send] = nil
    #expect(d.ask("see", "e5") == Reply(ok: false, text: "stale e5 is gone or changed, nothing looks like it now"))
    #expect(d.ask("see", "e77").text.hasPrefix("not_found "))
}

@Test func findAnswersLines() {
    let reply = Desk().ask("find", "send", "--app", "ledger")
    #expect(stable(reply.text) == "e5 button \"Send\" disabled\n(1 shown of 8 elements, 238 rows not shown)")
    #expect(Desk().ask("find", "send", "--app", "ledger", "--role", "text").text.hasPrefix("(0 shown"))
}

@Test func severalWindows() {
    let d = Desk(), other = d.i.t.add("AXWindow", "Invoice 0043", [])
    d.desktop.open[7] = [d.i.window, other]
    #expect(d.ask("see", "--app", "ledger").text.hasPrefix("2 windows, this is e1, others: e2 \"Invoice 0043\"\ne1 window"))
    #expect(d.ask("see", "--app", "ledger", "--window", "0043").text.hasPrefix("e2 window \"Invoice 0043\""))
    #expect(d.ask("see", "--app", "ledger", "--window", "e2").text.hasPrefix("(no change"))
    #expect(d.ask("see", "--app", "ledger", "--window", "nope").text == "not_found no such window, the app has: e1 \"Invoice 0042\", e2 \"Invoice 0043\"")
}

@Test func errorsAreOneCodedLine() {
    let d = Desk()
    #expect(d.ask("see", "--app", "nope").text.hasPrefix("not_found "))
    #expect(d.ask("act").text.hasPrefix("bad_request "))
    #expect(d.ask("see", "--app").text.hasPrefix("bad_request "))
    #expect(d.ask("see", "--app", "ledger", "--colour", "red").text.hasPrefix("bad_request "))
    #expect(d.ask("find", "--app", "ledger").text.hasPrefix("bad_request "))
    d.i.t.silent = true
    #expect(d.ask("see", "--app", "ledger").text.hasPrefix("app_not_responding "))
    d.desktop.open[7] = nil
    #expect(d.ask("see", "--app", "ledger").text.hasPrefix("app_not_responding "))
    d.desktop.trusted = false
    #expect(d.ask("see", "--app", "ledger").text.hasPrefix("no_permission "))
    #expect(d.ask("see", "e2").text.hasPrefix("no_permission "))
}

@Test func closedWindowsAreForgotten() {
    let d = Desk()
    _ = d.ask("see", "--app", "ledger")
    for n in 0..<40 {
        let w = d.i.t.add("AXWindow", "Extra \(n)", [])
        d.desktop.open[7] = [w]
        _ = d.ask("see", "--app", "ledger")
        d.i.t.nodes[w] = nil
    }
    #expect(d.ask("see", "e10").text.hasPrefix("not_found "))
    #expect(d.ask("see", "e2").ok)
}
