import XCTest
@testable import AgentSwitchMacCore

/// Push v2's settings (PushSettings.swift; push-v2-plan.md §0): the answer read, the address checked, the routes.
final class PushSettingsTests: XCTestCase {
    func testTheAnswerIsRead() throws {
        let json = #"{"mode":"relay","relay":"https://push.example.com","phones":[{"device":"d1","name":"A","pushing":true,"lastPushAt":1765700000000},{"device":"d2","name":"B","pushing":false,"lastError":"  "},{"device":"d3","name":"C","pushing":true,"lastError":"503"}]}"#
        let s = try JSONDecoder().decode(PushSettings.self, from: Data(json.utf8))
        XCTAssertEqual(s.mode, .relay)
        XCTAssertEqual(s.relay, "https://push.example.com")
        XCTAssertEqual(s.phones.map(\.device), ["d1", "d2", "d3"])
        XCTAssertEqual(s.phones[0].lastPushAt, Date(timeIntervalSince1970: 1_765_700_000))
        XCTAssertNil(s.phones[1].lastError, "a blank error is no error")
        XCTAssertEqual(s.phones[2].lastError, "503")

        let phone = try JSONDecoder().decode(PushSettings.self, from: Data(#"{"mode":"phone","relay":null,"phones":[]}"#.utf8))
        XCTAssertEqual(phone, PushSettings(mode: .phone))
        // A newer service's mode: nil, and the page changes nothing by itself.
        let newer = try JSONDecoder().decode(PushSettings.self, from: Data(#"{"mode":"fcm","phones":[]}"#.utf8))
        XCTAssertNil(newer.mode)
        // lead #1808: the saved relay's certificate, shown in groups of eight; none, or an empty one: nil.
        let pinned = try JSONDecoder().decode(PushSettings.self, from: Data(#"{"mode":"relay","relay":"https://1.2.3.4:8443","pin":"8227d3286a1964b7dbb0a353485a9298bc82d4c1aba50d59458be9b5d03ada76","phones":[]}"#.utf8))
        XCTAssertEqual(pinned.pin.map(PushWords.fingerprint), "8227d328 6a1964b7 dbb0a353 485a9298 bc82d4c1 aba50d59 458be9b5 d03ada76")
        XCTAssertNil(s.pin)
        XCTAssertNil(try JSONDecoder().decode(PushSettings.self, from: Data(#"{"mode":"relay","pin":"","phones":[]}"#.utf8)).pin)
        XCTAssertEqual(PushWords.fingerprint("abcdefghij"), "abcdefgh ij")
    }

    func testTheRelayAddress() {
        XCTAssertNil(PushWords.relayProblem("https://push.example.com"))
        XCTAssertNil(PushWords.relayProblem("  https://push.example.com:8443/base/  "))
        XCTAssertEqual(PushWords.normalized(" https://push.example.com/ "), "https://push.example.com")
        for local in ["http://127.0.0.1:8787", "http://localhost:8787", "http://[::1]:8787"] {
            XCTAssertNil(PushWords.relayProblem(local), local)
        }
        XCTAssertEqual(PushWords.relayProblem(""), "请填写中转服务器地址")
        XCTAssertEqual(PushWords.relayProblem("http://push.example.com"), "中转服务器地址必须以 https:// 开头（只有本机调试可以用 http://）")
        XCTAssertEqual(PushWords.relayProblem("http://192.168.1.2:8787"), "中转服务器地址必须以 https:// 开头（只有本机调试可以用 http://）")
        XCTAssertEqual(PushWords.relayProblem("ftp://push.example.com"), "中转服务器地址必须以 https:// 开头（只有本机调试可以用 http://）")
        XCTAssertEqual(PushWords.relayProblem("push.example.com"), "中转服务器地址不是一个网址")
        XCTAssertEqual(PushWords.relayProblem("https://me:pw@push.example.com"), "中转服务器地址里不能带用户名或密码")
        XCTAssertEqual(PushWords.relayProblem("https://push.example.com/?a=1"), "中转服务器地址里不能带 ? 或 #")
    }

    func testAPhonesState() {
        let on = PushSettings.Phone(device: "d", name: "A", pushing: true)
        let off = PushSettings.Phone(device: "d", name: "A", pushing: false)
        XCTAssertEqual(PushWords.status(on, mode: .relay).word, "Pushing")
        XCTAssertEqual(PushWords.status(off, mode: .relay).word, "Waiting")
        XCTAssertEqual(PushWords.status(on, mode: .phone).word, "Phone Only")
        XCTAssertFalse(PushWords.status(on, mode: nil).on)
    }

    func testTheRoutes() async throws {
        let stub = StubTransport { req in
            switch (req.httpMethod ?? "", req.url?.path ?? "") {
            case ("GET", "/push/settings"): return (200, #"{"mode":"phone","relay":null,"phones":[]}"#)
            case ("PUT", "/push/settings"): return (204, "")
            default: return (500, #"{"error":"unexpected"}"#)
            }
        }
        let client = DaemonClient(port: 4811, transport: stub)
        let got = try await client.pushSettings()
        XCTAssertEqual(got.mode, .phone)
        try await client.savePushSettings(PushSettingsUpdate(mode: .relay, relay: "https://push.example.com"))
        try await client.savePushSettings(PushSettingsUpdate(mode: .phone))
        let requests = stub.requests
        XCTAssertEqual(requests.map { "\($0.httpMethod!) \($0.url!.path)" }, ["GET /push/settings", "PUT /push/settings", "PUT /push/settings"])
        let relay = try XCTUnwrap(requests[1].httpBody.flatMap { try JSONSerialization.jsonObject(with: $0) as? [String: String] })
        XCTAssertEqual(relay, ["mode": "relay", "relay": "https://push.example.com"])
        // Only the mode: the address left out, kept by the service.
        let phone = try XCTUnwrap(requests[2].httpBody.flatMap { try JSONSerialization.jsonObject(with: $0) as? [String: String] })
        XCTAssertEqual(phone, ["mode": "phone"])
    }

    func testARefusalIsShownInTheServicesWords() async {
        let client = DaemonClient(port: 1, transport: StubTransport { _ in (400, #"{"error":"中转服务器必须使用 https://"}"#) })
        do { try await client.savePushSettings(PushSettingsUpdate(mode: .relay, relay: "http://x")); XCTFail() } catch {
            XCTAssertEqual((error as? DaemonError)?.reason, "中转服务器必须使用 https://")
        }
        let old = DaemonClient(port: 1, transport: StubTransport { _ in (404, "404 Not Found") })
        do { _ = try await old.pushSettings(); XCTFail() } catch {
            XCTAssertEqual(error as? DaemonError, .notSupported("GET /push/settings"))
        }
    }
}
