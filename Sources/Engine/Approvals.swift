import CryptoKit
import Foundation

/// Proof that a person agreed to one message. The engine has one kind, `EnclavePresence`, and the tests have their own in the test target.
public protocol Presence {
    func sign(_ message: Data, reason: String, seconds: Double, mayAsk: Bool) throws -> Data
    func verifies(_ signature: Data, for message: Data) -> Bool
}

extension EnclavePresence: Presence {}

/// Everything an approval is bound to (R36). Two steps with the same claim are the same step.
struct Claim: Codable, Equatable {
    var verb: String, app: String, pid: Int32, window: String, title: String
    /// The ref, or the app and the path of a menu item.
    var element: String, role: String, label: String, path: [String], via: String
    /// A digest, so a password waits nowhere.
    var value: String
    /// A digest of all that the window showed: who approved "Send" saw this amount and no other.
    var content: String

    static func digest(_ parts: [String]) -> String {
        SHA256.hash(data: try! JSONEncoder().encode(parts)).map { String(format: "%02x", $0) }.joined()
    }
}

/// One-time approvals (R36). In memory only, so a new engine has none.
final class Approvals {
    private struct Entry {
        var id: String, client: String, claim: Claim, would: String, expires: Double
        var proof: (by: any Presence, signature: Data)?

        /// What is signed. It names the approval itself too, so a signature is good for this one and for no later one.
        func message(_ claim: Claim) -> Data {
            struct Message: Encodable { var id: String, client: String, claim: Claim, would: String, expires: Double }
            let encoder = JSONEncoder()
            encoder.outputFormatting = .sortedKeys
            return try! encoder.encode(Message(id: id, client: client, claim: claim, would: would, expires: expires))
        }
    }

    static let lifetime = 300.0, most = 8
    private let presence: () throws -> any Presence, now: () -> Double
    private var entries: [Entry] = []

    /// Seconds that also pass while the Mac sleeps, and that setting the clock does not move.
    static func clock() -> Double { Double(clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW)) / 1e9 }

    init(_ presence: @escaping () throws -> any Presence, now: @escaping () -> Double = Approvals.clock) { self.presence = presence; self.now = now }

    /// Grants with the same kind of proof and the same clock.
    func grants() -> Grants { Grants(presence, now: now) }

    /// Notes a step that needs a person, and gives the id to approve it by.
    func ask(_ claim: Claim, _ would: String, _ client: String) -> String {
        entries.removeAll { $0.expires <= now() || $0.client == client && $0.claim.element == claim.element && $0.claim.verb == claim.verb }
        if entries.count >= Self.most { entries.removeFirst() }
        let id = String(format: "%08x", UInt32.random(in: 0 ... .max))
        entries.append(Entry(id: id, client: client, claim: claim, would: would, expires: now() + Self.lifetime))
        return id
    }

    /// Shows the sheet of the system. The words in it are the ones the step was described with.
    func approve(_ id: String) throws -> String {
        guard let i = entries.firstIndex(where: { $0.id == id && $0.expires > now() }) else { throw Failure(.not_found, "no step waits under this id, or its 5 minutes are over") }
        guard entries[i].proof == nil else { throw Failure(.refused, "it is approved already") }
        let entry = entries[i], message = entry.message(entry.claim)
        do {
            // A key of its own for every approval. It is made now, because it cannot be made while the screen is locked.
            let by = try presence(), signature = try by.sign(message, reason: entry.would, seconds: min(60, entry.expires - now()), mayAsk: true)
            guard by.verifies(signature, for: message) else { throw PresenceError(description: "the signature is not for this step") }
            entries[i].proof = (by, signature)
        } catch {
            // One question, one answer: the step has to be asked for again.
            entries.remove(at: i)
            throw Failure(.refused, "\(error)")
        }
        return entry.would
    }

    /// Whether this very step was approved. An approval for the same element is used up by the question, whatever the answer is.
    func use(_ claim: Claim, _ client: String) -> (good: Bool, void: Bool) {
        guard let i = entries.firstIndex(where: { $0.client == client && $0.claim.element == claim.element && $0.proof != nil }) else { return (false, false) }
        let entry = entries.remove(at: i), proof = entry.proof!
        let good = entry.expires > now() && entry.claim == claim && proof.by.verifies(proof.signature, for: entry.message(claim))
        return (good, !good)
    }

    /// After something was delivered to an app, what was approved for it was approved for another state.
    func void(_ pid: Int32) { entries.removeAll { $0.claim.pid == pid } }
}
