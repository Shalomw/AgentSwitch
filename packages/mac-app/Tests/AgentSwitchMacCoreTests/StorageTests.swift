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
        XCTAssertEqual(StorageWords.room(.init(id: "a", name: "x", bytes: 2_100, files: 3), zh: true), "2.1 KB · 3 个文件")
        XCTAssertEqual(StorageWords.freed(5_000_000, zh: true), "已释放 5.0 MB")
        let folders = StorageReport.Place(key: "room-folders", group: "orphan", label: "已删除群留下的共享文件夹", note: "", bytes: 1000, items: 1)
        let uploads = StorageReport.Place(key: "uploads", group: "orphan", label: "没发出去的上传", note: "", bytes: 1000, items: 1)
        XCTAssertTrue(StorageWords.clearQuestion([folders], zh: true).message.contains("移到废纸篓"))
        XCTAssertFalse(StorageWords.clearQuestion([folders], zh: true).message.contains("无法恢复"))
        XCTAssertTrue(StorageWords.clearQuestion([uploads], zh: true).message.contains("删除后无法恢复"))
        XCTAssertEqual(StorageWords.clearQuestion([folders, uploads], zh: true).title, "清理这 2 项？")
        XCTAssertEqual(StorageWords.clearQuestion([uploads], zh: true).title, "清理“未发送的上传”？")
        XCTAssertEqual(StorageWords.removeQuestion(count: 2, bytes: 2000, zh: true).message, "删除后无法恢复")
        XCTAssertNil(StorageWords.dissolveFolder(bytes: 0, files: 0))
        XCTAssertEqual(StorageWords.dissolveFolder(bytes: 3_000_000, files: 4), "共享文件夹（3.0 MB）会移到废纸篓")
        // English, as the iPhone says it (user #1752, lead #1759).
        XCTAssertEqual(StorageWords.room(.init(id: "a", name: "x", bytes: 2_100, files: 1), zh: false), "2.1 KB · 1 file")
        XCTAssertEqual(StorageWords.freed(5_000_000, zh: false), "Freed 5.0 MB.")
        XCTAssertEqual(StorageWords.clearQuestion([folders], zh: false).title, "Clear Deleted Channel Folders?")
        XCTAssertEqual(StorageWords.clearQuestion([folders, uploads], zh: false).title, "Clear These 2 Items?")
        XCTAssertEqual(StorageWords.clearQuestion([uploads], zh: false).message, "About 1.0 KB will be freed. This cannot be undone.")
        XCTAssertEqual(StorageWords.removeQuestion(count: 2, bytes: 2000, zh: false).title, "Delete 2 files (2.0 KB)?")
    }

    func testAPlaceAndWhatBecameOfItAreSaidByKeyAndCode() throws {
        // lead #1759: each place by its key, the service's label only for one the app does not know; `busy` of an
        // update as `Updating`; no note.
        let update = StorageReport.Place(key: "release-update", group: "cache", label: "下载的更新包", note: "n", bytes: 1, items: 1, busy: "更新正在下载或等待安装")
        let other = StorageReport.Place(key: "new-thing", group: "cache", label: "新的一项", note: "", bytes: 1, items: 1, busy: "忙")
        XCTAssertEqual([update.name(zh: false), update.name(zh: true), other.name(zh: false)], ["Downloaded Updates", "已下载的更新", "新的一项"])
        XCTAssertEqual([update.busyWords(zh: false), update.busyWords(zh: true), other.busyWords(zh: false)], ["Updating", "正在更新", "忙"])
        XCTAssertEqual(["kept-pictures", "attachments", "uploads", "terminal-files", "room-folders"].compactMap { StorageWords.name($0, zh: false) },
                       ["Session Image Copies", "Closed Terminal Attachments", "Unsent Uploads", "Closed Terminal Config Files", "Deleted Channel Folders"])
        let cleared = try JSONDecoder().decode(StorageCleared.self, from: Data(#"""
        {"results":[
          {"key":"attachments","bytes":0,"items":0,"left":"留下了","held":[{"code":"no-copies","count":2},{"code":"unsure","count":1}]},
          {"key":"room-folders","bytes":0,"items":0,"left":"废纸篓拿不走 1 个","held":[{"code":"trash","count":1},{"code":"new","count":1}]},
          {"key":"uploads","bytes":0,"items":0,"error":"不在","code":"absent"},
          {"key":"terminal-files","bytes":0,"items":0,"error":"新的原因","code":"new"},
          {"key":"kept-pictures","bytes":0,"items":0,"error":"旧节点的话"}],
         "report":{"rooms":[],"places":[]}}
        """#.utf8))
        XCTAssertEqual(cleared.problems(names: [:], zh: false), [
            "Closed Terminal Attachments: Kept attachments from 2 terminals: they hold pictures this node keeps no copies of, and old sessions would lose them. Kept the files of 1 terminal that may still be in use.",
            "Deleted Channel Folders: 废纸篓拿不走 1 个",
            "Unsent Uploads: Not on this node.",
            "Closed Terminal Config Files: 新的原因",
            "Session Image Copies: 旧节点的话",
        ])
        XCTAssertEqual(cleared.problems(names: [:], zh: true).first, "“已关闭终端的附件”：保留了 2 个终端的附件：这台节点不保存图片副本，旧会话会丢失这些图片；保留了 1 个可能还在使用的终端的文件")
        XCTAssertEqual(StorageWords.refused("clearing", zh: false), "Already clearing. Try again in a moment.")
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
        let column = MacFetchedCopies.newFilesFolder(in: tmp)
        let room = MacFetchedCopies.roomFolder("r1", in: tmp)
        try fm.createDirectory(at: column.appendingPathComponent("x"), withIntermediateDirectories: true)
        try fm.createDirectory(at: room, withIntermediateDirectories: true)
        try fm.createDirectory(at: tmp.appendingPathComponent("agentswitch-files-AB12CD34/x"), withIntermediateDirectories: true)
        try fm.createDirectory(at: tmp.appendingPathComponent("agentswitch-room-files/r2"), withIntermediateDirectories: true)
        try fm.createDirectory(at: tmp.appendingPathComponent("agentswitch-attach/t1"), withIntermediateDirectories: true)
        try fm.createDirectory(at: outside, withIntermediateDirectories: true)
        try Data(count: 1000).write(to: column.appendingPathComponent("x/a.bin"))
        try Data(count: 500).write(to: room.appendingPathComponent("p.png"))
        try Data(count: 30).write(to: tmp.appendingPathComponent("agentswitch-files-AB12CD34/x/old.bin"))
        try Data(count: 20).write(to: tmp.appendingPathComponent("agentswitch-room-files/r2/old.png"))
        try Data(count: 9).write(to: tmp.appendingPathComponent("agentswitch-attach/t1/keep.png"))
        try Data(count: 77).write(to: outside.appendingPathComponent("theirs.txt"))
        try fm.createSymbolicLink(at: room.appendingPathComponent("link"), withDestinationURL: outside)

        XCTAssertEqual(MacFetchedCopies.folders(in: tmp).map(\.lastPathComponent).sorted(),
                       [column.lastPathComponent, "agentswitch-files-AB12CD34", "agentswitch-room-files", "r1"].sorted())
        let had = MacFetchedCopies.measure(in: tmp)
        XCTAssertEqual(had.bytes, 1550, "the link is not followed")
        XCTAssertEqual(had.files, 5)
        let freed = MacFetchedCopies.clear(in: tmp)
        XCTAssertEqual(freed.bytes, had.bytes, "what is freed is what was counted")
        XCTAssertEqual(freed.files, had.files)
        XCTAssertTrue(fm.fileExists(atPath: outside.appendingPathComponent("theirs.txt").path), "what the link points at stays")
        XCTAssertTrue(fm.fileExists(atPath: tmp.appendingPathComponent("agentswitch-attach/t1/keep.png").path), "the service's attachments stay")
        XCTAssertEqual(MacFetchedCopies.folders(in: tmp), [])
    }

    /// Review #1130: the same prefix in another form, a file of the name, a link of the name, a folder in use — all stay.
    func testOnlyTheExactFormIsTakenAndWhatIsInUseStays() throws {
        let fm = FileManager.default
        let tmp = fm.temporaryDirectory.appendingPathComponent("storage-\(UUID().uuidString.prefix(8))")
        let outside = fm.temporaryDirectory.appendingPathComponent("storage-outside-\(UUID().uuidString.prefix(8))")
        defer { try? fm.removeItem(at: tmp); try? fm.removeItem(at: outside) }
        try fm.createDirectory(at: outside, withIntermediateDirectories: true)
        try Data(count: 77).write(to: outside.appendingPathComponent("theirs.txt"))
        let others = ["agentswitch-files-preview", "agentswitch-files-ab12cd34", "agentswitch-files-AB12", "agentswitch-files-AB12CD34X", "agentswitch-files-AB12CD3G"]
        for name in others {
            try fm.createDirectory(at: tmp.appendingPathComponent(name), withIntermediateDirectories: true)
            try Data(count: 5).write(to: tmp.appendingPathComponent("\(name)/f"))
        }
        try fm.createDirectory(at: tmp, withIntermediateDirectories: true)
        try Data(count: 5).write(to: tmp.appendingPathComponent("agentswitch-files-0000AAAA"))
        try fm.createSymbolicLink(at: tmp.appendingPathComponent("agentswitch-room-files"), withDestinationURL: outside)
        let inUse = MacFetchedCopies.newFilesFolder(in: tmp)
        let shown = MacFetchedCopies.roomFolder("r1", in: tmp)
        let idle = MacFetchedCopies.roomFolder("r2", in: tmp)
        for f in [inUse, shown, idle] {
            try fm.createDirectory(at: f, withIntermediateDirectories: true)
            try Data(count: 10).write(to: f.appendingPathComponent("c.bin"))
        }
        let claims = MacCopyClaims()
        let held = [claims.claim(inUse), claims.claim(shown)]

        XCTAssertEqual(MacFetchedCopies.folders(in: tmp, keeping: claims.held()), [idle])
        XCTAssertEqual(MacFetchedCopies.measure(in: tmp, claims: claims).bytes, 10)
        XCTAssertEqual(MacFetchedCopies.clear(in: tmp, claims: claims).bytes, 10)
        for name in others { XCTAssertTrue(fm.fileExists(atPath: tmp.appendingPathComponent("\(name)/f").path), name) }
        XCTAssertTrue(fm.fileExists(atPath: tmp.appendingPathComponent("agentswitch-files-0000AAAA").path), "a file of the name stays")
        XCTAssertTrue(fm.fileExists(atPath: outside.appendingPathComponent("theirs.txt").path), "a link of the name is not gone into")
        XCTAssertTrue(fm.fileExists(atPath: inUse.appendingPathComponent("c.bin").path), "an open column's folder stays")
        XCTAssertTrue(fm.fileExists(atPath: shown.appendingPathComponent("c.bin").path), "a shown file's folder stays")
        XCTAssertFalse(fm.fileExists(atPath: idle.path))
        withExtendedLifetime(held) {}

        // The app's own folder as a link: nothing in it is taken.
        let linkedTmp = fm.temporaryDirectory.appendingPathComponent("storage-linked-\(UUID().uuidString.prefix(8))")
        defer { try? fm.removeItem(at: linkedTmp) }
        try fm.createDirectory(at: linkedTmp, withIntermediateDirectories: true)
        try fm.createDirectory(at: outside.appendingPathComponent("files-AAAA0000"), withIntermediateDirectories: true)
        try fm.createSymbolicLink(at: MacFetchedCopies.root(in: linkedTmp), withDestinationURL: outside)
        XCTAssertEqual(MacFetchedCopies.folders(in: linkedTmp), [])
    }

    /// Review #1140: a slow fetch claims its folder before making it; a clearing meanwhile leaves it, and once the claim
    /// goes the next clearing takes it.
    func testAFetchThatClaimedItsFolderKeepsItThroughAClearing() throws {
        let fm = FileManager.default
        let tmp = fm.temporaryDirectory.appendingPathComponent("storage-\(UUID().uuidString.prefix(8))")
        defer { try? fm.removeItem(at: tmp) }
        let claims = MacCopyClaims()
        let folder = MacFetchedCopies.roomFolder("r1", in: tmp)
        var claim: MacCopyClaim? = claims.claim(folder)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        XCTAssertEqual(MacFetchedCopies.clear(in: tmp, claims: claims).bytes, 0, "the fetch is still on its way")
        try Data(count: 40).write(to: folder.appendingPathComponent("p.png"))
        XCTAssertTrue(fm.fileExists(atPath: folder.appendingPathComponent("p.png").path))
        withExtendedLifetime(claim) {}
        claim = nil
        XCTAssertEqual(MacFetchedCopies.clear(in: tmp, claims: claims).bytes, 40)
        XCTAssertFalse(fm.fileExists(atPath: folder.path))
    }

    /// Clearings over and over on another thread while fetches claim, make, write and read their folders: none loses its file.
    func testClearingsAndFetchesAtOnceNeverLoseAFetchedFile() throws {
        let fm = FileManager.default
        let tmp = fm.temporaryDirectory.appendingPathComponent("storage-\(UUID().uuidString.prefix(8))")
        defer { try? fm.removeItem(at: tmp) }
        try fm.createDirectory(at: tmp, withIntermediateDirectories: true)
        let claims = MacCopyClaims()
        let stop = NSLock()
        nonisolated(unsafe) var done = false
        let cleared = expectation(description: "clearings")
        Thread.detachNewThread {
            while true {
                stop.lock(); let d = done; stop.unlock()
                if d { break }
                MacFetchedCopies.clear(in: tmp, claims: claims)
            }
            cleared.fulfill()
        }
        var lost = 0
        for i in 0..<300 {
            let folder = MacFetchedCopies.roomFolder("r\(i % 3)", in: tmp)
            let claim = claims.claim(folder)
            try? fm.createDirectory(at: folder, withIntermediateDirectories: true)
            let file = folder.appendingPathComponent("f\(i)")
            if (try? Data(count: 8).write(to: file)) == nil || !fm.fileExists(atPath: file.path) { lost += 1 }
            withExtendedLifetime(claim) {}
        }
        stop.lock(); done = true; stop.unlock()
        wait(for: [cleared], timeout: 30)
        XCTAssertEqual(lost, 0)
        // What an interrupted clearing left in the app's folder is taken next time.
        let away = MacFetchedCopies.root(in: tmp).appendingPathComponent(".clearing-left")
        try fm.createDirectory(at: away, withIntermediateDirectories: true)
        try Data(count: 3).write(to: away.appendingPathComponent("x"))
        MacFetchedCopies.clear(in: tmp, claims: claims)
        XCTAssertFalse(fm.fileExists(atPath: away.path))
    }

    func testWhyAClearingLeftSomethingIsRead() throws {
        let json = #"{"results":[{"key":"attachments","bytes":10,"items":1,"left":"1 个终端的附件里有图片没能留副本，先没删。"},{"key":"uploads","bytes":0,"items":0,"error":"busy"}],"report":{"rooms":[],"places":[]}}"#
        let done = try JSONDecoder().decode(StorageCleared.self, from: Data(json.utf8))
        XCTAssertEqual(done.results[0].left, "1 个终端的附件里有图片没能留副本，先没删。")
        XCTAssertEqual(done.errors, ["1 个终端的附件里有图片没能留副本，先没删。", "busy"])
    }

    func testWhyAFileWasNotDeletedIsSaidInTheAppsLanguage() throws {
        // lead #1808: by its code; one not known, the service's words.
        let json = #"{"freed":0,"results":[{"path":"a.png","error":"这个文件不在共享文件夹里了","code":"gone"},{"path":"b","error":"EPERM","code":"failed"},{"path":"c","error":"新的原因","code":"later"},{"path":"d.png","size":3}]}"#
        let done = try JSONDecoder().decode(RoomFilesRemoved.self, from: Data(json.utf8))
        XCTAssertEqual(done.results.map { $0.problem(zh: false) }, ["a.png: No longer in the shared folder.", "b: Could not be deleted: EPERM", "c: 新的原因", nil])
        XCTAssertEqual(done.results.map { $0.problem(zh: true) }, ["“a.png”：这个文件已经不在共享文件夹里了", "“b”：删不掉：EPERM", "“c”：新的原因", nil])
    }
}
