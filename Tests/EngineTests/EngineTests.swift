import CoreGraphics
import Testing
@testable import Engine

/// A window in memory. Handles are numbers, and it counts the calls and the secure values asked for.
final class FakeTree: Tree {
    final class Node {
        var facts: Facts, value: Value?, children: [Int], total: Int?
        init(_ facts: Facts, _ value: Value?, _ children: [Int]) { self.facts = facts; self.value = value; self.children = children }
    }
    var nodes: [Int: Node] = [:], next = 0, calls = 0, secureReads = 0, silent = false, timeouts = 0, slowValues = false
    var onCall = {}, labels: [Int: String] = [:]
    func label(for h: Int) -> String { labels[h] ?? "" }
    var hints: [Int: String] = [:]
    func hint(_ h: Int) -> String? { hints[h] }
    var shortcuts: [Int: String] = [:]
    func shortcut(_ h: Int) -> String? { shortcuts[h] }
    func around(_ h: Int) -> [String]? {
        var roles: [String] = [], at = h
        while let parent = nodes.first(where: { $0.value.children.contains(at) }) { roles.append(parent.value.facts.role); at = parent.key }
        return roles.isEmpty ? nil : roles
    }

    func add(_ role: String, _ title: String = "", value: Value? = nil, id: String = "", subrole: String = "", frame: CGRect? = nil, _ children: [Int] = []) -> Int {
        var facts = Facts(role: role)
        facts.title = title; facts.identifier = id; facts.subrole = subrole; facts.frame = frame
        next += 1
        nodes[next] = Node(facts, value, children)
        return next
    }
    func add(_ role: String, _ children: [Int]) -> Int { add(role, "", children) }
    func look(_ h: Int) -> Look {
        calls += 1
        onCall()
        if silent { return .noAnswer }
        return nodes[h].map { .alive($0.facts) } ?? .dead
    }
    /// Off, it answers the facts only, and the reader has to ask for the rest one by one.
    var batches = true, rowsAhead = 0
    func look(_ h: Int, _ ahead: Ahead) -> (Look, Early<Int>) {
        let look = look(h)
        var early = Early<Int>()
        guard batches, case .alive(let facts) = look else { return (look, early) }
        if ahead.contains(.value) {
            if facts.subrole == "AXSecureTextField" { secureReads += 1 }
            early.value = .some(nodes[h]!.value)
        }
        if ahead.contains(.children) {
            if facts.role == "AXTable" { rowsAhead += 1 }
            early.children = (nodes[h]!.children, nodes[h]!.total ?? nodes[h]!.children.count)
        }
        return (look, early)
    }
    /// What the app says it changed, when somebody listens.
    var watched = false, log: [(element: Int, shape: Bool)] = []
    func changes(_ window: Int, since: Int?) -> Changes<Int>? {
        guard watched else { return nil }
        let new = log[(since ?? log.count)...]
        return Changes(elements: new.map(\.element), everything: new.contains { $0.shape }, next: log.count)
    }
    func distrust(_ window: Int) { watched = false }
    func value(_ h: Int) -> Value? {
        calls += 1
        if nodes[h]?.facts.subrole == "AXSecureTextField" { secureReads += 1 }
        if slowValues { timeouts += 1; return nil }
        return nodes[h]?.value
    }
    func children(_ h: Int, role: String) -> (shown: [Int], total: Int) {
        calls += 1
        let n = nodes[h]
        return (n?.children ?? [], n?.total ?? n?.children.count ?? 0)
    }

    /// Every delivery, and what the app does about it.
    var did: [String] = [], onPress: [Int: () -> Void] = [:], answer = Delivery.done, onWrite: ((Int, Value) -> Void)?
    func press(_ h: Int) -> Delivery { did.append("press \(h)"); onPress[h]?(); return answer }
    func write(_ h: Int, _ v: Value) -> Delivery {
        did.append("write \(h)")
        if let onWrite { onWrite(h, v) } else { nodes[h]!.value = v }
        return answer
    }
    func select(_ h: Int) -> Delivery { did.append("select \(h)"); nodes[h]!.facts.selected = true; return answer }
    func settled(_ handle: Int, late: Bool, limit: Int, _ body: () -> Delivery) -> Delivery { body() }

