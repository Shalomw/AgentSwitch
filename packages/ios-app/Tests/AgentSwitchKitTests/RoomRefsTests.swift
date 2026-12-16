import XCTest
@testable import AgentSwitchKit

/// `#1572` in a message, a link to that message (lead #1582).
final class RoomRefsTests: XCTestCase {
    private func seqs(_ text: String) -> [Int] { RoomRefs.refs(in: text).map(\.seq) }

    func testNumbersStandingAlone() {
        XCTAssertEqual(seqs("看 #1572 和 #12。"), [1572, 12])
        XCTAssertEqual(seqs("#7"), [7])
        XCTAssertEqual(seqs("（#33）、#34，#35"), [33, 34, 35])
        XCTAssertEqual(seqs("@lead #1557 收到"), [1557])
        // Chinese written right against it, as it is: still the number.
        XCTAssertEqual(seqs("见#12里说的，#1572的截图"), [12, 1572])
    }

    func testNotAfterALetterADigitOrASlash() {
        XCTAssertEqual(seqs("C#12 F#3 a#1 9#2"), [])
        XCTAssertEqual(seqs("https://example.com/#123 and /#4"), [])
        // HTML's numbered characters, a name run into it (lead #1586).
        XCTAssertEqual(seqs("&#123; foo_#1 x&#5"), [])
    }

    func testNotFollowedByALetterOrADigit() {
        XCTAssertEqual(seqs("#12abc #4_ #5."), [4, 5])
        XCTAssertEqual(seqs("#ff00ff #a1 #"), [])
        XCTAssertEqual(seqs("#1234567890"), [])
        XCTAssertEqual(seqs("#123456789"), [123456789])
        // Not starting with 0 (lead #1586).
        XCTAssertEqual(seqs("#0 #012 #10"), [10])
    }

    func testLinkURLRoundTrip() {
        XCTAssertEqual(RoomRefs.seq(from: RoomRefs.url(1572)), 1572)
        XCTAssertNil(RoomRefs.seq(from: URL(string: "https://example.com/1572")!))
        XCTAssertNil(RoomRefs.seq(from: URL(string: "roommsg:0")!))
        XCTAssertNil(RoomRefs.seq(from: URL(string: "roommsg:x")!))
    }

    func testKnownNumbersOnly() {
        let known = RoomRefs.Known(last: 40, deleted: [12])
        XCTAssertTrue(known.has(40) && known.has(1))
        XCTAssertFalse(known.has(41) || known.has(12) || known.has(0))
        let run = RoomRefs.linked(AttributedString("#3 #12 #41 #40"), known: known)
        let links = run.runs.compactMap { r in r.link.map { (String(run[r.range].characters), $0) } }
        XCTAssertEqual(links.map(\.0), ["#3", "#40"])
        XCTAssertEqual(links.map { RoomRefs.seq(from: $0.1) }, [3, 40])
    }

    func testNotInCodeNorAnotherLink() {
        var run = AttributedString("see #5 and ")
        var code = AttributedString("#6")
        code.inlinePresentationIntent = .code
        var web = AttributedString("#7")
        web.link = URL(string: "https://example.com")
        run += code + AttributedString(" ") + web
        let out = RoomRefs.linked(run, known: RoomRefs.Known(last: 10))
        let linked = out.runs.filter { $0.link.flatMap(RoomRefs.seq(from:)) != nil }.map { String(out[$0.range].characters) }
        XCTAssertEqual(linked, ["#5"])
    }

    func testFencedBlocksApart() {
        var fenced = false
        let text = "看 #1\n```\nlet x = #2\n```\n再看 #3"
        let parts = RoomRefs.stretches(text, fenced: &fenced)
        XCTAssertEqual(parts.map(\.text).joined(), text)
        XCTAssertEqual(parts.map(\.code), [false, true, false])
        XCTAssertEqual(parts[1].text, "```\nlet x = #2\n```\n")
        XCTAssertFalse(fenced)
        // A block left open goes on in the next piece of the same message.
        var open = false
        _ = RoomRefs.stretches("a\n```swift\nb", fenced: &open)
        XCTAssertTrue(open)
        XCTAssertEqual(RoomRefs.stretches("#4 c\n```\nd", fenced: &open).map(\.code), [true, false])
    }

    /// What was pasted into an agent's prompt is not a message (helper #1718, lead #1720) — exactly so, both sides there.
    func testPastedPlaceholdersAreNotMessages() {
        func seqs(_ text: String) -> [Int] { RoomRefs.refs(in: text).map(\.seq) }
        XCTAssertEqual(seqs("看 [Image #4] 和 [Pasted text #1 +12 lines]"), [])
        XCTAssertEqual(seqs("Image #4] [Image #3 x [image #5] [Image #6"), [4, 3, 5, 6])
        XCTAssertEqual(seqs("[Pasted text #2 +lines] [Pasted text #7 +3 line] [pasted text #8 +1 lines]"), [2, 7, 8])
        XCTAssertEqual(seqs("[Image #4] 见 #12"), [12])
    }

    /// A file's place is not a message (user #3222, lead #3223): the terminal's `[File #1]`, a room's second file of a
    /// name `[File 周报 v2.pdf #2]`; only when it opens on that line and closes right after the number.
    func testFilePlaceholdersAreNotMessages() {
        func seqs(_ text: String) -> [Int] { RoomRefs.refs(in: text).map(\.seq) }
        XCTAssertEqual(seqs("[File #1] 和 [File 周报 v2.pdf #2]，[Image #3] [File #4]"), [])
        XCTAssertEqual(seqs("[File #1] 见 #12"), [12])
        XCTAssertEqual(seqs("File #4] [File #5 x [file #6] [Files #7] [File a] #8] [File a\n#9]"), [4, 5, 6, 7, 8, 9])
        // A long line of them (review #3235): each looked back from only as far as the `]` before it.
        XCTAssertEqual(seqs(String(repeating: "#1] ", count: 4000)), Array(repeating: 1, count: 4000))
        XCTAssertEqual(seqs("[File " + String(repeating: "#1 ", count: 4000) + "#2]"), Array(repeating: 1, count: 4000))
    }
}
