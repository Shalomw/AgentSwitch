import AgentSwitchLive
import XCTest
@testable import AgentSwitchKit

/// The Live Activity's state as the phone makes it, written out for the service (apns-push-plan.md: the Mac pushes the
/// same state, made by its own port of `LiveSummary.state`, and its tests read these and must make the same bytes).
/// Each case is a file in `Tests/Fixtures/live-state/`: what goes in — `GET /terminals`' terminals and `GET /live` as
/// the service sends them, the room whose message is on show, the clock, the look, the pictures drawn, the budget —
/// and what comes out. Made-up rooms, members and terminals only.
///
/// `LIVE_STATE_FIXTURES=write swift test --filter LiveStateFixtureTests` writes them; otherwise each must be as written.
final class LiveStateFixtureTests: XCTestCase {
    static let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Fixtures/live-state", isDirectory: true)

    enum Drawn { case none, all, only([String]) }

    struct Case {
        let name: String
        let about: String
        var terminals = "[]"
        /// `GET /live`'s rooms; its rows are made from `terminals` as the service makes them (`live`).
        var rooms: String?
        /// Terminal id → the room it sits in, as the service writes a row's `seat`.
        var seats: [String: String] = [:]
        /// Rows of another node, as the service passes them on (the phone leaves them out).
        var foreign: [String] = []
        var message: String?
        /// `GET /live`'s `ended`, as the service sends them (another node's with its `node`).
        var ended: [String] = []
        /// The terminal whose turn's end is on show by itself.
        var result: String?
        var now: Int64 = LiveStateFixtureTests.now
        var classic = false
        var drawn = Drawn.none
        var budget = LiveSummary.maxBytes
    }

    /// 2025-12-10 21:33:20.250 UTC: a clock between whole seconds.
    static let now: Int64 = 1_765_402_400_250
    static func ago(_ seconds: Int64, ms: Int64 = 0) -> Int64 { now - seconds * 1000 - ms }

    // MARK: - the pieces

    static let faceA = "{\"rows\":[\"#...#\",\".###.\",\"#.#.#\",\"..#..\",\"#####\"],\"color\":3}"
    static let faceB = "{\"rows\":[\".###.\",\"#.#.#\",\"#####\",\".#.#.\",\"#...#\"],\"color\":7}"
    static let faceC = "{\"rows\":[\"..#..\",\".###.\",\"#####\",\"#.#.#\",\".#.#.\"],\"color\":0}"
    static let emojiFox = #"{"pixel":null,"classic":{"kind":"emoji","id":"e1","emoji":"🦊","bg":4}}"#
    static let gridCat = #"{"pixel":{"kind":"grid","id":"p1","palette":["611c17","ab7c51","f2e6c9"],"rows":["0.1.","1221","0110"]},"classic":null}"#
    static let pixelFace = "{\"pixel\":{\"kind\":\"face\",\"id\":\"f2\",\"rows\":[\"#####\",\"#...#\",\"#.#.#\",\"#...#\",\"#####\"],\"color\":9},\"classic\":{\"kind\":\"emoji\",\"id\":\"e2\",\"emoji\":\"🐙\",\"bg\":1}}"

