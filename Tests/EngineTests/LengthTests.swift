import Foundation
import Testing
@testable import Engine

/// The fixtures F1 and F5 in memory, with the lines a live read of them gave.
private final class Desk0042 {
    let t = FakeTree(), desktop = FakeDesktop(), form: Int, session: Session<FakeTree, FakeDesktop>
    var fields: [String: Int] = [:]
    static let pid: Int32 = 51234

    init() {
        let t = t
        var inside = [text(t, "Changes: 0")]
        for name in ["Customer", "Reference", "Amount", "Note", "Passcode"] {
            let field = t.add("AXTextField", name, value: .text(""), subrole: name == "Passcode" ? "AXSecureTextField" : "")
            fields[name] = field
            inside += [text(t, name), field]
        }
        for name in ["Paid", "Urgent"] {
            let box = t.add("AXCheckBox", name, value: .number(0))
            t.onPress[box] = { t.nodes[box]!.value = .number(1) }
            inside.append(box)
        }
        inside.append(t.add("AXPopUpButton", "Currency", value: .text("EUR")))
        inside.append(t.add("AXScrollArea", [t.add("AXTable", "Lines", (1...12).map { row(t, "Article \($0)", "\($0).50") })]))
        let buttons = ["Details", "Delete line", "Archive", "Send"].map { t.add("AXButton", $0) }
        t.nodes[buttons[3]]!.facts.enabled = false
        let window = t.add("AXWindow", "Invoice 0042", inside + buttons + [text(t, "Saved")])
        form = window
        let discount = t.add("AXTextField", "Discount", value: .text("")), done = t.add("AXButton", "Done")
        let sheet = t.add("AXSheet", "Details", [text(t, "Discount"), discount, done])
        t.onPress[buttons[0]] = { t.nodes[window]!.children.append(sheet) }
        t.onPress[done] = { t.nodes[window]!.children.removeAll { $0 == sheet } }
        let ledgers = ["north", "south", "west"].map { t.add("AXWindow", "Ledger " + $0, [text(t, "Memo"), t.add("AXTextField", "Memo", value: .text("")), t.add("AXButton", "Stamp")]) }
        desktop.running = [App(pid: Self.pid, name: "QHForm", bundle: "org.example.form"), App(pid: Self.pid + 1, name: "QHTriple", bundle: "org.example.triple")]
        desktop.open = [Self.pid: [form], Self.pid + 1: ledgers]
        for ledger in ledgers { desktop.owners[ledger] = desktop.running[1] }
        session = Session(tree: t, desktop: desktop, policy: { try Policy("allow org.example.form\nallow org.example.triple") })
    }

    /// Requests and replies of what is asked, the way bench/compare.py counts them.
    var bytes = 0, said: [String] = []
    func ask(_ words: [String]) -> String {
        let reply = session.answer(words, client: "bench")
        bytes += words.joined(separator: " ").utf8.count + reply.text.utf8.count
        said.append(reply.text)
        return reply.text
    }
    func ref(_ text: String, _ role: String, _ label: String) -> String {
        for line in text.split(separator: "\n") where line.hasSuffix("\"\(label)\"") || line.contains("\"\(label)\" ") {
            let words = line.split(separator: " ").filter { $0 != "+" }
            if words.count > 1, words[1] == role { return String(words[0]) }
        }
        Issue.record("no \(role) \(label) in:\n\(text)")
        return "e0"
    }
}

/// The three tasks of X3 that axmd completed too, as bench/idioms.py does them.
private func tasks(_ how: String) -> [(name: String, bytes: Int, said: [String])] {
    func run(_ name: String, _ body: (Desk0042) -> Void) -> (String, Int, [String]) { let d = Desk0042(); body(d); return (name, d.bytes, d.said) }
    let pid = "\(Desk0042.pid)"
    return [
        run("fill") { d in
            let text = d.ask(["see", "--app", pid, how])
            var words = ["act"]
            for (label, value) in [("Customer", "Ada Example"), ("Reference", "R-17"), ("Note", "two boxes")] { words += ["set", d.ref(text, "field", label), value, "then"] }
            _ = d.ask(words + ["set", d.ref(text, "checkbox", "Paid"), "on"])
            #expect(d.t.nodes[d.fields["Note"]!]!.value == .text("two boxes"))
        },
        run("sheet") { d in
            let text = d.ask(["act", "press", d.ref(d.ask(["see", "--app", pid, how]), "button", "Details")])
            _ = d.ask(["act", "set", d.ref(text, "field", "Discount"), "9", "then", "press", d.ref(text, "button", "Done")])
            #expect(d.t.did.count == 3)
        },
        run("second window") { d in
            let text = d.ask(["see", "--app", "\(Desk0042.pid + 1)", "--window", "south", how])
            _ = d.ask(["act", "set", d.ref(text, "field", "Memo"), "south only", "then", "press", d.ref(text, "button", "Stamp")])
            #expect(d.t.did.count == 2)
        },
    ]
}

/// What axmd 0.1.0 needed for the same tasks on the live fixtures, requests and replies, in the run of X3 on 2026-12-26.
private let axmd = ["fill": 533, "sheet": 887, "second window": 226]

@Test func repliesAreNoLongerThanAxmds() {
    var whole: [String: Int] = [:]
    for how in ["--all", "--controls"] {
        let some = tasks(how)
        whole[how] = some.map(\.bytes).reduce(0, +)
        print("LENGTH \(how): " + some.map { "\($0.name) \($0.bytes)" }.joined(separator: ", ") + ", together \(whole[how]!) of axmd's \(axmd.values.reduce(0, +))")
        if ProcessInfo.processInfo.environment["QH_SHOW"] != nil { some.forEach { print("## \($0.name)\n" + $0.said.joined(separator: "\n--\n")) } }
    }
    // axmd reads controls alone here, so that is the read to compare with.
    #expect(whole["--controls"]! <= axmd.values.reduce(0, +))
    // Its read with texts was 681 bytes of the same window, a diff after one change 49, and a search 22.
    let d = Desk0042()
    let read = d.ask(["see", "--app", "\(Desk0042.pid)", "--all"]).utf8.count
    d.t.nodes[d.t.nodes[d.form]!.children[0]]!.value = .text("Changes: 1")
    let change = d.ask(["see", "--app", "\(Desk0042.pid)"]).utf8.count, find = d.ask(["find", "Archiv", "--app", "\(Desk0042.pid)"]).utf8.count
    print("LENGTH read \(read) of 681, change \(change) of 49, find \(find) of 22")
    #expect(read <= 681 && change <= 49 && find <= 22)
}
