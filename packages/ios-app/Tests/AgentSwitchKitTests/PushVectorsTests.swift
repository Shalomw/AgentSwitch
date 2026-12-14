import AgentSwitchLive
import CryptoKit
import XCTest

/// Push v2's shared samples (`Tests/Fixtures/push/vectors.json`, push-v2-plan.md §2): what the Mac seals and the relay
/// reads, checked against the phone's own code. The relay's derivation of a phone's secret is the relay's alone and
/// not checked here.
final class PushVectorsTests: XCTestCase {
    struct Vectors: Decodable {
        struct E2E: Decodable {
            struct Case: Decodable {
                let about: String
                let key: String
                let kid: String
                let purpose: String
                let nonce: String
                let json: String
                let deflated: String
                let sealed: String
                let envelope: PushSeal.Envelope
            }
            let cases: [Case]
        }
        struct Relay: Decodable {
            struct Handles: Decodable {
                struct Case: Decodable {
                    struct Body: Decodable { let kind: String; let token: String; let env: String; let until: Int }
                    let about: String
                    let phone: String
                    let secret: String
                    let nonce: String
                    let plaintext: String
                    let body: Body
                    let handle: String
                }
                let cases: [Case]
            }
            struct Revoke: Decodable {
                struct Case: Decodable { let phone: String; let secret: String; let proof: String }
                let cases: [Case]
            }
            let handles: Handles
            let revoke: Revoke
        }
        let e2e: E2E
        let relay: Relay
    }

    static let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Fixtures/push/vectors.json")

    private func vectors() throws -> Vectors {
        try JSONDecoder().decode(Vectors.self, from: Data(contentsOf: Self.file))
    }

    private func bytes(_ base64: String, _ what: String) throws -> Data {
        try XCTUnwrap(Data(base64Encoded: base64), "\(what) is not base64")
    }

    func testTheMacsSealedPiecesOpenHere() throws {
        let cases = try vectors().e2e.cases
        XCTAssertFalse(cases.isEmpty)
        for c in cases {
            let key = try bytes(c.key, "key")
            let purpose = try XCTUnwrap(PushSeal.Purpose(rawValue: c.purpose), c.about)
            XCTAssertEqual(PushSeal.kid(key), c.kid, c.about)
            XCTAssertEqual(c.envelope.v, 1, c.about)
            XCTAssertEqual(c.envelope.k, c.kid, c.about)
            XCTAssertEqual(c.envelope.s, c.sealed, c.about)
            XCTAssertEqual(String(decoding: try PushSeal.open(c.envelope, keys: [key], purpose: purpose), as: UTF8.self), c.json, c.about)
            // Nor under the other purpose, nor another key.
            let other: PushSeal.Purpose = purpose == .live ? .alert : .live
            XCTAssertThrowsError(try PushSeal.open(c.envelope, keys: [key], purpose: other), c.about)
            XCTAssertThrowsError(try PushSeal.open(c.envelope, keys: [Data(repeating: 7, count: 32)], purpose: purpose), c.about)
        }
    }

    /// The pieces one by one: the raw DEFLATE inflates to the JSON, and AES-256-GCM of it under the nonce and the purpose
    /// is the sealed bytes, nonce first and tag last.
    func testTheSealsMakingStepByStep() throws {
        for c in try vectors().e2e.cases {
            let deflated = try bytes(c.deflated, "deflated")
            let inflated = try (deflated as NSData).decompressed(using: .zlib) as Data
            XCTAssertEqual(String(decoding: inflated, as: UTF8.self), c.json, c.about)
            let box = try AES.GCM.seal(deflated, using: SymmetricKey(data: try bytes(c.key, "key")),
                                       nonce: try AES.GCM.Nonce(data: try bytes(c.nonce, "nonce")),
                                       authenticating: Data("agentswitch.push.v1.\(c.purpose)".utf8))
            XCTAssertEqual(box.combined?.base64EncodedString(), c.sealed, c.about)
        }
    }

    /// What the phone seals itself opens as well (the compressor may choose other bytes than Node's; the JSON is the same).
    func testWhatThePhoneSealsOpens() throws {
        for c in try vectors().e2e.cases {
            let key = try bytes(c.key, "key")
            let purpose = try XCTUnwrap(PushSeal.Purpose(rawValue: c.purpose))
            let envelope = try PushSeal.seal(Data(c.json.utf8), key: key, purpose: purpose, nonce: try bytes(c.nonce, "nonce"))
            XCTAssertEqual(envelope.k, c.kid)
            XCTAssertEqual(String(decoding: try PushSeal.open(envelope, keys: [key], purpose: purpose), as: UTF8.self), c.json, c.about)
        }
    }

    func testHandlesAreTheRelaysByteForByte() throws {
        let cases = try vectors().relay.handles.cases
        XCTAssertFalse(cases.isEmpty)
        for c in cases {
            let secret = try XCTUnwrap(Base64URL.decode(c.secret), c.about)
            let nonce = try bytes(c.nonce, "nonce")
            let kind = try XCTUnwrap(PushHandle.Kind(rawValue: c.body.kind), c.about)
            let grant = PushHandle.Grant(kind: kind, token: c.body.token, env: c.body.env, until: c.body.until)
            // The phone's own JSON is the sample's plaintext, key for key.
            XCTAssertEqual(String(decoding: grant.json, as: UTF8.self), c.plaintext, c.about)
            XCTAssertEqual(try PushHandle.make(grant, phone: c.phone, secret: secret, nonce: nonce), c.handle, c.about)
            XCTAssertEqual(try PushHandle.make(json: Data(c.plaintext.utf8), phone: c.phone, secret: secret, nonce: nonce), c.handle, c.about)
            let opened = try PushHandle.open(c.handle, secret: secret)
            XCTAssertEqual(opened.phone, c.phone, c.about)
            XCTAssertEqual(String(decoding: opened.json, as: UTF8.self), c.plaintext, c.about)
            XCTAssertEqual(try JSONDecoder().decode(PushHandle.Grant.self, from: opened.json), grant, c.about)
            // Another phone's name on the same sealed bytes does not open (the phone is the AAD).
            let swapped = c.handle.replacingOccurrences(of: "h1.\(c.phone).", with: "h1.\(c.phone)x.")
            XCTAssertThrowsError(try PushHandle.open(swapped, secret: secret), c.about)
        }
    }

    func testRevokeProofs() throws {
        let cases = try vectors().relay.revoke.cases
        XCTAssertFalse(cases.isEmpty)
        for c in cases {
            let secret = try XCTUnwrap(Base64URL.decode(c.secret))
            XCTAssertEqual(PushHandle.revokeProof(phone: c.phone, secret: secret), c.proof)
        }
    }
}
