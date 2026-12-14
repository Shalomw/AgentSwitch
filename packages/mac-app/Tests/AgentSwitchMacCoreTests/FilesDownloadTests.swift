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
        let to = folder.appendingPathComponent("report.xlsx")
        let told = Told()
        try await client.downloadFile(path: "/Users/you/report.xlsx", to: to) { done, total in
            told.add(done)
            XCTAssertNil(total, "the fake says no length")
        }
        XCTAssertEqual(try String(contentsOf: to, encoding: .utf8), "abcdefg")
        XCTAssertEqual(told.all, [0, 3, 7])
    }

    func testOneThatDoesNotAllComeLeavesNothingAndARefusalIsSaid() async throws {
        let broken = DispatchFakeTransport.streaming { _, _ in (200, [Data("abc".utf8)], URLError(.networkConnectionLost)) }
        let to = folder.appendingPathComponent("big.zip")
        do {
            try await DaemonClient(port: 4711, transport: broken).downloadFile(path: "/x/big.zip", to: to) { _, _ in }
            XCTFail("a broken download is not done")
        } catch {}
        XCTAssertFalse(FileManager.default.fileExists(atPath: to.path), "what came of it is removed")

        let refused = DispatchFakeTransport.streaming { _, _ in (403, [Data(#"{"error":"scope"}"#.utf8)], nil) }
        do {
            try await DaemonClient(port: 4711, transport: refused).downloadFile(path: "/x/y", to: to) { _, _ in XCTFail("nothing told") }
            XCTFail("refused")
        } catch let DaemonError.http(status, message) {
            XCTAssertEqual(status, 403)
            XCTAssertEqual(message, "scope")
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: to.path))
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