    /// The focus, a cursor that is always at the end, and keys that land in the element with the focus.
    var canPost = true, canInsert = true, takesFocus = true, onFocus = {}, typed: [Key] = [], keepsKeys = true, onKeys = {}
    func insert(_ h: Int, _ text: String) -> Delivery {
        guard canInsert else { return .refused("no text can be inserted") }
        did.append("insert \(h)")
        append(h, text)
        return answer
    }
    func focus(_ h: Int) -> Delivery {
        did.append("focus \(h)")
        onFocus()
        if takesFocus { nodes.forEach { $0.value.facts.focused = $0.key == h } }
        return .done
    }
    /// The context menus, whether the app shows them, and which one is open.
    var menus: [Int: Int] = [:], showsMenus = { true }, openMenus = Set<Int>()
    func openMenu(_ h: Int, limit: Int) -> Opening<Int> {
        guard let menu = menus[h] else { return Opening(.refused("it has no context menu")) }
        did.append("open \(h)")
        guard showsMenus() else { return Opening(answer) }
        openMenus.insert(menu)
        return Opening(answer, menu: menu, seen: true)
    }
    func closeMenu(_ menu: Int) -> Bool { did.append("close \(menu)"); openMenus.remove(menu); return true }
    func scroll(_ h: Int, _ direction: String, _ pages: Int) -> Delivery { did.append("scroll \(h) \(direction) \(pages)"); onScroll(); return answer }
    var onScroll = {}
    func cursorToEnd(_ h: Int) -> Bool { true }
    func post(_ keys: [Key], _ window: Int) -> Delivery {
        did.append("keys")
        typed += keys
        onKeys()
        if keepsKeys, let h = nodes.first(where: { $0.value.facts.focused })?.key { append(h, keys.map(\.text).joined()) }
        return answer
    }
    private func append(_ h: Int, _ text: String) {
        if case .text(let old)? = nodes[h]!.value { nodes[h]!.value = .text(old + text) }
    }
}

func text(_ t: FakeTree, _ s: String) -> Int { t.add("AXStaticText", value: .text(s)) }
func row(_ t: FakeTree, _ cells: String...) -> Int { t.add("AXRow", cells.map { t.add("AXCell", [text(t, $0)]) }) }

struct Invoice {
    let t = FakeTree(), window: Int, amount: Int, send: Int, list: Int
    init() {
        amount = t.add("AXTextField", "Amount", value: .text(""))
        send = t.add("AXButton", "Send")
        t.nodes[send]!.facts.enabled = false
        list = t.add("AXTable", "Lines", [row(t, "Paper A4", "12"), row(t, "Ink", "2")])
        t.nodes[list]!.total = 240
        window = t.add("AXWindow", "Invoice 0042", [
            t.add("AXButton", subrole: "AXCloseButton"), t.add("AXGroup", [amount, t.add("AXCheckBox", "Paid", value: .number(0))]),
            t.add("AXTextField", "Passcode", value: .text("hidden"), subrole: "AXSecureTextField"), send, t.add("AXScrollArea", [list]),
        ])
    }
}

