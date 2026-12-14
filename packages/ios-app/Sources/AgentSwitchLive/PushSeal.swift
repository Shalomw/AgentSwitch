import CryptoKit
import Foundation

/// What the Mac pushes through the relay, sealed for this phone alone (push-v2-plan.md §2.2): AES-256-GCM under the key
/// the phone made and gave its Macs (`PushKeys`), the plaintext raw DEFLATE of its JSON, the purpose bound in as AAD.
/// The relay and Apple see only the envelope. Byte for byte as the Mac's (Tests/Fixtures/push/vectors.json).
public enum PushSeal {
    /// What a sealed piece is for: the Live Activity's state, or a notification.
    public enum Purpose: String, Sendable { case live, alert }

    /// `{"v":1,"k":"<kid>","s":"<sealed>"}`: the version, the key's id, nonce ‖ ciphertext ‖ tag in standard base64.
    public struct Envelope: Codable, Equatable, Sendable {
        public let v: Int
        public let k: String
        public let s: String
        public init(v: Int = 1, k: String, s: String) { self.v = v; self.k = k; self.s = s }
    }

    public enum Failure: Error, Equatable { case version, noKey, malformed, compression }

    /// A key's id: the first 4 bytes of its SHA-256, lowercase hex.
    public static func kid(_ key: Data) -> String {
        SHA256.hash(data: key).prefix(4).map { String(format: "%02x", $0) }.joined()
    }

    static func aad(_ purpose: Purpose) -> Data { Data("agentswitch.push.v1.\(purpose.rawValue)".utf8) }

    /// Sealed as the Mac seals (the phone only opens; this is for the tests). `nonce`: 12 bytes, random when nil.
    public static func seal(_ plaintext: Data, key: Data, purpose: Purpose, nonce: Data? = nil) throws -> Envelope {
        guard let packed = try? (plaintext as NSData).compressed(using: .zlib) as Data else { throw Failure.compression }
        let box = try AES.GCM.seal(packed, using: SymmetricKey(data: key), nonce: try nonce.map { try AES.GCM.Nonce(data: $0) } ?? AES.GCM.Nonce(),
                                   authenticating: aad(purpose))
        guard let combined = box.combined else { throw Failure.malformed }
        return Envelope(k: kid(key), s: combined.base64EncodedString())
    }

    /// The plaintext, opened with whichever of `keys` the envelope names.
    public static func open(_ envelope: Envelope, keys: [Data], purpose: Purpose) throws -> Data {
        guard envelope.v == 1 else { throw Failure.version }
        guard let key = keys.first(where: { kid($0) == envelope.k }) else { throw Failure.noKey }
        guard let combined = Data(base64Encoded: envelope.s), combined.count >= 28 else { throw Failure.malformed }
        let packed = try AES.GCM.open(try AES.GCM.SealedBox(combined: combined), using: SymmetricKey(data: key), authenticating: aad(purpose))
        guard let plain = try? (packed as NSData).decompressed(using: .zlib) as Data else { throw Failure.compression }
        return plain
    }

    /// The `thread-id` and `apns-collapse-id` of a notification (§2.4): the first 16 hex digits of HMAC-SHA256 under the
    /// key — `thread.<terminal or room>`, `needs.<terminal>.<request>`, `mention.<room>.<seq>` — so nothing outside says
    /// which it is, and the same thing sounds once.
    public static func tag(_ what: String, key: Data) -> String {
        String(HMAC<SHA256>.authenticationCode(for: Data(what.utf8), using: SymmetricKey(data: key)).map { String(format: "%02x", $0) }.joined().prefix(16))
    }
}

/// The phone's permit with a relay (§2.5): the handles it makes for its Macs, and its proof to revoke them.
public enum PushHandle {
    /// What a handle lets a Mac push to.
    public enum Kind: String, Codable, Sendable { case alert, start, activity }

    /// A handle's sealed JSON, keys in this order.
    public struct Grant: Codable, Equatable, Sendable {
        public let kind: Kind
        public let token: String
        public let env: String
        public let until: Int
        public init(kind: Kind, token: String, env: String, until: Int) { self.kind = kind; self.token = token; self.env = env; self.until = until }

        /// `{"kind":…,"token":…,"env":…,"until":…}`, as the relay reads it.
        public var json: Data {
            func q(_ s: String) -> String {
                String(decoding: (try? JSONSerialization.data(withJSONObject: s, options: [.fragmentsAllowed, .withoutEscapingSlashes])) ?? Data("\"\"".utf8), as: UTF8.self)
            }
            return Data(#"{"kind":\#(q(kind.rawValue)),"token":\#(q(token)),"env":\#(q(env)),"until":\#(until)}"#.utf8)
        }
    }

    static func aad(_ phone: String) -> Data { Data("agentswitch.relay.handle.v1.\(phone)".utf8) }

    /// `h1.<phone>.<base64url(nonce ‖ AES-256-GCM(secret, JSON) ‖ tag)>`. `nonce`: 12 bytes, random when nil.
    public static func make(_ grant: Grant, phone: String, secret: Data, nonce: Data? = nil) throws -> String {
        try make(json: grant.json, phone: phone, secret: secret, nonce: nonce)
    }

    public static func make(json: Data, phone: String, secret: Data, nonce: Data? = nil) throws -> String {
        let box = try AES.GCM.seal(json, using: SymmetricKey(data: secret), nonce: try nonce.map { try AES.GCM.Nonce(data: $0) } ?? AES.GCM.Nonce(),
                                   authenticating: aad(phone))
        guard let combined = box.combined else { throw PushSeal.Failure.malformed }
        return "h1.\(phone).\(Base64URL.encode(combined))"
    }

    /// What a handle grants, opened with the permit's secret (the relay's side; the tests').
    public static func open(_ handle: String, secret: Data) throws -> (phone: String, json: Data) {
        let parts = handle.split(separator: ".", maxSplits: 2, omittingEmptySubsequences: false)
        guard parts.count == 3, parts[0] == "h1", let combined = Base64URL.decode(String(parts[2])) else { throw PushSeal.Failure.malformed }
        let phone = String(parts[1])
        let json = try AES.GCM.open(try AES.GCM.SealedBox(combined: combined), using: SymmetricKey(data: secret), authenticating: aad(phone))
        return (phone, json)
    }

    /// The proof that revokes permit `phone`: base64url(HMAC-SHA256(secret, "agentswitch.relay.revoke." + phone)).
    public static func revokeProof(phone: String, secret: Data) -> String {
        Base64URL.encode(Data(HMAC<SHA256>.authenticationCode(for: Data("agentswitch.relay.revoke.\(phone)".utf8), using: SymmetricKey(data: secret))))
    }
}

/// base64url without padding.
public enum Base64URL {
    public static func encode(_ data: Data) -> String {
        data.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }

    public static func decode(_ text: String) -> Data? {
        guard text.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }) else { return nil }
        var s = text.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        s += String(repeating: "=", count: (4 - s.count % 4) % 4)
        return Data(base64Encoded: s)
    }
}
