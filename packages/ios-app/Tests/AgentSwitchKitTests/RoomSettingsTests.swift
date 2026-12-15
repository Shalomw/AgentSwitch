import XCTest
@testable import AgentSwitchKit

/// The rooms' settings on the Mac (lead #2291): read, set, and none from a Mac before them.
final class RoomSettingsTests: XCTestCase {
    private let lan = APIEndpoint(host: "192.168.1.5", port: 4713, kind: .lan)

    func testReadSetAndAMacBefore() async throws {
        let replies: [(Int, String)] = [(200, #"{"safeguardRewind":"stop"}"#), (200, #"{"safeguardRewind":"fallback"}"#),
                                        (404, #"{"error":"room not found"}"#), (400, #"{"error":"bad"}"#)]
        let transport = FakeTransport { req, n in (Data(replies[n].1.utf8), httpResponse(req.url, status: replies[n].0)) }
        let api = AgentSwitchAPI(endpoints: FixedEndpoint(lan), transport: transport, token: "tok")
        let read = try await api.roomSettings()
        XCTAssertEqual(read, RoomSettings(safeguardRewind: .stop))
        let set = try await api.setSafeguardRewind(.fallback)
        XCTAssertEqual(set.safeguardRewind, .fallback)
        let before = try await api.roomSettings()
        XCTAssertNil(before, "a Mac before has none")
        do {
            _ = try await api.setSafeguardRewind(.stop)
            XCTFail("a 400 is an error")
        } catch {}
        XCTAssertEqual(transport.paths, ["/rooms/settings", "/rooms/settings", "/rooms/settings", "/rooms/settings"])
        XCTAssertEqual(transport.requests.map(\.httpMethod), ["GET", "PUT", "GET", "PUT"])
        XCTAssertEqual(transport.requests[1].httpBody.map { String(decoding: $0, as: UTF8.self) }, #"{"safeguardRewind":"fallback"}"#)
    }

    func testAWordNotKnownIsTheMacsDefault() throws {
        let later = try JSONDecoder().decode(RoomSettings.self, from: Data(#"{"safeguardRewind":"someday"}"#.utf8))
        XCTAssertEqual(later.safeguardRewind, .stop)
    }
}
