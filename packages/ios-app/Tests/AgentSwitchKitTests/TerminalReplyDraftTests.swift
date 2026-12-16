import XCTest
@testable import AgentSwitchKit

/// A terminal's reply and its pictures (lead #3277, review #3310, #3316; Android's TerminalSendFilesTest): while a reply
/// is on its way no file joins and the box says so; while files are read no reply goes; what went leaves the box, what
/// was typed on meanwhile stays; the pages of one terminal have one reply, so what a page left behind does lands in it.
final class TerminalReplyDraftTests: XCTestCase {
    func testWhatWentLeavesTheBoxWhatWasTypedSinceStays() {
        let went = ["[File #1]"]
        XCTAssertEqual(TerminalDraft.afterSent("see [File #1] ", now: "see [File #1] ", tokens: went), "")
        XCTAssertEqual(TerminalDraft.afterSent("see [File #1] ", now: "see [File #1] new", tokens: went), "new")
        XCTAssertEqual(TerminalDraft.afterSent("看这张", now: "看这张还有", tokens: []), "还有")
        // Changed within what went: its words are left to the user, the placeholder of the file that went is not.
        XCTAssertEqual(TerminalDraft.afterSent("see [File #1] ", now: "look [File #1] new", tokens: went), "look new")
        XCTAssertEqual(TerminalDraft.afterSent("see [File #1] ", now: "look new", tokens: went), "look new")
    }

    /// Review #3175: a picture given while the reply goes is refused and said, not lost later; after, it is taken.
    @MainActor
    func testAPictureGivenWhileTheReplyGoesIsRefusedAndTakenOnceItWent() async {
        let r = TerminalReply<Picture>(), mac = Mac()
        r.text = "看 "
        give(r, "a")
        show(r)
        let words = r.text
        let going = Task { await r.send(words, fromBox: true) { await mac.take($0) } }
        await until { r.sending }
        XCTAssertEqual(mac.sent, [["a"]])

        // A long press's or the keyboard's Paste, `+` › Paste Image, the camera, the Mac's files: not added, said.
        XCTAssertEqual(give(r, "b"), [])
        XCTAssertEqual(r.refusal, "正在发送，稍后再粘")
        // Photos, the Files app: not read.
        XCTAssertNil(r.whileReading { mac.notes.append("read") })
        XCTAssertEqual(r.reading, 0)
        XCTAssertEqual(r.files.map(\.name), ["a"])
        // Nor does a second reply go.
        let again = await r.send("again", fromBox: true) { await mac.take($0) }
        XCTAssertFalse(again)
        XCTAssertEqual(mac.sent.count, 1)
        // Typed on while it goes.
        r.text += "new"

        mac.open()
        let went = await going.value
        XCTAssertTrue(went)
        XCTAssertTrue(r.files.isEmpty)
        XCTAssertEqual(r.text, "new", "what went leaves the box with its placeholder; what was typed since stays")
        XCTAssertNil(r.refusal)
        XCTAssertTrue(mac.notes.isEmpty)

        // Once it went, the same picture is taken, and the next reply carries it.
        XCTAssertEqual(give(r, "b"), ["[Image #1]"])
        show(r)
        let next = await r.send(r.text, fromBox: true) { await mac.take($0) }
        XCTAssertTrue(next)
        XCTAssertEqual(mac.sent.last, ["b"])
        XCTAssertEqual(r.text, "")
    }

    /// Review #3179: Send asked while a picture is still read sends nothing; once it is in, the reply goes with it.
    @MainActor
    func testNothingGoesWhileAPictureIsStillRead() async {
        let r = TerminalReply<Picture>(), mac = Mac()
        mac.open()
        give(r, "a")
        show(r)
        let (gate, opener) = AsyncStream<Void>.makeStream()
        let reading = r.whileReading {
            for await _ in gate { break }
            give(r, "b")
        }
        XCTAssertNotNil(reading)
        XCTAssertEqual(r.reading, 1, "counted from the pick, not from its bytes")
        let early = await r.send(r.text, fromBox: true) { await mac.take($0) }
        XCTAssertFalse(early)
        XCTAssertTrue(mac.sent.isEmpty)
        XCTAssertFalse(r.sending)

        opener.finish()
        await reading?.value
        XCTAssertEqual(r.reading, 0)
        // Read, its placeholder not yet put in the box (review #3346): still nothing goes, or the words would go alone.
        XCTAssertEqual(r.pending, ["[Image #2]"])
        let beforeItIsIn = await r.send(r.text, fromBox: true) { await mac.take($0) }
        XCTAssertFalse(beforeItIsIn)
        XCTAssertTrue(mac.sent.isEmpty)
        show(r)
        XCTAssertEqual(r.text, "[Image #1] [Image #2] ")
        let went = await r.send(r.text, fromBox: true) { await mac.take($0) }
        XCTAssertTrue(went)
        XCTAssertEqual(mac.sent, [["a", "b"]])
    }

