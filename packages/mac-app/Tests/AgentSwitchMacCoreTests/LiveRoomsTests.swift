import XCTest
@testable import AgentSwitchMacCore

/// The island's rooms (user #338, #340): a room's message for you is shown by itself for a few seconds, with its own
/// tone; not when that room is on screen; rooms that are the user's keep the island up. Made-up names only.
final class LiveRoomsTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    private func room(seq: Int, toYou: Bool, at: Date, working: Int = 0, unread: Int = 1) -> LiveSnapshot.RoomLine {
        .init(id: "r1", name: "Launch", unread: unread, forYou: toYou, working: working, last: .init(seq: seq, from: "beta", text: "done", at: at, toYou: toYou))
    }

    func testMessageForYouShownByItself() {
        var p = LivePresenter()
        p.receive(LiveSnapshot(rows: [], now: t0, rooms: [room(seq: 1, toYou: false, at: t0 - 100, working: 1)]), at: t0)
        let cue = p.receive(LiveSnapshot(rows: [], now: t0 + 1, rooms: [room(seq: 2, toYou: true, at: t0 + 1, working: 1)]), at: t0 + 1)
        XCTAssertEqual(cue, .message)
        XCTAssertEqual(p.opener, .message)
        XCTAssertEqual(p.message?.last?.seq, 2)
        XCTAssertEqual(p.trail, .chat(unread: 1))
        p.tick(t0 + 1 + LivePresenter.messageShown + 0.1)
        XCTAssertNil(p.message)
        XCTAssertNil(p.opener)
    }

    /// Review #2253: another message in the room while one for you is on show does not take its place.
    func testTheMessageForYouStaysOnShow() {
        var p = LivePresenter()
        p.receive(LiveSnapshot(rows: [], now: t0, rooms: [room(seq: 1, toYou: false, at: t0 - 100)]), at: t0)
        XCTAssertEqual(p.receive(LiveSnapshot(rows: [], now: t0 + 1, rooms: [room(seq: 2, toYou: true, at: t0 + 1)]), at: t0 + 1), .message)
        let after = LiveSnapshot.RoomLine(id: "r1", name: "Launch", unread: 2, forYou: true,
                                          last: .init(seq: 3, from: "gamma", text: "ok", at: t0 + 2))
        XCTAssertNil(p.receive(LiveSnapshot(rows: [], now: t0 + 2, rooms: [after]), at: t0 + 2))
        XCTAssertEqual(p.opener, .message)
        XCTAssertEqual(p.message?.last?.seq, 2)
        XCTAssertEqual(p.message?.unread, 2)
        // A new one for you takes its place.
        let next = LiveSnapshot.RoomLine(id: "r1", name: "Launch", unread: 3, forYou: true,
                                         last: .init(seq: 4, from: "beta", text: "@you look", at: t0 + 3, toYou: true))
        XCTAssertEqual(p.receive(LiveSnapshot(rows: [], now: t0 + 3, rooms: [next]), at: t0 + 3), .message)
        XCTAssertEqual(p.message?.last?.seq, 4)
    }

    /// Review #2253, lead #2257: one for you and another after it between two looks: the one for you (`mention`) is told.
    func testTheOneForYouBetweenTwoLooks() throws {
        var p = LivePresenter()
        p.receive(LiveSnapshot(rows: [], now: t0, rooms: [room(seq: 1, toYou: false, at: t0 - 100)]), at: t0)
        let json = #"{"id":"r1","name":"Launch","unread":2,"forYou":true,"last":{"seq":3,"from":"gamma","text":"ok","at":1800000002000},"mention":{"seq":2,"from":"beta","text":"@you look","at":1800000001000},"faces":[{"handle":"beta","face":{"rows":[".....",".....",".....",".....","....."],"color":3}}]}"#
        let line = try JSONDecoder().decode(LiveSnapshot.RoomLine.self, from: Data(json.utf8))
        XCTAssertEqual(line.mention?.toYou, true)
        XCTAssertEqual(line.mention?.face?.color, 3)
        XCTAssertEqual(p.receive(LiveSnapshot(rows: [], now: t0 + 2, rooms: [line]), at: t0 + 2), .message)
        XCTAssertEqual(p.message?.last?.seq, 2)
        XCTAssertEqual(p.message?.last?.from, "beta")
        // Seen: the same again tells nothing.
        p.tick(t0 + 2 + LivePresenter.messageShown + 0.1)
        XCTAssertNil(p.receive(LiveSnapshot(rows: [], now: t0 + 10, rooms: [line]), at: t0 + 10))
    }

    func testNotForTheRoomOnScreenNorAnotherSessions() {
        var p = LivePresenter()
        p.receive(LiveSnapshot(rows: [], now: t0, rooms: [room(seq: 1, toYou: false, at: t0 - 100)]), at: t0)
        XCTAssertNil(p.receive(LiveSnapshot(rows: [], now: t0 + 1, rooms: [room(seq: 2, toYou: true, at: t0 + 1)]), at: t0 + 1, watchingRooms: ["r1"]))
        XCTAssertNil(p.receive(LiveSnapshot(rows: [], now: t0 + 2, rooms: [room(seq: 3, toYou: false, at: t0 + 2)]), at: t0 + 2))
        XCTAssertNil(p.message)
    }

    func testRoomsThatAreTheUsersKeepItUp() {
        var p = LivePresenter()
        p.receive(LiveSnapshot(rows: [], now: t0, rooms: [room(seq: 1, toYou: false, at: t0 - 100)]), at: t0)
        XCTAssertFalse(p.visible)
        p.receive(LiveSnapshot(rows: [], now: t0, rooms: [room(seq: 1, toYou: true, at: t0 - 100)]), at: t0)
        XCTAssertTrue(p.visible)
        p.receive(LiveSnapshot(rows: [], now: t0 + LiveSnapshot.RoomLine.forYouFor + 200, rooms: [room(seq: 1, toYou: true, at: t0 - 100)]), at: t0 + LiveSnapshot.RoomLine.forYouFor + 200)
        XCTAssertFalse(p.visible)
    }

    func testDecodesRoomsAndSeats() throws {
        let json = #"{"rows":[{"kind":"terminal","id":"t1","title":"x","step":"s","startedAt":1,"needsYou":false,"seat":{"room":"r1","roomName":"Launch","handle":"alpha","face":{"rows":[".....",".....",".....",".....","....."],"color":1}}}],"running":1,"waiting":0,"ended":[],"now":1000,"rooms":[{"id":"r1","name":"Launch","unread":2,"forYou":true,"questions":1,"working":1,"last":{"seq":5,"from":"beta","text":"hi","at":900,"toYou":true},"faces":[{"handle":"beta","working":true}]}]}"#
        let s = try JSONDecoder().decode(LiveSnapshot.self, from: Data(json.utf8))
        XCTAssertEqual(s.rows.first?.seat?.handle, "alpha")
        XCTAssertEqual(s.rooms.first?.questions, 1)
        XCTAssertEqual(s.rooms.first?.last?.toYou, true)
        XCTAssertEqual(s.rooms.first?.faces.first?.working, true)
    }
}

