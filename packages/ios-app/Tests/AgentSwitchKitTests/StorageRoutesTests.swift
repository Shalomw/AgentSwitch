import XCTest
@testable import AgentSwitchKit

/// Settings › Storage on the phone (docs/files-v0.md §17): the Mac's report read, cleared, a room's files removed — said
/// in the app's words by key and code (user #1752), the service's only where the app knows neither.
final class StorageRoutesTests: XCTestCase {
    private let lan = APIEndpoint(host: "192.168.1.5", port: 4713, kind: .lan)
    nonisolated(unsafe) private static let report: [String: Any] = [
        "rooms": [["id": "r2", "name": "周报", "bytes": 10, "files": 1], ["id": "r1", "name": "设计", "bytes": 5_000_000, "files": 34]],
        "places": [
            ["key": "release-update", "group": "cache", "label": "下载的更新包", "note": "下次更新会重新下载。", "bytes": 900, "items": 1, "busy": "更新正在下载或等待安装"],
            ["key": "room-folders", "group": "orphan", "label": "已删除群的共享文件夹", "note": "移到废纸篓。", "bytes": 2048, "items": 2],
            ["key": "uploads", "group": "orphan", "label": "没发出去的上传", "note": "一天内没有发出去。", "bytes": 100, "items": 3],
        ],
    ]

