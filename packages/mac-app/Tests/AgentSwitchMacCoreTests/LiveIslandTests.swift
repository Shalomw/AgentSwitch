import XCTest
@testable import AgentSwitchMacCore

/// What the Mac's island shows and what drops it (user #2235, #2237, #2240; lead #2241): a terminal a room's message set
/// going is the room's line's, with no row of its own unless it waits for you; only a terminal waiting for you, the end of
/// a turn you set going in a terminal, and a room's message for you drop the card and sound. Made-up names only.
final class LiveIslandTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    private func row(_ id: String, forRoom: String? = nil, needsYou: Bool = false) -> LiveSnapshot.Row {
        .init(id: id, title: "t \(id)", step: "Bash: ls", startedAt: t0 - 30, needsYou: needsYou,
              ask: needsYou ? .decide(id: "a-\(id)", tool: "Bash", target: "ls", place: "~") : nil, forRoom: forRoom)
    }

    private func room(working: Int) -> LiveSnapshot.RoomLine {
        .init(id: "r1", name: "Launch", working: working, last: .init(seq: 1, from: "beta", text: "on it", at: t0 - 100))
    }

    func testDecodesForRoomAndByRoom() throws {
        let json = #"""
        {"rows":[
          {"kind":"terminal","id":"t1","title":"a","step":"s","startedAt":1,"needsYou":false,"forRoom":"r1"},
          {"kind":"terminal","id":"t2","title":"b","step":"s","startedAt":1,"needsYou":false},
          {"kind":"terminal","id":"t3","title":"c","step":"s","startedAt":1,"needsYou":true,"forRoom":"r1","ask":{"id":"q1","tool":"Bash","target":"rm x","where":"~"}},
          {"kind":"terminal","id":"t4","title":"d","step":"s","startedAt":1,"needsYou":false,"forRoom":""}
        ],"running":3,"waiting":1,
        "ended":[{"kind":"terminal","id":"t5","title":"e","line":"x","ok":false,"at":900,"byRoom":true},
                 {"kind":"terminal","id":"t6","title":"f","line":"y","ok":true,"at":800}],"now":1000}
        """#
        let s = try JSONDecoder().decode(LiveSnapshot.self, from: Data(json.utf8))
        XCTAssertEqual(s.rows.map(\.forRoom), ["r1", nil, "r1", nil])
        XCTAssertEqual(s.ended.map(\.byRoom), [true, false])
        XCTAssertEqual(s.running, 3)
        XCTAssertEqual(s.waiting, 1)

        let island = s.island
        XCTAssertEqual(island.rows.map(\.id), ["t2", "t3", "t4"])
        XCTAssertEqual(island.running, 2)
        XCTAssertEqual(island.waiting, 1)
        XCTAssertEqual(island.ended, s.ended)
    }

    func testNothingLeftOutIsTheSame() {
        let s = LiveSnapshot(rows: [row("t1"), row("t2", forRoom: "r1", needsYou: true)], now: t0)
        XCTAssertEqual(s.island, s)
    }

    func testARoomsTurnIsItsLineNotARow() {
        var p = LivePresenter()
        p.receive(LiveSnapshot(rows: [], now: t0), at: t0)
        let cue = p.receive(LiveSnapshot(rows: [row("t1", forRoom: "r1")], now: t0 + 1, rooms: [room(working: 1)]), at: t0 + 1)
        XCTAssertNil(cue)
        XCTAssertNil(p.opener)
        XCTAssertTrue(p.visible)
        XCTAssertEqual(p.cardRows, [])
        XCTAssertEqual(p.snapshot?.running, 0)
        XCTAssertEqual(p.trail, .chat(unread: 0))
        XCTAssertEqual(p.look, .busy)
    }

    func testYourOwnTerminalBesideARoomsKeepsItsRow() {
        var p = LivePresenter()
        p.receive(LiveSnapshot(rows: [row("t1", forRoom: "r1"), row("t2")], now: t0, rooms: [room(working: 1)]), at: t0)
        XCTAssertEqual(p.cardRows.map(\.id), ["t2"])
        XCTAssertEqual(p.trail, .word("Busy", waiting: false))
    }

    func testARoomsTurnWaitingForYouDropsTheCard() {
        var p = LivePresenter()
        p.receive(LiveSnapshot(rows: [row("t1", forRoom: "r1")], now: t0, rooms: [room(working: 1)]), at: t0)
        let cue = p.receive(LiveSnapshot(rows: [row("t1", forRoom: "r1", needsYou: true)], now: t0 + 1, rooms: [room(working: 1)]), at: t0 + 1)
        XCTAssertEqual(cue, .needsYou)
        XCTAssertEqual(p.opener, .request)
        XCTAssertEqual(p.cardRows.map(\.id), ["t1"])
        XCTAssertEqual(p.snapshot?.waiting, 1)
    }

    func testARoomsFailedTurnSaysNothing() {
        var p = LivePresenter()
        p.receive(LiveSnapshot(rows: [row("t1", forRoom: "r1")], now: t0, rooms: [room(working: 1)]), at: t0)
        let failed = LiveSnapshot.End(id: "t1", title: "t t1", line: "API Error", ok: false, at: t0 + 1, byRoom: true)
        let cue = p.receive(LiveSnapshot(rows: [], ended: [failed], now: t0 + 1, rooms: [room(working: 1)]), at: t0 + 1)
        XCTAssertNil(cue)
        XCTAssertNil(p.opener)
        XCTAssertNil(p.flash)
        XCTAssertEqual(p.unseenFailures, [])
        // The room's members still at work: its line is what shows, not the end.
        XCTAssertNil(p.shownEnd)
        XCTAssertEqual(p.trail, .chat(unread: 0))
        // Nothing at work any more: the end shown, by itself and still.
        p.receive(LiveSnapshot(rows: [], ended: [failed], now: t0 + 3, rooms: [room(working: 0)]), at: t0 + 3)
        XCTAssertEqual(p.shownEnd, failed)
        XCTAssertNil(p.opener)
        XCTAssertEqual(p.look, .incomplete)
    }

    func testYourOwnTurnsEndStillTells() {
        var p = LivePresenter()
        p.receive(LiveSnapshot(rows: [row("t2")], now: t0, rooms: [room(working: 1)]), at: t0)
        let done = LiveSnapshot.End(id: "t2", title: "t t2", line: "ok", ok: true, at: t0 + 1)
        XCTAssertEqual(p.receive(LiveSnapshot(rows: [], ended: [done], now: t0 + 1, rooms: [room(working: 1)]), at: t0 + 1), .done)
        XCTAssertEqual(p.opener, .result)
        XCTAssertEqual(p.shownEnd, done)

        var q = LivePresenter()
        q.receive(LiveSnapshot(rows: [row("t2")], now: t0), at: t0)
        let failed = LiveSnapshot.End(id: "t2", title: "t t2", line: "no", ok: false, at: t0 + 1)
        XCTAssertEqual(q.receive(LiveSnapshot(rows: [], ended: [failed], now: t0 + 1), at: t0 + 1), .failed)
        XCTAssertEqual(q.unseenFailures, [failed])
    }
}
