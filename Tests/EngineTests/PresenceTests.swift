import CryptoKit
import Foundation
import Testing
@testable import Engine

private let presence = try? EnclavePresence()

/// Never prompts. Skipped without a sensor and while the screen is locked: there is nothing to test, and nothing that could approve.
@Test(.enabled(if: presence != nil, "no usable fingerprint sensor, or the screen is locked")) func theKeyDoesNotSignWithoutAPerson() throws {
    let presence = try #require(presence), message = Data("press Send".utf8)
    #expect(throws: PresenceError.self) { try presence.sign(message, reason: "test", mayAsk: false) }
    // Only a signature of this very key counts.
    let other = try P256.Signing.PrivateKey().signature(for: message).rawRepresentation
    #expect(!presence.verifies(other, for: message))
    #expect(!presence.verifies(Data(), for: message))
}