    func testTheReportClearingAndRemoving() async throws {
        let transport = FakeTransport { req, _ in
            switch req.url?.path {
            case "/storage": return (json(Self.report), httpResponse(req.url))
            case "/storage/clear":
                return (json(["results": [["key": "uploads", "bytes": 100, "items": 3], ["key": "room-folders", "bytes": 1024, "items": 1, "left": "废纸篓拿不走 1 个"],
                                          ["key": "attachments", "bytes": 0, "items": 0, "left": "…", "held": [["code": "no-copies", "count": 2], ["code": "unsure", "count": 1]]],
                                          ["key": "release-update", "bytes": 0, "items": 0, "error": "更新正在下载", "code": "updating"],
                                          ["key": "terminal-files", "bytes": 0, "items": 0, "error": "新的原因", "code": "later"]],
                              "report": ["rooms": [], "places": []]]), httpResponse(req.url))
            default:
                return (json(["results": [["path": "shots/a.png", "size": 70], ["path": "../x", "error": "不在共享文件夹里"], ["path": "_room/a.md", "error": "群自己的记录", "code": "record"], ["path": "b", "error": "新的原因", "code": "later"]], "freed": 70]), httpResponse(req.url))
            }
        }
        let api = AgentSwitchAPI(endpoints: FixedEndpoint(lan), transport: transport, token: "tok")
        let got = try await api.storage()
        XCTAssertEqual(got.roomsBySize.map { $0.name }, ["设计", "周报"])
        XCTAssertEqual(got.caches.map { $0.key }, ["release-update"])
        XCTAssertEqual(got.caches.first?.busy, "更新正在下载或等待安装")
        XCTAssertEqual(got.orphans.map { $0.key }, ["room-folders", "uploads"])
        XCTAssertEqual(StorageWords.room(got.roomsBySize[0]), "4.8 MB · 34 files")
        XCTAssertEqual(StorageWords.room(got.roomsBySize[1]), "10 B · 1 file")
        XCTAssertEqual(got.places.map(\.name), ["Downloaded Updates", "Deleted Channel Folders", "Unsent Uploads"])
        XCTAssertEqual(got.caches.first?.busyWords, "Updating")
        XCTAssertEqual(StorageReport.Place(key: "later", group: "cache", label: "以后的一项", note: "", bytes: 0, items: 0).name, "以后的一项")

        let cleared = try await api.clearStorage(["uploads", "room-folders"])
        XCTAssertEqual(cleared.freed, 1124)
        // By code where the app knows it; a Mac before's words, or a code not known, as the service says them.
        XCTAssertEqual(cleared.problems(names: [:]), [
            "Deleted Channel Folders: 废纸篓拿不走 1 个",
            "Closed Terminal Attachments: Kept attachments from 2 terminals: they hold pictures this Mac keeps no copies of, and old sessions would lose them. Kept the files of 1 terminal that may still be in use.",
            "Downloaded Updates: An update is downloading or waiting to install. Try again once it is installed.",
            "Closed Terminal Config Files: 新的原因",
        ])
        XCTAssertEqual(StorageWords.freed(cleared.freed), "Freed 1.1 KB.")
        XCTAssertEqual(StorageWords.held("pictures", 1), "Kept attachments from 1 terminal: they hold pictures no copy could be made of.")

        let removed = try await api.removeRoomFiles(["shots/a.png", "../x"], in: "r 1")
        XCTAssertEqual(removed.freed, 70)
        // By code where the app knows it; a Mac before's words, or a code not known, as the service says them.
        XCTAssertEqual(removed.results.compactMap { $0.errorWords }, ["不在共享文件夹里", "The channel's own record; not deleted.", "新的原因"])

        XCTAssertEqual(transport.requests.map { "\($0.httpMethod ?? "") \($0.url?.path ?? "")" },
                       ["GET /storage", "POST /storage/clear", "POST /rooms/r 1/files/remove"])
        XCTAssertEqual(String(data: transport.requests[1].httpBody ?? Data(), encoding: .utf8), #"{"keys":["uploads","room-folders"]}"#)
        XCTAssertEqual(String(data: transport.requests[2].httpBody ?? Data(), encoding: .utf8), #"{"paths":["shots\/a.png","..\/x"]}"#)
    }

    func testAnOlderMacSaysSo() async {
        let transport = FakeTransport { req, _ in (json(["error": "not found"]), httpResponse(req.url, status: 404)) }
        let api = AgentSwitchAPI(endpoints: FixedEndpoint(lan), transport: transport, token: "tok")
        do { _ = try await api.storage(); XCTFail() } catch APIError.http(let status, _) { XCTAssertEqual(status, 404) } catch { XCTFail("\(error)") }
    }

    func testTheQuestionsAndQuickPicks() {
        let trash = StorageReport.Place(key: "room-folders", group: "orphan", label: "已删除群的共享文件夹", note: "", bytes: 2048, items: 2)
        let uploads = StorageReport.Place(key: "uploads", group: "orphan", label: "没发出去的上传", note: "", bytes: 1024, items: 1)
        XCTAssertEqual(StorageWords.clearWord([trash]), "Move to Trash")
        XCTAssertEqual(StorageWords.clearWord([trash, uploads]), "Clear")
        XCTAssertEqual(StorageWords.clearQuestion([trash]).message, "About 2.0 KB will be freed. The folders go to the Trash, where they can be restored.")
        XCTAssertEqual(StorageWords.clearQuestion([trash]).title, "Clear Deleted Channel Folders?")
        XCTAssertEqual(StorageWords.clearQuestion([trash, uploads]).title, "Clear These 2 Items?")
        XCTAssertTrue(StorageWords.clearQuestion([uploads]).message.hasSuffix("This cannot be undone."))
        XCTAssertEqual(StorageWords.removeQuestion(count: 1, bytes: 2048).title, "Delete 1 file (2.0 KB)?")
        let now = Date(timeIntervalSince1970: 100 * 86_400)
        let files = [RoomFile(path: "a.PNG", size: 1, modifiedAt: 99 * 86_400_000), RoomFile(path: "b.md", size: 1, modifiedAt: 60 * 86_400_000),
                     RoomFile(path: "c.jpg", size: 1, modifiedAt: 10 * 86_400_000)]
        XCTAssertEqual(StorageWords.pictures(files), ["a.PNG", "c.jpg"])
        XCTAssertEqual(StorageWords.older(files, now: now), ["b.md", "c.jpg"])
    }
}
