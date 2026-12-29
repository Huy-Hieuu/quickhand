import Foundation
import Testing
@testable import Engine

/// A front whose engine answers with the words it was given.
private func front(_ ok: Bool = true) -> MCP { MCP { Reply(ok: ok, text: $0.joined(separator: "|")) } }
private func call(_ front: MCP, _ tool: String, _ arguments: String) -> String {
    let line = front.answer(#"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"\#(tool)","arguments":\#(arguments)}}"#)!
    let reply = try! JSONSerialization.jsonObject(with: Data(line.utf8)) as! [String: Any]
    guard let result = reply["result"] as? [String: Any] else { return "error \((reply["error"] as! [String: Any])["code"]!)" }
    return (result["isError"] as! Bool ? "failed " : "") + ((result["content"] as! [[String: Any]])[0]["text"] as! String)
}

@Test func theFrontSpeaksTheProtocol() {
    let m = front()
    #expect(m.answer(#"{"jsonrpc":"2.0","id":"a","method":"initialize","params":{"protocolVersion":"2025-06-18"}}"#)!.contains(#""protocolVersion":"2025-06-18""#))
    #expect(m.answer(#"{"jsonrpc":"2.0","id":0,"method":"initialize","params":{"protocolVersion":"1999-01-01"}}"#)!.contains(#""protocolVersion":"2025-11-25""#))
    #expect(m.answer(#"{"jsonrpc":"2.0","method":"notifications/initialized"}"#) == nil)
    #expect(m.answer(#"{"jsonrpc":"2.0","id":7,"method":"ping"}"#) == #"{"id":7,"jsonrpc":"2.0","result":{}}"#)
    #expect(m.answer(#"{"jsonrpc":"2.0","id":7,"method":"resources/list"}"#)!.contains("-32601"))
    #expect(m.answer("junk")!.contains("-32700"))
    #expect(m.answer("[1]")!.contains("-32600"))
}

/// R6 and R8: only what exists, nothing that could approve, and small.
@Test func theToolsAreFewAndSmall() {
    let list = front().answer(#"{"jsonrpc":"2.0","id":1,"method":"tools/list"}"#)!
    #expect(list.utf8.count <= 3000, "\(list.utf8.count) bytes")
    #expect(MCP.tools.map { $0["name"] as! String } == ["see", "find", "act", "wait", "look"])
}

@Test func aCallBecomesTheWordsOfTheCommandLine() {
    let m = front()
    #expect(call(m, "see", "{}") == "see")
    #expect(call(m, "see", #"{"app":"Ledger","window":"south","all":true}"#) == "see|--app|Ledger|--window|south|--all")
    #expect(call(m, "see", #"{"ref":"e2","all":true}"#) == "see|--full|--|e2")
    #expect(call(m, "find", #"{"text":"--all","app":"Ledger","role":"button"}"#) == "find|--app|Ledger|--role|button|--|--all")
    #expect(call(m, "act", #"{"steps":[["set","e2","then"],["press","e5","expect","e5","gone"]]}"#) == "act|set|e2|then|then|press|e5|expect|e5|gone")
    #expect(call(m, "wait", #"{"for":["exists","Saved"],"app":"Ledger","limit_ms":200}"#) == "wait|--app|Ledger|--limit|200|--|exists|Saved")
    #expect(call(m, "look", #"{"ref":"e2"}"#) == "look|--|e2" && call(m, "look", #"{"app":"--out"}"#) == "look|--app|--out")
    for (tool, arguments) in [("act", "{}"), ("act", #"{"steps":["press"]}"#), ("act", #"{"steps":[["press",5]]}"#), ("see", #"{"app":5}"#), ("find", #"{"app":"a"}"#), ("see", #"{"approve":"x"}"#)] {
        #expect(call(m, tool, arguments).hasPrefix("failed bad_request"), "\(tool) \(arguments)")
    }
    for tool in ["approve", "stop", "serve", "doctor"] { #expect(call(m, tool, "{}") == "error -32602") }
    #expect(call(front(false), "see", "{}") == "failed see")
    #expect(call(m, "see", #"{"approve":"x"}"#) == "failed bad_request see has no argument \"approve\", it has: all, app, controls, ref, window")
}

@Test func anImageTravelsAsAnImage() {
    let m = MCP { _ in
        var reply = Reply(ok: true, text: "1x1")
        reply.image = Picture(data: Data([1, 2, 3]), mime: "image/png", width: 1, height: 1)
        return reply
    }
    let line = m.answer(#"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"look","arguments":{"ref":"e1"}}}"#)!
    #expect(line.contains(#"{"data":"AQID","mimeType":"image/png","type":"image"}"#) && line.contains(#""text":"1x1""#))
}

@Test func anEngineThatWentAwayLeavesAnActOpen() {
    let m = MCP { _ in throw SocketError("the engine closed the connection") }
    #expect(call(m, "act", #"{"steps":[["press","e2"]]}"#).contains("not known what was done"))
    #expect(!call(m, "see", "{}").contains("not known"))
}

@Test func waitLooksUntilItHolds() {
    let d = Desk(), t = d.i.t
    _ = d.ask("see", "--app", "ledger")
    #expect(d.ask("wait", "e5", "disabled").text.hasPrefix("ok e5 disabled\n(no change"))
    var looks = 0
    t.onCall = { looks += 1; if looks == 4 { t.nodes[d.i.send]!.facts.enabled = true } }
    let reply = d.ask("wait", "e5", "enabled")
    #expect(reply.ok && reply.text.contains("~ e5 button \"Send\""), "\(reply.text)")
    t.onCall = {}
    #expect(d.ask("wait", "exists", "Nowhere", "--app", "ledger", "--limit", "1").text.hasPrefix("timeout after 1 ms, expected exists Nowhere"))
    #expect(d.ask("wait", "e4", "value", "hidden", "--limit", "1").text.hasPrefix("timeout after 1 ms, it cannot be told"))
    #expect(d.ask("wait", "exists", "Send").text.hasPrefix("bad_request"))
    #expect(d.ask("wait", "e5", "enabled", "press").text.hasPrefix("bad_request"))
    #expect(t.did.isEmpty && t.secureReads == 0)
}

@Test func theDoctorNamesWhatToSwitchOn() {
    var h = Health(accessibility: false, events: false, recording: false, locked: false, ownIdentity: true, signer: nil, app: "/x/Quickhand.app", policy: "p", directory: "d")
    #expect(!h.reply.ok)
    #expect(h.reply.text.contains("System Settings > Privacy & Security > Accessibility > Quickhand"))
    #expect(h.reply.text.contains("/x/Quickhand.app") && h.reply.text.contains("signature: ad hoc, so a rebuild loses"))
    (h.ownIdentity, h.signer) = (false, "My certificate")
    #expect(h.reply.text.contains("\"My certificate\", a rebuild"))
    #expect(h.reply.text.contains("such as your terminal"))
    (h.accessibility, h.events) = (true, true)
    // Without images it still works, and that is what the exit code says.
    #expect(h.reply.ok && h.reply.text.contains("Privacy & Security > Screen & System Audio Recording > "))
    h.recording = true
    #expect(h.reply.ok && !h.reply.text.contains("System Settings"))
}

@Test func theDoctorSaysWhenTheAppIsUnderTmp() {
    var h = Health(accessibility: false, events: false, recording: false, locked: false, ownIdentity: true, signer: nil, app: "", policy: "p", directory: "d")
    for path in ["/tmp/x/Quickhand.app", "/private/tmp/x/Quickhand.app"] {
        h.app = path
        #expect(h.reply.text.contains("location: NOT usable") && h.reply.text.contains("~/Applications"), "\(path)")
        // Adding it from there is what does not work.
        #expect(!h.reply.text.contains("not in the list yet"), "\(path)")
    }
    for path in ["/Applications/Quickhand.app", "/x/tmp/Quickhand.app", "/tmpx/Quickhand.app"] {
        h.app = path
        #expect(!h.reply.text.contains("location:") && h.reply.text.contains("not in the list yet"), "\(path)")
    }
}
