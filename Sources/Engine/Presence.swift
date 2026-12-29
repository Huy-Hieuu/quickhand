import CryptoKit
import Foundation
import LocalAuthentication

public struct PresenceError: Error, CustomStringConvertible {
    public var description: String
}

/// The human presence check of R35: a signature that the Secure Enclave gives only while an enrolled finger is on the sensor.
///
/// The key lives as long as this object. It is never written down, so there is no stored key or public key to replace, and a new engine starts with a new one.
public final class EnclavePresence {
    private let key: SecureEnclave.P256.Signing.PrivateKey

    /// Why no finger could be asked for on this Mac now, or nil. Never prompts.
    public static var missing: String? {
        var error: NSError?
        if SecureEnclave.isAvailable, LAContext().canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &error) { return nil }
        return "no usable fingerprint sensor" + (error.map { " (\($0.code))" } ?? "")
    }

    /// Fails on a Mac without a usable sensor and while the screen is locked, and then nothing can be approved. Never prompts.
    public init() throws {
        if let missing = Self.missing { throw PresenceError(description: missing) }
        // The finger set of now: one that is enrolled later cannot use this key. No password in its place.
        guard let access = SecAccessControlCreateWithFlags(nil, kSecAttrAccessibleWhenUnlockedThisDeviceOnly, [.privateKeyUsage, .biometryCurrentSet], nil) else {
            throw PresenceError(description: "the key cannot be protected")
        }
        do { key = try SecureEnclave.P256.Signing.PrivateKey(accessControl: access) } catch {
            throw PresenceError(description: "the key cannot be made, which is so while the screen is locked (\((error as NSError).code))")
        }
    }

    /// Shows the system's sheet with `reason` and waits for a finger, for `seconds` at most.
    /// With `mayAsk` false it never shows one, and so has to fail.
    public func sign(_ message: Data, reason: String, seconds: Double = 60, mayAsk: Bool = true) throws -> Data {
        // A context of its own for every signature, because one that was used may count as the match for the next.
        let context = LAContext()
        context.touchIDAuthenticationAllowableReuseDuration = 0
        context.localizedReason = reason
        context.localizedFallbackTitle = ""
        context.interactionNotAllowed = !mayAsk
        let end = DispatchWorkItem { context.invalidate() }
        DispatchQueue.global().asyncAfter(deadline: .now() + seconds, execute: end)
        defer { end.cancel(); context.invalidate() }
        do {
            return try SecureEnclave.P256.Signing.PrivateKey(dataRepresentation: key.dataRepresentation, authenticationContext: context)
                .signature(for: message).rawRepresentation
        } catch {
            throw PresenceError(description: "not approved (\((error as NSError).domain) \((error as NSError).code))")
        }
    }

    public func verifies(_ signature: Data, for message: Data) -> Bool {
        guard let signature = try? P256.Signing.ECDSASignature(rawRepresentation: signature) else { return false }
        return key.publicKey.isValidSignature(signature, for: message)
    }
}
