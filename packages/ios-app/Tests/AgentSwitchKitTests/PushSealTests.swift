import AgentSwitchLive
import CryptoKit
import XCTest

/// What the Mac pushes through the relay, sealed for the phone alone (push-v2-plan.md §2): sealing and opening, the keys,
/// the relay's handles. Made-up keys only.
final class PushSealTests: XCTestCase {
    private let key = Data((0..<32).map { UInt8($0) })
    private let other = Data((0..<32).map { UInt8(255 - $0) })
    private let nonce = Data((0..<12).map { UInt8(0xA0 + $0) })

    func testASealedPieceOpensWithItsKeyForItsPurposeOnly() throws {
        let json = Data(#"{"rows":[],"running":0,"waiting":0}"#.utf8)
        let envelope = try PushSeal.seal(json, key: key, purpose: .live, nonce: nonce)
        XCTAssertEqual(envelope.v, 1)
        XCTAssertEqual(envelope.k, PushSeal.kid(key))
        XCTAssertEqual(envelope.k.count, 8)
        XCTAssertEqual(Data(base64Encoded: envelope.s)?.prefix(12), nonce, "nonce ‖ ciphertext ‖ tag")
        XCTAssertEqual(try PushSeal.open(envelope, keys: [other, key], purpose: .live), json, "the key it names, among others")
        XCTAssertThrowsError(try PushSeal.open(envelope, keys: [other], purpose: .live)) { XCTAssertEqual($0 as? PushSeal.Failure, .noKey) }
        XCTAssertThrowsError(try PushSeal.open(envelope, keys: [key], purpose: .alert), "the purpose is bound in")
        XCTAssertThrowsError(try PushSeal.open(PushSeal.Envelope(v: 2, k: envelope.k, s: envelope.s), keys: [key], purpose: .live))
        var bytes = try XCTUnwrap(Data(base64Encoded: envelope.s))
        bytes[14] ^= 1
        XCTAssertThrowsError(try PushSeal.open(PushSeal.Envelope(k: envelope.k, s: bytes.base64EncodedString()), keys: [key], purpose: .live), "tampered")
    }

    /// The plaintext is raw DEFLATE (no zlib header), as Node's `deflateRawSync` writes it.
    func testThePlaintextIsRawDeflate() throws {
        let json = Data(String(repeating: #"{"a":"bbbbbbbb"}"#, count: 50).utf8)
        let envelope = try PushSeal.seal(json, key: key, purpose: .alert, nonce: nonce)
        let combined = try XCTUnwrap(Data(base64Encoded: envelope.s))
        let packed = try AES.GCM.open(try AES.GCM.SealedBox(combined: combined), using: SymmetricKey(data: key),
                                      authenticating: Data("agentswitch.push.v1.alert".utf8))
        XCTAssertLessThan(packed.count, json.count, "compressed")
        XCTAssertNotEqual(packed.first, 0x78, "no zlib header")
        // Raw DEFLATE from Node (`zlib.deflateRawSync(Buffer.from('{"ok":true}'))`).
        let fromNode = Data([0xab, 0x56, 0xca, 0xcf, 0x56, 0xb2, 0x2a, 0x29, 0x2a, 0x4d, 0xad, 0x05, 0x00])
        XCTAssertEqual(try (fromNode as NSData).decompressed(using: .zlib) as Data, Data(#"{"ok":true}"#.utf8))
    }

    /// Sealed by Node's crypto and zlib as the Mac seals (the key 0…31, the nonce A0…AB).
    func testWhatNodeSealsOpensHere() throws {
        let envelope = #"{"v":1,"k":"630dcd29","s":"oKGio6Slpqeoqaqr05U9J4f7EvrNN3nppw9ZRfjYaPjWNTRquwN/EiELTg7zDnbCKEuT4LxvfLePE8oJ4NqH+ipEMQKuDiMQKYfw56mL4CmMZSeazOpyRHY9sMUaXBxPc+wSS7uW3oplFNd1jFk4kD+cKLI0f9B77z+SE/TJulPsGaSDlv/h6Gff2ll8cSQurf4E"}"#
        let decoder = JSONDecoder()
        decoder.userInfo[LiveState.keysKey] = [key]
        let state = try decoder.decode(LiveState.self, from: Data(envelope.utf8))
        XCTAssertEqual(state.running, 1)
        XCTAssertEqual(state.roomList.first?.name, "周报 / 1")
        XCTAssertEqual(state.roomList.first?.unread, 2)
        XCTAssertEqual(PushSeal.kid(key), "630dcd29")
        XCTAssertEqual(PushSeal.tag("thread.t-1", key: key), "74f567c1871bf3be")
    }

    func testTheCardTakesASealedStateAndAPlainOne() throws {
        let state = LiveState(rows: [], running: 0, waiting: 0, rooms: [LiveState.Room(id: "r1", name: "周报", unread: 2)])
        let plain = try JSONEncoder().encode(state)
        let sealed = try JSONEncoder().encode(try PushSeal.seal(plain, key: key, purpose: .live))
        let decoder = JSONDecoder()
        decoder.userInfo[LiveState.keysKey] = [key]
        XCTAssertEqual(try decoder.decode(LiveState.self, from: sealed), state)
        XCTAssertEqual(try decoder.decode(LiveState.self, from: plain), state)
        decoder.userInfo[LiveState.keysKey] = [other]
        XCTAssertThrowsError(try decoder.decode(LiveState.self, from: sealed), "its key gone: the card keeps the one before")
        // A notification's seal is not a card's.
        decoder.userInfo[LiveState.keysKey] = [key]
        XCTAssertThrowsError(try decoder.decode(LiveState.self, from: try JSONEncoder().encode(try PushSeal.seal(plain, key: key, purpose: .alert))))
    }

    /// A notification's payload as Apple hands it to the extension: `e2e` beside `aps`.
    func testANotificationOpensFromItsPayload() throws {
        let alert = PushAlert(kind: .needsYou, title: "fix-login 等你处理", subtitle: "Claude Code", body: "Bash: make", terminal: "t-1", at: 1_765_402_400_250)
        let envelope = try PushSeal.seal(try JSONEncoder().encode(alert), key: key, purpose: .alert)
        let e2e = try XCTUnwrap(try JSONSerialization.jsonObject(with: try JSONEncoder().encode(envelope)) as? [String: Any])
        let info: [AnyHashable: Any] = ["aps": ["alert": ["title": "AgentSwitch", "body": "有新提醒"], "mutable-content": 1], "e2e": e2e]
        XCTAssertEqual(PushAlert.open(info, keys: [key]), alert)
        XCTAssertNil(PushAlert.open(info, keys: [other]), "shown as it came")
        XCTAssertNil(PushAlert.open(["aps": [:]], keys: [key]))
        let mention = #"{"kind":"mention","title":"接口联调","body":"@你 看一下","room":"r-1","seq":9,"at":1765402400250}"#
        let sealed = try JSONSerialization.jsonObject(with: try JSONEncoder().encode(try PushSeal.seal(Data(mention.utf8), key: key, purpose: .alert)))
        XCTAssertEqual(PushAlert.open(["e2e": sealed], keys: [key])?.seq, 9)
        XCTAssertNil(PushAlert.open(["e2e": sealed], keys: [key])?.mac, "a Mac before says neither")
        // The Mac it came from and the topic the message is in (lead #1662).
        let inTopic = #"{"kind":"mention","title":"接口联调","body":"@你 看一下","room":"r-1","seq":12,"topic":9,"mac":"ab12cd","at":1765402400250}"#
        let topical = try JSONSerialization.jsonObject(with: try JSONEncoder().encode(try PushSeal.seal(Data(inTopic.utf8), key: key, purpose: .alert)))
        let opened = PushAlert.open(["e2e": topical], keys: [key])
        XCTAssertEqual(opened?.topic, 9)
        XCTAssertEqual(opened?.mac, "ab12cd")
        let card = try JSONSerialization.jsonObject(with: try JSONEncoder().encode(try PushSeal.seal(Data(mention.utf8), key: key, purpose: .live)))
        XCTAssertNil(PushAlert.open(["e2e": card], keys: [key]), "a card's seal is not a notification's")
        // A turn of the user's own ended, where no card of the Mac's shows it (lead #2267): opened, its terminal for the tap.
        let result = #"{"kind":"result","title":"fix-login","subtitle":"完成了","body":"测试都过了","terminal":"t-1","mac":"ab12cd","at":1765402400250}"#
        let ended = try JSONSerialization.jsonObject(with: try JSONEncoder().encode(try PushSeal.seal(Data(result.utf8), key: key, purpose: .alert)))
        let told = PushAlert.open(["e2e": ended], keys: [key])
        XCTAssertEqual(told?.kind, .result)
        XCTAssertEqual(told?.terminal, "t-1")
        XCTAssertEqual(told?.subtitle, "完成了")
        // A kind this build does not know: what the Mac wrote all the same, not "有新提醒".
        let later = #"{"kind":"something-new","title":"标题","body":"正文","at":1765402400250}"#
        let unknown = try JSONSerialization.jsonObject(with: try JSONEncoder().encode(try PushSeal.seal(Data(later.utf8), key: key, purpose: .alert)))
        XCTAssertEqual(PushAlert.open(["e2e": unknown], keys: [key])?.kind, .other)
        XCTAssertEqual(PushAlert.open(["e2e": unknown], keys: [key])?.body, "正文")
    }

    func testAKeyPutAsideStillOpensForSevenDays() {
        let start = Date(timeIntervalSince1970: 1_765_000_000)
        var keys = PushKeys(current: key)
        keys.rotate(now: start, to: other)
        XCTAssertEqual(keys.current, other)
        XCTAssertEqual(keys.all(now: start.addingTimeInterval(6 * 86_400)), [other, key])
        XCTAssertEqual(keys.all(now: start.addingTimeInterval(7 * 86_400)), [other])
        let third = Data(repeating: 7, count: 32)
        keys.rotate(now: start.addingTimeInterval(8 * 86_400), to: third)
        XCTAssertEqual(keys.old.map(\.key), [other], "the one older than a week is gone")
        XCTAssertEqual(PushKeys.fresh().count, 32)
        XCTAssertNotEqual(PushKeys.fresh(), PushKeys.fresh())
    }

    func testTagsSayNothingOfWhatTheyTag() {
        let a = PushSeal.tag("thread.t-1", key: key)
        XCTAssertEqual(a.count, 16)
        XCTAssertTrue(a.allSatisfy(\.isHexDigit))
        XCTAssertEqual(a, PushSeal.tag("thread.t-1", key: key))
        XCTAssertNotEqual(a, PushSeal.tag("thread.t-2", key: key))
        XCTAssertNotEqual(a, PushSeal.tag("thread.t-1", key: other))
    }

    func testAHandleGrantsWhatThePhoneSaysAndOnlyWithItsSecret() throws {
        let secret = Data(repeating: 9, count: 32)
        let grant = PushHandle.Grant(kind: .activity, token: "ab12", env: "sandbox", until: 1_767_000_000)
        XCTAssertEqual(String(decoding: grant.json, as: UTF8.self), #"{"kind":"activity","token":"ab12","env":"sandbox","until":1767000000}"#)
        let handle = try PushHandle.make(grant, phone: "1AAAA", secret: secret, nonce: nonce)
        XCTAssertTrue(handle.hasPrefix("h1.1AAAA."))
        XCTAssertFalse(handle.contains("=") || handle.contains("+") || handle.contains("/"))
        let opened = try PushHandle.open(handle, secret: secret)
        XCTAssertEqual(opened.phone, "1AAAA")
        XCTAssertEqual(try JSONDecoder().decode(PushHandle.Grant.self, from: opened.json), grant)
        XCTAssertThrowsError(try PushHandle.open(handle, secret: Data(repeating: 8, count: 32)))
        XCTAssertThrowsError(try PushHandle.open(handle.replacingOccurrences(of: "h1.1AAAA.", with: "h1.1AAAB."), secret: secret), "bound to its phone")
        XCTAssertEqual(PushHandle.revokeProof(phone: "1AAAA", secret: secret),
                       Base64URL.encode(Data(HMAC<SHA256>.authenticationCode(for: Data("agentswitch.relay.revoke.1AAAA".utf8), using: SymmetricKey(data: secret)))))
    }

    func testBase64URL() {
        let data = Data([0xfb, 0xff, 0xfe, 0x01])
        XCTAssertEqual(Base64URL.encode(data), "-__-AQ")
        XCTAssertEqual(Base64URL.decode("-__-AQ"), data)
        XCTAssertNil(Base64URL.decode("a+b"))
    }
}
