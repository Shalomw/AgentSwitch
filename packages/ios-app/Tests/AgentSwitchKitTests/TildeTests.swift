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

    /// The stand-in is one the text has in no form: encoded or as an entity, it stays as written (review #1817).
    func testTheStandInIsNotTheTexts() {
        XCTAssertNil(Markdown.tildeMark(for: "没有波浪线"))
        let mark = Markdown.tildeMark(for: "~/a \u{E000} %EE%80%81 &#xe002; &#57347;")
        XCTAssertNotNil(mark)
        XCTAssertFalse(["\u{E000}", "\u{E001}", "\u{E002}", "\u{E003}"].map(Character.init).contains(mark!))
        for render in renders {
            XCTAssertEqual(String(render("~/a 和 [x](https://example.org/%EE%80%80)").characters), "~/a 和 x")
            XCTAssertEqual(links(render("~/a 和 [x](https://example.org/%EE%80%80)")), ["x → https://example.org/%EE%80%80"])
        }
        XCTAssertEqual(Markdown.singleTildes("`~/a` ~/b ``x ~ y`` \\~ ~~z~~", mark: "\u{E000}"), "`~/a` \u{E000}/b ``x ~ y`` \\~ ~~z~~")
    }
}
