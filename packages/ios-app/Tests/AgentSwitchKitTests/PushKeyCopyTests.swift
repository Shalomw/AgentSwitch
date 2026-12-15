@testable import AgentSwitchLive
import XCTest

/// The push keys' copy in the app group (lead #2407): the process drawing the card on a real phone is kept from the
/// keychain and opens a pushed state with the copy. Made-up keys only.
final class PushKeyCopyTests: XCTestCase {
    private var folder: URL!
    private let key = Data((0..<32).map { UInt8($0) })
    private let other = Data((0..<32).map { UInt8(255 - $0) })

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("push-key-copy-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: folder)
    }

    func testTheCopyIsWrittenReadAndKeptFromBackups() throws {
        XCTAssertNil(PushKeyCopy.read(in: folder))
        var keys = PushKeys(current: key)
        keys.rotate(now: Date(timeIntervalSinceNow: -3600), to: other)
        XCTAssertTrue(PushKeyCopy.write(keys, in: folder))
        let read = try XCTUnwrap(PushKeyCopy.read(in: folder))
        XCTAssertEqual(read, keys, "the old key with when it was put aside")
        XCTAssertEqual(read.all(), [other, key])
        let url = try XCTUnwrap(PushKeyCopy.url(in: folder))
        XCTAssertEqual(try url.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup, true)
        let mode = try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int
        XCTAssertEqual(mode, 0o600)
        XCTAssertFalse(PushKeyCopy.write(keys, in: nil), "no group: none")
        XCTAssertNil(PushKeyCopy.read(in: nil))
    }

    func testTheSameKeysAreNotWrittenAgain() throws {
        let keys = PushKeys(current: key)
        XCTAssertTrue(PushKeyCopy.write(keys, in: folder))
        let url = try XCTUnwrap(PushKeyCopy.url(in: folder))
        let first = try FileManager.default.attributesOfItem(atPath: url.path)[.systemFileNumber] as? Int
        XCTAssertTrue(PushKeyCopy.write(keys, in: folder))
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: url.path)[.systemFileNumber] as? Int, first, "left as it was")
        var rotated = keys
        rotated.rotate(to: other)
        XCTAssertTrue(PushKeyCopy.write(rotated, in: folder))
        XCTAssertEqual(PushKeyCopy.read(in: folder), rotated, "a new key: written")
    }

    func testAnOldKeyInTheCopyIsLeftOutAfterSevenDays() throws {
        var keys = PushKeys(current: key)
        keys.rotate(now: Date(timeIntervalSinceNow: -8 * 24 * 3600), to: other)
        XCTAssertTrue(PushKeyCopy.write(keys, in: folder))
        XCTAssertEqual(PushKeyCopy.read(in: folder)?.all(), [other])
    }

    /// The copy first; the keychain only where the copy has not the state's key — not reached at all where it has.
    func testTheCardOpensWithTheCopyBeforeTheKeychain() {
        var asked = 0
        let keychain = { () -> PushKeyStore.Lookup in asked += 1; return .found(PushKeys(current: self.other)) }
        let fromCopy = LiveState.keys(for: PushSeal.kid(key), copy: PushKeys(current: key), keychain: keychain)
        XCTAssertEqual(fromCopy.keys, [key])
        XCTAssertEqual(fromCopy.said, "1 key(s) in the app group's copy")
        XCTAssertEqual(asked, 0, "the keychain not asked")

        let notIt = LiveState.keys(for: PushSeal.kid(other), copy: PushKeys(current: key), keychain: keychain)
        XCTAssertEqual(notIt.keys, [other, key])
        XCTAssertEqual(notIt.said, "1 key(s) in the app group's copy, not its; 1 key(s) in the keychain")

        let none = LiveState.keys(for: PushSeal.kid(key), copy: nil, keychain: { .missing(-25308) })
        XCTAssertEqual(none.keys, [])
        XCTAssertEqual(none.said, "no copy in the app group; keychain status -25308")
    }

    /// A sealed state opens with what the copy holds, as the drawing process reads it.
    func testASealedStateOpensWithTheCopysKeys() throws {
        let state = LiveState(rows: [], running: 1, waiting: 0)
        let sealed = try JSONEncoder().encode(try PushSeal.seal(try JSONEncoder().encode(state), key: other, purpose: .live))
        var keys = PushKeys(current: other)
        keys.rotate(to: key)
        XCTAssertTrue(PushKeyCopy.write(keys, in: folder))
        let decoder = JSONDecoder()
        decoder.userInfo[LiveState.keysKey] = PushKeyCopy.read(in: folder)?.all()
        XCTAssertEqual(try decoder.decode(LiveState.self, from: sealed), state, "a key put aside still opens")
    }
}
