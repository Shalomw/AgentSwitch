import XCTest
@testable import AgentSwitchKit

/// Chains of answers (user #1493, lead #1496, #1504, #1514, #1523): b answers a and c answers b — one talk, a's; listed
/// with the topics. Made-up rooms and members only.
final class RoomChainTests: XCTestCase {
    private func m(_ seq: Int, _ from: String = "dev", replyTo: Int? = nil, topic: Int? = nil, thread: Int? = nil, alsoRoom: Bool = false) -> RoomMessage {
        RoomMessage(seq: seq, from: from, replyTo: replyTo, text: "said \(seq)", at: Int64(seq) * 1000, topic: topic, alsoRoom: alsoRoom, thread: thread)
    }

    func testTheServicesThreadIsReadAndItsOwnNumberIsNone() throws {
        let json = #"{"seq":7,"from":"dev","text":"c","replyTo":6,"thread":5}"#
        XCTAssertEqual(try JSONDecoder().decode(RoomMessage.self, from: Data(json.utf8)).thread, 5)
        let own = #"{"seq":5,"from":"dev","text":"a","thread":5}"#
        XCTAssertNil(try JSONDecoder().decode(RoomMessage.self, from: Data(own.utf8)).thread)
        let before = #"{"seq":6,"from":"dev","text":"b","replyTo":5}"#
        XCTAssertNil(try JSONDecoder().decode(RoomMessage.self, from: Data(before.utf8)).thread)
    }

    func testAChainIsTheFirstOnesFromAnyOfIt() {
        // As the service gives it, and as a service before (no `thread`): up the answers.
        for given in [true, false] {
            let messages = [m(1), m(2, replyTo: 1, thread: given ? 1 : nil), m(3, "you", replyTo: 2, thread: given ? 1 : nil), m(4)]
            let message = { (n: Int) in messages.first { $0.seq == n } }
            XCTAssertEqual(RoomChains.roots(messages, topics: [:]), [2: 1, 3: 1], "given \(given)")
            for seq in [1, 2, 3] { XCTAssertEqual(RoomChains.root(of: seq, topics: [:], message: message), 1) }
            XCTAssertEqual(RoomChains.root(of: 4, topics: [:], message: message), 4)
        }
        // Said in a topic: that topic's. A topic hanging from b, no `thread`: b's.
        let inTopic = [m(1), m(2, replyTo: 1), m(5, topic: 2)]
        XCTAssertEqual(RoomChains.root(of: 5, topics: [:]) { n in inTopic.first { $0.seq == n } }, 2)
        XCTAssertEqual(RoomChains.root(of: 2, topics: [2: RoomTopicInfo(replies: 1)]) { n in inTopic.first { $0.seq == n } }, 2)
        // The first one not on the page: the one answered last found.
        XCTAssertEqual(RoomChains.root(of: 3, topics: [:]) { n in [m(3, replyTo: 2)].first { $0.seq == n } }, 2)
    }

    func testTheCountIsUnderTheFirstOnly() {
        // a, something else, b answering a, c answering b: "2 条回复" under a, nothing under b.
        let messages = [m(1), m(2), m(3, replyTo: 1, thread: 1), m(4, "you", replyTo: 3, thread: 1)]
        let threads = RoomThread.of(messages, topics: [:], readSeq: 0)
        XCTAssertEqual(threads[1]?.replies, 2)
        XCTAssertEqual(threads[1]?.people, ["dev", "you"])
        XCTAssertEqual(threads[1]?.last?.seq, 4)
        XCTAssertNil(threads[3])
        // The chain standing right under a, all of it: no count (user #669, kept, lead #1498).
        let under = [m(1), m(2, replyTo: 1, thread: 1), m(3, replyTo: 2, thread: 1), m(4)]
        XCTAssertNil(RoomThread.of(under, topics: [:], readSeq: 0)[1])
        // One said in a's topic and sent to the room too is the topic's, not counted twice.
        let also = [m(1), m(2), m(3, replyTo: 1, thread: 1), m(4, topic: 1, alsoRoom: true)]
        XCTAssertEqual(RoomThread.of(also, topics: [:], readSeq: 0)[1]?.replies, 1)
    }

    func testAPageKeepsTheWholeChainAndWhatHangsFromIt() {
        let page = [m(1), m(2, replyTo: 1), m(3, replyTo: 2), m(4), m(5, replyTo: 4), m(6, topic: 3), m(7, replyTo: 3, thread: 1)]
        XCTAssertEqual(RoomChains.keep(page, of: 1).map(\.seq), [1, 2, 3, 6, 7])
        XCTAssertEqual(RoomChains.keep(page, of: 4).map(\.seq), [4, 5])
    }

    private func detail(_ json: String) throws -> RoomDetail {
        try JSONDecoder().decode(RoomDetail.self, from: Data(json.utf8))
    }