final class SeatCompactingTests: XCTestCase {
    func testCompactingSaidInPlaceOfWorking() throws {
        let json = #"{"handle":"alpha","kind":"session","joinedAt":1,"state":"busy","compacting":true}"#
        XCTAssertEqual(try JSONDecoder().decode(RoomSeat.self, from: Data(json.utf8)).stateSays, "Compacting")
        let plain = #"{"handle":"alpha","kind":"session","joinedAt":1,"state":"busy"}"#
        XCTAssertEqual(try JSONDecoder().decode(RoomSeat.self, from: Data(plain.utf8)).stateSays, "Busy")
    }

    func testFailedAndRetrying() throws {
        let failed = #"{"handle":"alpha","kind":"session","joinedAt":1,"state":"idle","failed":{"at":5,"line":"API Error: Connection error."}}"#
        let seat = try JSONDecoder().decode(RoomSeat.self, from: Data(failed.utf8))
        XCTAssertEqual(seat.failed?.line, "API Error: Connection error.")
        XCTAssertEqual(seat.stateSays, "Failed")
        let retrying = #"{"handle":"alpha","kind":"session","joinedAt":1,"state":"busy","retrying":{"text":"Waiting for API","retryAt":null,"attempt":"2/10"}}"#
        XCTAssertEqual(try JSONDecoder().decode(RoomSeat.self, from: Data(retrying.utf8)).stateSays, "Retrying")
    }

