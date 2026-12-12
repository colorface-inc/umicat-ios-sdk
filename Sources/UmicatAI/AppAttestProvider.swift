import Foundation
import CryptoKit
#if canImport(DeviceCheck)
import DeviceCheck
#endif

/// Wraps Apple App Attest. The server's clientData is the nonce string, so the
/// clientDataHash is SHA256(nonce). On a device with no registered key we
/// attest a fresh one (first sign-in); otherwise we assert with it.
enum AppAttestProvider {

    struct Signed {
        let keyId: String
        let attestation: String?   // base64, only on first registration
        let assertion: String?     // base64, on every later sign-in
    }

    static var isSupported: Bool {
        #if canImport(DeviceCheck)
        if #available(iOS 14.0, macOS 11.0, *) { return DCAppAttestService.shared.isSupported }
        #endif
        return false
    }

    static func sign(nonce: String, storedKeyId: String?) async throws -> Signed {
        #if canImport(DeviceCheck)
        if #available(iOS 14.0, macOS 11.0, *) {
            let service = DCAppAttestService.shared
            guard service.isSupported else {
                throw UmicatError(code: .attestationUnavailable, status: 0,
                                  message: "App Attest is not supported here (a simulator or an unsupported device)")
            }
            let clientDataHash = Data(SHA256.hash(data: Data(nonce.utf8)))
            if let keyId = storedKeyId {
                let assertion = try await service.generateAssertion(keyId, clientDataHash: clientDataHash)
                return Signed(keyId: keyId, attestation: nil, assertion: assertion.base64EncodedString())
            }
            let keyId = try await service.generateKey()
            let attestation = try await service.attestKey(keyId, clientDataHash: clientDataHash)
            return Signed(keyId: keyId, attestation: attestation.base64EncodedString(), assertion: nil)
        }
        #endif
        throw UmicatError(code: .attestationUnavailable, status: 0,
                          message: "App Attest is not available on this platform")
    }
}
