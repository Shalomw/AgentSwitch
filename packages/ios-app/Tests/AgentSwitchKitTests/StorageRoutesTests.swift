import XCTest
@testable import AgentSwitchKit

/// Settings › Storage on the phone (docs/files-v0.md §17): the Mac's report read, cleared, a room's files removed — its
/// words shown as they are.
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
                return (json(["results": [["key": "uploads", "bytes": 100, "items": 3], ["key": "room-folders", "bytes": 1024, "items": 1, "left": "废纸篓拿不走 1 个"]],
                              "report": ["rooms": [], "places": []]]), httpResponse(req.url))
            default:
                return (json(["results": [["path": "shots/a.png", "size": 70], ["path": "../x", "error": "不在共享文件夹里"]], "freed": 70]), httpResponse(req.url))
            }
        }
        let api = AgentSwitchAPI(endpoints: FixedEndpoint(lan), transport: transport, token: "tok")
        let got = try await api.storage()
        XCTAssertEqual(got.roomsBySize.map { $0.name }, ["设计", "周报"])
        XCTAssertEqual(got.caches.map { $0.key }, ["release-update"])
        XCTAssertEqual(got.caches.first?.busy, "更新正在下载或等待安装")
        XCTAssertEqual(got.orphans.map { $0.key }, ["room-folders", "uploads"])
        XCTAssertEqual(StorageWords.room(got.roomsBySize[0]), "4.8 MB · 34 个文件")

        let cleared = try await api.clearStorage(["uploads", "room-folders"])
        XCTAssertEqual(cleared.freed, 1124)
        XCTAssertEqual(cleared.problems(labels: ["room-folders": "已删除群的共享文件夹"]), ["“已删除群的共享文件夹”：废纸篓拿不走 1 个"])
        XCTAssertEqual(StorageWords.freed(cleared.freed), "已释放 1.1 KB。")

        let removed = try await api.removeRoomFiles(["shots/a.png", "../x"], in: "r 1")
        XCTAssertEqual(removed.freed, 70)
        XCTAssertEqual(removed.results.compactMap { $0.error }, ["不在共享文件夹里"])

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
        XCTAssertEqual(StorageWords.clearQuestion([trash]).message, "将释放约 2.0 KB。这些文件夹会移到废纸篓，需要时还能从那里找回。")
        XCTAssertEqual(StorageWords.clearQuestion([trash, uploads]).title, "清理这 2 项？")
        XCTAssertTrue(StorageWords.clearQuestion([uploads]).message.hasSuffix("删除后无法恢复。"))
        let now = Date(timeIntervalSince1970: 100 * 86_400)
        let files = [RoomFile(path: "a.PNG", size: 1, modifiedAt: 99 * 86_400_000), RoomFile(path: "b.md", size: 1, modifiedAt: 60 * 86_400_000),
                     RoomFile(path: "c.jpg", size: 1, modifiedAt: 10 * 86_400_000)]
        XCTAssertEqual(StorageWords.pictures(files), ["a.PNG", "c.jpg"])
        XCTAssertEqual(StorageWords.older(files, now: now), ["b.md", "c.jpg"])
    }
}
