import Foundation
#if canImport(GameKit)
import GameKit
#endif

/// Who the player is, optionally, at sign-in. The developer opts in; the
/// default `.none` signs in as an anonymous device and nothing changes.
public enum PlayerIdentity: Equatable {
    /// No player identity: the session is an anonymous device (`anon:apple:…`).
    case none
    /// Attach a Game Center identity proof when the local player is signed in
    /// to Game Center, so the service can count and limit usage per player
    /// (`gc:<teamPlayerID>`). The SDK never presents Game Center UI — your game
    /// owns `GKLocalPlayer.local.authenticateHandler`. When the player is not
    /// signed in, sign-in goes ahead without identity and the service applies
    /// your setting for unidentified players (it may refuse with 403).
    case gameCenter
}

/// The `identity` object of the `/apple/session` body. Field names and types
/// are the wire contract (`AiServiceExtService.IdentityProof`): `timestamp` is
/// milliseconds as a JSON number; `signature` and `salt` are base64.
struct IdentityProof: Encodable, Equatable {
    var type: String = "gamecenter"
    let playerId: String
    let publicKeyUrl: String
    let signature: String
    let salt: String
    let timestamp: UInt64
}

/// The seam between the client and Game Center, so tests can fake it.
/// `fetchProof` must return a FRESH signature each call — the service accepts
/// each one once and refuses any older than 10 minutes.
protocol PlayerIdentityProvider {
    var isAuthenticated: Bool { get }
    func fetchProof() async throws -> IdentityProof
}

/// The real provider: `GKLocalPlayer.local`. Reads state only — it never
/// authenticates or shows UI.
struct GameCenterIdentityProvider: PlayerIdentityProvider {

    var isAuthenticated: Bool {
        #if canImport(GameKit)
        return GKLocalPlayer.local.isAuthenticated
        #else
        return false
        #endif
    }

    func fetchProof() async throws -> IdentityProof {
        #if canImport(GameKit)
        let player = GKLocalPlayer.local
        let playerId = player.teamPlayerID
        guard player.isAuthenticated, !playerId.isEmpty else {
            throw UmicatError(code: .identityUnavailable, status: 0,
                              message: "the Game Center player is not signed in")
        }
        let (url, signature, salt, timestamp): (URL, Data, Data, UInt64) = try await withCheckedThrowingContinuation { cont in
            player.fetchItems(forIdentityVerificationSignature: { url, signature, salt, timestamp, error in
                if let error {
                    cont.resume(throwing: error)
                } else if let url, let signature, let salt {
                    cont.resume(returning: (url, signature, salt, timestamp))
                } else {
                    cont.resume(throwing: UmicatError(code: .identityUnavailable, status: 0,
                                                      message: "Game Center returned an incomplete identity signature"))
                }
            })
        }
        return IdentityProof(playerId: playerId, publicKeyUrl: url.absoluteString,
                             signature: signature.base64EncodedString(),
                             salt: salt.base64EncodedString(), timestamp: timestamp)
        #else
        throw UmicatError(code: .identityUnavailable, status: 0,
                          message: "Game Center is not available on this platform")
        #endif
    }
}
