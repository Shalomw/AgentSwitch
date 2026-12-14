import Foundation

/// A Markdown file opened (user #1764, lead #1765): shown rendered, its source a switch away; one over `renderedUpTo`
/// shown as its source only, so a large one does not hold the page up. A link in it to another Markdown file beside it
/// (relative: `other.md`, `../docs/a.md#part`) opens that one in the preview.
public enum MarkdownFile {
    /// The largest file shown rendered.
    public static let renderedUpTo: Int64 = 1 << 20

    /// `.md` or `.markdown`, any case.
    public static func isMarkdown(_ path: String) -> Bool {
        let ext = (path as NSString).pathExtension.lowercased()
        return ext == "md" || ext == "markdown"
    }

    /// A link to another Markdown file, by where it is from the one it is in: no scheme, no host, a Markdown name.
    public static func isFileLink(_ url: URL) -> Bool {
        url.scheme == nil && url.host == nil && isMarkdown(url.path)
    }

    /// The links to keep besides the web's: a Markdown file's (`isFileLink`) where `files`, else none.
    public static func links(_ files: Bool) -> ((URL) -> Bool)? {
        guard files else { return nil }
        return { isFileLink($0) }
    }

    /// Where a link of `file`'s leads (`isFileLink`): its path from `file`'s folder, `.` and `..` taken — absolute
    /// where `file` is, else from the same place; nil where it is not such a link or goes above where `file` is from.
    public static func target(_ url: URL, from file: String) -> String? {
        guard isFileLink(url) else { return nil }
        let link = url.path
        let absolute = link.hasPrefix("/") || file.hasPrefix("/")
        var parts: [Substring] = link.hasPrefix("/") ? [] : file.split(separator: "/").dropLast()
        for part in link.split(separator: "/") {
            switch part {
            case ".": continue
            case "..":
                guard !parts.isEmpty else { return nil }
                parts.removeLast()
            default: parts.append(part)
            }
        }
        guard !parts.isEmpty else { return nil }
        return (absolute ? "/" : "") + parts.joined(separator: "/")
    }
}