    /// Review #3181: the reply's picture taken out (×) while it goes, then another given, which would get the same
    /// `[Image #1]`: refused and said; once the reply went it is taken as `[Image #1]` and goes with the next.
    @MainActor
    func testAPictureTakenOutAndAnotherGivenWhileTheReplyGoes() async {
        let r = TerminalReply<Picture>(), mac = Mac()
        r.text = "看 "
        give(r, "a")
        show(r)
        let words = r.text
        let going = Task { await r.send(words, fromBox: true) { await mac.take($0) } }
        await until { r.sending }
        // × on a's chip: its placeholder leaves the box, and its picture the reply.
        r.text = TerminalDraft.remove("[Image #1]", from: r.text)
        XCTAssertTrue(r.files.isEmpty)
        XCTAssertEqual(give(r, "b"), [])

        mac.open()
        let went = await going.value
        XCTAssertTrue(went)
        XCTAssertEqual(mac.sent, [["a"]])
        XCTAssertEqual(r.text, "看 ")

        XCTAssertEqual(give(r, "b"), ["[Image #1]"])
        show(r)
        let next = await r.send(r.text, fromBox: true) { await mac.take($0) }
        XCTAssertTrue(next)
        XCTAssertEqual(mac.sent.last, ["b"])
        XCTAssertTrue(r.files.isEmpty)
    }

    /// Review #3253: a command sent from a menu (`/model`) takes no picture, and the reply being written keeps its
    /// pictures and words.
    @MainActor
    func testACommandLeavesTheReply() async {
        let r = TerminalReply<Picture>(), mac = Mac()
        mac.open()
        r.text = "看 "
        give(r, "a")
        show(r)
        let went = await r.send("/model", fromBox: false) { await mac.take($0) }
        XCTAssertTrue(went)
        XCTAssertEqual(mac.sent, [[]])
        XCTAssertEqual(r.files.map(\.name), ["a"])
        XCTAssertEqual(r.text, "看 [Image #1] ")
    }

    /// Review #3345: an answer picked whose words hold the reply's placeholder takes no file; the reply keeps its words
    /// and its picture.
    @MainActor
    func testAnAnswerPickedTakesNoneOfTheReplysFiles() async {
        let r = TerminalReply<Picture>(), mac = Mac()
        mac.open()
        r.text = "草稿 "
        give(r, "draft")
        show(r)
        let went = await r.send("查看 [Image #1]", fromBox: false) { await mac.take($0) }
        XCTAssertTrue(went)
        XCTAssertEqual(mac.sent, [[]])
        XCTAssertEqual(r.files.map(\.name), ["draft"])
        XCTAssertEqual(r.text, "草稿 [Image #1] ")
    }

    /// Review #3310: a page left with a command on its way, the terminal opened again: the new page has the same reply,
    /// takes a's placeholder out, and b waits for the command; its answer gives nothing back, and b then goes in as #1.
    @MainActor
    func testACommandAnsweredAfterItsPageWasLeft() async {
        let replies = TerminalReplies<Picture>(), mac = Mac()
        let old = replies.reply("t1")
        give(old, "a")
        show(old)
        let going = Task { await old.send("/model", fromBox: false) { await mac.take($0) } }
        await until { old.sending }

        let new = replies.reply("t1")
        XCTAssertTrue(new === old)
        XCTAssertEqual(new.files.map(\.name), ["a"])
        new.text = "b "
        XCTAssertTrue(new.files.isEmpty)
        XCTAssertEqual(give(new, "b"), [])
        XCTAssertEqual(new.refusal, "正在发送，稍后再粘")

        mac.open()
        let went = await going.value
        XCTAssertTrue(went)
        XCTAssertTrue(new.files.isEmpty, "the answer gives back none of what the page had")
        XCTAssertEqual(give(new, "b"), ["[Image #1]"])
        show(new)

        let again = replies.reply("t1")
        XCTAssertEqual(again.text, "b [Image #1] ")
        XCTAssertEqual(again.files.map(\.name), ["b"])
    }

