#if os(macOS)
import AgentSwitchLive
import AgentSwitchLiveUI
import AppKit
import SwiftUI
import XCTest

/// Renders the Live Activity's views to PNG for a look before a phone does (`AGENTSWITCH_RENDER_DIR=<dir> swift test
/// --filter LiveRenderTests`; also the showcase's, docs/showcase/build.sh). The island's regions are laid out the way
/// the expanded and compact island place them, black on a clear margin; the lock screen card on a busy background
/// standing in for a wallpaper.
@MainActor
final class LiveRenderTests: XCTestCase {
    private static let now = Date()

    static let states: [(String, LiveState)] = [
        ("routing", LiveState(rows: [.init(id: "a", title: "总结一下 AgentSwitch 最近的改动", step: "选择模型", model: nil,
                                             startedAt: now.addingTimeInterval(-8), needsYou: false, doing: "Route")], running: 1, waiting: 0)),
        ("running3", LiveState(rows: [
            .init(id: "a", title: "修 AgentSwitch 的 bug", step: "第 2 步：运行 npx vitest run tests/projects.test.ts", model: "Opus 5.5",
                  startedAt: now.addingTimeInterval(-640), needsYou: false),
            .init(id: "b", title: "整理下载目录", step: "交给 DeepSeek Flash", model: "DeepSeek Flash", startedAt: now.addingTimeInterval(-40), needsYou: false),
            .init(id: "c", title: "登录 x.com 看通知", step: "在用工具 browser_navigate", model: "Sonnet 4.6", startedAt: now.addingTimeInterval(-15), needsYou: false),
        ], running: 3, waiting: 0)),
        ("needsYou", LiveState(rows: [
            .init(id: "a", title: "登录财务平台", step: "短信验证码是多少？", model: "Sonnet 4.6", startedAt: now.addingTimeInterval(-95), needsYou: true,
                  doing: "Answer"),
            .init(id: "b", title: "修 AgentSwitch 的 bug", step: "第 2 步：交给 Opus 5.5", model: "Opus 5.5", startedAt: now.addingTimeInterval(-640), needsYou: false),
        ], running: 1, waiting: 1)),
        ("terminal", LiveState(rows: [
            .init(id: "a", title: "fix-login", step: "Bash: npm test -- --watch=false", model: "Claude Code",
                  startedAt: now.addingTimeInterval(-42), needsYou: true, doing: "Allow?"),
            .init(id: "b", title: "整理下载目录", step: "交给 DeepSeek Flash", model: "DeepSeek Flash", startedAt: now.addingTimeInterval(-40), needsYou: false),
        ], running: 1, waiting: 1)),
        ("rooms", chat(message: false, waits: false)),
        ("roomsWaiting", chat(message: false, waits: true)),
        ("roomsOnly", LiveState(rows: [], running: 0, waiting: 0, rooms: Array(chat(message: false, waits: false).roomList))),
        // Nothing new in the rooms (user #3138: then the grey bubble), members at work, one waiting, or no one at work.
        ("roomsQuiet", quiet(chat(message: false, waits: false))),
        ("roomsQuietWaiting", quiet(chat(message: false, waits: true))),
        ("roomsQuietIdle", quiet(LiveState(rows: [], running: 0, waiting: 0, rooms: Array(chat(message: false, waits: false).roomList)))),
        // One terminal, waiting for you to allow (`Allow?` beside the camera before user #3108).
        ("oneWaiting", LiveState(rows: [.init(id: "a", title: "fix-login", step: "Bash: npm test -- --watch=false", model: "Claude Code",
                                              startedAt: now.addingTimeInterval(-42), needsYou: true, doing: "Allow?")], running: 0, waiting: 1)),
        ("message", chat(message: true, waits: false)),
        // The message on show is read already (user #2440: then a red bubble beside the camera, not a count).
        ("messageRead", read(chat(message: true, waits: false))),
        // Two-digit counts and more unread than the badge holds: the widest the right of the camera gets.
        ("roomsMany", many(chat(message: false, waits: true))),
        // As the Mac's capsule (user #2012): a minute after the last turn ended, how each did; one on show by itself.
        ("ended", LiveState(rows: [], running: 0, waiting: 0, ended: ends)),
        ("endedRooms", LiveState(rows: [], running: 0, waiting: 0, rooms: Array(chat(message: false, waits: false).roomList), ended: ends)),
        ("result", LiveState(rows: [], running: 0, waiting: 0, rooms: chat(message: false, waits: false).roomList.map {
            LiveState.Room(id: $0.id, name: "", unread: $0.unread, forYou: $0.forYou, questions: $0.questions, working: $0.working)
        }, ended: ends, result: ends[1])),
        ("resultRunning", LiveState(rows: Array(chat(message: false, waits: false).rows), running: 2, waiting: 0, result: ends[0])),
    ]

