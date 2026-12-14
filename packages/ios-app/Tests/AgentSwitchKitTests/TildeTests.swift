import XCTest
@testable import AgentSwitchKit

/// A lone `~` is a character (lead #1778): `~/a 和 ~/b` is two paths; only `~~x~~` strikes through — in a room's
/// message and in a record alike; code as written; an address with a `~` in it shown and linked whole (review #1820,
/// #1817).
final class TildeTests: XCTestCase {
    private func struck(_ s: AttributedString) -> String {
        s.runs.filter { $0.inlinePresentationIntent?.contains(.strikethrough) ?? false }.map { String(s[$0.range].characters) }.joined(separator: "|")
    }

    /// Each link: the words it is on, where it goes.
    private func links(_ s: AttributedString) -> [String] {
        s.runs.compactMap { run in run.link.map { "\(String(s[run.range].characters)) → \($0.absoluteString)" } }
    }

    private let renders: [(String) -> AttributedString] = [{ Markdown.inline($0) }, { RoomMarkdown.attributed($0, lineStart: true) }]

    func testLoneTildesAreCharacters() {
        for render in renders {
            let paths = render("~/a 和 ~/b")
            XCTAssertEqual(String(paths.characters), "~/a 和 ~/b")
            XCTAssertEqual(struck(paths), "")
            XCTAssertEqual(struck(render("先 ~~删掉~~ 再说 ~1.5")), "删掉")
            XCTAssertEqual(String(render("约 ~1.5 和 ~2").characters), "约 ~1.5 和 ~2")
            XCTAssertEqual(String(render("`~/a` 和 ~/b").characters), "~/a 和 ~/b")
        }
    }

    func testAddressesWithATildeAreWhole() {
        for render in renders {
            let bare = render("见 https://example.org/~u 和 ~/b")
            XCTAssertEqual(String(bare.characters), "见 https://example.org/~u 和 ~/b")
            XCTAssertEqual(links(bare), ["https://example.org/~u → https://example.org/~u"])
            let angled = render("<https://example.org/~u>")
            XCTAssertEqual(String(angled.characters), "https://example.org/~u")
            XCTAssertEqual(links(angled), ["https://example.org/~u → https://example.org/~u"])
            let named = render("~/a 和 [主页](https://example.org/~u)")
            XCTAssertEqual(links(named), ["主页 → https://example.org/~u"])
            let same = render("[https://example.org/a~](https://example.org/a~)")
            XCTAssertEqual(String(same.characters), "https://example.org/a~")
            XCTAssertEqual(links(same).first?.hasSuffix("→ https://example.org/a~"), true)
            XCTAssertEqual(struck(render("~/a 和 https://example.org/~u 和 ~/b")), "")
            let www = render("www.example.com/~foo")
            XCTAssertEqual(String(www.characters), "www.example.com/~foo")
            XCTAssertFalse(links(www).contains { $0.contains("%5C") || $0.contains("\\") })
        }
    }

    /// An address found in the words ends before a `~` at its end, as it does with no other `~` about; one written
    /// out keeps it, in the same paragraph too (review #1826).
    func testATildeEndingAnAddressInTheWordsIsNotItsOwn() {
        for render in renders {
            let bare = render("https://example.org/x~ 和 ~/b")
            XCTAssertEqual(String(bare.characters), "https://example.org/x~ 和 ~/b")
            XCTAssertEqual(links(bare), ["https://example.org/x → https://example.org/x"])
            let both = render("https://example.org/x~ 和 [https://example.org/x~](https://example.org/x~) ~/b")
            XCTAssertEqual(links(both), ["https://example.org/x → https://example.org/x",
                                         "https://example.org/x~ → https://example.org/x~"])
            XCTAssertEqual(links(render("<https://example.org/x~> 和 ~/b")), ["https://example.org/x~ → https://example.org/x~"])
            XCTAssertEqual(links(render("见 https://example.org/~u。和 ~/b")), ["https://example.org/~u → https://example.org/~u"])
            // A space before a written address is not its end (review #1842): linked whole, its words whole.
            for written in ["[主页~]( https://example.org/a~ )", "[https://example.org/a~]( https://example.org/a~ )", "[主页~](<https://example.org/a~>)"] {
                let label = String(written.dropFirst().prefix { $0 != "]" })
                XCTAssertEqual(links(render(written + " ~/b")), ["\(label) → https://example.org/a~"], written)
            }
        }
    }

    /// The stand-ins made `~` again a run at a time, not read from the start for each (review #1841).
    func testManyTildesAreQuick() {
        let text = String(repeating: "~/a ", count: 1600)
        let start = Date()
        XCTAssertEqual(String(Markdown.inline(text).characters), text)
        XCTAssertLessThan(Date().timeIntervalSince(start), 0.5)
    }

    /// A `<…>` address is the parser's whole, a `~` in it as written: an email's is not cut at it (review #1826).
    func testAnAngledAddressIsWhole() {
        let mail = Markdown.inline("<test~u@example.com> 和 ~/b")
        XCTAssertEqual(String(mail.characters), "test~u@example.com 和 ~/b")
        XCTAssertEqual(links(mail), [])   // only the web's links stay in a record
        let room = RoomMarkdown.attributed("<test~u@example.com> 和 ~/b", lineStart: true)
        XCTAssertEqual(String(room.characters), "test~u@example.com 和 ~/b")
        XCTAssertFalse(links(room).contains { $0.contains("mailto:u@") })
        XCTAssertEqual(Markdown.singleTildes("<a ~ b> <https://e.org/~u> ~", marks: .init(inLink: "\u{E000}", word: "\u{E001}")),
                       "<a \u{E001} b> <https://e.org/~u> \u{E001}")
    }

    /// The stand-ins are ones the text has in no form: encoded or as an entity, leading zeros and all, it stays as
    /// written (review #1817, #1826).
    func testTheStandInIsNotTheTexts() {
        XCTAssertNil(Markdown.tildeMarks(for: "没有波浪线"))
        let marks = Markdown.tildeMarks(for: "~/a \u{E000} %EE%80%81 &#xe002; &#57347; &#x0E004; &#057349;")
        XCTAssertNotNil(marks)
        let taken = (0xE000...0xE005).map { Character(Unicode.Scalar($0)!) }
        XCTAssertFalse(taken.contains(marks!.inLink) || taken.contains(marks!.word))
        XCTAssertNotEqual(marks!.inLink, marks!.word)
        for render in renders {
            XCTAssertEqual(String(render("~/a &#x0E000; &#057344;").characters), "~/a \u{E000} \u{E000}")
        }
        for render in renders {
            XCTAssertEqual(String(render("~/a 和 [x](https://example.org/%EE%80%80)").characters), "~/a 和 x")
            XCTAssertEqual(links(render("~/a 和 [x](https://example.org/%EE%80%80)")), ["x → https://example.org/%EE%80%80"])
        }
        XCTAssertEqual(Markdown.singleTildes("`~/a` ~/b ``x ~ y`` \\~ ~~z~~ [~](a~b)", marks: .init(inLink: "\u{E000}", word: "\u{E001}")),
                       "`~/a` \u{E001}/b ``x ~ y`` \\~ ~~z~~ [\u{E001}](a\u{E000}b)")
    }
}
