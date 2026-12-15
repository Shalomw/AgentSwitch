import AgentSwitchLive
import AgentSwitchLiveUI
import XCTest

/// A room's message for you pushed by the Mac to the card in place of a banner (lead #1947, user #1941): one update
/// with the message in its state, sealed as the Mac seals a card, then one without it. Opened here as the widget opens
/// an update's `content-state`, it is the message's state — the island and the lock screen show the message by itself —
/// and the one after is the list again. The key, the nonce and the state are the shared samples' (`push/vectors.json`,
/// `live-state/message.json`); made-up rooms and members only.
final class LiveMessagePushTests: XCTestCase {
    private static let fixtures = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Fixtures")

    private struct Vectors: Decodable {
        struct E2E: Decodable {
            struct Case: Decodable { let key: String; let nonce: String; let purpose: String }
            let cases: [Case]
        }
        let e2e: E2E
    }

    private struct Sample: Decodable { let state: String }

    /// The sample's card key and nonce (purpose live).
    private func liveKey() throws -> (key: Data, nonce: Data) {
        let vectors = try JSONDecoder().decode(Vectors.self, from: Data(contentsOf: Self.fixtures.appendingPathComponent("push/vectors.json")))
        let live = try XCTUnwrap(vectors.e2e.cases.first { $0.purpose == "live" })
        return (try XCTUnwrap(Data(base64Encoded: live.key)), try XCTUnwrap(Data(base64Encoded: live.nonce)))
    }

    /// What APNs hands ActivityKit: `aps.content-state` the sealed card, beside the update's alert.
    private func update(_ state: Data, key: Data, nonce: Data) throws -> Data {
        let envelope = try JSONSerialization.jsonObject(with: try JSONEncoder().encode(try PushSeal.seal(state, key: key, purpose: .live, nonce: nonce)))
        let aps: [String: Any] = ["timestamp": 1_765_402_400, "event": "update", "content-state": envelope,
                                  "alert": ["title": "AgentSwitch", "body": "有新消息"]]
        return try JSONSerialization.data(withJSONObject: ["aps": aps])
    }

    /// The card as the widget reads it from an update.
    private func card(_ payload: Data, keys: [Data]) throws -> LiveState {
        let aps = try XCTUnwrap(try XCTUnwrap(JSONSerialization.jsonObject(with: payload) as? [String: Any])["aps"] as? [String: Any])
        let decoder = JSONDecoder()
        decoder.userInfo[LiveState.keysKey] = keys
        return try decoder.decode(LiveState.self, from: try JSONSerialization.data(withJSONObject: try XCTUnwrap(aps["content-state"])))
    }

    func testAMessagePushedToTheCardIsShownByItselfThenTheListAgain() throws {
        let (key, nonce) = try liveKey()
        let sample = try JSONDecoder().decode(Sample.self, from: Data(contentsOf: Self.fixtures.appendingPathComponent("live-state/message.json")))
        let plain = try JSONDecoder().decode(LiveState.self, from: Data(sample.state.utf8))
        let message = try XCTUnwrap(plain.message, "the sample has a message on show")

        // The update with the message: the message's state, on the island and on the lock screen alike.
        let shown = try card(try update(Data(sample.state.utf8), key: key, nonce: nonce), keys: [key])
        XCTAssertEqual(shown, plain)
        XCTAssertEqual(shown.phase, .message)
        XCTAssertEqual(shown.message?.id, message.id)
        XCTAssertEqual(shown.message?.last?.text, message.last?.text)
        XCTAssertEqual(LiveLook.word(shown), "Message")
        XCTAssertEqual(shown.face, message.last?.face, "beside the camera: who said it")

        // Six seconds on, the same without it: the list again.
        let after = LiveState(rows: plain.rows, running: plain.running, waiting: plain.waiting, classic: plain.classic, rooms: plain.roomList)
        let back = try card(try update(try JSONEncoder().encode(after), key: key, nonce: nonce), keys: [key])
        XCTAssertNil(back.message)
        XCTAssertNotEqual(back.phase, .message)
        XCTAssertNotEqual(LiveLook.word(back), "Message")

        // Under a key the phone has not: not read (the card keeps what it showed).
        XCTAssertThrowsError(try card(try update(Data(sample.state.utf8), key: key, nonce: nonce), keys: [Data(repeating: 7, count: 32)]))
    }
}