    /// Turns that ended: made-up terminals.
    static let ends: [LiveState.End] = [
        .init(id: "a", title: "api-refactor", line: "登录接口改好了，测试都过了，字段名改成了驼峰，错误码也对过一遍。", ok: true, at: now.addingTimeInterval(-5)),
        .init(id: "b", title: "notes", line: "构建失败：缺少依赖 left-pad，npm install 之后再试", ok: false, at: now.addingTimeInterval(-20)),
        .init(id: "c", title: "docs", line: "目录改成两级了", ok: true, at: now.addingTimeInterval(-40)),
    ]

    /// The rooms on the island (user #418): made-up rooms and members.
    static func chat(message: Bool, waits: Bool) -> LiveState {
        func face(_ handle: String, _ bits: Int, _ color: Int) -> LiveState.Avatar { .init(handle: handle, bits: bits, color: color) }
        let api = face("api", 0b01110_10101_11111_01010_10001, 2), web = face("web", 0b10001_01110_11011_01110_00100, 6)
        let docs = face("docs", 0b00100_01110_11111_10101_01010, 0), ops = LiveState.Avatar(handle: "ops", bits: nil, color: 8)
        let launch = LiveState.Room(id: "r1", name: "接口联调", unread: 3, forYou: true, working: 2,
                                    last: .init(from: "api", text: "登录接口改好了，@你 看一下返回的字段名要不要改成驼峰？顺便把错误码也对一下。", at: now.addingTimeInterval(-40), face: api),
                                    faces: [api, web, docs, ops])
        let docsRoom = LiveState.Room(id: "r2", name: "文档整理", unread: 1, questions: 1,
                                      last: .init(from: "docs", text: "目录分三级还是两级？", at: now.addingTimeInterval(-300), face: docs), faces: [docs])
        let release = LiveState.Room(id: "r3", name: "发版", unread: 0, last: .init(from: "you", text: "好的，今晚发", at: now.addingTimeInterval(-900), face: nil), faces: [ops, web])
        var rows: [LiveState.Row] = [
            .init(id: "b", title: "api-refactor", step: "运行 npm test", model: "Codex", startedAt: now.addingTimeInterval(-640), needsYou: false,
                  doing: "Run", seat: .init(room: "r1", roomName: "接口联调", face: api)),
            .init(id: "c", title: "整理下载目录", step: "交给 DeepSeek Flash", model: "DeepSeek Flash", startedAt: now.addingTimeInterval(-40), needsYou: false),
        ]
        if waits {
            rows.insert(.init(id: "a", title: "fix-login", step: "Bash: npm test -- --watch=false", model: "Claude Code", startedAt: now.addingTimeInterval(-42),
                              needsYou: true, doing: "Allow?", seat: .init(room: "r1", roomName: "接口联调", face: web)), at: 0)
        }
        return LiveState(rows: rows, running: 2, waiting: waits ? 1 : 0, rooms: [launch, docsRoom, release], message: message ? launch : nil)
    }

    /// The same rooms with nothing unread; the first one's message on show.
    static func read(_ state: LiveState) -> LiveState {
        let rooms = state.roomList.map {
            LiveState.Room(id: $0.id, name: $0.name, forYou: $0.forYou, questions: $0.questions, working: $0.working, last: $0.last, faces: $0.faces)
        }
        return LiveState(rows: state.rows, running: state.running, waiting: state.waiting, rooms: rooms, message: rooms.first)
    }

    /// The same rooms with nothing new: nothing unread, no question, no message on show.
    static func quiet(_ state: LiveState) -> LiveState {
        let rooms = state.roomList.map { LiveState.Room(id: $0.id, name: $0.name, working: $0.working, last: $0.last, faces: $0.faces) }
        return LiveState(rows: state.rows, running: state.running, waiting: state.waiting, rooms: rooms)
    }

