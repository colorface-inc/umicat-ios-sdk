import Foundation

/// The umicat AI service client for iOS (ADR-069 / ADR-071).
///
/// A game built elsewhere calls a umicat AI service over HTTPS: sign in, get a
/// short-lived token, then `act` / `complete`. No model key ships in the app —
/// the token works only for this one service. On iOS the sign-in proves the
/// caller is this app with **App Attest** over a server-issued nonce; nothing
/// secret lives in the binary.
///
/// ```swift
/// let ai = UmicatAI(projectId: "svc-123")
/// let reply = try await ai.act(ActRequest(playbook: "suspect"))
/// print(reply.say ?? "")
/// ```
public final class UmicatAI {

    public private(set) var projectId: String
    public var baseURL: URL
    /// A umicat personal access token for developing without App Attest (editor/dev only).
    /// Setting it makes sign-in use `/dev/session`. Never ship one in a release build.
    public var devToken: String?
    /// Dev session only: call the playbooks as they are in the workspace, unreleased.
    public var useDrafts: Bool = false
    /// Dev session only: a made-up reply with no model call — free, never billed.
    public var fakeReplies: Bool = false

    public var isDevSession: Bool { devToken != nil }

    /// Opt in to a player identity at sign-in. Default `.none`: an anonymous
    /// device, as before. With `.gameCenter`, a signed-in Game Center player's
    /// identity proof is attached to every App Attest sign-in (a fresh one each
    /// time); the SDK never shows Game Center UI. Takes effect at the next
    /// sign-in — after the player signs in to Game Center, call `signIn()` to
    /// switch the session to them.
    public var playerIdentity: PlayerIdentity = .none

    /// The signed-in player as the service counts them: `gc:<teamPlayerID>`
    /// with a Game Center identity, `anon:apple:<random>` without one. `nil`
    /// until the first sign-in.
    public private(set) var currentPlayerId: String?

    private var token: String?
    private var tokenExpiry: Date = .distantPast
    private let session: URLSession
    private let keyIdDefaultsKey: String
    private let identityProvider: PlayerIdentityProvider
    private let attest: (_ nonce: String, _ storedKeyId: String?) async throws -> AppAttestProvider.Signed

    public convenience init(projectId: String, baseURL: URL = URL(string: "https://api.umicat.ai")!,
                            session: URLSession = .shared, playerIdentity: PlayerIdentity = .none) {
        self.init(projectId: projectId, baseURL: baseURL, session: session, playerIdentity: playerIdentity,
                  identityProvider: GameCenterIdentityProvider(),
                  attest: { nonce, keyId in try await AppAttestProvider.sign(nonce: nonce, storedKeyId: keyId) })
    }

    /// The seams tests fake: Game Center and App Attest.
    init(projectId: String, baseURL: URL, session: URLSession, playerIdentity: PlayerIdentity,
         identityProvider: PlayerIdentityProvider,
         attest: @escaping (_ nonce: String, _ storedKeyId: String?) async throws -> AppAttestProvider.Signed) {
        self.projectId = projectId
        self.baseURL = baseURL
        self.session = session
        self.playerIdentity = playerIdentity
        self.identityProvider = identityProvider
        self.attest = attest
        self.keyIdDefaultsKey = "ai.umicat.appattest.keyId.\(projectId)"
    }

    public func configure(projectId: String, playerIdentity: PlayerIdentity = .none) {
        self.projectId = projectId
        self.playerIdentity = playerIdentity
    }

    // ── the calls ────────────────────────────────────────────────────────────

    public func act(_ request: ActRequest) async throws -> ActResponse {
        try await call(path: "act", query: actQuery(), body: request)
    }

    /// Run a task: a prompt you wrote in the AI service project
    /// (`public/tasks/<name>.md`), by name, with the values it declares. The app
    /// never sends the prompt.
    ///
    ///     let out = try await ai.task("name_item", variables: ["rarity": "rare", "level": 12])
    ///
    /// A value that does not fit what the task declares throws with status 400 and a
    /// message naming the variable; no model is called. A task whose output is
    /// `one-of` answers with one of its choices, or `ok == false` and no text when
    /// the model's answer was none of them — check `ok`.
    public func task(_ name: String, variables: [String: JSONValue] = [:]) async throws -> CompleteResponse {
        var q: [URLQueryItem] = []
        if isDevSession {
            if useDrafts { q.append(URLQueryItem(name: "tasks", value: "draft")) }
            if fakeReplies { q.append(URLQueryItem(name: "fake", value: "1")) }
        }
        return try await call(path: "task", query: q, body: TaskRequest(task: name, variables: variables))
    }

