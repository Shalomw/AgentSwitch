import AgentSwitchMacCore
import AppKit
import SwiftUI

/// A Markdown file as it reads (user #1764: 打开 md 文件时显示渲染后的效果, lead #1765): the room's Markdown
/// (MarkdownBlocks — headings, lists, code with `Copy`, tables, quotes, links), `Rendered / Source` at its top right.
/// A web link opens in the browser; one by place to another Markdown file opens that one here (`open`). Larger than
/// `MarkdownFile.renderLimit`, its source only, the start of it.
struct MarkdownDocView: View {
    /// nil while it is read.
    let text: String?
    /// The file's whole size, as read.
    let size: Int64
    let problem: String?
    /// The folder it is in: where its links by place lead from.
    let base: URL?
    /// A link to another Markdown file, as a file URL of the node it is on.
    let open: (URL) -> Void
    /// Why a link clicked was not followed (a file locked, gone): said at the top, the text kept (review #1872).
    let notice: String?
    /// The column's foot: a smaller text.
    let compact: Bool
    @State private var source: Bool
    /// A link it does not follow was clicked (lead #1809): said at the top for a while.
    @State private var refused = false

    init(text: String?, size: Int64, problem: String? = nil, base: URL? = nil, open: @escaping (URL) -> Void = { _ in }, notice: String? = nil, compact: Bool = false, source: Bool = false) {
        self.notice = notice
        self.text = text
        self.size = size
        self.problem = problem
        self.base = base
        self.open = open
        self.compact = compact
        _source = State(initialValue: source)
    }

    private var large: Bool { size > MarkdownFile.renderLimit }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                if let said = refused ? "只能打开同一文件夹里的相对链接" : notice {
                    Text(said).font(.system(size: 11)).foregroundStyle(Color.failed).lineLimit(2)
                } else if large {
                    Text("文件较大（\(FilesText.size(size, short: false))），只显示原文的开头").font(.system(size: 11)).foregroundStyle(Look.ink2).lineLimit(2)
                }
                Spacer(minLength: 0)
                Picker("", selection: Binding(get: { source || large }, set: { source = $0 })) {
                    Text("Rendered").tag(false)
                    Text("Source").tag(true)
                }
                .pickerStyle(.segmented).labelsHidden().fixedSize().controlSize(.small)
                .disabled(large)
            }
            .padding(.horizontal, 10).padding(.vertical, 6)
            HairRule(color: Look.line)
            content.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    @ViewBuilder
    private var content: some View {
        if let problem {
            Text(problem).font(.system(size: 12)).foregroundStyle(Color.failed).padding(12).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        } else if let text {
            if source || large {
                MarkdownSourceView(text: large ? String(text.prefix(MarkdownFile.sourceLimit)) : text, compact: compact)
            } else {
                ScrollView(.vertical) {
                    MarkdownBlocks(text: text, size: compact ? 12.5 : 14, lineSpacing: compact ? 3 : 4, blockSpacing: compact ? 7 : 10)
                        .padding(compact ? 10 : 18)
                }
                .environment(\.markdownBase, base)
                .environment(\.openURL, OpenURLAction { url in
                    if url == DispatchMarkdown.refusedLink {
                        refused = true
                        Task { try? await Task.sleep(for: .seconds(4)); refused = false }
                        return .handled
                    }
                    guard url.isFileURL else { return DispatchMarkdown.isWebLink(url) ? .systemAction : .discarded }
                    open(url)
                    return .handled
                })
            }
        } else {
            ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

/// The source as typed: fixed-width, line by line (a long file's lines laid out as they come into sight), selectable.
private struct MarkdownSourceView: View {
    let text: String
    let compact: Bool

    var body: some View {
        ScrollView(.vertical) {
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(Array(text.split(separator: "\n", omittingEmptySubsequences: false).enumerated()), id: \.offset) { _, line in
                    Text(line.isEmpty ? " " : String(line)).frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .font(.system(size: compact ? 11 : 12, design: .monospaced))
            .foregroundStyle(Look.ink)
            .textSelection(.enabled)
            .padding(compact ? 8 : 14)
        }
    }
}

/// A Markdown file read for MarkdownDocView: this Mac's from disk, off the main thread (`MarkdownFile.read`).
enum MarkdownDocRead {
    static func local(_ url: URL) async -> MarkdownFile.Read {
        await Task.detached(priority: .userInitiated) { MarkdownFile.read(url) }.value
    }
}

#if DEBUG
/// `-designPreviewOnly markdown`: a Markdown file as the room's preview shows it, rendered and as its source, and a
/// Files column's foot — made-up words, nothing read.
@MainActor enum MarkdownDocPreview {
    static let sample = """
    # Relay Setup

    The relay forwards **sealed** notifications to iPhones. Keep the key in `~/agentswitch-relay` and see [the notes](notes.md).

    ## Steps

    1. Copy the key: `scp ~/Downloads/AuthKey.p8 host:~/agentswitch-relay/`
    2. Start the service
       - check the port
       - check the certificate

    > The certificate's fingerprint is shown once the relay starts.

    ```sh
    chmod 600 ~/agentswitch-relay/AuthKey.p8
    ./relay --port 8443
    ```

    | Setting | Value |
    |---|---|
    | Port | 8443 |
    | Mode | Relay |

    More at https://example.com/docs.
    """

    static func render(model: AppModel, into directory: URL) async throws {
        for (name, appearance) in [("markdown", NSAppearance(named: .darkAqua)), ("markdown-light", NSAppearance(named: .aqua))] {
            try await DesignPreview.renderSheet(MarkdownDocView(text: sample, size: 1200, base: URL(fileURLWithPath: "/tmp/docs", isDirectory: true)).frame(width: 640, height: 720),
                                                model: model, appearance: appearance, to: directory.appendingPathComponent("\(name).png"))
        }
        try await DesignPreview.renderSheet(MarkdownDocView(text: sample, size: 1200, source: true).frame(width: 640, height: 420), model: model,
                                            appearance: NSAppearance(named: .darkAqua), to: directory.appendingPathComponent("markdown-source.png"))
        try await DesignPreview.renderSheet(MarkdownDocView(text: String(repeating: sample + "\n", count: 3), size: 3_400_000).frame(width: 640, height: 420), model: model,
                                            appearance: NSAppearance(named: .darkAqua), to: directory.appendingPathComponent("markdown-large.png"))
    }
}

#endif