    /// The same rooms with many unread and many asking; twelve at work and ten waiting.
    static func many(_ state: LiveState) -> LiveState {
        let rooms = state.roomList.map {
            LiveState.Room(id: $0.id, name: $0.name, unread: 40, forYou: $0.forYou, questions: 3, working: $0.working, last: $0.last, faces: $0.faces)
        }
        return LiveState(rows: state.rows, running: 12, waiting: 10, rooms: rooms)
    }

    private func renderDir() throws -> URL {
        guard let dir = ProcessInfo.processInfo.environment["AGENTSWITCH_RENDER_DIR"], !dir.isEmpty else {
            throw XCTSkip("set AGENTSWITCH_RENDER_DIR to render the Live Activity views")
        }
        return URL(fileURLWithPath: dir)
    }

    private func png<V: View>(_ view: V) throws -> Data {
        let renderer = ImageRenderer(content: view.environment(\.colorScheme, .dark))
        renderer.scale = 3
        let image = try XCTUnwrap(renderer.nsImage)
        let rep = try XCTUnwrap(image.tiffRepresentation.flatMap(NSBitmapImageRep.init(data:)))
        return try XCTUnwrap(rep.representation(using: .png, properties: [:]))
    }

    private func write<V: View>(_ view: V, _ name: String, to dir: URL) throws {
        try png(view).write(to: dir.appendingPathComponent("\(name).png"))
    }

    /// The status word and the count in Apple's title case (ui-v0 §7.2.7), as in the app; no rendering needed.
    func testTheWordsAreInTitleCase() {
        let state = { (name: String) in Self.states.first { $0.0 == name }!.1 }
        XCTAssertEqual(["running3", "needsYou"].map { LiveLook.word(state($0)) }, ["Busy", "Waiting"])
        // How it ended, as the Mac's capsule says it: the latest of the minute, or the one on show.
        XCTAssertEqual(["ended", "result", "resultRunning"].map { LiveLook.word(state($0)) }, ["Done", "Incomplete", "Done"])
        XCTAssertEqual(["ended", "endedRooms", "result", "resultRunning"].map { state($0).phase }, [.ended, .needsYou, .result, .result], "a question in a room is over an end")
        XCTAssertEqual(LiveLook.others(state("running3")), "+2 More")
        XCTAssertNil(LiveLook.others(state("routing")))
    }

    /// The look rides with the state (docs/ui-v0.md §8): the classic look has its own two words, the pixel look's are
    /// untouched; a state saved before the look existed reads as the pixel one.
    func testTheStateCarriesTheLook() throws {
        let state = Self.states.first { $0.0 == "needsYou" }!.1
        XCTAssertFalse(state.isClassic)
        XCTAssertTrue(state.looking(classic: true).isClassic)
        XCTAssertEqual(state.looking(classic: true).looking(classic: false), state, "back to the pixel look, the state is as it was")
        XCTAssertNotEqual(state.looking(classic: true), state, "a change of look is a change of state: the activity is drawn again")
        XCTAssertEqual(LiveLook.word(state.looking(classic: true)), "Needs You")
        XCTAssertEqual(LiveLook.word(Self.states.first { $0.0 == "running3" }!.1.looking(classic: true)), "Working")
        let saved = try JSONEncoder().encode(state)
        XCTAssertFalse(String(decoding: saved, as: UTF8.self).contains("classic"), "the pixel look adds nothing to the state")
        XCTAssertFalse(try JSONDecoder().decode(LiveState.self, from: saved).isClassic)
        let classic = try JSONDecoder().decode(LiveState.self, from: JSONEncoder().encode(state.looking(classic: true)))
        XCTAssertTrue(classic.isClassic)
    }

