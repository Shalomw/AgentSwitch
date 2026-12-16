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
}
