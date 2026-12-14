import Foundation
import XCTest
@testable import AgentSwitchMacCore

/// Settings › Storage (docs/files-v0.md §17): the service's report and answers, the page's sentences and quick picks,
/// and this Mac's fetched copies — measured and removed in a temporary folder only, a link as itself.
final class StorageTests: XCTestCase {
    func testTheReportAndAnswersAsTheServiceSendsThem() async throws {
        let report = #"{"rooms":[{"id":"a","name":"小","bytes":10,"files":1},{"id":"b","name":"大","bytes":5000,"files":3}],"places":[{"key":"release-update","group":"cache","label":"下载的更新包","note":"n","bytes":100,"items":1,"busy":"更新正在下载或等待安装"},{"key":"uploads","group":"orphan","label":"没发出去的上传","note":"m","bytes":7,"items":2}]}"#
        let transport = DispatchFakeTransport { request, _ in
            switch (request.httpMethod ?? "", request.url?.path ?? "") {
            case ("GET", "/nodes/mini/storage"): return (200, Data(report.utf8))
            case ("POST", "/nodes/mini/storage/clear"):
                let body = try JSONSerialization.jsonObject(with: request.httpBody ?? Data()) as? [String: [String]]
                XCTAssertEqual(body?["keys"], ["uploads", "room-folders"])
                return (200, Data(#"{"results":[{"key":"uploads","bytes":7,"items":2},{"key":"room-folders","bytes":0,"items":0,"error":"清理失败"}],"report":\#(report)}"#.utf8))
            case ("POST", "/nodes/mini/rooms/r 1/files/remove"):
                return (200, Data(#"{"results":[{"path":"a.png","size":12},{"path":"x","error":"不是文件"}],"freed":12}"#.utf8))
            default: XCTFail("\(request)"); return (404, Data())
            }
        }
        let client = DaemonClient(port: 4711, transport: transport).onNode("mini")
        let got = try await client.storage()
        XCTAssertEqual(got.roomsBySize.map(\.name), ["大", "小"])
        XCTAssertEqual(got.caches.first?.busy, "更新正在下载或等待安装")
        XCTAssertEqual(got.orphans.map(\.key), ["uploads"])
        let cleared = try await client.clearStorage(["uploads", "room-folders"])
        XCTAssertEqual(cleared.freed, 7)
        XCTAssertEqual(cleared.errors, ["清理失败"])
        XCTAssertEqual(cleared.report, got)
        let removed = try await client.removeRoomFiles(["a.png", "x"], in: "r 1")
        XCTAssertEqual(removed.freed, 12)
        XCTAssertEqual(removed.results.map(\.error), [nil, "不是文件"])
    }

    func testThePagesSentences() {
        XCTAssertEqual(StorageWords.room(.init(id: "a", name: "x", bytes: 2_100, files: 3)), "2.1 KB · 3 个文件")
        XCTAssertEqual(StorageWords.freed(5_000_000), "已释放 5.0 MB。")
        let folders = StorageReport.Place(key: "room-folders", group: "orphan", label: "已删除群留下的共享文件夹", note: "", bytes: 1000, items: 1)
        let uploads = StorageReport.Place(key: "uploads", group: "orphan", label: "没发出去的上传", note: "", bytes: 1000, items: 1)
        XCTAssertTrue(StorageWords.clearQuestion([folders]).message.contains("移到废纸篓"))
        XCTAssertFalse(StorageWords.clearQuestion([folders]).message.contains("无法恢复"))
        XCTAssertTrue(StorageWords.clearQuestion([uploads]).message.contains("删除后无法恢复"))
        XCTAssertEqual(StorageWords.clearQuestion([folders, uploads]).title, "清理这 2 项？")
        XCTAssertEqual(StorageWords.removeQuestion(count: 2, bytes: 2000).message, "删除后无法恢复。")
        XCTAssertNil(StorageWords.dissolveFolder(bytes: 0, files: 0))
        XCTAssertEqual(StorageWords.dissolveFolder(bytes: 3_000_000, files: 4), "共享文件夹（3.0 MB）会移到废纸篓。")
    }

    func testTheQuickPicks() throws {
        let now = Date(timeIntervalSince1970: 100 * 86_400)
        func file(_ path: String, daysAgo: Double) throws -> RoomFiles.File {
            try JSONDecoder().decode(RoomFiles.File.self, from: Data(#"{"path":"\#(path)","size":1,"modifiedAt":\#(Int64((100 - daysAgo) * 86_400_000))}"#.utf8))
        }
        let files = [try file("a.PNG", daysAgo: 1), try file("notes/b.md", daysAgo: 31), try file("c.jpg", daysAgo: 30), try file("d.txt", daysAgo: 29)]
        XCTAssertEqual(StorageWords.pictures(files), ["a.PNG", "c.jpg"])
        XCTAssertEqual(StorageWords.older(files, now: now), ["notes/b.md", "c.jpg"])
    }

    func testThisMacsFetchedCopiesAreOnlyItsOwnFoldersAndALinkGoesAsALink() throws {
        let fm = FileManager.default
        let tmp = fm.temporaryDirectory.appendingPathComponent("storage-\(UUID().uuidString.prefix(8))")
        let outside = fm.temporaryDirectory.appendingPathComponent("storage-outside-\(UUID().uuidString.prefix(8))")
        defer { try? fm.removeItem(at: tmp); try? fm.removeItem(at: outside) }
        try fm.createDirectory(at: tmp.appendingPathComponent("agentswitch-files-ab12/x"), withIntermediateDirectories: true)
        try fm.createDirectory(at: tmp.appendingPathComponent("agentswitch-room-files/r1"), withIntermediateDirectories: true)
        try fm.createDirectory(at: tmp.appendingPathComponent("agentswitch-attach/t1"), withIntermediateDirectories: true)
        try fm.createDirectory(at: outside, withIntermediateDirectories: true)
        try Data(count: 1000).write(to: tmp.appendingPathComponent("agentswitch-files-ab12/x/a.bin"))
        try Data(count: 500).write(to: tmp.appendingPathComponent("agentswitch-room-files/r1/p.png"))
        try Data(count: 9).write(to: tmp.appendingPathComponent("agentswitch-attach/t1/keep.png"))
        try Data(count: 77).write(to: outside.appendingPathComponent("theirs.txt"))
        try fm.createSymbolicLink(at: tmp.appendingPathComponent("agentswitch-room-files/r1/link"), withDestinationURL: outside)

        XCTAssertEqual(MacFetchedCopies.folders(in: tmp).map(\.lastPathComponent), ["agentswitch-files-ab12", "agentswitch-room-files"])
        let had = MacFetchedCopies.measure(in: tmp)
        XCTAssertEqual(had.bytes, 1500, "the link is not followed")
        XCTAssertEqual(had.files, 3)
        let freed = MacFetchedCopies.clear(in: tmp)
        XCTAssertEqual(freed.bytes, 1500)
        XCTAssertTrue(fm.fileExists(atPath: outside.appendingPathComponent("theirs.txt").path), "what the link points at stays")
        XCTAssertTrue(fm.fileExists(atPath: tmp.appendingPathComponent("agentswitch-attach/t1/keep.png").path), "the service's attachments stay")
        XCTAssertEqual(MacFetchedCopies.folders(in: tmp), [])
    }
}