    /// Lead #2988: at rest yet a message cannot be typed in — said after its state, drawn as what waits on the user;
    /// a message on its way through its companion is said, not held; nothing said once the reason is gone.
    func testSayBlockedAtRest() throws {
        func seat(_ json: String) throws -> RoomSeat { try JSONDecoder().decode(RoomSeat.self, from: Data(json.utf8)) }
        let held = try seat(#"{"handle":"alpha","kind":"session","joinedAt":1,"state":"idle","sayBlocked":"输入框里有字"}"#)
        XCTAssertEqual(held.sayBlocked, "输入框里有字")
        XCTAssertEqual(held.stateSays, "Idle")
        XCTAssertEqual(held.sayBlockedSays, "打不进去：输入框里有字")
        XCTAssertTrue(held.sayHeld)
        XCTAssertEqual(held.tone, .needsYou)

        let trying = try seat(#"{"handle":"alpha","kind":"session","joinedAt":1,"state":"idle","sayBlocked":"正在尝试投递"}"#)
        XCTAssertEqual(trying.sayBlockedSays, "正在尝试投递")
        XCTAssertFalse(trying.sayHeld)
        XCTAssertEqual(trying.tone, .ready)

        let clear = try seat(#"{"handle":"alpha","kind":"session","joinedAt":1,"state":"idle"}"#)
        XCTAssertNil(clear.sayBlocked)
        XCTAssertNil(clear.sayBlockedSays)
        XCTAssertFalse(clear.sayHeld)
        XCTAssertEqual(clear.tone, .ready)

        // Only at rest: a reason with another state says nothing (the service sends none then; a stale one is not read).
        let busy = try seat(#"{"handle":"alpha","kind":"session","joinedAt":1,"state":"busy","sayBlocked":"输入框里有字"}"#)
        XCTAssertNil(busy.sayBlockedSays)
        XCTAssertFalse(busy.sayHeld)
        XCTAssertEqual(busy.tone, .working)
        XCTAssertNil(busy.blockedSays)
    }

    /// Review #3638 (0921a77b): waiting on the user for what the service names — agy asking to be rated — is said
    /// as it is in the list and the @ suggestions, even just after it failed; at rest the reason reads as before.
    func testWaitingReasonIsSaid() throws {
        func seat(_ json: String) throws -> RoomSeat { try JSONDecoder().decode(RoomSeat.self, from: Data(json.utf8)) }
        let rating = try seat(#"{"handle":"agy","kind":"session","joinedAt":1,"state":"waiting","sayBlocked":"agy 在请你打分"}"#)
        XCTAssertEqual(rating.waitingSays, "agy 在请你打分")
        XCTAssertEqual(rating.blockedSays, "agy 在请你打分")
        XCTAssertNil(rating.sayBlockedSays, "the card's State line does not say it again: its Asks line does")
        XCTAssertFalse(rating.sayHeld)

        let failed = try seat(#"{"handle":"agy","kind":"session","joinedAt":1,"state":"waiting","sayBlocked":"agy 在请你打分","failed":{"line":"x","at":1}}"#)
        XCTAssertEqual(failed.stateSays, "Failed")
        XCTAssertEqual(failed.blockedSays, "agy 在请你打分")

        let asking = try seat(#"{"handle":"agy","kind":"session","joinedAt":1,"state":"waiting"}"#)
        XCTAssertNil(asking.blockedSays, "an ordinary question says nothing more")

        let held = try seat(#"{"handle":"alpha","kind":"session","joinedAt":1,"state":"idle","sayBlocked":"输入框里有字"}"#)
        XCTAssertEqual(held.blockedSays, "打不进去：输入框里有字")
        XCTAssertNil(held.waitingSays)
    }
}
