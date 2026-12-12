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
- Surface mirrors the engine SDKs (configure/act/complete/signIn, isDevSession,
  useDrafts/fakeReplies, the error-code set).

**Validation:** `swift build` compiles. The dev-token layer-3 e2e runs against
prod with no device; real App Attest is layer 4-5 (a real device + an App Store
Connect app record), deferred like the engines' real-Steam-library launch.

Related: ADR-071, the Android SDK (umicat-android-sdk), the engine SDKs
(umicat-{godot,unity,unreal}-sdk).
