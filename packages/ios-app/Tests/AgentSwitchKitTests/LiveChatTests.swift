import AgentSwitchLive
import XCTest
@testable import AgentSwitchKit
@testable import AgentSwitchLiveUI

/// The rooms in the Live Activity (ios-island-chat-brief.md, user #418): `GET /live` read, a room's new message for you
/// picked out, the state built and kept under ActivityKit's 4 KB. Made-up rooms, members and nodes only.
final class LiveChatTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_765_400_000)
    private var ms: Int { Int(now.timeIntervalSince1970 * 1000) }
    private let face = "{\"rows\":[\"#...#\",\".###.\",\"#.#.#\",\"..#..\",\"#####\"],\"color\":3}"

    private func feed(_ rooms: String, rows: String = "[]", at: Int? = nil) throws -> LiveFeed {
        try JSONDecoder().decode(LiveFeed.self, from: Data(#"{"rows":\#(rows),"running":0,"waiting":0,"ended":[],"now":\#(at ?? ms),"rooms":\#(rooms)}"#.utf8))
    }

    private func room(_ id: String, seq: Int, toYou: Bool, at: Int? = nil, unread: Int = 1, node: String? = nil) -> String {
        #"{"id":"\#(id)","name":"Room \#(id)","unread":\#(unread),"forYou":\#(toYou),"questions":0,"working":0,"#
            + #""last":{"seq":\#(seq),"from":"api","text":"hello","toYou":\#(toYou),"at":\#(at ?? ms),"face":\#(face),"avatar":null},"faces":[]"#
            + (node.map { #","node":{"id":"\#($0)","name":"studio-mini"}"# } ?? "") + "}"
    }

    func testLiveIsReadWithoutOtherNodes() throws {
        let rows = #"""
        [{"kind":"terminal","id":"t1","title":"a","step":"","startedAt":1,"needsYou":false,
          "seat":{"room":"r1","roomName":"Launch","handle":"api","face":\#(face),"avatar":null}},
         {"kind":"terminal","id":"t2","title":"b","step":"","startedAt":1,"needsYou":false,"node":{"id":"n2","name":"studio-mini"},
          "seat":{"room":"r9","roomName":"Far","handle":"far","face":null}},
         {"kind":"terminal","id":"t3","title":"c","step":"","startedAt":1,"needsYou":false}]
        """#
        let got = try feed("[\(room("r1", seq: 4, toYou: true)),\(room("r2", seq: 1, toYou: false, node: "n2"))]", rows: rows)
        XCTAssertEqual(got.rooms.map(\.id), ["r1"], "another node's room is not this phone's to open")
        XCTAssertEqual(got.seats.keys.sorted(), ["t1"])
        XCTAssertEqual(got.seats["t1"]?.handle, "api")
        XCTAssertEqual(got.seats["t1"]?.face?.color, 3)
        XCTAssertEqual(got.rooms.first?.last?.toYou, true)
        XCTAssertEqual(got.now, now)
        // A service before rooms: none, and nothing fails.
        XCTAssertTrue(try JSONDecoder().decode(LiveFeed.self, from: Data(#"{"rows":[],"now":1}"#.utf8)).rooms.isEmpty)
    }

    func testAMessageForYouPopsOnceAndNotInTheRoomOnScreen() throws {
        var messages = LiveMessages()
        // What is there when the phone first reads is known, unless it was said just now.
        XCTAssertNil(messages.receive(try feed("[\(room("r1", seq: 4, toYou: true, at: ms - 60_000))]"), watching: nil))
        XCTAssertEqual(messages.receive(try feed("[\(room("r1", seq: 5, toYou: true))]"), watching: nil)?.id, "r1")
        XCTAssertNil(messages.receive(try feed("[\(room("r1", seq: 5, toYou: true))]"), watching: nil), "once")
        XCTAssertNil(messages.receive(try feed("[\(room("r1", seq: 6, toYou: false))]"), watching: nil), "not for you")
        XCTAssertNil(messages.receive(try feed("[\(room("r1", seq: 7, toYou: true))]"), watching: "r1"), "the room is on screen")
        // A room new to the list with a message said just now: shown; said long ago: not.
        XCTAssertEqual(messages.receive(try feed("[\(room("r1", seq: 7, toYou: true)),\(room("r2", seq: 1, toYou: true))]"), watching: nil)?.id, "r2")
        XCTAssertNil(messages.receive(try feed("[\(room("r3", seq: 9, toYou: true, at: ms - 120_000))]"), watching: nil))
    }

    /// A turn's end by itself, as the Mac's capsule picks it (lead #2017): once, while fresh, not for the terminal on
    /// screen, not another node's.
    func testATurnsEndPopsOnceWhileFresh() throws {
        func ends(_ list: [(String, Int)], node: String? = nil) throws -> LiveFeed {
            let items = list.map { id, ago in
                #"{"id":"\#(id)","kind":"terminal","title":"T \#(id)","line":"ok","ok":true,"at":\#(ms - ago)"#
                    + (node.map { #","node":{"id":"\#($0)","name":"studio-mini"}"# } ?? "") + "}"
            }
            return try JSONDecoder().decode(LiveFeed.self, from: Data(#"{"rows":[],"rooms":[],"now":\#(ms),"ended":[\#(items.joined(separator: ","))]}"#.utf8))
        }
        var results = LiveResults()
        // What is there when the phone first reads is taken as seen, even just ended.
        XCTAssertNil(results.receive(try ends([("t1", 1_000)]), watching: nil))
        XCTAssertNil(results.receive(try ends([("t1", 1_000)]), watching: nil), "the same end again")
        XCTAssertEqual(results.receive(try ends([("t2", 2_000), ("t1", 1_000)]), watching: nil)?.id, "t2", "a new one")
        XCTAssertNil(results.receive(try ends([("t2", 2_000)]), watching: nil), "once")
        XCTAssertEqual(results.receive(try ends([("t1", 500), ("t2", 2_000)]), watching: nil)?.id, "t1", "the same terminal's next turn")
        XCTAssertNil(results.receive(try ends([("t3", 500)]), watching: "t3"), "the terminal is on screen")
        XCTAssertNil(results.receive(try ends([("t4", 10_000)]), watching: nil), "ten seconds on: not fresh")
        XCTAssertNil(results.receive(try ends([("t5", 500)], node: "n2"), watching: nil), "another node's")
        // Two new at once: the latest.
        XCTAssertEqual(results.receive(try ends([("t6", 3_000), ("t7", 1_000)]), watching: nil)?.id, "t7")
        XCTAssertNil(results.receive(try ends([("t6", 3_000), ("t7", 1_000)]), watching: nil), "the other is not shown after")
        // One that went wrong first, as the Mac picks (review #2047): one well a second ago, one wrong two seconds ago.
        let mixed = #"{"rows":[],"rooms":[],"now":\#(ms),"ended":[{"id":"t8","kind":"terminal","title":"a","line":"","ok":true,"at":\#(ms - 1_000)},"#
            + #"{"id":"t9","kind":"terminal","title":"b","line":"","ok":false,"at":\#(ms - 2_000)}]}"#
        XCTAssertEqual(results.receive(try JSONDecoder().decode(LiveFeed.self, from: Data(mixed.utf8)), watching: nil)?.id, "t9")
        XCTAssertNil(results.receive(try JSONDecoder().decode(LiveFeed.self, from: Data(mixed.utf8)), watching: nil), "once")
        // A room's gone wrong and the user's own gone well, at once (review #2254): the user's own, the one told.
        let ours = #"{"rows":[],"rooms":[],"now":\#(ms),"ended":[{"id":"t10","kind":"terminal","title":"a","line":"","ok":true,"at":\#(ms - 1_000)},"#
            + #"{"id":"t11","kind":"terminal","title":"b","line":"","ok":false,"at":\#(ms - 900),"byRoom":true}]}"#
        let shown = try XCTUnwrap(results.receive(try JSONDecoder().decode(LiveFeed.self, from: Data(ours.utf8)), watching: nil))
        XCTAssertEqual(shown.id, "t10")
        XCTAssertTrue(LiveEndNotice.tells(shown, inFront: false, cards: []))
        // A room's alone: shown all the same (on the card, not told).
        let theirs = #"{"rows":[],"rooms":[],"now":\#(ms),"ended":[{"id":"t12","kind":"terminal","title":"c","line":"","ok":false,"at":\#(ms - 500),"byRoom":true}]}"#
        let room = try XCTUnwrap(results.receive(try JSONDecoder().decode(LiveFeed.self, from: Data(theirs.utf8)), watching: nil))
        XCTAssertEqual(room.id, "t12")
        XCTAssertFalse(LiveEndNotice.tells(room, inFront: false, cards: []))
    }

    func testTheStateCarriesRoomsAndTheMessage() throws {
        let rows = #"[{"kind":"terminal","id":"t1","title":"a","step":"","startedAt":1,"needsYou":false,"seat":{"room":"r1","roomName":"Room r1","handle":"api","face":\#(face)}}]"#
        let quiet = #"{"id":"q","name":"Quiet","unread":0,"forYou":false,"questions":0,"working":0,"last":null,"faces":[]}"#
        let got = try feed("[\(room("r1", seq: 4, toYou: true)),\(room("r2", seq: 1, toYou: false)),\(quiet),\(room("r3", seq: 1, toYou: false)),\(room("r4", seq: 1, toYou: false))]", rows: rows)
        let state = try XCTUnwrap(LiveSummary.state(terminals: [], feed: got, message: got.rooms[0], now: now))
        XCTAssertEqual(state.roomList.map(\.id), ["r1", "r2", "r3"], "a quiet room is left out; three at most")
        XCTAssertEqual(state.message?.id, "r1")
        XCTAssertEqual(state.phase, .message)
        XCTAssertEqual(state.face?.initial, "A", "who said it (its letter only: the name is said beside it)")
        XCTAssertNil(state.roomList.first?.last, "under the message only the rooms' counts ride")
        XCTAssertEqual(state.unread, 3)
        XCTAssertEqual(state.link, LiveLink.room("r1"))
        XCTAssertEqual(state.message?.last?.face?.lit(0, 0), true)
        XCTAssertEqual(state.message?.last?.face?.lit(1, 0), false)
        XCTAssertEqual(state.message?.last?.face?.lit(4, 4), true)
        // Rooms alone keep the activity; none at all ends it.
        let list = try XCTUnwrap(LiveSummary.state(terminals: [], feed: got, now: now))
        XCTAssertEqual(list.phase, .chat)
        XCTAssertEqual(list.roomList.first?.last?.text, "hello")
        XCTAssertEqual(list.roomList.first?.faces.count, 0)
        XCTAssertNil(LiveSummary.state(terminals: [], feed: try feed("[\(quiet)]"), now: now))
        XCTAssertNil(LiveSummary.state(terminals: []))
        // An old state, saved before the rooms, still reads.
        let old = #"{"rows":[],"running":0,"waiting":0}"#
        XCTAssertTrue(try JSONDecoder().decode(LiveState.self, from: Data(old.utf8)).roomList.isEmpty)
        // A face as 1.5.5 wrote it, with its long keys; and back and forth with the short ones.
        let long = try JSONDecoder().decode(LiveState.Avatar.self, from: Data(#"{"handle":"api","bits":1,"color":3}"#.utf8))
        XCTAssertEqual(long, LiveState.Avatar(handle: "api", bits: 1, color: 3))
        let short = LiveState.Avatar(handle: "api", bits: nil, color: 3, pic: "abc")
        XCTAssertEqual(try JSONDecoder().decode(LiveState.Avatar.self, from: JSONEncoder().encode(short)), short)
    }

    /// ActivityKit keeps a state under 4 KB: the longest it can be — three terminals and three rooms with every text at its
    /// longest in three-byte characters, and a message — fits.
    func testTheLongestStateIsUnderFourKilobytes() throws {
        let long = String(repeating: "群", count: 400)
        let member = (0..<6).map { RoomFace(rows: ["#####", "#####", "#####", "#####", "#####"], color: $0) }
        // Every one with a chosen avatar drawn as a picture: its name rides too (user #432).
        let chosen = (0..<6).map { RoomAvatar(classic: RoomClassicAvatar(emoji: "🦊", bg: $0)) }
        let drawn = Set(chosen.map { LiveSummary.picture("x", nil, $0, classic: true).name })
        let rooms = (0..<6).map { i in
            LiveFeed.Room(id: String(repeating: "r", count: 30) + "\(i)", name: long, unread: 120, forYou: true, questions: 2, working: 3,
                          last: .init(seq: 1, from: long, text: long, at: now, toYou: true, face: member[i], avatar: chosen[i]),
                          faces: (0..<6).map { .init(handle: long, face: member[$0], avatar: chosen[$0]) })
        }
        let seats = Dictionary(uniqueKeysWithValues: (0..<3).map { ("t\($0)", LiveFeed.Seat(room: String(repeating: "r", count: 31), roomName: long, handle: long, face: member[0], avatar: chosen[$0])) })
        let state = try XCTUnwrap(LiveSummary.state(terminals: [], feed: LiveFeed(rooms: rooms, seats: seats, now: now), message: rooms[0], now: now, classic: true, drawn: drawn))
        let rows = (0..<3).map { i in
            LiveSummary.row(TerminalInfo(id: "t\(i)", harness: "claude-code", cwd: "/Users/me/p", name: long, status: .waiting, createdAt: 1, lastOutputAt: 1,
                                         permissions: [TerminalPermission(id: "p", tool: "Bash", summary: long, at: 1)]), seat: seats["t\(i)"], look: .init(classic: true, drawn: drawn))
        }
        let list = try XCTUnwrap(LiveSummary.state(terminals: [], feed: LiveFeed(rooms: rooms, seats: seats, now: now), now: now, classic: true, drawn: drawn))
        XCTAssertNotNil(list.roomList.first?.faces.first?.pic)
        for full in [LiveState(rows: rows, running: 3, waiting: 0, classic: true, rooms: state.roomList, message: state.message),
                     LiveState(rows: rows, running: 3, waiting: 0, classic: true, rooms: list.roomList)] {
            let bytes = try JSONEncoder().encode(full).count
            XCTAssertLessThan(bytes, 3700, "\(bytes) bytes: ActivityKit takes 4096 at most; room to spare")
        }
    }

    /// Review #977: an emoji of several joined is one character of 25 bytes — a text is cut by its bytes too, and a state
    /// still over the budget goes without the pictures' names.
    func testEmojiOfManyPartsDoNotTakeTheStateOverItsBudget() throws {
        let family = String(repeating: "👨‍👩‍👧‍👦", count: 30)
        let clipped = LiveSummary.clip(family, 40)
        XCTAssertLessThanOrEqual(clipped.utf8.count, 120)
        XCTAssertTrue(clipped.hasPrefix("👨‍👩‍👧‍👦") && clipped.hasSuffix("…"))
        XCTAssertEqual(LiveSummary.clip("短的", 40), "短的")
        let long = String(repeating: "群", count: 400)
        let member = (0..<4).map { i in LiveFeed.Room.Member(handle: "成员\(i)", face: RoomFace(rows: ["#####", "#####", "#####", "#####", "#####"], color: i)) }
        let rooms = (0..<3).map { i in
            LiveFeed.Room(id: String(repeating: "r", count: 30) + "\(i)", name: long, unread: 120, forYou: true, questions: 2, working: 3,
                          last: .init(seq: 1, from: long, text: i == 0 ? family : long, at: now, toYou: true, face: member[0].face), faces: member)
        }
        let feed = LiveFeed(rooms: rooms, now: now)
        let terminals = (0..<3).map { i in
            TerminalInfo(id: "t\(i)", harness: "claude-code", cwd: "/Users/me/p", name: family + long, status: .waiting, createdAt: 1, lastOutputAt: 1,
                         permissions: [TerminalPermission(id: "p", tool: "Bash", summary: family + long, at: 1)])
        }
        let drawn = Set(LiveSummary.pictures(feed, classic: true).keys)
        let state = try XCTUnwrap(LiveSummary.state(terminals: terminals, feed: feed, message: rooms[0], now: now, classic: true, drawn: drawn))
        XCTAssertLessThanOrEqual(LiveSummary.bytes(state, classic: true), LiveSummary.maxBytes)
        XCTAssertNotNil(state.roomList.first?.faces.first?.pic, "cut by its bytes, the names fit")
        // Over the budget, the names go: the faces as bits; still over, the texts are cut shorter — never over it.
        for budget in [3_000, 2_000, 1_500] {
            let tight = try XCTUnwrap(LiveSummary.state(terminals: terminals, feed: feed, message: rooms[0], now: now, classic: true, drawn: drawn, budget: budget))
            XCTAssertLessThanOrEqual(LiveSummary.bytes(tight, classic: true), budget, "\(budget)")
            XCTAssertNil(tight.roomList.first?.faces.first?.pic)
            XCTAssertNotNil(tight.roomList.first?.faces.first?.bits)
        }
        // Over even at an eighth (review #1064): the least there is — names and counts, no faces, steps nor words said.
        let least = try XCTUnwrap(LiveSummary.state(terminals: terminals, feed: feed, message: rooms[0], now: now, classic: true, drawn: drawn, budget: 700))
        XCTAssertLessThanOrEqual(LiveSummary.bytes(least, classic: true), 700)
        XCTAssertEqual(least.rows.map(\.id), ["t0", "t1", "t2"])
        XCTAssertEqual(least.waiting, 3)
        XCTAssertNil(least.message)
        XCTAssertEqual(least.roomList.map(\.unread), [120, 120, 120])
        XCTAssertTrue(least.roomList.allSatisfy { $0.faces.isEmpty && $0.last == nil })
        XCTAssertTrue(least.roomList.allSatisfy { !$0.name.isEmpty }, "named, though a message was on show")
        // Smaller still: fewer, never over.
        for budget in [400, 250, 120] {
            let fewer = try XCTUnwrap(LiveSummary.state(terminals: terminals, feed: feed, message: rooms[0], now: now, classic: true, drawn: drawn, budget: budget))
            XCTAssertLessThanOrEqual(LiveSummary.bytes(fewer, classic: true), budget, "\(budget)")
            XCTAssertEqual(fewer.waiting, 3)
        }
        let roomy = try XCTUnwrap(LiveSummary.state(terminals: terminals, feed: feed, message: rooms[0], now: now, classic: true, drawn: [], budget: 3_000))
        XCTAssertLessThanOrEqual(LiveSummary.bytes(roomy, classic: true), 3_000, "no pictures to begin with: the texts go shorter")
        // Control characters are not carried (JSON writes each as six bytes); a line break is a space.
        XCTAssertEqual(LiveSummary.clip("a\u{01}\u{02}b\nc\td", 40), "ab c d")
        XCTAssertEqual(LiveSummary.clip("👨‍👩‍👧", 40), "👨‍👩‍👧", "a joined emoji is kept whole")
    }

    /// The list's three: one waiting and one at work beside the rooms, the rest to the rooms.
    func testTheListShareOfEach() {
        func row(_ id: String, asks: Bool) -> LiveState.Row { .init(id: id, title: id, step: "", model: nil, startedAt: now, needsYou: asks) }
        let rooms = (1...3).map { LiveState.Room(id: "r\($0)", name: "R\($0)", unread: 1) }
        func ids(_ s: LiveState) -> [String] { ChatList.entries(s).map(\.id) }
        XCTAssertEqual(ids(LiveState(rows: [row("w1", asks: true), row("w2", asks: true), row("b1", asks: false)], running: 1, waiting: 2, rooms: rooms)),
                       ["a:w1", "r:r1", "t:b1"])
        XCTAssertEqual(ids(LiveState(rows: [row("b1", asks: false), row("b2", asks: false)], running: 2, waiting: 0, rooms: rooms)), ["r:r1", "r:r2", "t:b1"])
        XCTAssertEqual(ids(LiveState(rows: [row("b1", asks: false), row("b2", asks: false)], running: 2, waiting: 0, rooms: [rooms[0]])), ["r:r1", "t:b1", "t:b2"])
        XCTAssertEqual(ids(LiveState(rows: [], running: 0, waiting: 0, rooms: rooms)), ["r:r1", "r:r2", "r:r3"])
        // The island's two: a room keeps its place beside what waits.
        func two(_ s: LiveState) -> [String] { ChatList.entries(s, limit: 2).map(\.id) }
        XCTAssertEqual(two(LiveState(rows: [row("w1", asks: true), row("b1", asks: false)], running: 1, waiting: 1, rooms: rooms)), ["a:w1", "r:r1"])
        XCTAssertEqual(two(LiveState(rows: [row("b1", asks: false)], running: 1, waiting: 0, rooms: rooms)), ["r:r1", "t:b1"])
        XCTAssertEqual(two(LiveState(rows: [row("w1", asks: true), row("w2", asks: true)], running: 0, waiting: 2, rooms: [])), ["a:w1", "a:w2"])
    }
}

/// The members' chosen avatars on the island (user #432): a picture's name in the state, never the picture; a 5 × 5 one
/// as its bits.
final class LivePictureTests: XCTestCase {
    private let grid = RoomAvatar(pixel: .grid(id: "p-cat", palette: ["ffffff", "000000"], rows: Array(repeating: "0101010101010101", count: 16)))
    private let emoji = RoomAvatar(classic: RoomClassicAvatar(emoji: "🦊", bg: 4))

    func testWhatIsDrawnAsAPictureInEachLook() throws {
        let face = RoomFace(rows: ["#.#.#", ".....", "..#..", ".....", "#.#.#"], color: 3)
        func name(_ handle: String, _ face: RoomFace?, _ chosen: RoomAvatar?, classic: Bool) -> String { LiveSummary.picture(handle, face, chosen, classic: classic).name }
        let pixel = name("cat", face, grid, classic: false)
        XCTAssertEqual(pixel.count, 12)
        XCTAssertEqual(pixel, name("cat", face, grid, classic: false), "the same picture, the same name")
        XCTAssertEqual(pixel, name("dog", nil, grid, classic: false), "the 16 × 16 character is what is drawn, whoever it is")
        XCTAssertNotEqual(name("cat", face, emoji, classic: true), pixel)
        // No avatar chosen (user #944): the classic look draws the handle's two letters on its face's colour, as the rooms do.
        let letters = name("代码审计", face, nil, classic: true)
        XCTAssertEqual(letters, name("代码", face, grid, classic: true), "the same two letters and colour: one picture")
        XCTAssertNotEqual(letters, name("代码审计", RoomFace(rows: face.rows, color: 4), nil, classic: true), "another colour")
        XCTAssertNotEqual(letters, name("lead", face, nil, classic: true))
        XCTAssertNotEqual(letters, name("代码审计", face, nil, classic: false), "the pixel look draws the face")
        XCTAssertEqual(LiveSummary.picture("代码审计", face, nil, classic: true).drawing.handle, "代码审计")
        // The pixel look: a chosen 5 × 5 face over its own; the emoji is the classic look's only.
        let chosenFace = RoomAvatar(pixel: .face(id: nil, face: RoomFace(rows: ["#....", ".....", ".....", ".....", "....#"], color: 7)))
        XCTAssertNotEqual(name("cat", face, chosenFace, classic: false), name("cat", face, nil, classic: false))
        XCTAssertEqual(name("cat", face, emoji, classic: false), name("cat", face, nil, classic: false))
        XCTAssertEqual(name("you", nil, nil, classic: true), name("you", face, nil, classic: true), "the user's mark")
        XCTAssertTrue(LiveSummary.picture("you", nil, nil, classic: true).drawing.you)
        // A 5 × 5 face chosen rides as bits too: drawn where the picture is not there.
        let a = LiveSummary.avatar("cat", RoomFace(rows: ["#####"], color: 1), chosenFace)
        XCTAssertNil(a.pic)
        XCTAssertEqual(a.color, 7)
        XCTAssertTrue(a.lit(0, 0) && a.lit(4, 4) && !a.lit(1, 0))
    }

    func testTheStateNamesThePicturesTheAppDraws() throws {
        let face = RoomFace(rows: ["#####", ".....", ".....", ".....", "....."], color: 2)
        let seat = LiveFeed.Seat(room: "r1", roomName: "Launch", handle: "cat", avatar: grid)
        let room = LiveFeed.Room(id: "r1", name: "Launch", unread: 1, last: .init(seq: 1, from: "fox", text: "hi", at: Date(), avatar: emoji),
                                 faces: [.init(handle: "cat", avatar: grid), .init(handle: "fox", avatar: emoji), .init(handle: "owl", face: face)])
        let feed = LiveFeed(rooms: [room], seats: ["t1": seat], now: Date())
        let cat = LiveSummary.picture("cat", nil, grid, classic: true).name, fox = LiveSummary.picture("fox", nil, emoji, classic: true).name
        let owl = LiveSummary.picture("owl", face, nil, classic: true).name
        // Every member, whether or not it chose an avatar (user #944).
        XCTAssertEqual(Set(LiveSummary.pictures(feed, classic: true).keys), [cat, fox, owl])
        XCTAssertEqual(Set(LiveSummary.pictures(feed, classic: false).keys),
                       Set(["cat", "fox", "owl"].map { h in LiveSummary.picture(h, h == "owl" ? face : nil, h == "cat" ? grid : h == "fox" ? emoji : nil, classic: false).name }))
        XCTAssertEqual(LiveSummary.pictures(feed, classic: true)[owl]?.handle, "owl")
        let state = try XCTUnwrap(LiveSummary.state(terminals: [], feed: feed, classic: true, drawn: [fox, owl]))
        XCTAssertEqual(state.roomList.first?.last?.face?.pic, fox)
        XCTAssertEqual(state.roomList.first?.faces.map(\.pic), [nil, fox, owl], "only what was drawn is named")
        XCTAssertEqual(state.roomList.first?.faces.last?.bits, 0b11111, "the face rides too")
        // No app group (a free signature without it): nothing drawn, nothing named — the faces as before.
        let bare = try XCTUnwrap(LiveSummary.state(terminals: [], feed: feed, classic: true))
        XCTAssertEqual(bare.roomList.first?.faces.map(\.pic), [nil, nil, nil])
        XCTAssertNil(LivePictures.url("../x", in: URL(fileURLWithPath: "/tmp")), "only a name the app made")
    }

    #if os(macOS)
    func testTheWidgetReadsThePictureAndOtherwiseDrawsTheFace() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("live-pictures-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let image = NSImage(size: NSSize(width: 4, height: 4), flipped: false) { r in NSColor.red.setFill(); r.fill(); return true }
        let png = try XCTUnwrap(NSBitmapImageRep(data: try XCTUnwrap(image.tiffRepresentation))?.representation(using: .png, properties: [:]))
        try png.write(to: folder.appendingPathComponent("abc123.png"))
        XCTAssertNotNil(LiveAvatar.picture("abc123", in: folder))
        XCTAssertNil(LiveAvatar.picture("missing", in: folder))
        XCTAssertNil(LiveAvatar.picture(nil, in: folder))
        // Nothing on it (user #1418: drawn blank on the lock screen): none, so the face is drawn.
        let clear = NSImage(size: NSSize(width: 4, height: 4), flipped: false) { _ in true }
        let blank = try XCTUnwrap(NSBitmapImageRep(data: try XCTUnwrap(clear.tiffRepresentation))?.representation(using: .png, properties: [:]))
        try blank.write(to: folder.appendingPathComponent("blank1.png"))
        XCTAssertNil(LiveAvatar.picture("blank1", in: folder))
    }

    /// The pictures the widget draws (user #1418): 96 px, 8 bits a channel in sRGB, from a picture of any size, depth and
    /// colour space; one with nothing on it is not written.
    func testAPictureIsWrittenAndReadInTheOneFormTheWidgetDraws() throws {
        let p3 = try XCTUnwrap(CGColorSpace(name: CGColorSpace.extendedDisplayP3))
        let deep = try XCTUnwrap(CGContext(data: nil, width: 200, height: 200, bitsPerComponent: 16, bytesPerRow: 200 * 8, space: p3,
                                           bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.floatComponents.rawValue
                                                       | CGBitmapInfo.byteOrder16Little.rawValue))
        deep.setFillColor(CGColor(red: 0.2, green: 0.5, blue: 0.9, alpha: 1))
        deep.fillEllipse(in: CGRect(x: 20, y: 20, width: 160, height: 160))
        let png = try XCTUnwrap(LivePicture.png(try XCTUnwrap(deep.makeImage())))
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("live-pictures-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("deep1.png")
        try png.write(to: url)
        let read = try XCTUnwrap(LivePicture.read(url))
        XCTAssertEqual([read.width, read.height, read.bitsPerComponent], [96, 96, 8])
        XCTAssertEqual(read.colorSpace?.name, CGColorSpace.sRGB)

        let empty = try XCTUnwrap(CGContext(data: nil, width: 8, height: 8, bitsPerComponent: 8, bytesPerRow: 32, space: CGColorSpaceCreateDeviceRGB(),
                                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        XCTAssertNil(LivePicture.png(try XCTUnwrap(empty.makeImage())), "a blank one is not written")
    }
    #endif
}