    /// A completion whose PROMPT the app supplies. A released app gets 403 from
    /// this unless the project's owner turned on "Accept prompts written in the
    /// game" — use `task` instead. It always works in a developer session.
    public func complete(_ request: CompleteRequest) async throws -> CompleteResponse {
        try await call(path: "complete", query: fakeReplies && isDevSession ? [URLQueryItem(name: "fake", value: "1")] : [], body: request)
    }

    // ── memory (ADR-078, 0.5.0) ──────────────────────────────────────────────
    //  Put `memory: UmicatMemoryOption(...)` on an ActRequest to read and store a
    //  conversation; these four manage this player's memories directly.

    /// This player's memories.
    public func memoryList() async throws -> [UmicatMemoryKey] {
        let r: MemoryListResponse = try await call(path: "memory/list", query: [], body: EmptyBody())
        return r.memories
    }

    /// What one memory holds, oldest first.
    public func memoryRead(_ key: String) async throws -> [UmicatMemoryEntry] {
        let r: MemoryReadResponse = try await call(path: "memory/read", query: [], body: MemoryKeyBody(key: key))
        return r.entries
    }

    /// Forget one memory of this player.
    public func memoryClear(_ key: String) async throws {
        let _: MemoryClearResponse = try await call(path: "memory/clear", query: [], body: MemoryKeyBody(key: key))
    }

    /// Write a fact into a memory ("The player saved the cat."); the character hears
    /// it as the game speaking. `expiresInDays`: nil keeps the memory's expiry, 0 = never.
    public func memoryWrite(_ key: String, fact: String, expiresInDays: Int? = nil) async throws {
        let _: MemoryWriteResponse = try await call(path: "memory/write", query: [],
                                                    body: MemoryWriteBody(key: key, fact: fact, expiresInDays: expiresInDays))
    }

    /// Sign in now. Normally you don't call this — `act`/`complete` sign in on
    /// demand and renew on a 401 — but it is here for warming up at launch.
    public func signIn() async throws {
        try await ensureToken(force: true)
    }

    private func actQuery() -> [URLQueryItem] {
        guard isDevSession else { return [] }
        var q: [URLQueryItem] = []
        if useDrafts { q.append(URLQueryItem(name: "playbooks", value: "draft")) }
        if fakeReplies { q.append(URLQueryItem(name: "fake", value: "1")) }
        return q
    }

    private func call<Req: Encodable, Res: Decodable>(path: String, query: [URLQueryItem], body: Req) async throws -> Res {
        try await ensureToken(force: false)
        do {
            return try await post(path: path, query: query, body: body, bearer: token)
        } catch let e as UmicatError where e.code == .unauthorized {
            // The token expired or was rejected: sign in again with one fresh
            // attestation and retry exactly once.
            try await ensureToken(force: true)
            return try await post(path: path, query: query, body: body, bearer: token)
        }
    }

    // ── sign-in ────────────────────────────────────────────────────────────

    private func ensureToken(force: Bool) async throws {
        if projectId.isEmpty {
            throw UmicatError(code: .notConfigured, status: 0, message: "call configure(projectId:) first")
        }
        if !force, token != nil, tokenExpiry.timeIntervalSinceNow > 30 { return }
        let session: SessionResponse = isDevSession ? try await devSignIn() : try await appleSignIn()
        token = session.token
        currentPlayerId = session.steamId
        tokenExpiry = Date(timeIntervalSince1970: TimeInterval(session.expiresAt) / 1000.0)
    }

    private func devSignIn() async throws -> SessionResponse {
        guard let devToken else { throw UmicatError(code: .notConfigured, status: 0, message: "no dev token") }
        return try await post(path: "dev/session", query: [], body: EmptyBody(), bearer: devToken)
    }

    private func appleSignIn() async throws -> SessionResponse {
        let nonce: NonceResponse = try await post(path: "apple/nonce", query: [], body: EmptyBody(), bearer: nil)
        let stored = UserDefaults.standard.string(forKey: keyIdDefaultsKey)
        do {
            return try await appleSession(nonce: nonce.nonce, storedKeyId: stored)
        } catch let e as UmicatError where e.code == .forbidden && stored != nil && e.message.contains("not registered") {
            // The server lost our key (or it never registered): drop it and attest fresh.
            UserDefaults.standard.removeObject(forKey: keyIdDefaultsKey)
            let fresh: NonceResponse = try await post(path: "apple/nonce", query: [], body: EmptyBody(), bearer: nil)
            return try await appleSession(nonce: fresh.nonce, storedKeyId: nil)
        }
    }

