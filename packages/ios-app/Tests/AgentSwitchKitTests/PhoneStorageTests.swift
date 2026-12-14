import XCTest
@testable import AgentSwitchKit

/// User #1032: what the phone keeps, how big, cleared — and only that.
final class PhoneStorageTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("phone-storage-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: root) }

    private func put(_ path: String, _ bytes: Int) throws {
        let url = root.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(repeating: 7, count: bytes).write(to: url)
    }

    func testEachPartIsMeasuredAndClearedAlone() throws {
        let caches = root.appendingPathComponent("Caches"), temp = root.appendingPathComponent("tmp")
        try put("Caches/agentswitch-files/mac/ab/notes.md", 5_000)
        try put("Caches/responses/0123/aa.json", 3_000)
        try put("tmp/record-pictures/Image 1.png", 2_000)
        try put("tmp/room-export-1/设计.agentswitch-room", 1_000)
        // Not ours to clear: a file on its way to the Mac, the system's own.
        try put("tmp/uploads/u1/photo.jpg", 9_000)
        try put("Caches/com.apple.thing/x", 9_000)

        try put("Group/live-avatars/0123456789ab.png", 4_000)
        let island = PhoneStorage.folders(.island, caches: caches, temp: temp, island: root.appendingPathComponent("Group/live-avatars"))
        XCTAssertGreaterThanOrEqual(PhoneStorage.bytes(island), 4_000)
        XCTAssertEqual(PhoneStorage.folders(.island, caches: caches, temp: temp, island: nil), [], "a build without the app group")
        let files = PhoneStorage.folders(.files, caches: caches, temp: temp)
        let pages = PhoneStorage.folders(.pages, caches: caches, temp: temp)
        let temporary = PhoneStorage.folders(.temporary, caches: caches, temp: temp)
        XCTAssertGreaterThanOrEqual(PhoneStorage.bytes(files), 5_000)
        XCTAssertGreaterThanOrEqual(PhoneStorage.bytes(pages), 3_000)
        XCTAssertGreaterThanOrEqual(PhoneStorage.bytes(temporary), 3_000)
        XCTAssertLessThan(PhoneStorage.bytes(temporary), 9_000, "not the upload")
        XCTAssertEqual(Set(temporary.map(\.lastPathComponent)), ["record-pictures", "room-export-1"])

        PhoneStorage.clear(files + temporary)
        XCTAssertEqual(PhoneStorage.bytes(files), 0)
        XCTAssertEqual(PhoneStorage.bytes(temporary), 0)
        XCTAssertGreaterThan(PhoneStorage.bytes(pages), 0, "a part not asked for stays")
        XCTAssertTrue(FileManager.default.fileExists(atPath: temp.appendingPathComponent("uploads/u1/photo.jpg").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: caches.appendingPathComponent("com.apple.thing/x").path))
    }

    func testNothingThereIsNothing() {
        XCTAssertEqual(PhoneStorage.bytes([root.appendingPathComponent("none")]), 0)
        PhoneStorage.clear([root.appendingPathComponent("none")])
    }

    /// What is in use stays (review #1116, #1299): a file downloading for the viewer, the viewer's picture, an export
    /// on its way to the share sheet; the rest of the same folders goes, and once let go, it goes too.
    func testWhatIsInUseStaysThroughAClearing() throws {
        let caches = root.appendingPathComponent("Caches"), temp = root.appendingPathComponent("tmp")
        try put("Caches/agentswitch-files/mac/ab/notes.md", 5_000)
        try put("Caches/agentswitch-files/mac/cd/old.pdf", 5_000)
        try put("tmp/record-pictures/Image 1.png", 2_000)
        try put("tmp/record-pictures/Image 2.png", 2_000)
        try put("tmp/room-export-1/设计.agentswitch-room", 1_000)
        let downloading = caches.appendingPathComponent("agentswitch-files/mac/ab", isDirectory: true)
        let shown = temp.appendingPathComponent("record-pictures/Image 1.png")
        let export = temp.appendingPathComponent("room-export-1", isDirectory: true)
        // Not there yet: held all the same.
        let coming = caches.appendingPathComponent("agentswitch-files/mac/ef", isDirectory: true)
        for url in [downloading, shown, export, coming] { PhoneStorage.hold(url) }
        defer { for url in [downloading, shown, export, coming] { PhoneStorage.release(url) } }

        let all = PhoneStorage.folders(.files, caches: caches, temp: temp) + PhoneStorage.folders(.temporary, caches: caches, temp: temp)
        PhoneStorage.clear(all)
        let fm = FileManager.default
        XCTAssertTrue(fm.fileExists(atPath: downloading.appendingPathComponent("notes.md").path))
        XCTAssertFalse(fm.fileExists(atPath: caches.appendingPathComponent("agentswitch-files/mac/cd").path))
        XCTAssertTrue(fm.fileExists(atPath: shown.path))
        XCTAssertFalse(fm.fileExists(atPath: temp.appendingPathComponent("record-pictures/Image 2.png").path))
        XCTAssertTrue(fm.fileExists(atPath: export.appendingPathComponent("设计.agentswitch-room").path))
        // Written into after the clearing: its folder is still there to take it.
        try fm.createDirectory(at: coming, withIntermediateDirectories: true)
        try Data(repeating: 1, count: 10).write(to: coming.appendingPathComponent("late.txt"))

        // Let go: the next clearing takes it.
        PhoneStorage.release(downloading)
        PhoneStorage.clear(all)
        XCTAssertFalse(fm.fileExists(atPath: downloading.path))
        XCTAssertTrue(fm.fileExists(atPath: shown.path))
        PhoneStorage.hold(downloading)
    }

    /// The same file opened twice: its folder stays until both are done (review #1308).
    func testAFolderHeldTwiceGoesWithTheLast() throws {
        try put("Caches/agentswitch-files/mac/ab/notes.md", 10)
        let dir = root.appendingPathComponent("Caches/agentswitch-files/mac/ab", isDirectory: true)
        PhoneStorage.hold(dir)
        PhoneStorage.hold(dir)
        PhoneStorage.release(dir, removing: true)
        XCTAssertTrue(FileManager.default.fileExists(atPath: dir.appendingPathComponent("notes.md").path), "the other still has it")
        PhoneStorage.release(dir, removing: true)
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir.path))
    }

    func testOnePlaceHasOneKeyThroughTheSystemsLinks() {
        let tmp = URL(fileURLWithPath: "/var/folders/x/not-there/a.png")
        XCTAssertEqual(PhoneStorage.key(tmp), PhoneStorage.key(URL(fileURLWithPath: "/private/var/folders/x/not-there/a.png")))
        // There, and not yet: the same place under the same folder.
        let there = root.appendingPathComponent("a", isDirectory: true)
        XCTAssertEqual(PhoneStorage.key(there.appendingPathComponent("b.png")) , PhoneStorage.key(root) + "/a/b.png")
    }
}
