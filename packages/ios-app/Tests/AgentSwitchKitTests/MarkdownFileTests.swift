import XCTest
@testable import AgentSwitchKit

/// A Markdown file opened shows rendered (user #1764, lead #1765); its links to others beside it open those. Made-up
/// paths only.
final class MarkdownFileTests: XCTestCase {
    func testWhatIsMarkdown() {
        XCTAssertTrue(MarkdownFile.isMarkdown("/Users/dev/notes/README.md"))
        XCTAssertTrue(MarkdownFile.isMarkdown("docs/Guide.MARKDOWN"))
        XCTAssertFalse(MarkdownFile.isMarkdown("notes.mdx"))
        XCTAssertFalse(MarkdownFile.isMarkdown("md"))
    }

    func testALinkBesideItLeadsWhereItSays() throws {
        func target(_ link: String, _ file: String) -> String? { URL(string: link).flatMap { MarkdownFile.target($0, from: file) } }
        XCTAssertEqual(target("other.md", "/Users/dev/notes/a.md"), "/Users/dev/notes/other.md")
        XCTAssertEqual(target("./sub/b.md#part", "/Users/dev/notes/a.md"), "/Users/dev/notes/sub/b.md")
        XCTAssertEqual(target("../docs/c.markdown", "/Users/dev/notes/a.md"), "/Users/dev/docs/c.markdown")
        XCTAssertEqual(target("/Users/dev/x.md", "/Users/dev/notes/a.md"), "/Users/dev/x.md")
        XCTAssertEqual(target("My%20Notes.md", "/Users/dev/a.md"), "/Users/dev/My Notes.md")
        // Within a room's shared folder, from where it is.
        XCTAssertEqual(target("../plan.md", "docs/a.md"), "plan.md")
        XCTAssertNil(target("../../plan.md", "docs/a.md"))
        // Not a Markdown file's link: the web's, another file, an anchor.
        XCTAssertNil(target("https://example.com/a.md", "/Users/dev/a.md"))
        XCTAssertNil(target("shot.png", "/Users/dev/a.md"))
        XCTAssertNil(target("#part", "/Users/dev/a.md"))
    }

    func testItsLinksAreKeptOnlyWhereAsked() {
        let text = "见 [另一篇](other.md) 和 [官网](https://example.com)"
        let links = { (s: AttributedString) in s.runs.compactMap { $0.link?.absoluteString } }
        XCTAssertEqual(links(Markdown.inline(text)), ["https://example.com"])
        XCTAssertEqual(links(Markdown.inline(text, keeping: MarkdownFile.isFileLink)), ["other.md", "https://example.com"])
    }
}