    private func appleSession(nonce: String, storedKeyId: String?) async throws -> SessionResponse {
        // Identity first, so a failure here costs no App Attest key. A fresh
        // signature every time: the service accepts each one once.
        let identity = try await identityProof()
        let signed = try await attest(nonce, storedKeyId)
        let body = AppleSessionBody(nonce: nonce, keyId: signed.keyId,
                                    attestation: signed.attestation, assertion: signed.assertion,
                                    identity: identity)
        let resp: SessionResponse = try await post(path: "apple/session", query: [], body: body, bearer: nil)
        UserDefaults.standard.set(signed.keyId, forKey: keyIdDefaultsKey)
        return resp
    }

    /// The Game Center proof for this sign-in, or nil to sign in without
    /// identity (`.none`, or the player is not signed in to Game Center — the
    /// service then applies the developer's rule for unidentified players). A
    /// signed-in player whose proof can't be fetched fails the sign-in: the
    /// service refuses a failed proof rather than downgrading it, and so do we.
    private func identityProof() async throws -> IdentityProof? {
        guard playerIdentity == .gameCenter, identityProvider.isAuthenticated else { return nil }
        do {
            return try await identityProvider.fetchProof()
        } catch let e as UmicatError {
            throw e
        } catch {
            throw UmicatError(code: .identityUnavailable, status: 0,
                              message: "could not get the Game Center identity signature: \(error.localizedDescription)")
        }
    }

    // ── HTTP ─────────────────────────────────────────────────────────────────

    private func post<Req: Encodable, Res: Decodable>(path: String, query: [URLQueryItem], body: Req, bearer: String?) async throws -> Res {
        var comps = URLComponents(url: baseURL.appendingPathComponent("ext/v1/ai-services/\(projectId)/\(path)"),
                                  resolvingAgainstBaseURL: false)!
        if !query.isEmpty { comps.queryItems = query }
        var req = URLRequest(url: comps.url!)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if let bearer { req.setValue("Bearer \(bearer)", forHTTPHeaderField: "Authorization") }
        let encoder = JSONEncoder()
        req.httpBody = try encoder.encode(body)

        let (data, response): (Data, URLResponse)
        do {
            (data, response) = try await session.data(for: req)
        } catch {
            throw UmicatError(code: .transport, status: 0, message: error.localizedDescription)
        }
        guard let http = response as? HTTPURLResponse else {
            throw UmicatError(code: .transport, status: 0, message: "no HTTP response")
        }
        guard (200..<300).contains(http.statusCode) else {
            throw UmicatError.fromStatus(http.statusCode, message: messageFrom(data) ?? "request failed", reason: reasonFrom(data))
        }
        do {
            return try JSONDecoder().decode(Res.self, from: data)
        } catch {
            throw UmicatError(code: .server, status: http.statusCode, message: "could not read the reply: \(error.localizedDescription)")
        }
    }

    private func reasonFrom(_ data: Data) -> String? {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        return obj["code"] as? String
    }

    private func messageFrom(_ data: Data) -> String? {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        return (obj["message"] as? String) ?? (obj["error"] as? String)
    }

    // ── wire types ───────────────────────────────────────────────────────────

    private struct EmptyBody: Encodable {}
    private struct MemoryKeyBody: Encodable { let key: String }
    private struct MemoryWriteBody: Encodable { let key: String; let fact: String; let expiresInDays: Int? }
    private struct MemoryListResponse: Decodable { let memories: [UmicatMemoryKey] }
    private struct MemoryReadResponse: Decodable { let entries: [UmicatMemoryEntry] }
    private struct MemoryClearResponse: Decodable { let cleared: Bool? }
    private struct MemoryWriteResponse: Decodable { let written: Bool? }
    private struct NonceResponse: Decodable { let nonce: String; let expiresAt: Int64 }
    private struct SessionResponse: Decodable { let token: String; let expiresAt: Int64; let steamId: String? }
    private struct AppleSessionBody: Encodable {
        let nonce: String
        let keyId: String
        let attestation: String?
        let assertion: String?
        let identity: IdentityProof?   // omitted from the JSON when nil
    }
}