    /// Review #3316: the old page's reply with a on its way, the new page writes other words without a's placeholder:
    /// b waits; the answer takes a off and leaves the new words; b then goes in as #1 with them.
    @MainActor
    func testAReplyAnsweredAfterItsPageWasLeft() async {
        let replies = TerminalReplies<Picture>(), mac = Mac()
        let old = replies.reply("t1")
        old.text = "看 "
        give(old, "a")
        show(old)
        let words = old.text
        let going = Task { await old.send(words, fromBox: true) { await mac.take($0) } }
        await until { old.sending }

        let new = replies.reply("t1")
        new.text = "换一张 "
        XCTAssertEqual(give(new, "b"), [])

        mac.open()
        let went = await going.value
        XCTAssertTrue(went)
        XCTAssertEqual(mac.sent, [["a"]])
        XCTAssertEqual(new.text, "换一张 ")
        XCTAssertTrue(new.files.isEmpty)
        XCTAssertEqual(give(new, "b"), ["[Image #1]"])
        show(new)

        let again = replies.reply("t1")
        XCTAssertEqual(again.text, "换一张 [Image #1] ")
        XCTAssertEqual(again.files.map(\.name), ["b"])
    }

    /// Review #3310: the terminal closed from the new page while the old page's command is on its way: the answer, and
    /// what the old page does as it goes, land in nothing kept; the terminal's reply asked for after is empty.
    @MainActor
    func testNothingComesBackOnceTheTerminalIsGone() async {
        let replies = TerminalReplies<Picture>(), mac = Mac()
        let old = replies.reply("t1")
        old.text = "看 "
        give(old, "a")
        show(old)
        let going = Task { await old.send("/model", fromBox: false) { await mac.take($0) } }
        await until { old.sending }

        replies.forget("t1")
        mac.open()
        let went = await going.value
        XCTAssertTrue(went)
        old.text += "再"
        give(old, "b")

        let after = replies.reply("t1")
        XCTAssertFalse(after === old)
        XCTAssertEqual(after.text, "")
        XCTAssertTrue(after.files.isEmpty)
        XCTAssertTrue(after.pending.isEmpty)
    }

    /// Review #3316: a picture picked, its page left before it was read: once read it waits with its placeholder, a key
    /// typed before the box puts that in does not take it off, and the page opened again puts it in. One taken out before
    /// its placeholder is put in leaves none.
    @MainActor
    func testAPictureReadAfterItsPageWasLeftKeepsItsPlaceholder() async {
        let replies = TerminalReplies<Picture>()
        let r = replies.reply("t1")
        r.text = "看 "
        let (gate, opener) = AsyncStream<Void>.makeStream()
        let reading = r.whileReading {
            for await _ in gate { break }
            give(r, "slow")
        }
        // The page is left; the picture is read after.
        opener.finish()
        await reading?.value

        let again = replies.reply("t1")
        XCTAssertEqual(again.files.map(\.name), ["slow"])
        XCTAssertEqual(again.pending, ["[Image #1]"])
        again.text = "看 一"
        XCTAssertEqual(again.files.map(\.name), ["slow"], "its placeholder is still to come")
        show(again)
        XCTAssertEqual(again.text, "看 一 [Image #1] ")
        again.text += "x"
        XCTAssertEqual(again.files.map(\.name), ["slow"])

        XCTAssertEqual(give(again, "out"), ["[Image #2]"])
        let out = again.files.first { $0.name == "out" }
        XCTAssertNotNil(out)
        if let out { again.remove(out.id) }
        XCTAssertTrue(again.pending.isEmpty)
        XCTAssertEqual(again.files.map(\.name), ["slow"])
    }
}

private struct Picture: TerminalReplyItem {
    let id = UUID()
    let token: String
    let number: Int
    let name: String
}

/// `names` given as pictures, numbered on.
@MainActor
@discardableResult
private func give(_ r: TerminalReply<Picture>, _ names: String...) -> [String] {
    r.add(names) { name, n in Picture(token: TerminalDraft.token(image: true, number: n), number: n, name: name) }
}

/// What the box showing the reply does with placeholders added: puts them in (here at the end), then lets them go.
@MainActor
private func show(_ r: TerminalReply<Picture>) {
    guard !r.pending.isEmpty else { return }
    r.text = TerminalDraft.insert(r.pending, into: r.text, at: nil).text
    r.pending = []
}

@MainActor
private func until(_ what: () -> Bool) async {
    for _ in 0..<10_000 {
        if what() { return }
        await Task.yield()
    }
    XCTFail("waited too long")
}

/// A Mac that holds every reply until `open`; what each took.
@MainActor
private final class Mac {
    private(set) var sent: [[String]] = []
    var notes: [String] = []
    private let gate: AsyncStream<Void>
    private let opener: AsyncStream<Void>.Continuation

    init() { (gate, opener) = AsyncStream<Void>.makeStream() }

    func take(_ files: [Picture]) async -> Bool {
        sent.append(files.map(\.name))
        for await _ in gate { break }
        return true
    }

    func open() { opener.finish() }
}