    static func terminal(_ id: String, harness: String = "claude-code", name: String = "", status: String, since: Int64? = nil, output: Int64? = nil,
                         activity: String? = nil, permissions: String = "[]", forRoom: String? = nil) -> String {
        #"{"id":"\#(id)","harness":"\#(harness)","cwd":"/w/\#(id)","name":"\#(name)","status":"\#(status)","createdAt":\#(ago(3600)),"lastOutputAt":\#(output ?? ago(5)),"#
            + (since.map { #""statusSince":\#($0),"# } ?? "")
            + (forRoom.map { #""forRoom":"\#($0)","# } ?? "")
            + (activity.map { #""activity":\#($0),"# } ?? "")
            + #""permissions":\#(permissions)}"#
    }

    static func seat(room: String, roomName: String, handle: String, face: String = "null", avatar: String = "null") -> String {
        #"{"room":"\#(room)","roomName":"\#(roomName)","handle":"\#(handle)","face":\#(face),"avatar":\#(avatar)}"#
    }

    /// The service's names of the agents (daemon src/api/live.ts HARNESS): an agent it does not know goes by its id.
    static let agents = ["claude-code": "Claude Code", "codex": "Codex", "opencode": "OpenCode", "pi": "pi", "grok": "Grok", "agy": "Antigravity", "echo": "Echo"]

    /// `GET /live` as the service makes it of the case's terminals (daemon src/api/live.ts `liveSnapshot`, `terminalRow`):
    /// a row for each at work or waiting, the waiting first, then the newest; the texts as the phone cuts them (the same
    /// limits as the service's), the agent as the service names it, the clock as it takes it; each row's seat.
    static func live(_ c: Case) throws -> String {
        let terminals = try JSONDecoder().decode([TerminalInfo].self, from: Data(c.terminals.utf8))
        var rows: [(needsYou: Bool, at: Int64, json: String)] = []
        for t in terminals where t.waitsForYou || t.status == .working {
            let row = LiveSummary.row(t)
            let ask = t.permissions.first
            let at = t.waitsForYou ? (ask.map(\.at).flatMap { $0 > 0 ? $0 : nil } ?? t.statusSince ?? t.lastOutputAt) : (t.statusSince ?? t.lastOutputAt)
            let asked: String = try ask.map { ask in
                if let q = ask.questions.first {
                    return #"{"kind":"question","id":\#(try quoted(ask.id)),"questionId":"","text":\#(try quoted(q.question)),"options":[],"answerable":false}"#
                }
                return #"{"kind":"permission","id":\#(try quoted(ask.id)),"tool":\#(try quoted(ask.tool)),"target":"","where":\#(try quoted(t.cwd))}"#
            } ?? "null"
            // One piece at a time: as one expression, CI's compiler gave up type-checking it in time.
            var json = #"{"id":\#(try quoted(t.id)),"kind":"terminal","title":\#(try quoted(row.title)),"step":\#(try quoted(row.step)),"#
            json += #""doing":\#(try quoted(row.doing ?? "")),"model":\#(try quoted(agents[t.harness] ?? t.harness)),"agent":\#(try quoted(t.harness)),"#
            json += #""startedAt":\#(at),"needsYou":\#(row.needsYou),"ask":\#(asked)"#
            if let seat = c.seats[t.id] { json += #","seat":\#(seat)"# }
            if let room = t.forRoom { json += #","forRoom":"\#(room)""# }
            json += "}"
            rows.append((row.needsYou, at, json))
        }
        rows.sort { ($0.needsYou ? 0 : 1, $1.at) < ($1.needsYou ? 0 : 1, $0.at) }
        let waiting = rows.filter(\.needsYou).count
        let open = terminals.filter { $0.status != .exited }.count
        var live = #"{"rows":[\#((rows.map(\.json) + c.foreign).joined(separator: ","))],"running":\#(rows.count - waiting),"waiting":\#(waiting),"#
        live += #""ended":[\#(c.ended.joined(separator: ","))],"open":\#(open),"now":\#(c.now)"#
        if let rooms = c.rooms { live += #","rooms":\#(rooms)"# }
        return live + "}"
    }

    static func quoted(_ s: String) throws -> String {
        String(decoding: try JSONSerialization.data(withJSONObject: s, options: [.fragmentsAllowed, .withoutEscapingSlashes]), as: UTF8.self)
    }

    static func room(_ id: String, name: String, unread: Int = 0, forYou: Bool = false, questions: Int = 0, working: Int = 0,
                     last: String? = nil, faces: String = "[]", node: String? = nil) -> String {
        #"{"id":"\#(id)","name":"\#(name)","unread":\#(unread),"forYou":\#(forYou),"questions":\#(questions),"working":\#(working),"#
            + #""last":\#(last ?? "null"),"faces":\#(faces)"#
            + (node.map { #","node":{"id":"\#($0)","name":"studio-mini"}"# } ?? "") + "}"
    }

    static func said(_ seq: Int, from: String, text: String, at: Int64, toYou: Bool = false, face: String = "null", avatar: String = "null") -> String {
        #"{"seq":\#(seq),"from":"\#(from)","text":"\#(text)","toYou":\#(toYou),"at":\#(at),"face":\#(face),"avatar":\#(avatar)}"#
    }

    /// A turn's end as `GET /live` sends it (daemon src/api/live.ts `terminalEnds`).
    static func end(_ id: String, title: String, line: String, ok: Bool = true, at: Int64, node: String? = nil, kind: String = "terminal") -> String {
        (node.map { #"{"node":{"id":"\#($0)","name":"studio-mini"},"# } ?? "{")
            + #""kind":"\#(kind)","id":"\#(id)","title":"\#(title)","line":"\#(line)","ok":\#(ok),"at":\#(at)}"#
    }

    /// An end's line longer than a row's and shorter than a message's.
    static let resultLine = "构建失败：缺少依赖 left-pad，" + String(repeating: "安装后再跑一遍单元测试", count: 6)

    static func member(_ handle: String, face: String = "null", avatar: String = "null") -> String {
        #"{"handle":"\#(handle)","face":\#(face),"avatar":\#(avatar)}"#
    }

    // MARK: - the cases

    static var cases: [Case] {
        let bash = #"{"tool":"Bash","target":"npm test -- --watch=false","note":null}"#
        let edit = #"{"tool":"Edit","target":"/w/api/src/login.ts","note":"改登录"}"#
        let mcp = #"{"tool":"mcp__playwright__browser_click","target":"","note":null}"#
        let ask = #"[{"id":"p1","tool":"Bash","summary":"Bash: rm -rf build && make","at":\#(ago(95, ms: 125)),"questions":[]}]"#
        let question = #"[{"id":"p2","tool":"AskUserQuestion","summary":"目录分三级还是两级？","at":\#(ago(20)),"questions":[{"question":"目录分三级还是两级？","options":[]}]}]"#
        let busyRooms = "[" + [
            room("r-api", name: "接口联调", unread: 3, forYou: true, working: 2,
                 last: said(9, from: "api", text: "登录接口改好了，@你 看一下返回的字段名要不要改成驼峰？", at: ago(40), toYou: true, face: faceA),
                 faces: "[" + [member("you"), member("api", face: faceA), member("web", face: faceB, avatar: emojiFox), member("ops", face: faceC, avatar: gridCat),
                               member("docs", face: faceA, avatar: pixelFace)].joined(separator: ",") + "]"),
            room("r-docs", name: "文档整理", unread: 1, questions: 1,
                 last: said(4, from: "docs", text: "目录分三级还是两级？", at: ago(300), face: faceA, avatar: pixelFace),
                 faces: "[" + member("docs", face: faceA, avatar: pixelFace) + "]"),
            room("r-quiet", name: "周报", last: said(2, from: "you", text: "好", at: ago(7200))),
        ].joined(separator: ",") + "]"
        let seats = ["t-api": seat(room: "r-api", roomName: "接口联调", handle: "api", face: faceA),
                     "t-web": seat(room: "r-api", roomName: "接口联调", handle: "web", face: faceB, avatar: emojiFox)]
        let far = [#"{"node":{"id":"n2","name":"studio-mini"},"id":"t-far","kind":"terminal","title":"far","step":"等你处理","doing":"Allow?","model":"Codex","agent":"codex","startedAt":\#(ago(50)),"needsYou":true,"ask":null,"seat":\#(seat(room: "r-far", roomName: "Far", handle: "far"))}"#]
        let long = String(repeating: "很长的一句话，", count: 30)

        return [
            Case(name: "empty", about: "Nothing at work, nothing waiting, no room on the island: no state (null).",
                 terminals: "[" + terminal("t-idle", status: "idle") + "," + terminal("t-done", status: "exited") + "]",
                 rooms: ("[" + room("r-quiet", name: "周报", last: said(2, from: "you", text: "好", at: ago(7200))) + "]")),
            Case(name: "terminals", about: "Terminals only (no GET /live): the waiting first, then the newest at work; idle and ended ones left out; a step from the activity, 进行中 without one; the clock from the permission's time, else statusSince, else the last output.",
                 terminals: "[" + [
                    terminal("t-run", harness: "codex", name: "api-refactor", status: "working", since: ago(640, ms: 333), activity: bash),
                    terminal("t-edit", name: "", status: "working", since: ago(90), activity: edit),
                    terminal("t-think", harness: "opencode", name: "notes", status: "working", output: ago(12, ms: 7)),
                    terminal("t-ask", name: "fix-login", status: "waiting", since: ago(100), permissions: ask),
                    terminal("t-idle", status: "idle"),
                 ].joined(separator: ",") + "]"),
            Case(name: "question-and-tools", about: "A question waits (Answer), a tool the table does not name (Web from a browser server), a harness the table does not know.",
                 terminals: "[" + [
                    terminal("t-q", name: "docs-plan", status: "working", since: ago(30), permissions: question),
                    terminal("t-web", harness: "grok", name: "web-check", status: "working", since: ago(15), activity: mcp),
                    terminal("t-new", harness: "some-agent", name: "", status: "working", since: ago(5)),
                 ].joined(separator: ",") + "]"),
            Case(name: "rooms-classic", about: "Rooms and seats, classic look, every picture drawn: the quiet room off the island, another node's seat left out, a seat's face and tag on its terminal.",
                 terminals: "[" + [
                    terminal("t-api", harness: "codex", name: "api", status: "working", since: ago(200), activity: bash),
                    terminal("t-web", name: "web", status: "working", since: ago(45), activity: edit),
                 ].joined(separator: ",") + "]",
                 rooms: busyRooms, seats: seats, foreign: far, classic: true, drawn: .all),
            Case(name: "rooms-pixel-some-drawn", about: "The same in the pixel look with only some pictures drawn: the rest go as bits and letters.",
                 terminals: "[" + terminal("t-api", harness: "codex", name: "api", status: "working", since: ago(200), activity: bash) + "]",
                 rooms: busyRooms, seats: seats, foreign: far, classic: false, drawn: .only(["api", "ops"])),
            Case(name: "message", about: "A room's message for you on show by itself: the rooms' counts only under it.",
                 terminals: "[" + terminal("t-web", name: "web", status: "working", since: ago(45), activity: edit) + "]",
                 rooms: busyRooms, seats: seats, foreign: far, message: "r-api", classic: true, drawn: .all),
            Case(name: "message-under-waiting", about: "A terminal waits for you: no message on show.",
                 terminals: "[" + terminal("t-ask", name: "fix-login", status: "waiting", since: ago(100), permissions: ask) + "]",
                 rooms: busyRooms, seats: seats, foreign: far, message: "r-api", classic: false, drawn: .all),
            Case(name: "rooms-only-old-for-you", about: "Rooms alone; one for you an hour ago (off the island, past 30 minutes), one 29 minutes ago (on), more than three on the island (three kept), another node's room left out.",
                 rooms: ("[" + [
                    room("r1", name: "一", forYou: true, last: said(3, from: "a", text: "早", at: ago(3600), toYou: true)),
                    room("r2", name: "二", forYou: true, last: said(5, from: "b", text: "午", at: ago(29 * 60), toYou: true)),
                    room("r3", name: "三", working: 1),
                    room("r4", name: "四", unread: 2),
                    room("r5", name: "五", questions: 1),
                    room("r6", name: "六", unread: 9, node: "n2"),
                 ].joined(separator: ",") + "]")),
            Case(name: "three-rows", about: "Five at work or waiting: the two waiting first, then the newest, three kept; the counts of all five; a question room first among the rooms; the pixel look with every picture drawn.",
                 terminals: "[" + [
                    terminal("t-api", harness: "codex", name: "api", status: "working", since: ago(200), activity: bash),
                    terminal("t-web", name: "web", status: "working", since: ago(45), activity: edit),
                    terminal("t-ask", name: "fix-login", status: "waiting", since: ago(100), permissions: ask),
                    terminal("t-q", name: "docs-plan", status: "working", since: ago(30), permissions: question),
                    terminal("t-old", harness: "pi", name: "old", status: "working", since: ago(4000)),
                 ].joined(separator: ",") + "]",
                 rooms: busyRooms, seats: seats, foreign: far, classic: false, drawn: .all),
            Case(name: "for-room", about: "Terminals a room's message set going (forRoom, user #2235): the one at work has no row (its room says it), the one waiting for you keeps its row; the user's own at work keeps its row; running counts the rows only.",
                 terminals: "[" + [
                    terminal("t-mine", name: "mine", status: "working", since: ago(80), activity: edit),
                    terminal("t-api", harness: "codex", name: "api", status: "working", since: ago(200), activity: bash, forRoom: "r-api"),
                    terminal("t-web", name: "web", status: "waiting", since: ago(100), permissions: ask, forRoom: "r-api"),
                 ].joined(separator: ",") + "]",
                 rooms: busyRooms, seats: seats, classic: true, drawn: .all),
            Case(name: "for-room-ended", about: "Only a room's work at work (no row) and turns ended in the last minute: the ends listed, as with nothing at work (lead #2245).",
                 terminals: "[" + terminal("t-api", harness: "codex", name: "api", status: "working", since: ago(200), activity: bash, forRoom: "r-api") + "]",
                 rooms: busyRooms, seats: seats,
                 ended: [end("t-a", title: "mine", line: "改好了，测试都过了", at: ago(20)), end("t-b", title: "web", line: "构建失败", ok: false, at: ago(40))],
                 classic: true, drawn: .all),
            Case(name: "seat-off-the-island", about: "A terminal seated in a room with nothing going on: the room is not listed, the seat's face and tag are on its row.",
                 terminals: "[" + terminal("t-quiet", name: "weekly", status: "working", since: ago(70), activity: edit) + "]",
                 rooms: "[" + room("r-quiet", name: "周报", last: said(2, from: "you", text: "好", at: ago(7200))) + "]",
                 seats: ["t-quiet": seat(room: "r-quiet", roomName: "周报", handle: "weekly", face: faceC, avatar: gridCat)], classic: false, drawn: .all),
            Case(name: "texts", about: "Texts cut: line breaks and tabs to spaces, other control characters gone, trimmed, Markdown kept as it is, a sealed token as 🔒密文 and the sealer's legend cut, emoji of several joined counted as one character, a long name cut with …",
                 terminals: "[" + terminal("t-x", name: "一个名字非常非常长的终端，超过二十八个字符的那种名字啊啊啊", status: "working", since: ago(9),
                                           activity: #"{"tool":"Bash","target":"bash -lc 'echo hi\nsecond line'","note":null}"#) + "]",
                 rooms: ("[" + room("r-t", name: "👩‍👩‍👧‍👦家庭群👨‍👩‍👧组名很长很长很长很长很长很长", unread: 1,
                                               last: said(7, from: "a-very-long-handle-name", text: #"  **好**\t了\n第二行\u0007 密码是 enc:v1:AAAAAAAAAAAAAAAAAAAA== 收到\n\n[AgentSwitch sealed the credentials …]"#, at: ago(10), face: faceB)) + "]")),
            Case(name: "ended", about: "Nothing at work nor waiting: the turns that ended in the last minute by the service's clock, the latest first, three kept — one at 59 s on, one 61 s ago off, another node's and a task's left out; the texts cut as a row's; the rooms under them.",
                 terminals: "[" + terminal("t-idle", status: "idle") + "]",
                 rooms: "[" + room("r3", name: "三", working: 1) + "]",
                 ended: [end("t-a", title: "api-refactor", line: "改好了登录接口，测试都过了。" + long, at: ago(5)),
                         end("t-b", title: "notes", line: "这一轮出错结束", ok: false, at: ago(20)),
                         end("t-far", title: "far", line: "别的 Mac 上的", at: ago(8), node: "n2"),
                         end("k-1", title: "task", line: "一个任务，不是终端", at: ago(6), kind: "task"),
                         end("t-c", title: "docs", line: "目录改成两级了", at: ago(40)),
                         end("t-d", title: "edge", line: "第 59 秒还在", at: ago(59)),
                         end("t-e", title: "gone", line: "第 61 秒已收", at: ago(61))]),
            Case(name: "ended-edge", about: "The last end at 59.999 s still on; nothing else: the card stays.",
                 ended: [end("t-d", title: "edge", line: "第 59 秒还在", at: ago(59, ms: 999))]),
            Case(name: "ended-gone", about: "The last end past the minute (60.001 s): no state (null) — the card ends.",
                 ended: [end("t-e", title: "gone", line: "过了一分钟", at: ago(60, ms: 1))]),
            Case(name: "ended-under-running", about: "One at work again within the minute: no ends listed, the card goes on as a row's.",
                 terminals: "[" + terminal("t-a", name: "api-refactor", status: "working", since: ago(3), activity: bash) + "]",
                 ended: [end("t-b", title: "notes", line: "这一轮已完成", at: ago(10))]),
            Case(name: "result", about: "A turn's end on show by itself (a terminal's own turn ended, or any that went wrong), its line cut as a message's (100), the listed ones' as a row's (60): the rooms' counts only under it; the ends listed as nothing is at work.",
                 rooms: busyRooms,
                 ended: [end("t-b", title: "notes", line: resultLine, ok: false, at: ago(2)), end("t-c", title: "docs", line: "目录改成两级了", at: ago(40))],
                 result: "t-b", classic: true, drawn: .all),
            Case(name: "result-gone", about: "The end asked to be on show is past the minute: none on show, nothing listed, no state (null).",
                 ended: [end("t-b", title: "notes", line: "构建失败", ok: false, at: ago(61))], result: "t-b"),
            Case(name: "result-under-message", about: "A room's message and an end both asked to be on show: the message alone.",
                 rooms: busyRooms, message: "r-api",
                 ended: [end("t-b", title: "notes", line: "构建失败", ok: false, at: ago(2))], result: "t-b"),
            Case(name: "result-under-waiting", about: "A terminal waits for you: no end on show, no ends listed.",
                 terminals: "[" + terminal("t-ask", name: "fix-login", status: "waiting", since: ago(100), permissions: ask) + "]",
                 ended: [end("t-b", title: "notes", line: "构建失败", ok: false, at: ago(2))], result: "t-b"),
            Case(name: "budget-pictures", about: "Over a small budget with the pictures' names: the same without them.",
                 terminals: "[" + terminal("t-api", harness: "codex", name: "api", status: "working", since: ago(200), activity: bash) + "]",
                 rooms: busyRooms, seats: seats, foreign: far, classic: true, drawn: .all, budget: 1_000),
            Case(name: "budget-shorter", about: "Over a smaller budget still: the texts at half, a quarter, an eighth of their length.",
                 terminals: "[" + terminal("t-x", name: long, status: "working", since: ago(9), activity: #"{"tool":"Bash","target":"\#(long)","note":null}"#) + "]",
                 rooms: ("[" + room("r-long", name: long, unread: 1, last: said(1, from: "api", text: long, at: ago(5), face: faceA)) + "]"),
                 budget: 700),
            Case(name: "budget-ended", about: "Over even at an eighth with ends and one on show: the end on show gone with the message, each end's name and how it ended, its line empty.",
                 rooms: ("[" + room("r-1", name: long, unread: 1, last: said(1, from: "api", text: long, at: ago(5))) + "]"),
                 ended: [end("t-1", title: long, line: long, ok: false, at: ago(3)), end("t-2", title: long, line: long, at: ago(9)), end("t-3", title: long, line: long, at: ago(19))],
                 result: "t-1", budget: 380),
            Case(name: "budget-ended-fewer", about: "Over even with the ends bare: fewer ends till it fits, the latest kept.",
                 ended: [end("t-1", title: long, line: long, ok: false, at: ago(3)), end("t-2", title: long, line: long, at: ago(9)), end("t-3", title: long, line: long, at: ago(19))],
                 budget: 250),
            Case(name: "budget-bare", about: "Over even at an eighth: each terminal's name and whether it waits, each room's counts, and fewer rooms and terminals till it fits.",
                 terminals: "[" + [
                    terminal("t-1", name: long, status: "working", since: ago(9), activity: bash),
                    terminal("t-2", name: long, status: "waiting", since: ago(19), permissions: ask),
                    terminal("t-3", name: long, status: "working", since: ago(29), activity: edit),
                 ].joined(separator: ",") + "]",
                 rooms: ("[" + [
                    room("r-1", name: long, unread: 1, last: said(1, from: "api", text: long, at: ago(5))),
                    room("r-2", name: long, working: 1),
                    room("r-3", name: long, questions: 2),
                 ].joined(separator: ",") + "]"),
                 message: "r-1", budget: 420),
        ]
    }

    // MARK: - the files

    func testTheStatesAreAsWrittenForTheService() throws {
        let write = ProcessInfo.processInfo.environment["LIVE_STATE_FIXTURES"] == "write"
        if write { try FileManager.default.createDirectory(at: Self.folder, withIntermediateDirectories: true) }
        var names: Set<String> = []
        for c in Self.cases {
            names.insert(c.name + ".json")
            let text = try Self.file(c)
            let url = Self.folder.appendingPathComponent(c.name + ".json")
            if write {
                try Data(text.utf8).write(to: url, options: .atomic)
            } else {
                let there = try? String(contentsOf: url, encoding: .utf8)
                XCTAssertEqual(there, text, "\(c.name): not as written — LIVE_STATE_FIXTURES=write swift test --filter LiveStateFixtureTests")
            }
        }
        if !write {
            let files = Set(((try? FileManager.default.contentsOfDirectory(atPath: Self.folder.path)) ?? []).filter { $0.hasSuffix(".json") })
            XCTAssertEqual(files, names, "a file for every case, and no other")
        }
    }

    /// The cases cover what the service has to get right.
    func testTheCasesCoverEachWay() throws {
        let states = try Self.cases.map { try Self.made($0).state }
        XCTAssertNil(states[0], "empty")
        XCTAssertTrue(states.contains { $0?.message != nil }, "a message on show")
        let byName = Dictionary(uniqueKeysWithValues: try Self.cases.map { ($0.name, try Self.made($0).state) })
        XCTAssertEqual(byName["ended"]??.endedList.map(\.id), ["t-a", "t-b", "t-c"], "the latest three of this Mac's within the minute")
        XCTAssertEqual(byName["for-room"]??.rows.map(\.id), ["t-web", "t-mine"], "a room's at work: no row; waiting for you: a row")
        XCTAssertEqual(byName["for-room"]??.running, 1)
        XCTAssertEqual(byName["for-room-ended"]??.rows, [])
        XCTAssertEqual(byName["for-room-ended"]??.endedList.map(\.id), ["t-a", "t-b"], "ends listed under a room's work alone")
        XCTAssertEqual(byName["ended"]??.phase, .ended)
        XCTAssertEqual(byName["ended-edge"]??.endedList.map(\.id), ["t-d"], "59.999 s: on")
        XCTAssertNil(byName["ended-gone"] ?? nil, "60.001 s: the card ends")
        XCTAssertEqual(byName["ended-under-running"]??.endedList, [], "at work again: no ends")
        XCTAssertEqual(byName["result"]??.phase, .result)
        XCTAssertEqual(byName["result"]??.roomList.allSatisfy { $0.name.isEmpty && $0.last == nil }, true, "counts only under it")
        XCTAssertNil(byName["result-under-waiting"]??.result, "not over a terminal waiting")
        let popped = try XCTUnwrap(byName["result"]??.result)
        XCTAssertTrue(popped.line.count > 60 && popped.line.count <= 100, "on show: cut as a message")
        XCTAssertEqual(byName["result"]??.endedList.first { $0.id == "t-b" }?.line.count, 60, "listed: cut as a row")
        XCTAssertNil(byName["result-gone"] ?? nil, "past the minute: nothing")
        XCTAssertEqual(byName["result-under-message"]??.phase, .message)
        XCTAssertNil(byName["result-under-message"]??.result, "the message alone")
        let tight = try XCTUnwrap(byName["budget-ended"] ?? nil)
        XCTAssertNil(tight.result)
        XCTAssertTrue(tight.endedList.allSatisfy { $0.line.isEmpty } && !tight.endedList.isEmpty, "bare ends")
        let fewer = try XCTUnwrap(byName["budget-ended-fewer"] ?? nil)
        XCTAssertTrue((1..<3).contains(fewer.endedList.count) && fewer.endedList.first?.id == "t-1", "fewer ends, the latest kept")
        XCTAssertTrue(states.contains { $0?.roomList.contains { $0.faces.contains { $0.pic != nil } } == true }, "pictures named")
        XCTAssertTrue(states.contains { $0?.roomList.contains { $0.faces.contains { $0.pic == nil && $0.bits != nil } } == true }, "faces as bits")
        let bare = try XCTUnwrap(states.last.flatMap { $0 })
        XCTAssertTrue(bare.rows.allSatisfy { $0.step.isEmpty && $0.model == nil }, "bare at the end")
        XCTAssertLessThan(bare.rows.count + bare.roomList.count, 6, "fewer till it fits")
    }

    /// One case's state and the bytes the budget counts.
    static func made(_ c: Case) throws -> (state: LiveState?, drawn: [String]) {
        let terminals = try JSONDecoder().decode([TerminalInfo].self, from: Data(c.terminals.utf8))
        let feed = try JSONDecoder().decode(LiveFeed.self, from: Data(try live(c).utf8))
        let message = c.message.flatMap { id in feed.rooms.first { $0.id == id } }
        let all = LiveSummary.pictures(feed, classic: c.classic)
        let drawn: [String] = switch c.drawn {
        case .none: []
        case .all: Array(all.keys)
        case .only(let handles): all.filter { handles.contains($0.value.handle) }.map(\.key)
        }
        let state = LiveSummary.state(terminals: terminals, feed: feed, message: message, result: c.result, now: Date(milliseconds: c.now), classic: c.classic,
                                      drawn: Set(drawn), budget: c.budget)?.looking(classic: c.classic)
        return (state, drawn.sorted())
    }

    /// The file: what goes in as the service sends it, the state as Swift's JSONEncoder writes it with its keys sorted
    /// (slashes escaped as `\/`, as the budget counts them), and the bytes the budget counts.
    static func file(_ c: Case) throws -> String {
        let (state, drawn) = try made(c)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let stateText = try state.map { String(decoding: try encoder.encode($0), as: UTF8.self) }
        let bytes = state.map { LiveSummary.bytes($0, classic: c.classic) }
        if let stateText, let bytes { XCTAssertEqual(stateText.utf8.count, bytes, "\(c.name): the bytes are the state's") }
        let text = """
        {
          "about": \(try quoted(c.about)),
          "input": {
            "now": \(c.now),
            "classic": \(c.classic),
            "drawn": [\(try drawn.map(quoted).joined(separator: ", "))],
            "budget": \(c.budget),
            "message": \(try c.message.map(quoted) ?? "null"),
            "result": \(try c.result.map(quoted) ?? "null"),
            "terminals": \(c.terminals),
            "live": \(try live(c))
          },
          "bytes": \(bytes.map(String.init) ?? "null"),
          "state": \(try stateText.map(quoted) ?? "null")
        }

        """
        // Whole JSON, as the service's tests read it.
        XCTAssertNoThrow(try JSONSerialization.jsonObject(with: Data(text.utf8)), c.name)
        return text
    }
}
