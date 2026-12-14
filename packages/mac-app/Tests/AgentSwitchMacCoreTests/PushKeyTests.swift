import XCTest
@testable import AgentSwitchMacCore

/// The push key's form, file and routes (PushKey.swift). The key here is made-up text, not a key.
final class PushKeyTests: XCTestCase {
    private let pem = "-----BEGIN PRIVATE KEY-----\nTk9UQUtFWQ==\n-----END PRIVATE KEY-----\n"

    private func folder() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("pushkey-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        return dir
    }

    func testTheStateReadsTheIDsAndTheTime() throws {
        let ms = try JSONDecoder().decode(PushKeyState.self, from: Data(#"{"imported":true,"keyId":"ABC123DEFG","teamId":"TEAM123456","importedAt":1765700000000}"#.utf8))
        XCTAssertEqual(ms, PushKeyState(imported: true, keyId: "ABC123DEFG", teamId: "TEAM123456", importedAt: Date(timeIntervalSince1970: 1_765_700_000)))
        let none = try JSONDecoder().decode(PushKeyState.self, from: Data(#"{"imported":false,"keyId":null,"teamId":null,"importedAt":null}"#.utf8))
        XCTAssertEqual(none, PushKeyState(imported: false))
        let odd = try JSONDecoder().decode(PushKeyState.self, from: Data(#"{"imported":true,"importedAt":"yesterday"}"#.utf8))
        XCTAssertNil(odd.importedAt)
    }

    func testTheFormsChecks() {
        XCTAssertEqual(PushKeyForm.keyID(fromFileName: "AuthKey_ABC123DEFG.p8"), "ABC123DEFG")
        XCTAssertNil(PushKeyForm.keyID(fromFileName: "AuthKey_abc123defg.p8"))
        XCTAssertNil(PushKeyForm.keyID(fromFileName: "AuthKey_ABC123.p8"))
        XCTAssertNil(PushKeyForm.keyID(fromFileName: "key.p8"))
        XCTAssertTrue(PushKeyForm.isID(" abc123defg\n"))
        XCTAssertFalse(PushKeyForm.isID("ABC-23DEFG"))
        XCTAssertFalse(PushKeyForm.isID("ＡBC123DEFG"))
        let file = URL(fileURLWithPath: "/x/AuthKey_ABC123DEFG.p8")
        XCTAssertEqual(PushKeyForm.problem(keyId: "ABC123DEFG", teamId: "TEAM123456", file: nil), "请选择 .p8 密钥文件。")
        XCTAssertEqual(PushKeyForm.problem(keyId: "ABC", teamId: "TEAM123456", file: file), "Key ID 应是 10 位大写字母或数字（文件名 AuthKey_ 后面那段）。")
        XCTAssertEqual(PushKeyForm.problem(keyId: "ABC123DEFG", teamId: "", file: file), "Team ID 应是 10 位大写字母或数字（开发者网站 Membership 里能看到）。")
        XCTAssertNil(PushKeyForm.problem(keyId: "abc123defg", teamId: "team123456", file: file))
    }

    func testOnlyASmallRegularPEMFileIsRead() throws {
        let dir = try folder()
        let good = dir.appendingPathComponent("AuthKey_ABC123DEFG.p8")
        try pem.write(to: good, atomically: true, encoding: .utf8)
        XCTAssertEqual(try PushKeyForm.read(good), pem)

        let other = dir.appendingPathComponent("notes.p8")
        try "hello".write(to: other, atomically: true, encoding: .utf8)
        XCTAssertThrowsError(try PushKeyForm.read(other)) { XCTAssertEqual($0 as? PushKeyError, PushKeyError("所选文件不是 .p8 密钥。")) }

        let big = dir.appendingPathComponent("big.p8")
        try Data((pem + String(repeating: "A", count: PushKeyForm.largest)).utf8).write(to: big)
        XCTAssertThrowsError(try PushKeyForm.read(big)) { XCTAssertEqual($0 as? PushKeyError, PushKeyError("所选文件过大，不是 .p8 密钥。")) }

        let link = dir.appendingPathComponent("link.p8")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: good)
        XCTAssertThrowsError(try PushKeyForm.read(link)) { XCTAssertEqual($0 as? PushKeyError, PushKeyError("所选的不是普通文件。")) }

        XCTAssertThrowsError(try PushKeyForm.read(dir)) { XCTAssertEqual($0 as? PushKeyError, PushKeyError("所选的不是普通文件。")) }
        XCTAssertThrowsError(try PushKeyForm.read(dir.appendingPathComponent("gone.p8"))) { XCTAssertEqual($0 as? PushKeyError, PushKeyError("无法读取所选文件。")) }
    }

    func testTheRoutes() async throws {
        let stub = StubTransport { req in
            switch (req.httpMethod ?? "", req.url?.path ?? "") {
            case ("GET", "/push/key"): return (200, #"{"imported":true,"keyId":"ABC123DEFG","teamId":"TEAM123456","importedAt":1765700000000}"#)
            case ("POST", "/push/key"), ("DELETE", "/push/key"): return (204, "")
            default: return (500, #"{"error":"unexpected"}"#)
            }
        }
        let client = DaemonClient(port: 4811, transport: stub)
        let state = try await client.pushKey()
        XCTAssertEqual(state.keyId, "ABC123DEFG")
        try await client.importPushKey(PushKeyImport(keyId: "ABC123DEFG", teamId: "TEAM123456", key: pem))
        try await client.removePushKey()
        let requests = stub.requests
        XCTAssertEqual(requests.map { "\($0.httpMethod!) \($0.url!.path)" }, ["GET /push/key", "POST /push/key", "DELETE /push/key"])
        let sent = try XCTUnwrap(requests[1].httpBody.flatMap { try JSONSerialization.jsonObject(with: $0) as? [String: String] })
        XCTAssertEqual(sent, ["keyId": "ABC123DEFG", "teamId": "TEAM123456", "key": pem])
    }

    func testARefusalIsShownInTheServicesWords() async {
        let client = DaemonClient(port: 1, transport: StubTransport { _ in (400, #"{"error":"无法用此密钥签名"}"#) })
        do { try await client.importPushKey(PushKeyImport(keyId: "ABC123DEFG", teamId: "TEAM123456", key: pem)); XCTFail() } catch {
            XCTAssertEqual((error as? DaemonError)?.reason, "无法用此密钥签名")
        }
        let old = DaemonClient(port: 1, transport: StubTransport { _ in (404, "404 Not Found") })
        do { _ = try await old.pushKey(); XCTFail() } catch {
            XCTAssertEqual(error as? DaemonError, .notSupported("GET /push/key"))
        }
    }
}
