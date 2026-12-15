import AgentSwitchLive
import XCTest

/// What the card leaves in the log and in the app group's file (lead #2361, #2363): kinds and counts only, never what
/// the state says; the file appended, capped, taken once. Made-up names only.
final class LiveLogTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("live-trail-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: folder)
    }

    func testAnErrorIsLoggedByItsKindAlone() throws {
        XCTAssertEqual(LiveLog.kind(PushSeal.Failure.noKey), "seal.noKey")
        let json = Data(#"{"rows":[],"running":"秘密的字","waiting":0}"#.utf8)
        XCTAssertThrowsError(try JSONDecoder().decode(LiveState.self, from: json)) { error in
            let kind = LiveLog.kind(error)
            XCTAssertEqual(kind, "decode.typeMismatch at running")
            XCTAssertFalse(kind.contains("秘密"), "never a value")
        }
        XCTAssertThrowsError(try JSONDecoder().decode(LiveState.self, from: Data(#"{"rows":[]}"#.utf8))) {
            XCTAssertEqual(LiveLog.kind($0), "decode.keyNotFound running at top")
        }
    }

    func testTheSummaryHasCountsAndNoText() {
        let state = LiveState(rows: [], running: 2, waiting: 1, rooms: [LiveState.Room(id: "r1", name: "周报小组", unread: 3)])
        let summary = LiveLog.summary(state)
        XCTAssertEqual(summary, "phase needsYou, rows 0, running 2, waiting 1, rooms 1, ended 0")
        XCTAssertFalse(summary.contains("周报"))
    }

    func testNoKeychainGroupIsSaidSo() {
        guard case .noGroup = PushKeyStore.lookup(group: nil) else { return XCTFail("no group") }
        XCTAssertEqual(PushKeyStore.Lookup.noGroup.summary, "no keychain group")
        XCTAssertEqual(PushKeyStore.Lookup.missing(-25308).summary, "keychain status -25308")
        var keys = PushKeys(current: Data(repeating: 1, count: 32))
        keys.rotate(to: Data(repeating: 2, count: 32))
        XCTAssertEqual(PushKeyStore.Lookup.found(keys).summary, "2 key(s) in the keychain")
        XCTAssertNil(PushKeyStore.load(group: nil))
    }

    func testTheTrailIsAppendedAndTakenOnce() {
        let now = Date(timeIntervalSince1970: 1_765_402_400.25)
        LiveTrail.add("state sealed: decoding", in: folder, now: now)
        LiveTrail.add("state sealed: opened, 812 bytes", in: folder, now: now.addingTimeInterval(1))
        let lines = LiveTrail.take(in: folder)
        XCTAssertEqual(lines.count, 2)
        XCTAssertTrue(lines[0].hasSuffix(" state sealed: decoding"), lines[0])
        XCTAssertTrue(lines[0].hasPrefix("2025-12-10T21:33:20.250Z "), "the time in UTC to the millisecond: \(lines[0])")
        XCTAssertTrue(lines[1].hasSuffix(" state sealed: opened, 812 bytes"))
        XCTAssertEqual(LiveTrail.take(in: folder), [], "taken once")
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.appendingPathComponent(LiveTrail.file).path))
        LiveTrail.add("after", in: folder)
        XCTAssertEqual(LiveTrail.take(in: folder).count, 1, "kept again after a take")
        XCTAssertEqual(LiveTrail.take(in: nil), [], "no group: nothing")
    }

    func testTheTrailStopsAtItsCap() throws {
        let url = folder.appendingPathComponent(LiveTrail.file)
        try Data(repeating: UInt8(ascii: "x"), count: LiveTrail.cap).write(to: url)
        LiveTrail.add("one more", in: folder)
        XCTAssertEqual(try Data(contentsOf: url).count, LiveTrail.cap, "nothing past the cap until it is taken")
    }

    /// A sealed state still opens and still fails as before, now with each step logged.
    func testASealedStateOpensWithTheLogging() throws {
        let key = Data((0..<32).map { UInt8($0) })
        let state = LiveState(rows: [], running: 1, waiting: 0)
        let sealed = try JSONEncoder().encode(try PushSeal.seal(try JSONEncoder().encode(state), key: key, purpose: .live))
        let decoder = JSONDecoder()
        decoder.userInfo[LiveState.keysKey] = [key]
        XCTAssertEqual(try decoder.decode(LiveState.self, from: sealed), state)
        decoder.userInfo[LiveState.keysKey] = [Data]()
        XCTAssertThrowsError(try decoder.decode(LiveState.self, from: sealed)) { XCTAssertEqual($0 as? PushSeal.Failure, .noKey) }
    }
}
