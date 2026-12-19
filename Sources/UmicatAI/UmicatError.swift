import Foundation

/// The reasons a call can fail. `status` is the HTTP status the service gave
/// (0 for a client-side problem); `message` is the sentence it returned. The
/// `code` groups them so game code can branch without matching strings.
public struct UmicatError: Error, CustomStringConvertible {
    public enum Code {
        case notConfigured          // configure(projectId:) was never called
        case attestationUnavailable // App Attest is not supported here (simulator, Mac, old OS)
        case identityUnavailable    // playerIdentity is .gameCenter, the player is signed in, but the identity signature could not be fetched
        case badRequest             // 400
        case unauthorized           // 401 — the token or attestation was refused; the SDK already retried once
        case paymentRequired        // 402 — the developer's budget or credits are out
        case forbidden              // 403 — app access off, or the device failed attestation
        case notFound               // 404 — no such service, or the playbook is not in the release
        case conflict               // 409 — nothing released, or a nonce already used
        case rateLimited            // 429 — back off; handle it in-fiction
        case upstream               // 502 — the developer's model key/provider was refused
        case transport              // the request never reached the service
        case server                 // any other non-2xx
    }

    public let code: Code
    public let status: Int
    public let message: String
    /// The service's own reason when it gives one (`feature_not_enabled`,
    /// `memory_needs_player`, `memory_not_configured`, …); nil otherwise.
    public var reason: String? = nil

    public var description: String { "UmicatError(\(code), status: \(status)): \(message)" }

    static func fromStatus(_ status: Int, message: String, reason: String? = nil) -> UmicatError {
        let code: Code
        switch status {
        case 400: code = .badRequest
        case 401: code = .unauthorized
        case 402: code = .paymentRequired
        case 403: code = .forbidden
        case 404: code = .notFound
        case 409: code = .conflict
        case 429: code = .rateLimited
        case 502: code = .upstream
        default: code = .server
        }
        return UmicatError(code: code, status: status, message: message, reason: reason)
    }
}
