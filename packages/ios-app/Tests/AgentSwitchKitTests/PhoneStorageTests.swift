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
}
