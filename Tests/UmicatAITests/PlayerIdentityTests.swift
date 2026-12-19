import XCTest
@testable import UmicatAI

// ── fakes ────────────────────────────────────────────────────────────────────

/// A stand-in for Game Center: every fetch returns a new salt/signature/timestamp,
/// as the real one does.
final class FakeIdentityProvider: PlayerIdentityProvider {
    var isAuthenticated: Bool
    var error: Error?
    private(set) var fetches = 0

    init(authenticated: Bool, error: Error? = nil) { self.isAuthenticated = authenticated; self.error = error }

    func fetchProof() async throws -> IdentityProof {
        fetches += 1
        if let error { throw error }
        return IdentityProof(playerId: "T:_player1",
                             publicKeyUrl: "https://static.gc.apple.com/public-key/gc-prod-10.cer",
                             signature: Data("sig-\(fetches)".utf8).base64EncodedString(),
                             salt: Data("salt-\(fetches)".utf8).base64EncodedString(),
                             timestamp: 1_766_000_000_000 + UInt64(fetches))
    }
}

/// Records every request and answers with a scripted handler.
final class StubURLProtocol: URLProtocol {
    struct Seen { let path: String; let body: [String: Any] }
    static var handler: ((URLRequest, [String: Any]) -> (Int, [String: Any]))?
    static var seen: [Seen] = []

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        let body = Self.readBody(request)
        Self.seen.append(Seen(path: request.url!.path, body: body))
        let (status, json) = Self.handler!(request, body)
        let resp = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil,
                                   headerFields: ["Content-Type": "application/json"])!
        client?.urlProtocol(self, didReceive: resp, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: try! JSONSerialization.data(withJSONObject: json))
        client?.urlProtocolDidFinishLoading(self)
    }

    /// URLSession hands a URLProtocol the body as a stream, not httpBody.
    private static func readBody(_ request: URLRequest) -> [String: Any] {
        var data = request.httpBody ?? Data()
        if data.isEmpty, let stream = request.httpBodyStream {
            stream.open(); defer { stream.close() }
            var buf = [UInt8](repeating: 0, count: 4096)
            while stream.hasBytesAvailable {
                let n = stream.read(&buf, maxLength: buf.count)
                if n <= 0 { break }
                data.append(buf, count: n)
            }
        }
        return (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
    }
}

// ── tests ────────────────────────────────────────────────────────────────────

final class PlayerIdentityTests: XCTestCase {

    private var projectId = ""

    override func setUp() {
        projectId = "svc-test-\(UUID().uuidString)"
        StubURLProtocol.seen = []
        StubURLProtocol.handler = nil
    }

    override func tearDown() {
        UserDefaults.standard.removeObject(forKey: "ai.umicat.appattest.keyId.\(projectId)")
    }

