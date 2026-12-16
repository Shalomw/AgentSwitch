import Foundation
import Observation

/// A picture or file of a terminal reply (docs/terminal-v0.md §4): its placeholder in the words and the number in it.
public protocol TerminalReplyItem: Identifiable {
    var token: String { get }
    var number: Int { get }
}

/// A terminal's reply being written: its words, the pictures and files standing in them, and whether one is on its way
/// or files are still read for it. One for each terminal (`TerminalReplies`), shared by every page of it (review #3310):
/// a page opened again has it, and what a page left behind does after — a reply's answer, a picture read — lands in the
/// one the page now shows, by which files they are, not by the list that page had.
///
/// While a reply is on its way no file joins (lead #3277, as Android's #3182): its answer takes off the files that went
/// and the words that went, so one given meanwhile would be lost or numbered as one that went (review #3175, #3181);
/// while files are read no reply goes, or its words would go without them (review #3179).
@MainActor
@Observable
public final class TerminalReply<Item: TerminalReplyItem> {
    /// Said to a picture or file given while a reply is on its way.
    public static var busySending: String { "正在发送，稍后再粘" }

    /// The words; a placeholder deleted from them takes its file off.
    public var text = "" { didSet { if text != oldValue { follow() } } }
    /// Placeholders of files added and not yet in the words: the box showing them puts them where its caret is, or at the end
    /// when it opens — a picture read after its page was left (review #3316) waits here, its file with it.
    public var pending: [String] = [] { didSet { if pending != oldValue { follow() } } }
    /// In the order they were added.
    public private(set) var files: [Item] = []
    public private(set) var sending = false
    /// Lots of files given and still being read.
    public private(set) var reading = 0

    public init() {}

    /// Why no file is taken now: a reply is on its way.
    public var refusal: String? { sending ? Self.busySending : nil }

    /// Files made by `make` for the next numbers (nil: that one is not added), their placeholders pending for the words.
    /// None while a reply is on its way (`refusal`).
    @discardableResult
    public func add<Source>(_ sources: [Source], as make: (Source, Int) -> Item?) -> [String] {
        guard refusal == nil else { return [] }
        var tokens: [String] = []
        for source in sources {
            guard let item = make(source, (files.map(\.number).max() ?? 0) + 1) else { continue }
            files.append(item)
            tokens.append(item.token)
        }
        if !tokens.isEmpty { pending += tokens }
        return tokens
    }

    /// A file taken out (its ×): its placeholder, if not in the words yet, is not put in.
    public func remove(_ id: Item.ID) {
        guard let i = files.firstIndex(where: { $0.id == id }) else { return }
        let token = files.remove(at: i).token
        pending.removeAll { $0 == token }
    }

    /// Files given (Photos, the Files app): counted in `reading` from now — the pick, not its bytes (review #3241) —
    /// until `read`, which adds them, ends. Not while a reply is on its way: nil, and `refusal` says why.
    @discardableResult
    public func whileReading(_ read: @escaping @MainActor () async -> Void) -> Task<Void, Never>? {
        guard refusal == nil else { return nil }
        reading += 1
        return Task { @MainActor in
            await read()
            self.reading -= 1
        }
    }

    /// A reply sent by `go`: not while another is on its way or files are read for it, asked as it runs (review #3179);
    /// from the box, not while a placeholder read is still to be put in it either, or the words would go without its file
    /// (review #3346). True when it went. From the box it takes the files whose placeholders stand in `words`, which are
    /// then taken off by which they are, from the files as they are now (review #3310), and what went leaves the words
    /// while what was typed on meanwhile stays (review #3211). A command from a menu or an answer picked takes no file,
    /// whatever its words say (review #3345), and leaves the reply as it is.
    public func send(_ words: String, fromBox: Bool, by go: @MainActor ([Item]) async -> Bool) async -> Bool {
        guard !sending, reading == 0, !fromBox || pending.isEmpty else { return false }
        sending = true
        defer { sending = false }
        let took = fromBox ? files.filter { words.contains($0.token) } : []
        guard await go(took) else { return false }
        let went = Set(took.map(\.id))
        files.removeAll { went.contains($0.id) }
        if fromBox { text = TerminalDraft.afterSent(words, now: text, tokens: took.map(\.token)) }
        return true
    }

    /// A file whose placeholder is neither in the words nor about to be: gone with it.
    private func follow() {
        let kept = files.filter { text.contains($0.token) || pending.contains($0.token) }
        if kept.count != files.count { files = kept }
    }
}

/// Each terminal's reply by its id, for as long as the app runs (2026-10-08, user: 我切过去切回来聊天框内容就没了).
@MainActor
public final class TerminalReplies<Item: TerminalReplyItem> {
    private var replies: [String: TerminalReply<Item>] = [:]

    public init() {}

    /// Terminal `id`'s reply: the one its pages share, else a new one.
    public func reply(_ id: String) -> TerminalReply<Item> {
        if let reply = replies[id] { return reply }
        let reply = TerminalReply<Item>()
        replies[id] = reply
        return reply
    }

    /// The terminal is gone (closed here, removed on the Mac): its reply is not kept, and a page still holding it writes
    /// to one nobody opens again (review #3284, #3310).
    public func forget(_ id: String) { replies[id] = nil }
}
