import XCTest
@testable import AgentSwitchKit

/// A lone `~` is a character (lead #1778): `~/a 和 ~/b` is two paths; only `~~x~~` strikes through — in a room's
/// message and in a record alike; code as written.
final class TildeTests: XCTestCase {
    private func struck(_ s: AttributedString) -> String {
        s.runs.filter { $0.inlinePresentationIntent?.contains(.strikethrough) ?? false }.map { String(s[$0.range].characters) }.joined(separator: "|")
    }

    func testLoneTildesAreCharacters() {
        for render in [{ Markdown.inline($0) }, { RoomMarkdown.attributed($0, lineStart: true) }] as [(String) -> AttributedString] {
            let paths = render("~/a 和 ~/b")
            XCTAssertEqual(String(paths.characters), "~/a 和 ~/b")
            XCTAssertEqual(struck(paths), "")
            XCTAssertEqual(struck(render("先 ~~删掉~~ 再说 ~1.5")), "删掉")
            XCTAssertEqual(String(render("约 ~1.5 和 ~2").characters), "约 ~1.5 和 ~2")
        }
        // Code as written; an escaped one stays escaped.
        XCTAssertEqual(Markdown.singleTildes("`~/a` ~/b ``x ~ y`` \\~"), "`~/a` \\~/b ``x ~ y`` \\~")
        XCTAssertEqual(Markdown.singleTildes("~~x~~"), "~~x~~")
        XCTAssertEqual(Markdown.singleTildes("`open ~/a"), "`open \\~/a")
    }
}