/// Without the time at the end.
func stable(_ s: String) -> String { s.replacing(#/, \d+ ms\)/#, with: ")") }

@Test func fullBlock() {
    let i = Invoice()
    #expect(stable(block(Reader(i.t).read(window: i.window))) == """
    e1 window "Invoice 0042"
    e2 field "Amount" =""
    e3 checkbox "Paid" =off
    e4 field "Passcode" secure
    e5 button "Send" disabled
    e6 list "Lines" 2 of 240 rows
     e7 "Paper A4" "12"
     e8 "Ink" "2"
    """)
    #expect(i.t.secureReads == 0)
}

/// What is left out of a block is said, or it is there in another line.
@Test func aBlockSaysNothingTwice() {
    let t = FakeTree(), label = text(t, "Customer"), field = t.add("AXTextField", "Customer", value: .text(""))
    let held = t.add("AXRow", [t.add("AXCell", [text(t, "Ink"), t.add("AXButton", "Remove")])])
    let list = t.add("AXList", "Lines", [row(t, "Paper"), held, text(t, "loose")])
    let w = t.add("AXWindow", "W", [text(t, "Status"), label, field, list, text(t, "after")])
    let r = Reader(t), old = r.read(window: w)
    #expect(block(old) == """
    e1 window "W"
    e2 "Status"
    e4 field "Customer" =""
    e5 list "Lines" 3 rows
     e6 "Paper"
     e7 "Ink"
      e8 button "Remove"
     e9 text "loose"
    e10 "after"
    """)
    #expect(block(old, controls: true) == """
    e1 window "W"
    e4 field "Customer" =""
    e5 list "Lines" 3 rows
     e7 "Ink"
      e8 button "Remove"
    (4 texts and rows left out)
    """)
    // The label is an element like any other: it is found, and it is news once it says something of its own, and not gone when it stops.
    #expect(find("Customer", in: old).map(\.ref) == ["e4", "e3"])
    t.nodes[label]!.value = .text("Client")
    let now = r.read(window: w)
    #expect(diff(from: old.lines, to: now) == "+ e3 \"Client\"")
    #expect(diff(from: now.lines, to: old) == "(no change)")
}

@Test func diffShowsOnlyChanges() {
    let i = Invoice(), r = Reader(i.t)
    let old = r.read(window: i.window)
    #expect(stable(diff(from: old.lines, to: r.read(window: i.window))) == "(no change)")
    i.t.nodes[i.amount]!.value = .text("12.50")
    i.t.nodes[i.send]!.facts.enabled = true
    i.t.nodes[i.list]!.children[0] = row(i.t, "Stapler", "1")
    #expect(stable(diff(from: old.lines, to: r.read(window: i.window))) == """
    ~ e2 field "Amount" ="12.50"
    ~ e5 button "Send"
    + e9 row "Stapler" "1"
    - e7
    """)
}

/// One call per element where possible, and never a different reply because of it.
@Test func aBatchedReadSaysTheSame() {
    var replies: [[String]] = [], calls: [[Int]] = []
    for batches in [false, true] {
        let i = Invoice(), t = i.t, r = Reader(t)
        t.batches = batches
        let box = t.nodes[i.window]!.children[1], paid = t.nodes[box]!.children[1]
        let steps: [() -> Void] = [
            {}, {},
            { t.nodes[i.amount]!.value = .text("12.50"); t.nodes[paid]!.value = .number(1) },
            { t.nodes[i.list]!.children[0] = row(t, "Stapler", "1") },
            { t.nodes[box]!.children.append(text(t, "Saved")) },
            // The visible text turned into a password, which an element that takes text may do at any time.
            { t.nodes[i.amount]!.facts.subrole = "AXSecureTextField" },
            { t.nodes[box]!.children.removeLast(); t.nodes[paid]!.value = nil },
            {},
        ]
        var some: [String] = [], cost: [Int] = []
        for step in steps {
            step()
            t.calls = 0
            some.append(stable(block(r.read(window: i.window))))
            cost.append(t.calls)
        }
        #expect(t.secureReads == 0)
        #expect(t.rowsAhead == 0)
        replies.append(some)
        calls.append(cost)
    }
    #expect(replies[0] == replies[1])
    // 19 elements. Left over: the table's rows and the value of Amount.
    #expect(calls[0][1] == 35)
    #expect(calls[1][1] == 21)
    #expect(calls[1][0] < calls[0][0])
}

@Test func aReadOfChangesAsksOnlyWhatMayHaveChanged() {
    let i = Invoice(), t = i.t, r = Reader(t)
    t.watched = true
    r.guarded = false
    let rows = t.nodes[i.list]!.children, cell = t.nodes[t.nodes[rows[0]]!.children[1]]!.children[0]
    _ = r.read(window: i.window)
    _ = r.read(window: i.window)
    func check(_ most: Int, _ change: () -> Void) {
        change()
        t.calls = 0
        let quick = stable(block(r.readChanges(window: i.window))), calls = t.calls
        #expect(quick == stable(block(r.read(window: i.window))))
        #expect(calls <= most, "\(calls) calls")
    }
    // The window twice, its 7 elements outside the rows, the visible rows and the value of Amount.
    check(12) {}
    check(12) { t.nodes[i.send]!.facts.enabled = true }                                     // never reported by an app
    check(13) { t.nodes[cell]!.value = .text("14"); t.log.append((cell, false)) }
    check(21) { t.nodes[rows[1]]!.facts.selected = true; t.log.append((i.list, false)) }    // the list and everything in it
    check(30) { t.nodes[i.list]!.children.append(row(t, "Stapler", "1")); t.log.append((i.window, true)) }
    // A scroll area that moved its content says nothing.
    check(30) { t.nodes[i.window]!.facts.frame = CGRect(x: 9, y: 9, width: 500, height: 500) }
}

@Test func anAppThatLeavesOutAChangeIsReadInFull() {
    let i = Invoice(), t = i.t, r = Reader(t)
    t.watched = true
    let cell = t.nodes[t.nodes[t.nodes[i.list]!.children[0]]!.children[1]]!.children[0]
    _ = r.readChanges(window: i.window)
    #expect(t.watched)
    t.nodes[cell]!.value = .text("14")
    #expect(block(r.readChanges(window: i.window)).contains("\"14\""))
    #expect(!t.watched)
}

@Test func offScreenIsNotEntered() {
    let t = FakeTree()
    let deep = t.add("AXGroup", frame: CGRect(x: 0, y: 900, width: 100, height: 100), [text(t, "below")])
    let area = t.add("AXScrollArea", frame: CGRect(x: 0, y: 0, width: 100, height: 100), [text(t, "seen"), deep])
    let w = t.add("AXWindow", "W", frame: CGRect(x: 0, y: 0, width: 500, height: 1000), [area])
    let reading = Reader(t).read(window: w)
    #expect(reading.lines.map(\.label) == ["W", "seen"])
    #expect(reading.offScreen == 1)
}

@Test func budgetsStopTheWalkAndSaySo() {
    let t = FakeTree()
    let w = t.add("AXWindow", "W", (0..<50).map { text(t, "\($0)") })
    let r = Reader(t)
    #expect(r.read(window: w, budget: Budget(nodes: 10)).stopped == "node budget")
    #expect(block(r.read(window: w, budget: Budget(seconds: 0))).contains("stopped early: time budget"))
    t.silent = true
    #expect(r.read(window: w).stopped == "the app did not answer")
}

@Test func aTreeThatHoldsItselfEnds() {
    let t = FakeTree(), app = t.add("AXApplication", [])
    t.nodes[app]!.children = [app, t.add("AXMenuBar", [t.add("AXMenuItem", "Quit")])]
    #expect(Reader(t).read(window: app).lines.count == 1)
}

@Test func aMissedValueIsReported() {
    let i = Invoice()
    i.t.slowValues = true
    let reading = Reader(i.t).read(window: i.window)
    #expect(reading.lines.count == 6)
    #expect(block(reading).contains("stopped early: the app did not answer"))
}

@Test func refSurvivesAValueChange() {
    let i = Invoice(), r = Reader(i.t)
    _ = r.read(window: i.window)
    i.t.nodes[i.amount]!.value = .text("7")
    guard case .found(i.amount, let line, _) = r.resolve("e2") else { Issue.record("not found"); return }
    #expect(line.text() == "e2 field \"Amount\" =\"7\"")
}

@Test func aRebuiltElementIsNeverRebound() {
    let i = Invoice(), r = Reader(i.t)
    _ = r.read(window: i.window)
    i.t.nodes[i.send] = nil
    i.t.nodes[i.window]!.children[3] = i.t.add("AXButton", "Send")
    // Even a single exact match is only offered, before and after another read.
    for _ in 0..<2 {
        guard case .stale(let lines) = r.resolve("e5") else { Issue.record("acted on a guess"); return }
        #expect(lines.map { $0.text() } == ["e9 button \"Send\""])
    }
}

@Test func ambiguousOrGoneIsStale() {
    let i = Invoice(), r = Reader(i.t)
    _ = r.read(window: i.window)
    i.t.nodes[i.send] = nil
    i.t.nodes[i.window]!.children[3] = i.t.add("AXButton", "Send")
    i.t.nodes[i.window]!.children.append(i.t.add("AXButton", "Send"))
    guard case .stale(let two) = r.resolve("e5") else { Issue.record("acted on a guess"); return }
    #expect(two.map(\.label) == ["Send", "Send"])
    #expect(!two.map(\.ref).contains("e5"))
    // Same handle, now another button: the handle answers and must still be refused.
    i.t.nodes[i.amount]!.facts.title = "Discount"
    guard case .stale = r.resolve("e2") else { Issue.record("wrong element"); return }
    guard case .unknown = r.resolve("e99") else { Issue.record("invented"); return }
}

@Test func aScrolledAwayTwinKeepsItsRef() {
    let t = FakeTree(), first = row(t, "Same")
    let list = t.add("AXTable", "L", [first]), w = t.add("AXWindow", "W", [list])
    let r = Reader(t)
    _ = r.read(window: w)
    t.nodes[list]!.children = [row(t, "Same")]
    #expect(r.read(window: w).lines.last!.ref == "e4")
    guard case .found(first, _, _) = r.resolve("e3") else { Issue.record("ref moved to another element"); return }
}

@Test func forgottenRefsAreNotReused() {
    let i = Invoice(), r = Reader(i.t)
    _ = r.read(window: i.window)
    r.forget(window: i.window)
    guard case .unknown = r.resolve("e2") else { Issue.record("kept"); return }
    #expect(r.read(window: i.window).lines[0].ref == "e9")
}

@Test func controlsInsideARowAndLabelsFromInside() {
    let t = FakeTree()
    let cell = t.add("AXCell", [text(t, "Ink"), t.add("AXButton", "Remove")])
    let link = t.add("AXLink", [t.add("AXGroup", [text(t, "Read more")])])
    let w = t.add("AXWindow", "W", [t.add("AXTable", "L", [t.add("AXRow", [cell])]), link, t.add("AXMadeUp\" e9", [text(t, "inner")])])
    #expect(Reader(t).read(window: w).lines.map { $0.text() } == [
        "e1 window \"W\"", "e2 list \"L\" 1 rows", "e3 row \"Ink\"", "e4 button \"Remove\"", "e5 link \"Read more\"", "e6 \"inner\"",
    ])
}

@Test func aFieldIsNamedByItsLabelElement() {
    let t = FakeTree(), field = t.add("AXTextField", value: .text("x")), named = t.add("AXTextField", "Own")
    t.labels = [field: "Amount", named: "Other"]
    #expect(Reader(t).read(window: t.add("AXWindow", "W", [field, named])).lines.map(\.label) == ["W", "Amount", "Own"])
}

/// A web table names all its rows, and only those inside the window are lines.
@Test func rowsOutsideTheWindowAreNotCountedAsShown() {
    let t = FakeTree()
    let rows = (0..<5).map { i in
        let row = t.add("AXRow", "", [text(t, "Row \(i)")])
        t.nodes[row]!.facts.frame = CGRect(x: 0, y: 40 * i, width: 100, height: 20)
        return row
    }
    let table = t.add("AXTable", "Lines", rows), window = t.add("AXWindow", "W", [table])
    t.nodes[window]!.facts.frame = CGRect(x: 0, y: 0, width: 100, height: 100)
    let reading = Reader(t).read(window: window)
    #expect(reading.lines[1].text().hasSuffix("list \"Lines\" 3 of 5 rows") && reading.lines.count == 5 && reading.offScreen == 2)
}

@Test func findRanks() {
    let t = FakeTree()
    let w = t.add("AXWindow", "W", ["Resend", "Send later", "Send", "Please send"].map { t.add("AXButton", $0) } + [text(t, "Send")])
    let reading = Reader(t).read(window: w)
    #expect(find("send", in: reading).map { "\($0.kind.rawValue) \($0.label)" } == ["button Send", "text Send", "button Send later", "button Please send", "button Resend"])
    #expect(find("send", role: "text", in: reading).count == 1)
    let many = Reader(t).read(window: t.add("AXWindow", "W", (0..<20).map { text(t, "x\($0)") }))
    #expect(find("x", in: many).count == 20)
}

@Test func quotingHoldsForAnyText() {
    #expect(quote("a\"b\\c\nd\u{202E}\u{2028}\u{7}") == #""a\"b\\c\nd\u{202e}\u{2028}\u{7}""#)
    #expect(quote(String(repeating: "x", count: 121)) == "\"" + String(repeating: "x", count: 120) + "\"...(121 characters)")
    var random = SystemRandomNumberGenerator()
    let nasty = Array("\"\\\n\r\t\u{0}\u{85}\u{2028}\u{2029}\u{202E}ue{}=~+-()é👩‍👩‍👧 e1".unicodeScalars)
    for _ in 0..<5000 {
        var raw = String.UnicodeScalarView()
        for _ in 0..<Int.random(in: 0...30, using: &random) { raw.append(nasty.randomElement(using: &random)!) }
        let quoted = quote(String(raw))
        #expect(!quoted.unicodeScalars.contains { $0.properties.generalCategory == .control || "\u{2028}\u{2029}\u{202E}".unicodeScalars.contains($0) })
        // No quote inside is unescaped, so the text cannot end early.
        #expect(quoted.wholeMatch(of: #/"(?:[^"\\]|\\.)*"/#.matchingSemantics(.unicodeScalar)) != nil, "\(quoted)")
    }
}
