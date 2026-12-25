// Evidence for docs/design.md D12: what the human presence APIs answer when no person may be asked. Never prompts.
// swiftc bench/trial/presence_check.swift -o /tmp/presence_check && /tmp/presence_check
import CryptoKit
import LocalAuthentication

var error: NSError?
let context = LAContext()
print("biometric policy available:", context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &error), error?.code ?? 0)
print("secure enclave available:", SecureEnclave.isAvailable)
let access = SecAccessControlCreateWithFlags(nil, kSecAttrAccessibleWhenUnlockedThisDeviceOnly, [.privateKeyUsage, .biometryCurrentSet], nil)!
let made = try SecureEnclave.P256.Signing.PrivateKey(accessControl: access)
print("key made without an entitlement: true")
context.interactionNotAllowed = true
let key = try SecureEnclave.P256.Signing.PrivateKey(dataRepresentation: made.dataRepresentation, authenticationContext: context)
do {
    _ = try key.signature(for: Data("step".utf8))
    print("signed without a person: true")
} catch {
    print("signed without a person: false,", (error as NSError).domain, (error as NSError).code)
}
