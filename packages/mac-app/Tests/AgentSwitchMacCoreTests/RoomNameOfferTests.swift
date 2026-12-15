import XCTest
@testable import AgentSwitchMacCore

/// The names offered after an `@` in a room's boxes — its own and a topic's reply box (user #2520) — the keys among
/// them, and what taking one writes.
final class RoomNameOfferTests: XCTestCase {
    private func room() throws -> Room {
        try JSONDecoder().decode(Room.self, from: Data("""
        {"room":{"id":"ab12cd34ef","name":"登录","topic":"","paused":false,"createdAt":1000,"createdBy":"you","lastSeq":0,"readSeq":0},
         "seats":[
          {"handle":"you","kind":"user","terminal":null,"face":null,"joinedAt":1000,"addedBy":"you","canAdd":true,"byAgent":false,"left":null,"state":null,"card":null},
          {"handle":"daemon","kind":"session","terminal":"t1","face":null,"joinedAt":1001,"addedBy":"you","canAdd":true,"byAgent":false,"left":null,"state":"busy","card":null},
          {"handle":"design","kind":"session","terminal":"t2","face":null,"joinedAt":1002,"addedBy":"you","canAdd":false,"byAgent":false,"left":null,"state":"idle","card":null},
          {"handle":"web","kind":"session","terminal":"t3","face":null,"joinedAt":1003,"addedBy":"you","canAdd":false,"byAgent":false,"left":null,"state":"idle","card":null}],
         "messages":[],"receipts":{}}
        """.utf8))
    }

    func testTheNamesFollowTheAtTheCaretIsIn() throws {
        let room = try room()
        var offer = RoomNameOffer()
        offer.typed("看一下 @", caret: 5, in: room)
        XCTAssertEqual(offer.names, ["daemon", "design", "web", "all"])
        offer.typed("看一下 @d", caret: 6, in: room)
        XCTAssertEqual(offer.names, ["daemon", "design"])
        offer.typed("看一下 @de", caret: 7, in: room)
        XCTAssertEqual(offer.names, ["design"])
        // The caret moved out of the `@…`, or no room: none.
        offer.typed("看一下 @de", caret: 2, in: room)
        XCTAssertEqual(offer.names, [])
        offer.typed("看一下 @de", caret: 7, in: nil)
        XCTAssertEqual(offer.names, [])
        // A caret past the end (not known yet) is the end.
        offer.typed("@w", caret: .max, in: room)
        XCTAssertEqual(offer.names, ["web"])
    }

    func testTheKeysMoveTakeAndPutAway() throws {
        let room = try room()
        var offer = RoomNameOffer()
        XCTAssertNil(offer.key(.take), "none offered: the key is the box's")
        offer.typed("@d", caret: 2, in: room)
        XCTAssertNil(offer.key(.down))
        XCTAssertEqual(offer.index, 1)
        XCTAssertNil(offer.key(.down))
        XCTAssertEqual(offer.index, 0, "round again")
        XCTAssertNil(offer.key(.up))
        XCTAssertEqual(offer.key(.take), "design")
        // Typing on narrows the list and starts it over at the first.
        offer.typed("@da", caret: 3, in: room)
        XCTAssertEqual(offer.index, 0)
        XCTAssertEqual(offer.key(.take), "daemon")
        XCTAssertNil(offer.key(.close))
        XCTAssertEqual(offer.names, [])
    }

    func testTakingWritesInPlaceOfTheAt() {
        let text = "第一行 @de\n第二行"
        let caret = ("第一行 @de" as NSString).length
        XCTAssertEqual(RoomNameOffer.taking("design", in: text, caret: caret), .replace(NSRange(location: 4, length: 3), "@design "))
        // The caret not known yet: the `@…` at the end.
        XCTAssertEqual(RoomNameOffer.taking("daemon", in: "看一下 @da", caret: nil), .replace(NSRange(location: 4, length: 3), "@daemon "))
        // The caret in no `@…` (a name clicked in the list after the caret moved on): the end completed.
        XCTAssertEqual(RoomNameOffer.taking("daemon", in: "看一下 @da 吧", caret: 2), .whole("看一下 @da 吧@daemon "))
    }
}