    /// A client wired to the stub HTTP layer, a fake App Attest, and `provider`.
    private func client(_ identity: PlayerIdentity, _ provider: FakeIdentityProvider) -> UmicatAI {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StubURLProtocol.self]
        return UmicatAI(projectId: projectId, baseURL: URL(string: "https://api.test")!,
                        session: URLSession(configuration: config), playerIdentity: identity,
                        identityProvider: provider,
                        attest: { _, keyId in
                            AppAttestProvider.Signed(keyId: keyId ?? "key-1",
                                                     attestation: keyId == nil ? "att" : nil,
                                                     assertion: keyId == nil ? nil : "asr")
                        })
    }

    /// A service that signs in (steamId depends on whether identity came) and
    /// answers act; `actStatuses` scripts the act replies in order.
    private func serve(actStatuses: [Int] = [200], sessionStatus: Int = 200, sessionMessage: String = "",
                       actTruncated: Bool = false, actExtra: [String: Any] = [:]) {
        var acts = actStatuses
        var sessions = 0
        StubURLProtocol.handler = { req, body in
            let path = req.url!.path
            if path.hasSuffix("/apple/nonce") {
                return (200, ["nonce": "n-\(sessions)", "expiresAt": 9_999_999_999_999])
            }
            if path.hasSuffix("/apple/session") {
                sessions += 1
                if sessionStatus != 200 { return (sessionStatus, ["message": sessionMessage]) }
                let who = (body["identity"] as? [String: Any]).map { "gc:\($0["playerId"]!)" } ?? "anon:apple:abc"
                return (200, ["token": "tok-\(sessions)", "expiresAt": 9_999_999_999_999, "steamId": who])
            }
            if path.hasSuffix("/act") {
                let status = acts.isEmpty ? 200 : acts.removeFirst()
                var reply: [String: Any] = ["ok": true, "say": "hi"]
                if actTruncated { reply["truncated"] = true }
                for (k, v) in actExtra { reply[k] = v }
                return status == 200 ? (200, reply) : (status, ["message": "expired"])
            }
            if path.hasSuffix("/memory/list") {
                return (200, ["memories": [["key": "npc:mira", "chars": 153, "entries": 2, "expiresAt": NSNull(), "updatedAt": "2026-12-18T20:05:00Z"]]])
            }
            if path.hasSuffix("/memory/read") {
                return (200, ["key": body["key"] ?? "", "entries": [["kind": "fact", "content": ["fact": "The player saved the cat."], "at": "2026-12-18T20:05:00Z"]]])
            }
            if path.hasSuffix("/memory/clear") { return (200, ["cleared": true, "entries": 2]) }
            if path.hasSuffix("/memory/write") {
                if (body["key"] as? String) == "refuse" {
                    return (403, ["message": "memory needs a signed-in player", "code": "memory_needs_player"])
                }
                return (200, ["written": true])
            }
            return (404, ["message": "no route \(path)"])
        }
    }

    private var sessionBodies: [[String: Any]] {
        StubURLProtocol.seen.filter { $0.path.hasSuffix("/apple/session") }.map(\.body)
    }

    func testGameCenterAttachesIdentityWithWireNamesAndTypes() async throws {
        let gc = FakeIdentityProvider(authenticated: true)
        let ai = client(.gameCenter, gc)
        serve()

        try await ai.signIn()

        XCTAssertEqual(sessionBodies.count, 1)
        let id = try XCTUnwrap(sessionBodies[0]["identity"] as? [String: Any])
        XCTAssertEqual(Set(id.keys), ["type", "playerId", "publicKeyUrl", "signature", "salt", "timestamp"])
        XCTAssertEqual(id["type"] as? String, "gamecenter")
        XCTAssertEqual(id["playerId"] as? String, "T:_player1")
        XCTAssertEqual(id["publicKeyUrl"] as? String, "https://static.gc.apple.com/public-key/gc-prod-10.cer")
        XCTAssertEqual(id["signature"] as? String, Data("sig-1".utf8).base64EncodedString())
        XCTAssertEqual(id["salt"] as? String, Data("salt-1".utf8).base64EncodedString())
        // A JSON number, not a string.
        let ts = try XCTUnwrap(id["timestamp"] as? NSNumber)
        XCTAssertFalse(id["timestamp"] is String)
        XCTAssertEqual(ts.uint64Value, 1_766_000_000_001)
        // The App Attest fields are still there.
        XCTAssertEqual(sessionBodies[0]["keyId"] as? String, "key-1")
        XCTAssertEqual(sessionBodies[0]["attestation"] as? String, "att")
        XCTAssertEqual(ai.currentPlayerId, "gc:T:_player1")
    }

    func testNoneSendsNoIdentityAndNeverTouchesGameCenter() async throws {
        let gc = FakeIdentityProvider(authenticated: true)
        let ai = client(.none, gc)
        serve()

        try await ai.signIn()

        XCTAssertNil(sessionBodies[0]["identity"])
        XCTAssertFalse(sessionBodies[0].keys.contains("identity"))
        XCTAssertEqual(gc.fetches, 0)
        XCTAssertEqual(ai.currentPlayerId, "anon:apple:abc")
    }

    func testDefaultIsNone() {
        XCTAssertEqual(UmicatAI(projectId: "x").playerIdentity, .none)
    }

    func testNotAuthenticatedSignsInWithoutIdentity() async throws {
        let gc = FakeIdentityProvider(authenticated: false)
        let ai = client(.gameCenter, gc)
        serve()

        try await ai.signIn()

        XCTAssertFalse(sessionBodies[0].keys.contains("identity"))
        XCTAssertEqual(gc.fetches, 0)
        XCTAssertEqual(ai.currentPlayerId, "anon:apple:abc")
    }

    func testReSignInAfter401FetchesFreshSignature() async throws {
        let gc = FakeIdentityProvider(authenticated: true)
        let ai = client(.gameCenter, gc)
        serve(actStatuses: [200, 401, 200])

        _ = try await ai.act(ActRequest(playbook: "p"))   // signs in, act ok
        let reply = try await ai.act(ActRequest(playbook: "p"))   // 401 → re-sign → retry ok
        XCTAssertEqual(reply.say, "hi")

        XCTAssertEqual(gc.fetches, 2)
        XCTAssertEqual(sessionBodies.count, 2)
        let first = try XCTUnwrap(sessionBodies[0]["identity"] as? [String: Any])
        let second = try XCTUnwrap(sessionBodies[1]["identity"] as? [String: Any])
        XCTAssertNotEqual(first["salt"] as? String, second["salt"] as? String)
        XCTAssertNotEqual(first["signature"] as? String, second["signature"] as? String)
        XCTAssertNotEqual((first["timestamp"] as? NSNumber), (second["timestamp"] as? NSNumber))
        // The second sign-in asserts with the stored key instead of attesting again.
        XCTAssertEqual(sessionBodies[1]["assertion"] as? String, "asr")
    }

    func testSignatureFailureFailsSignInInsteadOfDroppingIdentity() async throws {
        struct GKFailure: Error {}
        let gc = FakeIdentityProvider(authenticated: true, error: GKFailure())
        let ai = client(.gameCenter, gc)
        serve()

        do {
            try await ai.signIn()
            XCTFail("sign-in should fail")
        } catch let e as UmicatError {
            XCTAssertEqual(e.code, .identityUnavailable)
            XCTAssertTrue(e.message.contains("Game Center"), e.message)
        }
        XCTAssertTrue(sessionBodies.isEmpty, "no anonymous session may be sent in its place")
        XCTAssertNil(ai.currentPlayerId)
    }

    func testServerRefusalForUnidentifiedPlayerSurfacesItsMessage() async throws {
        let gc = FakeIdentityProvider(authenticated: false)
        let ai = client(.gameCenter, gc)
        let sentence = "this game needs players to sign in to Game Center to use its AI"
        serve(sessionStatus: 403, sessionMessage: sentence)

        do {
            try await ai.signIn()
            XCTFail("sign-in should fail")
        } catch let e as UmicatError {
            XCTAssertEqual(e.code, .forbidden)
            XCTAssertEqual(e.status, 403)
            XCTAssertEqual(e.message, sentence)
        }
    }

    // MARK: request options and reply flags

    func testDepthAndCapGoOutInOptionsAndTruncatedComesBack() async throws {
        serve(actTruncated: true)
        let ai = client(.none, FakeIdentityProvider(authenticated: false))
        let r = try await ai.act(ActRequest(playbook: "p", options: UmicatOptions(maxTokens: 50, depth: "complex")))
        let act = StubURLProtocol.seen.last { $0.path.hasSuffix("/act") }!.body
        let opts = act["options"] as! [String: Any]
        XCTAssertEqual(opts["depth"] as? String, "complex")
        XCTAssertEqual(opts["maxTokens"] as? Int, 50)
        XCTAssertEqual(r.truncated, true)
    }

    func testNoDepthNoCapSendsNeitherAndAWholeReplyIsNotTruncated() async throws {
        serve()
        let ai = client(.none, FakeIdentityProvider(authenticated: false))
        let r = try await ai.act(ActRequest(playbook: "p", options: UmicatOptions(temperature: 0.5)))
        let opts = StubURLProtocol.seen.last { $0.path.hasSuffix("/act") }!.body["options"] as! [String: Any]
        XCTAssertNil(opts["depth"])
        XCTAssertNil(opts["maxTokens"])
        XCTAssertNil(r.truncated)
    }

    // MARK: arg limits and required actions

    func testLimitsAndRequiredGoOutAndRejectedAndMissingComeBack() async throws {
        serve(actExtra: [
            "rejected": [["name": "set_mood", "args": ["trust": 140], "reason": "trust must be at most 100"]],
            "missing": ["set_mood"],
        ])
        let ai = client(.none, FakeIdentityProvider(authenticated: false))
        let r = try await ai.act(ActRequest(playbook: "p", actions: [
            UmicatActionDef(name: "wave", args: ["at": "string"]),
            UmicatActionDef(name: "set_mood", args: ["trust": "integer", "note": "string"], required: true,
                            argLimits: ["trust": UmicatArgSpec(min: 0, max: 100),
                                        "emotion": UmicatArgSpec(oneOf: [.string("CALM"), .string("ANGRY")])]),
        ]))
        let sent = StubURLProtocol.seen.last { $0.path.hasSuffix("/act") }!.body["actions"] as! [[String: Any]]
        XCTAssertNil(sent[0]["required"])
        XCTAssertEqual((sent[0]["args"] as! [String: Any])["at"] as? String, "string")
        XCTAssertEqual(sent[1]["required"] as? Bool, true)
        let args = sent[1]["args"] as! [String: Any]
        let trust = args["trust"] as! [String: Any]
        XCTAssertEqual(trust["type"] as? String, "integer")
        XCTAssertEqual(trust["max"] as? Double, 100)
        let emotion = args["emotion"] as! [String: Any]
        XCTAssertEqual(emotion["enum"] as? [String], ["CALM", "ANGRY"])
        XCTAssertNil(emotion["type"])
        XCTAssertEqual(args["note"] as? String, "string")

        XCTAssertEqual(r.rejected?.first?.name, "set_mood")
        XCTAssertEqual(r.rejected?.first?.args, .object(["trust": .integer(140)]))
        XCTAssertEqual(r.rejected?.first?.reason, "trust must be at most 100")
        XCTAssertEqual(r.missing, ["set_mood"])
    }

    func testAPlainReplyHasNoRejectedOrMissing() async throws {
        serve()
        let ai = client(.none, FakeIdentityProvider(authenticated: false))
        let r = try await ai.act(ActRequest(playbook: "p"))
        XCTAssertNil(r.rejected)
        XCTAssertNil(r.missing)
    }

    // MARK: memory (0.5.0)

    func testTheMemoryOptionGoesOutAndItsResultComesBack() async throws {
        serve(actExtra: ["memory": ["attachedChars": 120, "stored": true]])
        let ai = client(.none, FakeIdentityProvider(authenticated: false))
        let r = try await ai.act(ActRequest(playbook: "p",
                                            memory: UmicatMemoryOption(key: "npc:mira", readMaxChars: 4000, write: true)))
        let mem = StubURLProtocol.seen.last { $0.path.hasSuffix("/act") }!.body["memory"] as! [String: Any]
        XCTAssertEqual(mem["key"] as? String, "npc:mira")
        XCTAssertEqual((mem["read"] as? [String: Any])?["maxChars"] as? Int, 4000)
        XCTAssertEqual(mem["write"] as? Bool, true)
        XCTAssertNil(mem["expiresInDays"])
        XCTAssertEqual(r.memory?.attachedChars, 120)
        XCTAssertEqual(r.memory?.stored, true)
    }

    func testACallWithoutMemorySendsNone() async throws {
        serve()
        let ai = client(.none, FakeIdentityProvider(authenticated: false))
        let r = try await ai.act(ActRequest(playbook: "p"))
        XCTAssertNil(StubURLProtocol.seen.last { $0.path.hasSuffix("/act") }!.body["memory"])
        XCTAssertNil(r.memory)
    }

    func testTheFourMemoryCalls() async throws {
        serve()
        let ai = client(.none, FakeIdentityProvider(authenticated: false))
        let keys = try await ai.memoryList()
        XCTAssertEqual(keys.first?.key, "npc:mira")
        XCTAssertEqual(keys.first?.entries, 2)
        let entries = try await ai.memoryRead("npc:mira")
        XCTAssertEqual(entries.first?.kind, "fact")
        XCTAssertEqual(entries.first?.content, .object(["fact": .string("The player saved the cat.")]))
        XCTAssertEqual(StubURLProtocol.seen.last { $0.path.hasSuffix("/memory/read") }!.body["key"] as? String, "npc:mira")
        try await ai.memoryClear("npc:mira")
        try await ai.memoryWrite("npc:mira", fact: "x", expiresInDays: 0)
        let w = StubURLProtocol.seen.last { $0.path.hasSuffix("/memory/write") }!.body
        XCTAssertEqual(w["fact"] as? String, "x")
        XCTAssertEqual(w["expiresInDays"] as? Int, 0)
    }

    func testTheServicesReasonRidesOnTheError() async throws {
        serve()
        let ai = client(.none, FakeIdentityProvider(authenticated: false))
        do {
            try await ai.memoryWrite("refuse", fact: "x")
            XCTFail("expected a refusal")
        } catch let e as UmicatError {
            XCTAssertEqual(e.code, .forbidden)
            XCTAssertEqual(e.reason, "memory_needs_player")
        }
    }
}
