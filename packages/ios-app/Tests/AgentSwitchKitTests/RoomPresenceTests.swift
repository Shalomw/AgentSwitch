import XCTest
@testable import AgentSwitchKit

/// #1045: the faces under a room's name with what each is at, and who is answering now (as the Mac's #543).
final class RoomPresenceTests: XCTestCase {
    private func seat(_ json: String) throws -> RoomSeat { try JSONDecoder().decode(RoomSeat.self, from: Data(json.utf8)) }

    func testWhoIsAnswering() throws {
        let working = try seat(#"{"handle":"a","kind":"session","state":"busy"}"#)
        XCTAssertTrue(working.answering)
        XCTAssertEqual(working.dot, .spinner)
        XCTAssertFalse(try seat(#"{"handle":"b","kind":"session","state":"busy","elsewhere":true}"#).answering, "at another room's work")
        XCTAssertFalse(try seat(#"{"handle":"c","kind":"session","state":"busy","compacting":true}"#).answering)
        let retrying = try seat(#"{"handle":"d","kind":"session","state":"busy","retrying":{"attempt":2}}"#)
        XCTAssertFalse(retrying.answering)
        XCTAssertTrue(retrying.retrying)
        XCTAssertFalse(try seat(#"{"handle":"d2","kind":"session","state":"busy","retrying":null}"#).retrying)
        let failed = try seat(#"{"handle":"e","kind":"session","state":"idle","failed":{"at":1,"line":"429 rate limited"}}"#)
        XCTAssertEqual(failed.failedLine, "429 rate limited")
        XCTAssertEqual(failed.dot, .red)
        XCTAssertFalse(try seat(#"{"handle":"f","kind":"session","state":"busy","left":5}"#).answering, "gone from the room")
        XCTAssertFalse(try seat(#"{"handle":"you","kind":"user","state":"busy"}"#).answering)
        XCTAssertEqual(try seat(#"{"handle":"g","kind":"session","state":"waiting"}"#).dot, .amber)
        XCTAssertEqual(try seat(#"{"handle":"h","kind":"session","state":"idle","left":5}"#).dot, .ended)
    }

    func testTheStripAndTheTypingOfARoom() throws {
        let json = """
        {"room":{"id":"r","name":"n","paused":%@},"seats":[
          {"handle":"you","kind":"user"},
          {"handle":"idle1","kind":"session","state":"idle"},
          {"handle":"busy1","kind":"session","state":"busy"},
          {"handle":"asks","kind":"session","state":"waiting"},
          {"handle":"gone","kind":"session","state":"busy","left":3},
          {"handle":"busy2","kind":"session","state":"busy"}],"messages":[]}
        """
        let room = try JSONDecoder().decode(RoomDetail.self, from: Data(String(format: json, "false").utf8))
        XCTAssertEqual(room.strip.map(\.handle), ["asks", "busy1", "busy2", "idle1"])
        XCTAssertEqual(room.typing.map(\.handle), ["busy1", "busy2"])
        let paused = try JSONDecoder().decode(RoomDetail.self, from: Data(String(format: json, "true").utf8))
        XCTAssertEqual(paused.typing, [])
    }

    func testTheLine() {
        XCTAssertNil(RoomTyping.line([]))
        XCTAssertEqual(RoomTyping.line(["a"]), "@a 正在输入…")
        XCTAssertEqual(RoomTyping.line(["a", "b", "c"]), "@a、@b、@c 都在输入…")
        XCTAssertEqual(RoomTyping.line(["a", "b", "c", "d"]), "@a、@b 等 4 人都在输入…")
    }
}