    /// Either side of the camera is cut at its edge on the phone: what each holds fits, in every state and both looks
    /// (2026-10-07, user: 灵动岛有点遮挡问题).
    @MainActor func testWhatIsBesideTheCameraFitsItsSide() {
        for (name, state) in Self.states + Self.states.map({ ("\($0.0)-classic", $0.1.looking(classic: true)) }) {
            let leading = NSHostingView(rootView: IslandLeading(state: state)).fittingSize.width
            let trailing = NSHostingView(rootView: IslandTrailing(state: state)).fittingSize.width
            XCTAssertLessThanOrEqual(leading, LiveLook.islandSide, "\(name): left of the camera")
            XCTAssertLessThanOrEqual(trailing, LiveLook.islandSide, "\(name): right of the camera")
        }
        // The longest words there are, whatever the states above happen to hold.
        for word in ["Needs You", "Incomplete", "Working", "Waiting"] {
            for mono in [false, true] {
                let font = mono ? NSFont.monospacedSystemFont(ofSize: 13, weight: .semibold) : NSFont.systemFont(ofSize: 13, weight: .semibold)
                XCTAssertLessThanOrEqual((word as NSString).size(withAttributes: [.font: font]).width + 8, LiveLook.islandSide, word)
            }
        }
        // The clock's room holds an hour and more in either look's digits.
        for font in [NSFont.monospacedDigitSystemFont(ofSize: 13, weight: .medium), NSFont.monospacedSystemFont(ofSize: 13, weight: .medium)] {
            XCTAssertLessThanOrEqual(("8:88:88" as NSString).size(withAttributes: [.font: font]).width, LiveLook.islandClock)
        }
    }

    /// Right of the camera, how a turn ended only while that is what the island says (review #2480): a room's question
    /// waiting after the last turn ended is the red bubble there (user #3108), as the expanded island says `Waiting`.
    func testTheCompactIslandSaysAnEndOnlyWhenTheIslandDoes() throws {
        let states = Dictionary(uniqueKeysWithValues: Self.states)
        let endedRooms = try XCTUnwrap(states["endedRooms"])
        XCTAssertEqual(endedRooms.phase, .needsYou)
        XCTAssertNil(IslandCompactTrailing.end(endedRooms))
        XCTAssertEqual(IslandCompactTrailing.end(try XCTUnwrap(states["ended"]))?.id, Self.ends[0].id)
        XCTAssertEqual(IslandCompactTrailing.end(try XCTUnwrap(states["result"]))?.id, Self.ends[1].id, "one on show, rooms asking or not")
        XCTAssertEqual(IslandCompactTrailing.end(try XCTUnwrap(states["resultRunning"]))?.id, Self.ends[0].id)
        for name in ["rooms", "roomsWaiting", "message", "running3", "needsYou"] {
            XCTAssertNil(IslandCompactTrailing.end(try XCTUnwrap(states[name])), name)
        }
    }

    /// Right of the camera, marks and no words (user #3108, #3138; lead #3110): the hand only for a terminal waiting for
    /// you, the red bubble for anything new in the rooms (a question for you too), both side by side; else the grey
    /// bubble with the rooms on, members at work or not, and a grey terminal while terminals run with them off.
    func testWhatStandsRightOfTheCamera() {
        let states = Dictionary(uniqueKeysWithValues: Self.states)
        let marks = { (name: String) in IslandCompactTrailing.marks(states[name]!) }
        XCTAssertEqual(marks("routing"), [.terminal], "one terminal at work: no `Route`")
        XCTAssertEqual(marks("running3"), [.terminal], "no `Working`")
        XCTAssertEqual(marks("needsYou"), [.hand], "the one at work says nothing beside the hand")
        XCTAssertEqual(marks("terminal"), [.hand])
        XCTAssertEqual(marks("oneWaiting"), [.hand], "no `Allow?`")
        XCTAssertEqual(marks("rooms"), [.unread], "a room's question is the bubble's, not the hand's")
        XCTAssertEqual(marks("roomsWaiting"), [.hand, .unread])
        XCTAssertEqual(marks("roomsMany"), [.hand, .unread])
        XCTAssertEqual(marks("roomsOnly"), [.unread])
        XCTAssertEqual(marks("message"), [.unread])
        XCTAssertEqual(marks("messageRead"), [.unread], "a message on show, read: still the red bubble (user #2440)")
        XCTAssertEqual(marks("roomsQuiet"), [.rooms], "members at work, nothing new: the grey bubble, not a terminal")
        XCTAssertEqual(marks("roomsQuietWaiting"), [.hand])
        XCTAssertEqual(marks("roomsQuietIdle"), [.rooms])
        XCTAssertEqual(marks("endedRooms"), [.unread], "a question after the turns ended")
        XCTAssertEqual(marks("ended"), [.end(Self.ends[0])])
        XCTAssertEqual(marks("result"), [.end(Self.ends[1])])
        XCTAssertEqual(marks("resultRunning"), [.end(Self.ends[0])])
        let asking = LiveState(rows: [], running: 0, waiting: 0, rooms: [.init(id: "r", name: "问答", questions: 1)])
        XCTAssertEqual(IslandCompactTrailing.marks(asking), [.unread], "a question alone, nothing unread")
        XCTAssertEqual(IslandCompactTrailing.marks(LiveState(rows: [], running: 0, waiting: 0)), [])
        for (name, state) in Self.states {
            XCTAssertEqual(IslandCompactTrailing.marks(state), IslandCompactTrailing.marks(state.looking(classic: true)), "\(name): the same in either look")
        }
        // What VoiceOver says of them.
        let spoken = { (name: String, classic: Bool) in
            let state = states[name]!.looking(classic: classic)
            return IslandCompactTrailing.spoken(IslandCompactTrailing.marks(state), state)
        }
        XCTAssertEqual(spoken("roomsWaiting", false), "1 waiting, 4 unread")
        XCTAssertEqual(spoken("messageRead", false), "Message")
        XCTAssertEqual(spoken("roomsQuiet", false), "Rooms")
        XCTAssertEqual([spoken("running3", false), spoken("running3", true)], ["Busy", "Working"])
        XCTAssertEqual(spoken("result", false), "Incomplete")
    }

