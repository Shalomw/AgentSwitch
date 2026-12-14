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

    func testATurnIsFromWhatItWasLastAsked() {
        let items = [RecordItem(id: "1", kind: .user, text: "first"), RecordItem(id: "2", kind: .answer, text: "a"),
                     RecordItem(id: "3", kind: .user, text: "second"), RecordItem(id: "4", kind: .work), RecordItem(id: "5", kind: .answer, text: "b")]
        XCTAssertEqual(RoomTurn.last(items).map(\.id), ["3", "4", "5"])
        let none = (1...8).map { RecordItem(id: "\($0)", kind: .answer) }
        XCTAssertEqual(RoomTurn.last(none).map(\.id), ["3", "4", "5", "6", "7", "8"])
        XCTAssertEqual(RoomTurn.last([]).count, 0)
    }

    func testOneTerminalIsRead() async throws {
        let transport = FakeTransport { req, _ in
            (json(["terminal": ["id": "t 1", "harness": "codex", "cwd": "/w", "mode": "manual", "name": "x", "customName": false, "status": "working",
                                "cols": 80, "rows": 24, "createdAt": 1, "lastOutputAt": 2, "agentSessionId": "s1", "forked": false, "permissions": []]]),
             httpResponse(req.url))
        }
        let api = AgentSwitchAPI(endpoints: FixedEndpoint(APIEndpoint(host: "192.168.1.5", port: 4713, kind: .lan)), transport: transport, token: "tok")
        let t = try await api.terminal("t 1")
        XCTAssertEqual(t.agentSessionId, "s1")
        XCTAssertEqual(t.status, .working)
        XCTAssertEqual(transport.requests.map { $0.url?.path }, ["/terminals/t 1"])
    }

    func testRetryGoesOnlyOnTheFailureItWasPressedOn() throws {
        func seat(_ extra: String) throws -> RoomSeat {
            try JSONDecoder().decode(RoomSeat.self, from: Data(#"{"handle":"a","kind":"session","terminal":"t1","state":"idle"\#(extra)}"#.utf8))
        }
        func terminal(_ status: TerminalStatus, session: String? = "s1", id: String = "t1") -> TerminalInfo {
            TerminalInfo(id: id, harness: "codex", cwd: "/w", name: "a", status: status, createdAt: 0, lastOutputAt: 0, agentSessionId: session)
        }
        let failed = try seat(#","failed":{"at":7,"line":"529"}"#)
        XCTAssertEqual(failed.failedAt, 7)
        let pressed = RoomTurn.Failure(terminal: "t1", session: "s1", at: 7)
        XCTAssertTrue(RoomTurn.mayRetry(pressed, seat: failed, terminal: terminal(.idle)))
        XCTAssertFalse(RoomTurn.mayRetry(pressed, seat: failed, terminal: terminal(.working)), "at work again")
        XCTAssertFalse(RoomTurn.mayRetry(pressed, seat: failed, terminal: terminal(.idle, session: "s2")), "another session")
        XCTAssertFalse(RoomTurn.mayRetry(pressed, seat: failed, terminal: terminal(.idle, id: "t2")), "another terminal")
        XCTAssertFalse(RoomTurn.mayRetry(pressed, seat: try seat(#","failed":{"at":9,"line":"529"}"#), terminal: terminal(.idle)), "a later failure")
        XCTAssertFalse(RoomTurn.mayRetry(pressed, seat: try seat(""), terminal: terminal(.idle)), "no longer failed")
        XCTAssertFalse(RoomTurn.mayRetry(pressed, seat: try seat(#","left":5,"failed":{"at":7,"line":"529"}"#), terminal: terminal(.idle)), "gone from the room")
        XCTAssertFalse(RoomTurn.mayRetry(pressed, seat: nil, terminal: terminal(.idle)))
    }
}
