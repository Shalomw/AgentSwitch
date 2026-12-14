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

    /// Only a relative link within the file's folder opens (lead #1809); an absolute one, `file://`, `//host`, or one up
    /// out of the folder does not.
    func testALinkBesideItLeadsWhereItSays() throws {
        func target(_ link: String, _ file: String) -> String? { URL(string: link).flatMap { MarkdownFile.target($0, from: file) } }
        XCTAssertEqual(target("other.md", "/Users/dev/notes/a.md"), "/Users/dev/notes/other.md")
        XCTAssertEqual(target("./sub/b.md#part", "/Users/dev/notes/a.md"), "/Users/dev/notes/sub/b.md")
        XCTAssertEqual(target("sub/../c.markdown", "/Users/dev/notes/a.md"), "/Users/dev/notes/c.markdown")
        XCTAssertEqual(target("My%20Notes.md", "/Users/dev/a.md"), "/Users/dev/My Notes.md")
        XCTAssertEqual(target("plan.md", "docs/a.md"), "docs/plan.md")   // within a room's shared folder
        // Not opened: out of the folder, absolute, another scheme, another host.
        XCTAssertNil(target("../docs/c.md", "/Users/dev/notes/a.md"))
        XCTAssertNil(target("/abs/z.MD", "/Users/dev/notes/a.md"))
        XCTAssertNil(target("file:///abs/z.md", "/Users/dev/notes/a.md"))
        XCTAssertNil(target("//host/z.md", "/Users/dev/notes/a.md"))
        // Not a Markdown file's link: the web's, another file, an anchor.
        XCTAssertNil(target("https://example.com/a.md", "/Users/dev/a.md"))
        XCTAssertNil(target("shot.png", "/Users/dev/a.md"))
        XCTAssertNil(target("#part", "/Users/dev/a.md"))
        // Kept as links all the same, to be told why when tapped.
        for link in ["/abs/z.md", "file:///abs/z.md", "../c.md"] { XCTAssertTrue(MarkdownFile.isFileLink(URL(string: link)!), link) }
        XCTAssertFalse(MarkdownFile.isFileLink(URL(string: "shot.png")!))
    }

    func testItsLinksAreKeptOnlyWhereAsked() {
        let text = "见 [另一篇](other.md) 和 [官网](https://example.com)"
        let links = { (s: AttributedString) in s.runs.compactMap { $0.link?.absoluteString } }
        XCTAssertEqual(links(Markdown.inline(text)), ["https://example.com"])
        XCTAssertEqual(links(Markdown.inline(text, keeping: MarkdownFile.isFileLink)), ["other.md", "https://example.com"])
    }
}
