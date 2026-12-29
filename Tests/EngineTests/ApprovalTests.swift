import CryptoKit
import Foundation
import Testing
@testable import Engine

/// A finger for the tests. It exists in the test target only, and bench/tests/test_engine.py looks that no build of the tool has it.
final class FakePresence: Presence {
    let key = P256.Signing.PrivateKey()
    var agrees = true, asked: [String] = [], during: () -> Void = {}
    func sign(_ message: Data, reason: String, seconds: Double, mayAsk: Bool) throws -> Data {
        asked.append(reason)
        during()
        guard agrees else { throw PresenceError(description: "not approved") }
        return try key.signature(for: message).rawRepresentation
    }
    func verifies(_ signature: Data, for message: Data) -> Bool {
        (try? P256.Signing.ECDSASignature(rawRepresentation: signature)).map { key.publicKey.isValidSignature($0, for: message) } ?? false
    }
}

/// The invoice window with Send enabled, and a person who can approve.
private final class Counter {
    let o = Office(), finger = FakePresence()
    var now = 0.0
    lazy var session = Session(tree: o.i.t, desktop: o.desktop, policy: { [o] in try Policy(o.policy) }, log: { [o] in
        if o.logBroken { throw SocketError("disk full") }
        o.log.append($0)
    }, approvals: Approvals({ [finger] in finger }, now: { [unowned self] in now }))

    init() {
        o.policy += "\nsensitive touchid"
        o.i.t.nodes[o.i.send]!.facts.enabled = true
        _ = ask("see", "--app", "ledger")
    }
    func ask(_ args: String..., as client: String = "a") -> Reply { session.answer(args, client: client) }
    func ref(_ label: String) -> String { String(ask("find", label, "--app", "ledger").text.split(separator: " ")[0]) }
    /// The id in a reply that needs a permission.
    func id(_ reply: Reply) -> String { reply.text.contains("needs_permission id=") ? String(reply.text.components(separatedBy: "id=")[1].prefix(8)) : "none: \(reply.text)" }
}

@Test func anApprovedStepRunsOnce() {
    let c = Counter(), send = c.ref("Send"), first = c.ask("act", "press", send)
    #expect(!first.ok && first.text.contains("class=send\nwould press button \"Send\" in \"Invoice 0042\" (\"Ledger\")\n"), "\(first.text)")
    // Asking again without a person changes nothing, and the older question is gone.
    let second = c.ask("act", "press", send)
    #expect(c.ask("approve", c.id(first)).text.hasPrefix("not_found"))
    #expect(c.finger.asked.isEmpty && c.o.i.t.did.isEmpty)
    #expect(c.ask("approve", c.id(second), as: "person").ok)
    #expect(c.finger.asked == ["press button \"Send\" in \"Invoice 0042\" (\"Ledger\")"])
    #expect(c.o.i.t.did.isEmpty)       // the approval itself delivers nothing
    #expect(c.ask("act", "press", send).text.hasPrefix("step 1 "))
    #expect(c.o.i.t.did == ["press \(c.o.i.send)"])
    #expect(c.ask("act", "press", send).text.contains("needs_permission"))
    #expect(c.o.i.t.did.count == 1)
    #expect(c.o.log.map(\.decision) == ["needs_permission", "needs_permission", "asked", "not approved", "asked", "approved", "run", "no_change", "needs_permission"])
}

/// Each of these comes between the finger and the step, and each ends the approval.
@Test func anApprovalIsForThatStepOnly() {
    let changes: [(String, (Counter) -> Void)] = [
        ("time", { $0.now += 300 }),
        ("a field", { $0.o.i.t.nodes[$0.o.i.amount]!.value = .text("9999") }),
        ("the title", { $0.o.i.t.nodes[$0.o.i.window]!.facts.title = "Invoice 0043" }),
        ("a step", { _ = $0.ask("act", "press", $0.ref("Details"), as: "b") }),
        ("the scope", { $0.o.policy = "" }),
        ("the switch", { $0.o.policy = "allow org.example.ledger" }),
        ("the label", { $0.o.i.t.nodes[$0.o.i.send]!.facts.title = "Send all" }),
        ("the element", { $0.o.i.t.nodes[$0.o.i.send] = nil }),
        ("disabled", { $0.o.i.t.nodes[$0.o.i.send]!.facts.enabled = false }),
        ("the lock", { $0.o.desktop.locked = true }),
        ("the log", { $0.o.logBroken = true }),
    ]
    for (name, change) in changes {
        let c = Counter(), send = c.ref("Send")
        #expect(c.ask("approve", c.id(c.ask("act", "press", send))).ok)
        change(c)
        #expect(!c.ask("act", "press", send).ok, "\(name)")
        #expect(!c.o.i.t.did.contains("press \(c.o.i.send)"), "\(name)")
    }
    // The same change while the sheet is open counts as well.
    let c = Counter(), send = c.ref("Send"), id = c.id(c.ask("act", "press", send))
    c.finger.during = { c.o.i.t.nodes[c.o.i.amount]!.value = .text("9999") }
    #expect(c.ask("approve", id).ok)
    let void = c.ask("act", "press", send)
    #expect(void.text.contains("needs_permission") && void.text.contains("is void") && c.o.i.t.did.isEmpty)
}

