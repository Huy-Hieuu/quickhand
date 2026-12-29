import Foundation

/// Who a message goes to, and where in the window that is shown. Refs and process ids are left out, because an app that starts again has new ones.
struct Recipient: Codable, Equatable {
    var app: String, kind: String, label: String, identifier: String
    /// The roles around the element, up to the window.
    var around: [String]
}

/// Leave to send, given by a person ahead of time (R53 to R56): to one recipient, until a time, so many messages.
/// `send` is the only one that asks here. No other step can use a grant, whatever it says.
/// In memory only: a grant on the disk would need a key there, which other software of the same user could replace.
final class Grants {
    struct Terms: Encodable, Equatable { var id: String, to: Recipient, count: Int, files: Bool, expires: Double }
    struct Grant {
        var terms: Terms, used = 0, until: String, appName: String
        fileprivate var by: any Presence, signature: Data
        var left: Int { terms.count - used }
        var text: String { "grant \(terms.id) send \(terms.files ? "texts and files" : "texts") to \(quote(terms.to.label)) in \(quote(appName)), \(left) of \(terms.count) left, until \(until)" }
    }

    static let most = 8, longest = 720, highest = 50
    private let presence: () throws -> any Presence, now: () -> Double
    private var all: [Grant] = []

    init(_ presence: @escaping () throws -> any Presence, now: @escaping () -> Double) { self.presence = presence; self.now = now }

    private static func message(_ terms: Terms) -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return Data("grant ".utf8) + (try! encoder.encode(terms))
    }

    /// Shows the sheet of the system with all the terms in it, and keeps the grant when a finger signed them.
    func make(_ to: Recipient, _ appName: String, minutes: Int, count: Int, files: Bool) throws -> Grant {
        _ = current()
        if all.count >= Self.most { throw Failure(.refused, "there are \(Self.most) grants already, revoke one first") }
        let end = Date().addingTimeInterval(Double(minutes) * 60), format = DateFormatter()
        format.dateFormat = "yyyy-MM-dd HH:mm"
        let until = format.string(from: end)
        let terms = Terms(id: String(format: "%08x", UInt32.random(in: 0 ... .max)), to: to, count: count, files: files, expires: now() + Double(minutes) * 60)
        do {
            let by = try presence(), message = Self.message(terms)
            let signature = try by.sign(message, reason: "let software send \(count == 1 ? "1 message" : "up to \(count) messages") with any text\(files ? " AND ANY FILE of this Mac" : "") to \(quote(to.label)) in \(quote(appName)), without asking again, until \(until)", seconds: 60, mayAsk: true)
            guard by.verifies(signature, for: message) else { throw PresenceError(description: "the signature is not for this grant") }
            let grant = Grant(terms: terms, until: until, appName: appName, by: by, signature: signature)
            all.append(grant)
            return grant
        } catch { throw Failure(.refused, "no grant: \(error)") }
    }

    /// The ones that still hold.
    func current() -> [Grant] {
        all.removeAll { $0.terms.expires <= now() || $0.left <= 0 }
        return all
    }

    func fitting(_ to: Recipient, file: Bool = false) -> Grant? { current().first { $0.terms.to == to && ($0.terms.files || !file) && $0.by.verifies($0.signature, for: Self.message($0.terms)) } }

    /// Uses up one message right before it is sent. What becomes of it does not give it back.
    func take(_ id: String, for to: Recipient) -> Grant? {
        guard fitting(to) != nil, let i = all.firstIndex(where: { $0.terms.id == id && $0.terms.to == to }) else { return nil }
        all[i].used += 1
        return all[i]
    }

    /// Ends one, or all without an id. Needs no finger, because it only takes away.
    func revoke(_ id: String?) -> [Grant] {
        let gone = current().filter { id == nil || $0.terms.id == id }
        all.removeAll { grant in gone.contains { $0.terms.id == grant.terms.id } }
        return gone
    }
}

extension Session {
    /// `grant FIELD to RECIPIENT --minutes N --count N`, or `grant to NAME --app NAME ...` for the conversation that is open
    func grant(_ args: Arguments, _ client: String) throws -> String {
        try args.only(3, ["minutes", "count", "app", "window", "files"])
        let usage = "grant FIELD to RECIPIENT, or grant to NAME --app NAME, and --minutes 1 to \(Grants.longest) --count 1 to \(Grants.highest), and --files if files may go too"
        guard args.words.count == (args["app"] == nil ? 3 : 2), args.words[args.words.count - 2] == "to", let minutes = Int(args["minutes"] ?? ""), 1...Grants.longest ~= minutes,
              let count = Int(args["count"] ?? ""), 1...Grants.highest ~= count else { throw Failure(.bad_request, usage) }
        guard try asking() != nil else { throw Failure(.refused, "sensitive actions are off, so there is nothing to grant") }
        try permitted()
        let (field, name) = try args["app"].map { try conversation(app: $0, window: args["window"], with: args.words[1]) } ?? (args.words[0], args.words[2])
        guard let window = reader.window(of: field) else { throw Failure(.not_found, "no such ref, refs come from see and find") }
        let app = try inScope(window, toOperate: true)
        var record = Record(time: Date().timeIntervalSince1970, client: client, step: "grant", ref: "", app: app.bundle, window: reader.name(window: window)?.label ?? "", role: "recipient", label: "", decision: "asked")
        do {
            let to = try recipient(field, name, window, app)
            if [to.label, app.name].contains(where: { $0.unicodeScalars.count > Line.limit }) { throw Failure(.refused, "the name is too long for a person to see it whole") }
            record.label = to.label
            do { try log(record) } catch { throw Failure(.refused, "no grant without a log: \(error)") }
            let grant: Grants.Grant
            do { grant = try grants.make(to, app.name, minutes: minutes, count: count, files: args["files"] != nil) } catch {
                record.decision = "not granted"
                try? log(record)
                throw error
            }
            (record.ref, record.decision) = (grant.terms.id, "granted send\(grant.terms.files ? "+files" : "") count=\(count) until=\(grant.until)")
            do { try log(record) } catch {
                _ = grants.revoke(grant.terms.id)
                throw Failure(.refused, "no grant without a log: \(error)")
            }
            return grant.text + "\nTo end it: quickhand revoke \(grant.terms.id). It also ends when the engine stops."
        } catch let stop as Stopped { throw Failure(stop.verdict == .stale ? .stale : .refused, stop.reason) }
    }

    func listGrants() -> String {
        let all = grants.current()
        return all.isEmpty ? "(no grants)" : all.map(\.text).joined(separator: "\n")
    }

    /// Works always, also while the screen is locked or sensitive actions are off.
    func revoke(_ args: Arguments, _ client: String) throws -> String {
        try args.only(1, [])
        let gone = grants.revoke(args.words.first)
        for grant in gone {
            try? log(Record(time: Date().timeIntervalSince1970, client: client, step: "revoke", ref: grant.terms.id, app: grant.terms.to.app, window: "", role: "recipient", label: grant.terms.to.label, decision: "revoked left=\(grant.left)"))
        }
        if gone.isEmpty { throw Failure(.not_found, args.words.isEmpty ? "there are no grants" : "no such grant") }
        return "revoked " + gone.map(\.terms.id).joined(separator: " ")
    }
}