    func testChainsAreListedWithTheTopics() throws {
        let d = try detail(#"""
        {"room":{"id":"r1","name":"演示组","readSeq":20},"seats":[],
         "messages":[{"seq":10,"from":"you","text":"首条是我的"},{"seq":12,"from":"dev","text":"别人的首条"}],
         "topics":{"5":{"replies":2,"last":{"seq":9,"from":"dev","at":9000},"seen":9,"title":"一个话题"}},
         "threads":{"10":{"kind":"thread","replies":1,"last":{"seq":11,"from":"dev","at":11000},"people":["dev"]},
                    "12":{"kind":"thread","replies":2,"last":{"seq":22,"from":"qa","at":22000},"people":["qa"],"following":false},
                    "5":{"kind":"thread","replies":3}}}
        """#)
        XCTAssertEqual(Set(d.threads.keys), [10, 12], "one a topic hangs from is the topic")
        let items = RoomTopicList.items(d)
        XCTAssertEqual(items.map(\.n), [12, 10, 5])
        let byN = Dictionary(uniqueKeysWithValues: items.map { ($0.n, $0) })
        XCTAssertEqual(byN[12]?.thread, true)
        XCTAssertEqual(byN[12]?.title, "别人的首条")
        // Followed: as the service says; a service before it: the user began it.
        XCTAssertEqual(byN[12]?.following, false)
        XCTAssertEqual(byN[10]?.following, true)
        // New: an answer from another past where the room is read.
        XCTAssertEqual(byN[12]?.news, true)
        XCTAssertEqual(byN[10]?.news, false)
        XCTAssertEqual(byN[5]?.thread, false)
        XCTAssertEqual(RoomTopicListFilter.following.passes(byN[12]!), false)
        let badge = RoomTopicList.badge(d)
        XCTAssertEqual(badge.open, 3)
        XCTAssertTrue(badge.news)
        // A service before chains: none.
        XCTAssertTrue(try detail(#"{"room":{"id":"r1","name":"演示组"},"seats":[]}"#).threads.isEmpty)
    }

    /// Opened from any of its messages (review #1695): the talk the service gave, kept whole — [1, 2, 3] from #2 is all
    /// three, not #2 alone; a reply of a topic is its topic's.
    func testAConversationReadFromOneOfItsMessagesIsItsFirstOnes() {
        let chain = [m(1), m(2, replyTo: 1, thread: 1), m(3, "you", replyTo: 2, thread: 1)]
        XCTAssertEqual(RoomChains.head(of: 2, in: chain), 1)
        XCTAssertEqual(RoomChains.keep(chain, of: RoomChains.head(of: 2, in: chain)).map(\.seq), [1, 2, 3])
        let topic = [m(34), m(40, topic: 34), m(41, topic: 34)]
        XCTAssertEqual(RoomChains.head(of: 41, in: topic), 34)
        XCTAssertEqual(RoomChains.head(of: 34, in: topic), 34)
        XCTAssertEqual(RoomChains.head(of: 99, in: topic), 99)   // not given: its own
    }

    /// From the timeline, a reply that is a topic of its own opens its own (review #1857), as the topic list does: one
    /// hangs from it, or it has a status — though the service puts it in #1's chain; one of its replies, #2's.
    func testAReplyThatIsATopicOfItsOwnOpensItsOwn() throws {
        let d = try detail(#"""
        {"room":{"id":"r1","name":"演示组"},"seats":[],
         "messages":[{"seq":1,"from":"dev","text":"根"},{"seq":2,"from":"you","text":"答","replyTo":1,"thread":1},
                     {"seq":3,"from":"dev","text":"再答","replyTo":1,"thread":1},{"seq":7,"from":"dev","text":"话题里","topic":2}],
         "topics":{"1":{"replies":1},"2":{"replies":1}}}
        """#)
        let message = { (n: Int) in d.messages.first { $0.seq == n } }
        XCTAssertEqual(RoomChains.opened(d.messages[1], in: d, message: message), 2)
        XCTAssertEqual(RoomChains.opened(d.messages[2], in: d, message: message), 1)
        XCTAssertEqual(RoomChains.opened(d.messages[3], in: d, message: message), 2)
        XCTAssertTrue(RoomTopicList.items(d).contains { $0.n == 2 })   // the list opens 2 as well
        // A status of its own, nothing hanging from it.
        let status = try detail(#"""
        {"room":{"id":"r1","name":"演示组"},"seats":[],
         "messages":[{"seq":1,"from":"dev","text":"根"},{"seq":2,"from":"you","text":"答","replyTo":1,"thread":1}],
         "tasks":[{"n":1,"title":"卡片","state":"doing","topic":2}]}
        """#)
        XCTAssertEqual(RoomChains.opened(status.messages[1], in: status) { n in status.messages.first { $0.seq == n } }, 2)
    }
}
