import AgentSwitchKit
import XCTest

/// What waits in a room's box or a topic's to go with the next message (user #3113): the same rules for both.
final class RoomDraftFilesTests: XCTestCase {
    private struct File: RoomDraftItem {
        let key: String
        let name: String
    }

    private func pictures(_ n: Int, from first: Int = 1) -> [File] {
        (first..<first + n).map { File(key: "k\($0)", name: "photo-\($0).jpg") }
    }

    /// Each file stands in the box as its token; a message takes ten at most, and says so.
    func testFilesJoinAsTheirTokensAsFarAsAMessageTakesThem() {
        var files = RoomDraftFiles<File>()
        files.startReading()
        let first = files.add(pictures(2))
        XCTAssertEqual(first.tokens, ["[Image #1]", "[Image #2]"])
        XCTAssertNil(first.why)
        XCTAssertEqual(files.room, RoomMessage.maxFiles - 2)
        let mac = files.add([File(key: "/Users/demo/notes.md", name: "notes.md")], reading: false)
        XCTAssertEqual(mac.tokens, ["[File notes.md]"])
        files.startReading()
        let more = files.add(pictures(9, from: 3))
        XCTAssertEqual(more.tokens.count, RoomMessage.maxFiles - 3)
        XCTAssertEqual(files.items.count, RoomMessage.maxFiles)
        XCTAssertEqual(more.why, "一条消息最多带 \(RoomMessage.maxFiles) 个文件，多出的没有加上。")
        XCTAssertEqual(files.room, 0)
        files.startReading()
        XCTAssertEqual(files.add([], unread: 1).why, "有 1 个文件读不出来或超过 25 MB，没有加上。")
    }

    /// Two lots read at once (review #3136 on Android): the box waits for the second after the first is in.
    func testABoxWaitsTillEveryLotIsRead() {
        var files = RoomDraftFiles<File>()
        XCTAssertFalse(files.busy)
        files.startReading()
        files.startReading()
        _ = files.add(pictures(1))
        XCTAssertTrue(files.busy, "the second lot is still being read")
        _ = files.add(pictures(1, from: 2))
        XCTAssertFalse(files.busy)
        // The Mac's files are not read: they do not count a lot off.
        files.startReading()
        _ = files.add([File(key: "/a", name: "a.txt")], reading: false)
        XCTAssertTrue(files.busy)
    }

    /// A token deleted from the box takes its file off; a file taken off gives its token to cut.
    func testTheBoxAndItsFilesFollowEachOther() {
        var files = RoomDraftFiles<File>()
        files.startReading()
        let tokens = files.add(pictures(3)).tokens
        var draft = RoomAttachTokens.appended(tokens, to: "看下")
        files.follow(draft)
        draft = draft.replacingOccurrences(of: "[Image #2] ", with: "")
        files.follow(draft)
        XCTAssertEqual(files.items.map(\.key), ["k1", "k3"])
        XCTAssertEqual(files.remove("k1"), "[Image #1]")
        XCTAssertEqual(files.items.map(\.key), ["k3"])
        XCTAssertNil(files.remove("k1"))
        // A token not yet put in the box is not one deleted from it.
        files.startReading()
        _ = files.add(pictures(1, from: 4))
        files.follow("看下 [Image #3] ")
        XCTAssertEqual(files.items.map(\.key), ["k3", "k4"])
        // Sent: none left, and the next picture is `#1` again.
        files.clear()
        XCTAssertTrue(files.items.isEmpty)
        files.startReading()
        XCTAssertEqual(files.add(pictures(1, from: 5)).tokens, ["[Image #1]"])
    }

    @MainActor
    private final class Box: RoomFilesBox {
        var draft = ""
        var files = RoomDraftFiles<File>()
        var sendError: String?
    }

    /// From the pick, not from the bytes (review #3241, #3248): a slow lot A, a quick lot B after it. While A is read
    /// the box does not send, B in or not; A let in, both are there, each with its token.
    @MainActor
    func testABoxWaitsFromThePickTillTheLastLotIsIn() async {
        let box = Box()
        box.draft = "看下"
        let (gate, open) = AsyncStream<Void>.makeStream()
        let a = box.attach(loading: {
            for await _ in gate { break }
            return ([File(key: "a", name: "a.jpg")], 0)
        })
        XCTAssertTrue(box.files.busy, "waited for as soon as it is picked")
        let b = box.attach(loading: { ([File(key: "b", name: "b.jpg")], 0) })
        await b.value
        XCTAssertEqual(box.files.items.map(\.key), ["b"])
        XCTAssertTrue(box.files.busy, "B is in, A is not: nothing goes yet")
        open.yield()
        open.finish()
        await a.value
        XCTAssertFalse(box.files.busy)
        XCTAssertEqual(box.files.items.map(\.key), ["b", "a"])
        XCTAssertEqual(box.draft, "看下 [Image #1] [Image #2] ")
    }

