# umicat iOS SDK (ADR-071)

Swift Package. A thin client for a umicat AI service; the one iOS-specific part
is App Attest in sign-in. The HTTP contract is ADR-069 §5 (same as every engine
SDK); this SDK only wraps it. Policy is all server-side — no secret ships here.

- `Sources/UmicatAI/UmicatAI.swift` — the client. signIn: POST `/apple/nonce`
  → App Attest over SHA256(nonce) → POST `/apple/session`. act/complete attach
  the token and re-sign once on 401. Dev path (`devToken`) uses `/dev/session`,
  with `useDrafts` / `fakeReplies`.
- `AppAttestProvider.swift` — DCAppAttestService: first sign-in attests a fresh
  key, later ones assert with the stored keyId (UserDefaults, per project). The
  server's clientData is the nonce string, so clientDataHash = SHA256(nonce).
- `GameCenterIdentityProvider.swift` — optional player identity
  (`playerIdentity: .gameCenter`, default `.none`). Behind the internal
  `PlayerIdentityProvider` protocol (tests fake it). If `GKLocalPlayer.local`
  is authenticated, `/apple/session` gets an `identity` object
  (`type/playerId/publicKeyUrl/signature/salt/timestamp`, timestamp = JSON
  number ms) — fetched FRESH on every sign-in, because the server accepts each
  signature once and only within 10 minutes. Not authenticated → no `identity`
  key (server applies the developer's rule; a 403 surfaces as `.forbidden`).
  Fetch fails while authenticated → `.identityUnavailable`, never a silent
  anonymous downgrade. The SDK never shows Game Center UI. `currentPlayerId` =
  the session's `steamId` (`gc:<teamPlayerID>` / `anon:apple:<random>`).
  Server side: `AiServiceExtService` + `DefaultPlayerIdentityVerifier`.
- Surface mirrors the engine SDKs (configure/act/complete/signIn, isDevSession,
  useDrafts/fakeReplies, the error-code set).

**Validation:** `swift build` compiles; `swift test` runs
`Tests/UmicatAITests` (URLProtocol stub + fake App Attest + fake Game Center —
the internal `init(…identityProvider:attest:)` is the seam). The dev-token layer-3 e2e runs against
prod with no device. **On a real device:** App Attest passed on prod
2026-12-12, and Game Center identity 2026-12-18 (umicat iOS app build 221) —
see umicat-design ADR-071. Run a device test twice: the first sign-in attests,
only the second exercises the assertion path.

Related: ADR-071, the Android SDK (umicat-android-sdk), the engine SDKs
(umicat-{godot,unity,unreal}-sdk).

## Request options and reply flags

- `UmicatOptions.depth` / `CompleteRequest.depth` (0.3.1): `"simple"` (default)
  or `"complex"` — which model the service's Routing sends to. The game never
  names a model.
- `maxTokens`: the visible reply's cap. Unset = as long as the model allows
  (server, ADR-074 D10, 2026-12-19). `truncated` on `ActResponse` /
  `CompleteResponse` is `true` when the reply stopped at the cap, nil otherwise.

## Releasing

Public repo (MIT), installed with SwiftPM from git tags. SwiftPM accepts the
`v` prefix: tag `vX.Y.Z` is resolved by `from: "X.Y.Z"`. To release: update
the README/docs install line, `swift test`, commit, `git tag -a vX.Y.Z`, push
with `--follow-tags`, then resolve it from a throwaway package
(`.package(url: "https://github.com/colorface-inc/umicat-ios-sdk", from: "X.Y.Z")`
+ `swift build`). Versions: v0.3.0, v0.3.1, v0.4.0 (arg limits, `required`,
`rejected`/`missing`) and v0.5.0 (memory, `UmicatError.reason`), all 2026-12-19 (private before). The docs page is umicat-docs `content/docs/en/ai-service/ios.mdx`.