    /// Right of the camera in the compact island must keep the approved solid #3148 marks (lead #3198, review #3200):
    /// `marks`/`spoken` alone cannot catch a glyph swap, so compare the rendered trailing view pixels directly across
    /// every state and both looks.
    @MainActor func testCompactIslandTrailingDrawsApprovedMarks() throws {
        func expectedTrailing(_ state: LiveState) -> some View {
            let classic = state.isClassic
            return HStack(spacing: 6) {
                ForEach(IslandCompactTrailing.marks(state), id: \.self) { mark in
                    switch mark {
                    case .end(let end):
                        Image(systemName: end.ok ? "checkmark" : "exclamationmark")
                            .font(.system(size: 13, weight: .heavy))
                            .foregroundStyle(LiveLook.ended(end, classic: classic))
                    case .hand:
                        HStack(spacing: 2) {
                            Image(systemName: "hand.raised.fill").font(.system(size: 11)).foregroundStyle(LiveLook.waiting(in: classic))
                        }
                    case .unread:
                        HStack(spacing: 2) {
                            Image(systemName: "bubble.left.fill").font(.system(size: 11)).foregroundStyle(LiveLook.unreadRed)
                        }
                    case .rooms:
                        HStack(spacing: 2) {
                            Image(systemName: "bubble.left.fill").font(.system(size: 11)).foregroundStyle(LiveLook.faint)
                        }
                    case .terminal:
                        if classic {
                            Image(systemName: "terminal.fill").font(.system(size: 11)).foregroundStyle(LiveLook.faint)
                        } else {
                            let rows = LiveArt.terminal
                            let cell: CGFloat = 4.0 / 3.0
                            Canvas { context, _ in
                                for (y, row) in rows.enumerated() {
                                    for (x, ch) in row.enumerated() where ch == "#" {
                                        context.fill(Path(CGRect(x: CGFloat(x) * cell, y: CGFloat(y) * cell, width: cell, height: cell)), with: .foreground)
                                    }
                                }
                            }
                            .frame(width: CGFloat(rows.map(\.count).max() ?? 0) * cell, height: CGFloat(rows.count) * cell)
                            .foregroundStyle(LiveLook.faint)
                        }
                    }
                }
            }
            .fixedSize()
            .padding(.trailing, 4)
        }

        for (name, base) in Self.states {
            for (tag, state) in [(name, base), ("\(name)-classic", base.looking(classic: true))] {
                let actual = try png(IslandCompactTrailing(state: state).frame(width: 80, height: 37, alignment: .trailing).background(.black))
                let expected = try png(expectedTrailing(state).frame(width: 80, height: 37, alignment: .trailing).background(.black))
                XCTAssertEqual(actual, expected, "\(tag): compact island trailing glyph changed")
            }
        }
    }