    /// Lots read together say together what did not join (review #3272): a failed one is not unsaid by one that comes
    /// in after it, whichever is the slow one; the next pick made on its own starts afresh.
    @MainActor
    func testWhatDidNotJoinIsSaidTillTheNextPick() async {
        let failed = "有 1 个文件读不出来或超过 25 MB，没有加上。"
        for slowFails in [false, true] {
            let box = Box()
            let (gate, open) = AsyncStream<Void>.makeStream()
            let slow = box.attach(loading: {
                for await _ in gate { break }
                return slowFails ? ([], 1) : ([File(key: "a", name: "a.jpg")], 0)
            })
            await box.attach(loading: { slowFails ? ([File(key: "b", name: "b.jpg")], 0) : ([], 1) }).value
            XCTAssertEqual(box.sendError, slowFails ? nil : failed)
            open.yield()
            open.finish()
            await slow.value
            XCTAssertFalse(box.files.busy)
            XCTAssertEqual(box.files.items.count, 1)
            XCTAssertEqual(box.sendError, failed, slowFails ? "the slow one failed" : "the quick one's failure still said")
            await box.attach(loading: { ([File(key: "c", name: "c.jpg")], 0) }).value
            XCTAssertNil(box.sendError, "a pick on its own starts afresh")
        }
        // Two failing together are counted together.
        var files = RoomDraftFiles<File>()
        files.startReading()
        files.startReading()
        XCTAssertEqual(files.add([], unread: 1).why, failed)
        XCTAssertEqual(files.add([], unread: 2).why, "有 3 个文件读不出来或超过 25 MB，没有加上。")
    }

    /// Some not read and some over ten, in lots read together (review #3274): both said, whichever comes in first.
    func testBothReasonsAreSaidTogether() {
        let over = "一条消息最多带 \(RoomMessage.maxFiles) 个文件，多出的没有加上。"
        let unread = "有 1 个文件读不出来或超过 25 MB，没有加上。"
        for overFirst in [true, false] {
            var files = RoomDraftFiles<File>()
            files.startReading()
            _ = files.add(pictures(9))
            files.startReading()
            files.startReading()
            if overFirst {
                XCTAssertEqual(files.add(pictures(2, from: 10)).why, over)
                XCTAssertEqual(files.add([], unread: 1).why, unread + over)
            } else {
                XCTAssertEqual(files.add([], unread: 1).why, unread)
                XCTAssertEqual(files.add(pictures(2, from: 10)).why, unread + over)
            }
            XCTAssertEqual(files.items.count, RoomMessage.maxFiles)
        }
    }

    /// A topic left and opened again (lead #3215): its box as it was — the words, the files, 「同时发送到群」 — and a lot
    /// still being read when it was left is in it too; another topic's box is its own.
    @MainActor
    func testATopicsBoxIsKeptWhileTheRoomIsOpen() async {
        let boxes = RoomTopicBoxes<File>()
        let left = boxes.box(5)
        left.draft = "看下"
        left.alsoRoom = true
        await left.attach(loading: { ([File(key: "a", name: "a.jpg")], 0) }).value
        let (gate, open) = AsyncStream<Void>.makeStream()
        let late = left.attach(loading: {
            for await _ in gate { break }
            return ([File(key: "b", name: "b.jpg")], 0)
        })
        let again = boxes.box(5)
        XCTAssertTrue(again === left)
        XCTAssertEqual(again.draft, "看下 [Image #1] ")
        XCTAssertTrue(again.alsoRoom)
        XCTAssertTrue(again.files.busy, "still reading what was picked before it was left")
        open.yield()
        open.finish()
        await late.value
        XCTAssertEqual(again.files.items.map(\.key), ["a", "b"])
        XCTAssertEqual(again.draft, "看下 [Image #1] [Image #2] ")
        let other = boxes.box(6)
        XCTAssertFalse(other === again)
        XCTAssertEqual(other.draft, "")
        XCTAssertTrue(other.files.items.isEmpty)
        XCTAssertFalse(other.alsoRoom)
        // Its token deleted from the words takes its file off, as in the room's box.
        again.draft = "看下 [Image #2] "
        XCTAssertEqual(again.files.items.map(\.key), ["b"])
    }

    /// A lot that comes to nothing lets go all the same: none picked after all says nothing, none read says so.
    @MainActor
    func testALotThatComesToNothingLetsGoAndSaysWhy() async {
        let box = Box()
        await box.attach(loading: { ([], 0) }).value
        XCTAssertFalse(box.files.busy)
        XCTAssertNil(box.sendError)
        await box.attach(loading: { ([], 2) }).value
        XCTAssertFalse(box.files.busy)
        XCTAssertEqual(box.sendError, "有 2 个文件读不出来或超过 25 MB，没有加上。")
        XCTAssertEqual(box.draft, "")
    }
}
