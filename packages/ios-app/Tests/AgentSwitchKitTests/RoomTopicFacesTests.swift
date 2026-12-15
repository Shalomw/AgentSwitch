@testable import AgentSwitchKit
import XCTest

/// The followed topics' faces (lead #2362, user #2355): who wrote their last replies and their owner, with their faces
/// and avatars, the user's with the name they go by; a service without them drawn as before. Made-up names only.
final class RoomTopicFacesTests: XCTestCase {
    private func followed(_ json: String) throws -> RoomFollowedTopic {
        try JSONDecoder().decode(RoomFollowedTopic.self, from: Data(json.utf8))
    }

    func testFacesAreReadWithTheUsersName() throws {
        let topic = try followed(#"""
        {"room":"r","roomName":"设计","n":3,"title":"t","replies":2,"last":{"seq":9,"from":"you","at":9,"text":"好"},"unseen":false,"closed":false,
         "recent":[{"seq":8,"from":"api","text":"改好了","at":8},{"seq":9,"from":"you","text":"好","at":9}],
         "faces":[{"handle":"you","kind":"user","face":null,"avatar":{"pixel":null,"classic":{"kind":"emoji","emoji":"🦊","bg":3}},"name":"小林"},
                  {"handle":"api","kind":"session","face":{"rows":["#...#",".###.","#.#.#","..#..","#####"],"color":3},"avatar":null},
                  {"handle":"broken","face":7},
                  {"kind":"session"}]}
        """#)
        XCTAssertEqual(topic.faces.map(\.handle), ["you", "api", "broken"], "one with no handle left out")
        let you = try XCTUnwrap(topic.face(of: "you"))
        XCTAssertTrue(you.isUser)
        XCTAssertEqual(you.name, "小林")
        XCTAssertTrue(you.saysName)
        XCTAssertEqual(you.avatar?.classic?.emoji, "🦊")
        XCTAssertNil(you.face)
        let api = try XCTUnwrap(topic.face(of: "api"))
        XCTAssertFalse(api.isUser)
        XCTAssertEqual(api.face?.color, 3)
        XCTAssertNil(api.avatar)
        XCTAssertNil(api.name)
        XCTAssertFalse(api.saysName, "a member's has no name")
        XCTAssertNil(topic.face(of: "broken")?.face, "a face that does not read: none, the rest kept")
        XCTAssertNil(topic.face(of: "web"), "not among them: drawn as before")
        XCTAssertEqual(topic.yourName, .some("小林"))
    }

    func testTheUserWithNoNameAndAnOldService() throws {
        let unnamed = try followed(#"{"room":"r","n":1,"faces":[{"handle":"you","kind":"user","face":null,"avatar":null,"name":null}]}"#)
        XCTAssertEqual(unnamed.face(of: "you")?.saysName, true)
        XCTAssertEqual(unnamed.yourName, .some(nil), "the Mac says the user has set none")
        let old = try followed(#"{"room":"r","n":1,"last":{"seq":1,"from":"you","at":1}}"#)
        XCTAssertTrue(old.faces.isEmpty)
        XCTAssertNil(old.yourName, "nothing said: what is known stays")
        XCTAssertNil(try followed(#"{"room":"r","n":1,"faces":"no"}"#).face(of: "you"))
    }

    /// The topics' list says the user's name for the Mac it came from: the first topic that says it.
    func testTheListSaysTheUsersName() {
        let named = RoomFollowedTopic(room: "r", roomName: "设计", n: 1, title: "t",
                                      faces: [RoomTopicFace(handle: "you", kind: "user", name: "小林", saysName: true)])
        let plain = RoomFollowedTopic(room: "r", roomName: "设计", n: 2, title: "t")
        XCTAssertEqual(RoomFollowedTopic.yourName(in: [plain, named]), .some("小林"))
        XCTAssertNil(RoomFollowedTopic.yourName(in: [plain]))
        XCTAssertNil(RoomFollowedTopic.yourName(in: []))
    }
}
