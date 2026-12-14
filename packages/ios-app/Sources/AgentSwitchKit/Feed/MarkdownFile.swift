import Foundation

/// A Markdown file opened (user #1764, lead #1765): shown rendered, its source a switch away; one over `renderedUpTo`
/// shown as its source only, so a large one does not hold the page up. A relative link in it to another Markdown file
/// within its folder (`other.md`, `sub/a.md#part`) opens that one in the preview (lead #1809).
public enum MarkdownFile {
    /// The largest file shown rendered.
    public static let renderedUpTo: Int64 = 1 << 20

    /// `.md` or `.markdown`, any case.
    public static func isMarkdown(_ path: String) -> Bool {
        let ext = (path as NSString).pathExtension.lowercased()
        return ext == "md" || ext == "markdown"
    }

    /// A link to a Markdown file not on the web: kept as a link in the preview, to be opened (`target`) or said why not.
    public static func isFileLink(_ url: URL) -> Bool {
        (url.scheme == nil || url.scheme?.lowercased() == "file") && isMarkdown(url.path)
    }

    /// The links to keep besides the web's: a Markdown file's (`isFileLink`) where `files`, else none.
    public static func links(_ files: Bool) -> ((URL) -> Bool)? {
        guard files else { return nil }
        return { isFileLink($0) }
    }

    /// What a link that is not opened is told (lead #1809).
    public static let onlyBeside = "Only relative links within the same folder can be opened."

    /// Where a link of `file`'s leads, opened in the preview: only one relative to `file`'s folder and within it (lead
    /// #1809) — not an absolute path, `file://`, `//host`, nor one up out of the folder; `.` and `..` taken.
    public static func target(_ url: URL, from file: String) -> String? {
        guard url.scheme == nil, url.host == nil, isMarkdown(url.path) else { return nil }
        let link = url.path
        guard !link.hasPrefix("/") else { return nil }
        var below: [Substring] = []
        for part in link.split(separator: "/") {
            switch part {
            case ".": continue
            case "..":
                guard !below.isEmpty else { return nil }
                below.removeLast()
            default: below.append(part)
            }
        }
        guard !below.isEmpty else { return nil }
        let folder = file.split(separator: "/").dropLast()
        return (file.hasPrefix("/") ? "/" : "") + (folder + below).joined(separator: "/")
    }
}
