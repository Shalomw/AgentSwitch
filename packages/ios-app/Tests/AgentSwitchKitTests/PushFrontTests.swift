import XCTest
@testable import AgentSwitchKit

/// The phone telling the current Mac it is in front (lead #2238): the request, and the Mac's three answers.
final class PushFrontTests: XCTestCase {
    private let lan = APIEndpoint(host: "192.168.1.5", port: 4713, kind: .lan)

    func testTheMacTakesItKnowsItNotOrFails() async throws {
        let replies: [(Int, String)] = [(204, ""), (204, ""), (404, #"{"error":"not found"}"#), (500, #"{"error":"boom"}"#)]
        let transport = FakeTransport { req, n in (Data(replies[n].1.utf8), httpResponse(req.url, status: replies[n].0)) }
        let api = AgentSwitchAPI(endpoints: FixedEndpoint(lan), transport: transport, token: "tok")
        let front = try await api.pushFront(true)
        XCTAssertEqual(front, .taken)
        let behind = try await api.pushFront(false)
        XCTAssertEqual(behind, .taken)
        let before = try await api.pushFront(true)
        XCTAssertEqual(before, .unknown)
        do {
            _ = try await api.pushFront(true)
            XCTFail("a 500 is an error")
        } catch {}
        XCTAssertEqual(transport.requests.first?.httpMethod, "POST")
        XCTAssertEqual(transport.paths.first, "/push/front")
        XCTAssertEqual(transport.requests.map { $0.httpBody.map { String(decoding: $0, as: UTF8.self) } },
                       [#"{"front":true}"#, #"{"front":false}"#, #"{"front":true}"#, #"{"front":true}"#])
        XCTAssertEqual(transport.requests.first?.value(forHTTPHeaderField: "Content-Type"), "application/json")
    }

    func testSaidAgainWellWithinTheMacsMinute() {
        XCTAssertLessThanOrEqual(PushFront.every * 2, 60)
    }
}
