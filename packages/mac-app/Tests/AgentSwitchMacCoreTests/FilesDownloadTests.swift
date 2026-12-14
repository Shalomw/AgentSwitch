import Foundation
import XCTest
@testable import AgentSwitchMacCore

/// `Download` as a browser's (user #1015): written as it comes, how far told, nothing left of one that did not all come;
/// a terminal's attachments' folder in Places.
final class FilesDownloadTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("files-download-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: folder) }

    private final class Told: @unchecked Sendable {
        private let lock = NSLock()
        private var list: [Int64] = []
        func add(_ n: Int64) { lock.withLock { list.append(n) } }
        var all: [Int64] { lock.withLock { list } }
    }

    func testAFileIsWrittenAsItComesAndHowFarIsTold() async throws {
        let transport = DispatchFakeTransport.streaming { request, _ in
            XCTAssertEqual(request.url?.path, "/nodes/mini/files/content")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Accept"), "*/*")
            return (200, [Data("abc".utf8), Data("defg".utf8)], nil)
        }
        let client = DaemonClient(port: 4711, transport: transport).onNode("mini")
        let told = Told()
        let to = try await client.downloadFile(path: "/Users/you/report.xlsx", into: folder, name: "report.xlsx") { url, done, total in
            told.add(done)
            XCTAssertEqual(url.lastPathComponent, "report.xlsx")
            XCTAssertNil(total, "the fake says no length")
        }
        XCTAssertEqual(to, folder.appendingPathComponent("report.xlsx"))
        XCTAssertEqual(try String(contentsOf: to, encoding: .utf8), "abcdefg")
        XCTAssertEqual(told.all, [0, 3, 7])
    }

    func testOneThatDoesNotAllComeLeavesNothingAndARefusalMakesNothing() async throws {
        let broken = DispatchFakeTransport.streaming { _, _ in (200, [Data("abc".utf8)], URLError(.networkConnectionLost)) }
        do {
            try await DaemonClient(port: 4711, transport: broken).downloadFile(path: "/x/big.zip", into: folder, name: "big.zip") { _, _, _ in }
            XCTFail("a broken download is not done")
        } catch {}
        XCTAssertEqual(try names(), [], "what came of it is removed")

        let refused = DispatchFakeTransport.streaming { _, _ in (403, [Data(#"{"error":"scope"}"#.utf8)], nil) }
        do {
            try await DaemonClient(port: 4711, transport: refused).downloadFile(path: "/x/y", into: folder, name: "y") { _, _, _ in XCTFail("nothing told") }
            XCTFail("refused")
        } catch let DaemonError.http(status, message) {
            XCTAssertEqual(status, 403)
            XCTAssertEqual(message, "scope")
        }
        XCTAssertEqual(try names(), [], "nothing made")
    }

    /// Review #1066: two downloads of one name at once, answered late, one of them failing — each its own file, and
    /// the failing one removes only its own.
    func testTwoDownloadsOfOneNameNeverShareAFile() async throws {
        let transport = DispatchFakeTransport.streaming { request, _ in
            if request.url?.query?.contains("a%2Freport") == true || request.url?.query?.contains("a/report") == true {
                try await Task.sleep(for: .milliseconds(150))
                return (200, [Data("first".utf8)], URLError(.networkConnectionLost))
            }
            try await Task.sleep(for: .milliseconds(50))
            return (200, [Data("second".utf8)], nil)
        }
        let client = DaemonClient(port: 4711, transport: transport)
        let dir: URL = folder
        async let first: URL? = try? client.downloadFile(path: "/a/report.xlsx", into: dir, name: "report.xlsx") { _, _, _ in }
        async let second: URL? = try? client.downloadFile(path: "/b/report.xlsx", into: dir, name: "report.xlsx") { _, _, _ in }
        let (a, b) = await (first, second)
        XCTAssertNil(a, "the first failed")
        let kept = try XCTUnwrap(b)
        XCTAssertEqual(try String(contentsOf: kept, encoding: .utf8), "second", "the one that came is whole")
        XCTAssertEqual(try names(), [kept.lastPathComponent], "the failed one removed its own file only")

        // Both coming at once, slowly: two names.
        let slow = DispatchFakeTransport.streaming { request, _ in
            try await Task.sleep(for: .milliseconds(80))
            return (200, [Data((request.url?.query ?? "").utf8)], nil)
        }
        let other = DaemonClient(port: 4711, transport: slow)
        async let x = other.downloadFile(path: "/c/notes.md", into: dir, name: "notes.md") { _, _, _ in }
        async let y = other.downloadFile(path: "/d/notes.md", into: dir, name: "notes.md") { _, _, _ in }
        let (u, v) = try await (x, y)
        XCTAssertNotEqual(u, v)
        XCTAssertEqual(Set([u.lastPathComponent, v.lastPathComponent]), ["notes.md", "notes 2.md"])
    }

    /// Review #1066: a file of that name put there while the download waits is left alone, the download taking the next
    /// number; and when that download fails it is still left alone.
    func testAFilePutThereMeanwhileIsNeverTouched() async throws {
        let theirs = folder.appendingPathComponent("plan.pdf")
        let dir: URL = folder
        let late = DispatchFakeTransport.streaming { _, _ in
            try Data("theirs".utf8).write(to: dir.appendingPathComponent("plan.pdf"))
            return (200, [Data("ours".utf8)], nil)
        }
        let ours = try await DaemonClient(port: 4711, transport: late).downloadFile(path: "/x/plan.pdf", into: folder, name: "plan.pdf") { _, _, _ in }
        XCTAssertEqual(ours.lastPathComponent, "plan 2.pdf")
        XCTAssertEqual(try String(contentsOf: theirs, encoding: .utf8), "theirs")
        XCTAssertEqual(try String(contentsOf: ours, encoding: .utf8), "ours")

        // Ours taken, then replaced by another file under the same name before it fails: that one stays.
        let swapped = DispatchFakeTransport.streaming { _, _ in (200, [Data("a".utf8)], URLError(.networkConnectionLost)) }
        let told = Told()
        do {
            try await DaemonClient(port: 4711, transport: swapped).downloadFile(path: "/x/memo.txt", into: folder, name: "memo.txt") { url, done, _ in
                told.add(done)
                if done == 0 {
                    try? FileManager.default.removeItem(at: url)
                    try? Data("someone else's".utf8).write(to: url)
                }
            }
            XCTFail("broken")
        } catch {}
        XCTAssertEqual(try String(contentsOf: folder.appendingPathComponent("memo.txt"), encoding: .utf8), "someone else's")
    }

    /// Review #1082: the path replaced by another file while the download comes, and the download then comes whole —
    /// not taken for the download (nor marked, nor shown), and the other file left as it is.
    func testAFileReplacedWhileItComesIsNotTakenForTheDownload() async throws {
        let replaced = DispatchFakeTransport.streaming { _, _ in (200, [Data("one".utf8), Data("two".utf8)], nil) }
        do {
            try await DaemonClient(port: 4711, transport: replaced).downloadFile(path: "/x/a.txt", into: folder, name: "a.txt") { url, done, _ in
                if done == 3 {
                    try? FileManager.default.removeItem(at: url)
                    try? Data("another".utf8).write(to: url)
                }
            }
            XCTFail("not the download")
        } catch let error as FilesDownloads.Replaced {
            XCTAssertEqual(error.name, "a.txt")
        }
        XCTAssertEqual(try String(contentsOf: folder.appendingPathComponent("a.txt"), encoding: .utf8), "another")
        XCTAssertEqual(try names(), ["a.txt"])
    }

    private func names() throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted()
    }

    func testTheFootLineSaysHowFar() {
        XCTAssertEqual(FilesWords.downloading(["/a/report.xlsx"], done: 512, total: 1024), "正在下载“report.xlsx”… 50%")
        XCTAssertEqual(FilesWords.downloading(["/a/x", "/a/y"], done: 3, total: 3), "正在下载 2 项… 100%")
        XCTAssertEqual(FilesWords.downloading(["/a/report.xlsx"], done: 512, total: nil), "正在下载“report.xlsx”…")
    }

    func testATerminalsAttachmentsAreInTheTemporaryFolderOnceSomethingCame() throws {
        XCTAssertEqual(TerminalAttachments.folder(of: "t1", temporary: folder), folder.appendingPathComponent("agentswitch-attach/t1").path)
        XCTAssertNil(TerminalAttachments.existing(of: "t1", temporary: folder), "nothing attached yet")
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("agentswitch-attach/t1"), withIntermediateDirectories: true)
        XCTAssertEqual(TerminalAttachments.existing(of: "t1", temporary: folder), TerminalAttachments.folder(of: "t1", temporary: folder))
    }
}

/// The Files column along with the window (user #1015; review #1070).
final class FilesFollowingTests: XCTestCase {
    func testTheColumnGoesAlongWhileItStillShowsThePlaceBefore() {
        var f = FilesFollowing()
        f.pages(on: nil)
        XCTAssertNil(f.at("/r/a", node: nil, open: false, root: "/home"), "closed: nothing moves")
        XCTAssertEqual(f.followed, "/r/a")
        // Opened at the channel's folder, then another channel: along.
        XCTAssertEqual(f.at("/r/b", node: nil, open: true, root: "/r/a"), "/r/b")
        // The pane in focus on Terminals.
        XCTAssertEqual(f.at("/p/lumen", node: nil, open: true, root: "/r/b"), "/p/lumen")
        // A page with no place (Browser) moves nothing and forgets nothing.
        XCTAssertNil(f.at(nil, node: nil, open: true, root: "/p/lumen"))
        XCTAssertEqual(f.at("/r/b", node: nil, open: true, root: "/p/lumen"), "/r/b")
        // The user went elsewhere: it stays, through further changes.
        XCTAssertNil(f.at("/p/lumen", node: nil, open: true, root: "/Users/you/Desktop"))
        XCTAssertNil(f.at("/r/a", node: nil, open: true, root: "/Users/you/Desktop"))
    }

    /// The start still being asked (root nil) is overtaken by the place followed; another channel not read yet keeps
    /// the place before until it is.
    func testWhileTheStartIsAskedAndWhileAChannelIsNotReadYet() {
        var f = FilesFollowing()
        f.pages(on: nil)
        XCTAssertEqual(f.at("/r/a", node: nil, open: true, root: nil), "/r/a")
        XCTAssertNil(f.at(nil, node: nil, open: true, root: "/r/a"), "the next channel not read yet")
        XCTAssertEqual(f.at("/r/b", node: nil, open: true, root: "/r/a"), "/r/b", "read: along from the one before")
    }

    /// Another node's pages: the place before was the other node's, and an answer of the node before is not taken.
    func testAnotherNodeStartsAfreshAndTheSameNodeMadeAgainKeepsItsPlace() {
        var f = FilesFollowing()
        f.pages(on: nil)
        _ = f.at("/r/a", node: nil, open: true, root: "/r/a")
        f.pages(on: nil)
        XCTAssertEqual(f.followed, "/r/a", "the window closed and opened on this Mac: the place kept")
        XCTAssertEqual(f.at("/p/x", node: nil, open: true, root: "/r/a"), "/p/x", "and still followed")
        f.pages(on: "mini")
        XCTAssertNil(f.followed)
        XCTAssertNil(f.at("/r/late", node: nil, open: true, root: "/home/mini"), "a late place of the node before")
        XCTAssertNil(f.followed)
        XCTAssertNil(f.at("/home/mini/r/a", node: "mini", open: true, root: "/home/mini"), "a column the user had there stays")
        XCTAssertEqual(f.at("/home/mini/r/b", node: "mini", open: true, root: "/home/mini/r/a"), "/home/mini/r/b")
    }
}

extension FilesFollowingTests {
    /// Review #1083: opened on a channel not read yet, the column's start comes first (root set), then the channel —
    /// it goes there, the user not having gone anywhere; having gone somewhere, it does not.
    func testTheStartFirstAndTheChannelAfterStillGoesToTheChannel() {
        var f = FilesFollowing()
        f.pages(on: nil)
        XCTAssertNil(f.at(nil, node: nil, open: true, root: "/Users/you", awaiting: true), "not read yet")
        XCTAssertEqual(f.at("/r/a", node: nil, open: true, root: "/Users/you", awaiting: true), "/r/a")
        var g = FilesFollowing()
        g.pages(on: nil)
        XCTAssertNil(g.at("/r/a", node: nil, open: true, root: "/Users/you/Desktop", awaiting: false), "the user went elsewhere first")
    }
}