@Test func anotherClientOrTextHasNoApproval() {
    let c = Counter(), send = c.ref("Send"), pass = c.ref("Passcode")
    #expect(c.ask("approve", c.id(c.ask("act", "press", send))).ok)
    #expect(c.ask("act", "press", send, as: "b").text.contains("needs_permission"))
    let secret = c.ask("act", "set", pass, "hunter22")
    #expect(secret.text.contains("a text of 8 characters"))
    #expect(c.ask("approve", c.id(secret)).ok)
    #expect(c.ask("act", "set", pass, "hunter23").text.contains("is void"))
    #expect(c.o.i.t.did.isEmpty && c.o.i.t.secureReads == 0)
    #expect(!"\(c.o.log)\(c.finger.asked)".contains("hunter"))
}

@Test func withoutAFingerNothingIsApproved() {
    let c = Counter(), send = c.ref("Send"), id = c.id(c.ask("act", "press", send))
    c.finger.agrees = false
    #expect(c.ask("approve", id).text.hasPrefix("refused not approved"))
    c.finger.agrees = true
    #expect(c.ask("approve", id).text.hasPrefix("not_found"))      // one question, one answer
    #expect(c.ask("approve", "00000000").text.hasPrefix("not_found") && c.ask("approve").text.hasPrefix("bad_request"))
    #expect(c.ask("act", "press", send).text.contains("needs_permission") && c.o.i.t.did.isEmpty)
    // What the sheet could not show whole is not asked about.
    #expect(c.ask("act", "set", c.ref("Passcode"), String(repeating: "x", count: Line.limit + 1)).text.contains("too long"))
    #expect(c.finger.asked.count == 1)
}

/// Aiming keys checks the target several times, and that must use up one approval and not two.
@Test func anApprovedKeyIsAimedAndPosted() {
    let c = Counter(), amount = c.ref("Amount")
    let reply = c.ask("act", "key", amount, "return")
    #expect(c.ask("approve", c.id(reply)).ok, "\(reply.text)")
    let done = c.ask("act", "key", amount, "return")
    #expect(done.text.contains("via=event"), "\(done.text)")
    #expect(c.ask("act", "key", amount, "return").text.contains("needs_permission"))
}

/// What ships without a line in the policy: nobody is asked, and the verb says so.
@Test func withoutTheLineNobodyIsAsked() {
    let c = Counter(), send = c.ref("Send")
    c.o.policy = "allow org.example.ledger"
    #expect(c.ask("act", "press", send).text.contains("sensitive actions are off"))
    #expect(c.ask("approve", "00000000").text == "refused sensitive actions are off, so there is nothing to approve")
    #expect(c.finger.asked.isEmpty && c.o.i.t.did.isEmpty)
}

/// The line alone is not a person: it makes a step wait and lets none through. A word it does not know closes everything.
@Test func theLineAloneLetsNothingThrough() {
    let c = Counter(), send = c.ref("Send")
    for _ in 0..<3 { #expect(c.ask("act", "press", send).text.contains("needs_permission")) }
    #expect(c.finger.asked.isEmpty && c.o.i.t.did.isEmpty)
    for line in ["sensitive on", "sensitive", "sensitive touchid always"] {
        c.o.policy = "allow org.example.ledger\n" + line
        #expect(c.ask("act", "press", send).text.hasPrefix("out_of_scope "), "\(line)")
    }
}

/// Also when the step then ends before anything is delivered, which is what clears the rest.
@Test func anApprovalIsUsedUpByTheFirstUse() throws {
    let finger = FakePresence(), approvals = Approvals({ finger }, now: { 0 })
    let claim = Claim(verb: "press", app: "a", pid: 7, window: "e1", title: "t", element: "e5", role: "button", label: "Send", path: [], via: "", value: "", content: "")
    _ = try approvals.approve(approvals.ask(claim, "press Send", "a"))
    #expect(approvals.use(claim, "a").good)
    #expect(!approvals.use(claim, "a").good)
}