    /// The lock screen gives a Live Activity about 160 pt; what is taller is cut at its top, the title line first
    /// (user #445). Every state, in both looks and when stale, fits at the card's width.
    @MainActor func testTheLockScreenCardFitsItsHeight() {
        // The longest message the phone sends (LiveSummary's 100 characters, a 20-character room, a 12-character handle).
        let face = LiveState.Avatar(handle: "abcdefghijkl", bits: 0b01110_10101_11111_01010_10001, color: 2)
        let long = LiveState.Room(id: "r9", name: String(repeating: "长", count: 20), unread: 99, forYou: true, questions: 3, working: 9,
                                  last: .init(from: "abcdefghijkl", text: String(repeating: "很长的一句话，", count: 15).prefix(100).description,
                                              at: Self.now, face: face), faces: [face, face, face, face])
        let longest = LiveState(rows: [], running: 9, waiting: 9, rooms: [long, long], message: long)
        // The longest end the phone sends (LiveSummary's 28-character title, 60-character line).
        let end = LiveState.End(id: "e9", title: String(repeating: "长", count: 28), line: String(repeating: "很长的一句话，", count: 9).prefix(60).description,
                                ok: false, at: Self.now)
        let longestEnd = LiveState(rows: [], running: 0, waiting: 0, rooms: [long, long], ended: [end, end, end], result: end)
        let longestEnded = LiveState(rows: [], running: 0, waiting: 0, rooms: [long, long], ended: [end, end, end])
        let states = Self.states + [("longest", longest), ("longestEnd", longestEnd), ("longestEnded", longestEnded)]
        for (name, state) in states + states.map({ ("\($0.0)-classic", $0.1.looking(classic: true)) }) {
            for stale in [false, true] {
                let card = LockScreenCard(state: state, mac: "Studio Mac", stale: stale, linked: false).frame(width: LiveLook.lockWidth)
                let height = NSHostingView(rootView: card).fittingSize.height
                XCTAssertLessThanOrEqual(height, LiveLook.lockHeight, "\(name)\(stale ? " (stale)" : "")")
            }
        }
    }

    func testRenderEveryStateForALook() throws {
        let dir = try renderDir()
        // Each state in the pixel look, then in the classic one (`…-classic`).
        let both = Self.states + Self.states.map { ("\($0.0)-classic", $0.1.looking(classic: true)) }
        for (name, state) in both {
            try write(ExpandedIsland(state: state), "island-expanded-\(name)", to: dir)
            try write(CompactIsland(state: state), "island-compact-\(name)", to: dir)
            try write(LockScreen(state: state), "lock-\(name)", to: dir)
            // The minimal island's 37 pt circle, to see the mark clear of its edge.
            try write(IslandMinimal(state: state).frame(width: 37, height: 37).background(.black, in: Circle()).padding(12), "island-minimal-\(name)", to: dir)
        }
    }
}

/// The expanded island as WidgetKit lays it out: leading and trailing beside the camera, the bottom across; black,
/// with rounded ends. Each side is as wide as the phone gives it and cut there, as on the phone: drawn with all the
/// room there was, the pictures showed a word and a clock the phone had no room for.
private struct ExpandedIsland: View {
    let state: LiveState
    var body: some View {
        VStack(spacing: 6) {
            HStack(alignment: .center, spacing: 0) {
                IslandLeading(state: state).frame(width: Self.side, alignment: .leading).clipped()
                Spacer(minLength: 0)   // the camera
                IslandTrailing(state: state).frame(width: Self.side, alignment: .trailing).clipped()
            }
            .frame(height: 36)
            IslandBottom(state: state, linked: false)
        }
        .padding(.top, 12).padding(.horizontal, 14).padding(.bottom, 14)
        .frame(width: 372)
        .background(.black, in: RoundedRectangle(cornerRadius: 44, style: .continuous))
        .padding(12)
    }

    /// One side of the camera on a 402 pt phone (an iPhone 17 Pro's screenshot, 2026-10-07).
    static let side: CGFloat = 110
}

private struct CompactIsland: View {
    let state: LiveState
    var body: some View {
        HStack {
            IslandCompactLeading(state: state).padding(.leading, 8)
            Spacer(minLength: 126)   // the camera
            IslandCompactTrailing(state: state).padding(.trailing, 10)
        }
        .frame(width: 250, height: 37)
        .background(.black, in: Capsule())
        .padding(12)
    }
}

private struct LockScreen: View {
    let state: LiveState
    var body: some View {
        LockScreenCard(state: state, mac: "Studio Mac", stale: false, linked: false)
            .frame(width: 370, alignment: .leading)
            .background(LiveLook.background, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
            .padding(16)
            .background(LinearGradient(colors: [.pink, .orange, .yellow, .teal], startPoint: .topLeading, endPoint: .bottomTrailing))
    }
}
#endif
