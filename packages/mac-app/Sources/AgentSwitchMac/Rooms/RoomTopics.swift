import AgentSwitchMacCore
import SwiftUI

// Topics (user #564–#568: 感觉 as 得搞个类似飞书的 topic 机制 · 还得有 task tracker · 你先出设计稿让我审批): a message
// the talk about it hangs from, read and answered at the side; a task is a topic with a state and an owner. The
// board and RoomTopicDesign are still the design's (made-up rooms, DEBUG); the rest is the service's.

/// What the timeline shows of a topic under its first message.
struct RoomTopicPeek {
    var replies: Int
    /// Who has spoken in it, first to last.
    var faces: [String]
    var last: String
    var lastAt: String
    /// Replies the user has not read.
    var unread = 0
    var task: RoomTask?
    var following = true
    /// Closed, with its conclusion: one line in the talk.
    var closed: String?
}

/// A closed topic in the talk: who began it, what it was, what it came to, how many replies — one line.
struct RoomTopicClosedRow: View {
    let message: RoomMessage
    let room: Room
    let peek: RoomTopicPeek
    let conclusion: String
    var open: () -> Void = {}
    @Environment(\.interfaceLook) private var look

    var body: some View {
        Button(action: open) {
            HStack(spacing: 8) {
                Image(systemName: "checkmark.circle.fill").font(.system(size: 12)).foregroundStyle(Color.ok)
                if let task = peek.task {
                    Text("T\(task.n) \(task.title)").font(.system(size: 12.5, weight: .medium)).foregroundStyle(Look.ink2).lineLimit(1).fixedSize()
                } else {
                    RoomFaceView(seat: room.seat(message.from), side: 16, cell: 2.4)
                    Text(RoomText.quoteHead(message.text, handles: Set(room.seats.map(\.handle)))).font(.system(size: 12.5, weight: .medium)).foregroundStyle(Look.ink2).lineLimit(1)
                        .frame(maxWidth: 220, alignment: .leading)
                }
                Text("结论：" + conclusion).font(.system(size: 12.5)).foregroundStyle(Look.ink).lineLimit(1).truncationMode(.tail).layoutPriority(-1)
                Spacer(minLength: 6)
                Text("\(peek.replies) 条回复 · 已结").font(.system(size: 11.5)).foregroundStyle(Look.faint).fixedSize()
                Image(systemName: "chevron.right").font(.system(size: 9, weight: .semibold)).foregroundStyle(Look.faint)
            }
            .padding(.horizontal, 10).padding(.vertical, 6)
            .background(RoundedRectangle(cornerRadius: look.isClassic ? 8 : 0, style: .continuous).fill(Color.ok.opacity(0.07)))
            .frame(maxWidth: 760, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.leading, look.isClassic ? 60 : 54).padding(.trailing, 18).padding(.vertical, 4)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// A task's state as a small coloured word (the board, a topic's foot and its panel).
struct RoomTaskStateChip: View {
    let state: String
    var menu = false
    @Environment(\.interfaceLook) private var look

    static func colour(_ state: String) -> Color {
        switch state {
        case "doing": return .busy
        case "blocked": return .waiting
        case "done": return .ok
        default: return Look.faint
        }
    }

    static func word(_ state: String) -> String {
        switch state {
        case "doing": return "进行中"
        case "blocked": return "卡住"
        case "done": return "完成"
        default: return "待办"
        }
    }

    var body: some View {
        HStack(spacing: 4) {
            Circle().fill(Self.colour(state)).frame(width: 7, height: 7)
            Text(Self.word(state)).font(.system(size: 11.5, weight: .medium)).foregroundStyle(Look.ink)
            if menu { Image(systemName: "chevron.down").font(.system(size: 8, weight: .bold)).foregroundStyle(Look.faint) }
        }
        .padding(.horizontal, 7).padding(.vertical, 2.5)
        .background(Capsule().fill(Self.colour(state).opacity(0.13)))
        .fixedSize()
    }
}

/// A topic's foot under its first message: who spoke, how many replies, the last; a task's state and owner before
/// them. A click opens it at the side.
struct RoomTopicFooter: View {
    let peek: RoomTopicPeek
    let room: Room
    var open: () -> Void = {}
    @Environment(\.interfaceLook) private var look

    var body: some View {
        Button(action: open) {
            HStack(spacing: 8) {
                if let task = peek.task {
                    RoomTaskStateChip(state: task.state.rawValue)
                    if let owner = task.owner {
                        Text("@" + owner).font(.system(size: 11.5)).foregroundStyle(Look.ink2).fixedSize()
                    }
                    Text("·").foregroundStyle(Look.faint)
                }
                HStack(spacing: -5) {
                    ForEach(Array(peek.faces.prefix(4).enumerated()), id: \.offset) { _, handle in
                        RoomFaceView(seat: room.seat(handle), side: 18, cell: 2.6)
                            .overlay(Circle().stroke(Look.panel, lineWidth: look.isClassic ? 1.5 : 0))
                    }
                }
                Text("\(peek.replies) 条回复").font(.system(size: 12, weight: .semibold)).foregroundStyle(Color.signal).fixedSize()
                if peek.unread > 0 {
                    Text("\(peek.unread) 条新").font(.system(size: 10.5, weight: .bold)).foregroundStyle(.white)
                        .padding(.horizontal, 5).padding(.vertical, 1).background(Capsule().fill(Color.signal))
                }
                Text("最后 @\(peek.last) · \(peek.lastAt)").font(.system(size: 11.5)).foregroundStyle(Look.faint).lineLimit(1).truncationMode(.tail).layoutPriority(-1)
                Image(systemName: "chevron.right").font(.system(size: 9, weight: .semibold)).foregroundStyle(Look.faint)
            }
            .padding(.horizontal, 9).padding(.vertical, 5)
            .background(RoundedRectangle(cornerRadius: look.isClassic ? 8 : 0, style: .continuous).fill(Look.raised.opacity(look.isClassic ? 0.7 : 1)))
            .overlay(RoundedRectangle(cornerRadius: look.isClassic ? 8 : 0, style: .continuous).strokeBorder(Look.line, lineWidth: 1))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.top, 3)
    }
}

/// A reply given in a topic and sent to the whole room as well: which topic, above it; a click opens it.
struct RoomFromTopicLine: View {
    let title: String
    var open: () -> Void = {}
    var body: some View {
        Button(action: open) {
            HStack(spacing: 5) {
                Image(systemName: "arrow.turn.down.right").font(.system(size: 9.5, weight: .semibold))
                Text("回复了话题「\(title)」· 同时发到群").font(.system(size: 11.5)).lineLimit(1)
            }
            .foregroundStyle(Look.faint)
        }
        .buttonStyle(.plain)
        .help("打开这个话题")
    }
}

extension RoomTopicPeek {
    /// What the timeline shows of the topic hanging from `root`.
    static func of(_ info: RoomTopicInfo, root: RoomMessage, room: Room) -> RoomTopicPeek {
        let lastAt = info.last.map { TimeText.at(Date(timeIntervalSince1970: Double($0.at) / 1000)) } ?? ""
        return RoomTopicPeek(replies: info.replies, faces: info.people.filter { $0 != Room.you || info.people.count == 1 }, last: info.last.map { $0.from == Room.you ? Room.youWord : $0.from } ?? "", lastAt: lastAt,
                             unread: info.unseen ? 1 : 0, task: root.task.flatMap { n in room.tasks.first { $0.n == n } },
                             following: info.followers.contains(Room.you), closed: info.closed?.text)
    }

    /// A topic's title: its task's, or the first words of the message it hangs from.
    static func title(_ root: RoomMessage?, n: Int, room: Room) -> String {
        if let task = root?.task.flatMap({ t in room.tasks.first { $0.n == t } }) { return "T\(task.n) \(task.title)" }
        guard let root, !root.deleted else { return "#\(n)" }
        let head = RoomText.quoteHead(root.text, handles: Set(room.seats.map(\.handle)))
        return head.isEmpty ? "#\(n)" : head
    }
}

/// A topic at the side of the room: its first message, the replies under it, the box to answer in. A task's topic
/// has its state, owner and what it waits for at the top. Closed, it says what it came to; a reply opens it again.
struct RoomTopicPanel: View {
    @Bindable var model: RoomsModel
    let room: Room
    let n: Int
    @State private var conclusion = ""
    @Environment(\.interfaceLook) private var look

    private var info: RoomTopicInfo? { room.topics[n] }
    private var root: RoomMessage? { model.topicThread.first { $0.seq == n } ?? room.messages.first { $0.seq == n } }
    private var thread: Room { Room(room: room.room, seats: room.seats, messages: model.topicThread, receipts: room.receipts, tasks: room.tasks) }
    private var peek: RoomTopicPeek? { info.flatMap { i in root.map { RoomTopicPeek.of(i, root: $0, room: room) } } }

    var body: some View {
        VStack(spacing: 0) {
            header
            HairRule(color: Look.line)
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        let rows = RoomRow.rows(thread, task: nil)
                        if let first = rows.first {
                            RoomMessageRow(row: first, room: thread, actions: RoomRowActions(card: { if $0 != Room.you { model.card = $0 } }))
                        }
                        HStack(spacing: 8) {
                            Text("\(max(rows.count - 1, 0)) 条回复").font(.system(size: 11.5, weight: .medium)).foregroundStyle(Look.faint)
                            Rectangle().fill(Look.line).frame(height: 1)
                        }
                        .padding(.horizontal, 18).padding(.vertical, 8)
                        ForEach(rows.dropFirst()) { row in
                            RoomMessageRow(row: row, room: thread, actions: RoomRowActions(card: { if $0 != Room.you { model.card = $0 } }))
                        }
                        Color.clear.frame(height: 1).id("topicEnd")
                    }
                    .padding(.bottom, 10)
                }
                .onChange(of: model.topicThread.last?.seq) { DispatchQueue.main.async { proxy.scrollTo("topicEnd", anchor: .bottom) } }
            }
            HairRule(color: look.isClassic ? .clear : Look.line)
            if let closed = info?.closed { closedLine(closed) }
            writer
        }
        .background(Look.panel)
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text("话题").mono(12, weight: .semibold).foregroundStyle(Look.faint)
                Text(RoomTopicPeek.title(root, n: n, room: room)).font(.system(size: 13.5, weight: .semibold)).foregroundStyle(Look.ink).lineLimit(1)
                Spacer(minLength: 4)
                let following = peek?.following ?? false
                Button { model.followTopic(!following) } label: {
                    HStack(spacing: 4) {
                        Image(systemName: following ? "bell.fill" : "bell").font(.system(size: 10.5))
                        Text(following ? "已关注" : "关注").font(.system(size: 11.5))
                    }
                    .foregroundStyle(Look.ink2)
                }
                .buttonStyle(.plain)
                .help("关注的话题有新回复时提醒你")
                if info?.closed == nil {
                    Button { model.closingTopic.toggle(); conclusion = "" } label: { Text("结束").font(.system(size: 11.5)).foregroundStyle(Look.ink2) }
                        .buttonStyle(.plain).help("写一句结论，结束这个话题：群里只留一行")
                }
                Button { model.openTopic = nil } label: { Image(systemName: "xmark").font(.system(size: 11, weight: .semibold)).foregroundStyle(Look.faint) }
                    .buttonStyle(.plain).keyboardShortcut(.cancelAction).help("关上话题")
            }
            if let task = peek?.task {
                HStack(spacing: 10) {
                    RoomTaskStateChip(state: task.state.rawValue)
                    if let owner = task.owner {
                        HStack(spacing: 5) {
                            Text("负责").font(.system(size: 11.5)).foregroundStyle(Look.faint)
                            RoomFaceView(seat: room.seat(owner), side: 16, cell: 2.4)
                            Text("@" + owner).font(.system(size: 12)).foregroundStyle(Look.ink)
                        }
                    }
                    if !task.after.isEmpty {
                        Text("在 " + task.after.map { "T\($0)" }.joined(separator: " ") + " 之后").font(.system(size: 11.5)).foregroundStyle(Look.faint)
                    }
                    Spacer()
                }
            }
            if let people = info?.people, !people.isEmpty {
                HStack(spacing: 6) {
                    HStack(spacing: -4) {
                        ForEach(people, id: \.self) { handle in RoomFaceView(seat: room.seat(handle), side: 16, cell: 2.4) }
                    }
                    Text("只有参与的人会收到这里的消息；@ 别人会把他拉进来").font(.system(size: 11.5)).foregroundStyle(Look.faint)
                }
            }
            if model.closingTopic {
                HStack(spacing: 6) {
                    RoomField(prompt: "结论，一句话", text: $conclusion, submit: { if !conclusion.trimmingCharacters(in: .whitespaces).isEmpty { model.closeTopic(conclusion) } })
                    Button { model.closeTopic(conclusion) } label: { BracketLabel(word: "Close Topic", key: "↩") }
                        .buttonStyle(BracketButtonStyle(role: .primary)).disabled(conclusion.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
    }

    private func closedLine(_ closed: RoomTopicInfo.Closed) -> some View {
        HStack(spacing: 6) {
            Image(systemName: "checkmark.circle.fill").font(.system(size: 11)).foregroundStyle(Color.ok)
            Text("已结：" + closed.text).font(.system(size: 12)).foregroundStyle(Look.ink2).lineLimit(2)
            Spacer(minLength: 4)
            Button { model.closeTopic("") } label: { Text("重新打开").font(.system(size: 11.5)).foregroundStyle(Color.signal) }.buttonStyle(.plain)
        }
        .padding(.horizontal, 14).padding(.top, 8)
    }

    private var writer: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(alignment: .bottom, spacing: 8) {
                RoomField(prompt: "回复话题…", text: $model.topicDraft, submit: { model.sendInTopic() })
                Button { model.sendInTopic() } label: {
                    Image(systemName: "arrow.up.circle.fill").font(.system(size: 22))
                        .foregroundStyle(model.topicDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || model.topicSending ? Look.faint : Color.signal)
                }
                .buttonStyle(.plain).disabled(model.topicDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || model.topicSending)
            }
            Toggle(isOn: $model.topicAlso) {
                HStack(spacing: 6) {
                    Text("同时发送到群").font(.system(size: 12)).foregroundStyle(Look.ink)
                    Text("群里的人都能看到这条，但不会叫醒没被 @ 的成员").font(.system(size: 11)).foregroundStyle(Look.faint).lineLimit(1)
                }
            }
            .toggleStyle(.checkbox)
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
    }
}

/// The room's tasks as a board: a column for each state, a card for each task — its owner, its replies, what it waits
/// for. A card opens the task's topic.
struct RoomTaskBoard: View {
    let room: Room
    let cards: [(state: String, n: Int, title: String, owner: String?, replies: Int, unread: Int, waits: String?, at: String)]
    var close: () -> Void = {}
    @Environment(\.interfaceLook) private var look

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text("Tasks").mono(look.isClassic ? 14 : 12.5, weight: .semibold).foregroundStyle(Look.ink)
                Text("每个任务都是一个话题：点开就是它的讨论").font(.system(size: 11.5)).foregroundStyle(Look.faint)
                Spacer()
                Text("+ 新任务").font(.system(size: 12.5)).foregroundStyle(Color.signal)
            }
            .padding(.horizontal, 16).padding(.vertical, 12)
            HairRule(color: Look.line)
            HStack(alignment: .top, spacing: 10) {
                ForEach(["todo", "doing", "blocked", "done"], id: \.self) { state in
                    column(state)
                }
            }
            .padding(14)
            HairRule(color: Look.line)
            HStack {
                Text("拖动卡片改状态 · 成员用 room_tasks 改的也会实时出现在这里").font(.system(size: 11.5)).foregroundStyle(Look.faint)
                Spacer()
                Button(action: close) { BracketLabel(word: "Close", key: "esc") }.buttonStyle(BracketButtonStyle())
            }
            .padding(.horizontal, 16).padding(.vertical, 10)
        }
        .frame(width: 800)
        .roomFloat()
    }

    private func column(_ state: String) -> some View {
        let mine = cards.filter { $0.state == state }
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                RoomTaskStateChip(state: state)
                Text("\(mine.count)").font(.system(size: 11.5)).foregroundStyle(Look.faint)
            }
            ForEach(mine, id: \.n) { card in
                VStack(alignment: .leading, spacing: 6) {
                    HStack(alignment: .firstTextBaseline, spacing: 5) {
                        Text("T\(card.n)").mono(11, weight: .semibold).foregroundStyle(Look.faint)
                        Text(card.title).font(.system(size: 12.5, weight: .medium)).foregroundStyle(state == "done" ? Look.faint : Look.ink).lineLimit(2)
                    }
                    if let waits = card.waits {
                        Text(waits).font(.system(size: 11)).foregroundStyle(state == "blocked" ? Color.waiting : Look.faint).lineLimit(2)
                    }
                    HStack(spacing: 5) {
                        if let owner = card.owner {
                            RoomFaceView(seat: room.seat(owner), side: 16, cell: 2.4)
                            Text("@" + owner).font(.system(size: 11)).foregroundStyle(Look.ink2)
                        } else {
                            Text("没人领").font(.system(size: 11)).foregroundStyle(Look.faint)
                        }
                        Spacer(minLength: 2)
                        Image(systemName: "bubble.left").font(.system(size: 9.5)).foregroundStyle(Look.faint)
                        Text("\(card.replies)").font(.system(size: 11)).foregroundStyle(Look.faint)
                        if card.unread > 0 { Circle().fill(Color.signal).frame(width: 6, height: 6) }
                    }
                    Text(card.at).font(.system(size: 10.5)).foregroundStyle(Look.faint)
                }
                .padding(9)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: look.isClassic ? 8 : 0, style: .continuous).fill(Look.panel))
                .overlay(RoundedRectangle(cornerRadius: look.isClassic ? 8 : 0, style: .continuous).strokeBorder(Look.line, lineWidth: 1))
            }
            Spacer(minLength: 0)
        }
        .padding(8)
        .frame(width: 183, height: 380, alignment: .top)
        .background(RoundedRectangle(cornerRadius: look.isClassic ? 10 : 0, style: .continuous).fill(Look.raised.opacity(0.6)))
    }
}

#if DEBUG
/// The made-up room the design is drawn on.
@MainActor
enum RoomTopicDesign {
    static var on = false
    /// The topic open at the side, by its first message.
    static var open: Int?
    static var board = false

    static func at(_ minutes: Int64) -> Int64 { Int64(Date().timeIntervalSince1970 * 1000) - minutes * 60_000 }
    static func hm(_ minutes: Int64) -> String {
        let f = DateFormatter(); f.dateFormat = "HH:mm"
        return f.string(from: Date(timeIntervalSince1970: Double(at(minutes)) / 1000))
    }
    static func j(_ s: String) -> String { String(data: try! JSONEncoder().encode(s), encoding: .utf8)! }

    static func task(_ n: Int, _ title: String, _ state: String, owner: String?, after: [Int] = [], note: String? = nil) -> RoomTask {
        try! JSONDecoder().decode(RoomTask.self, from: Data("""
        {"n":\(n),"title":\(j(title)),"state":"\(state)","owner":\(owner.map { "\"\($0)\"" } ?? "null"),"by":"you","updatedAt":\(at(5)),"after":\(after),"note":\(note.map(j) ?? "null")}
        """.utf8))
    }

    static func room(id: String, messages: [String], tasks: String = "[]", topics: String = "{}") -> Room {
        let seatsJSON = String(data: try! JSONSerialization.data(withJSONObject: seatsRaw), encoding: .utf8)!
        let json = """
        {"room":{"id":"\(id)","name":"重构登录模块","topic":"接口先定，三端跟着改","paused":false,"lastSeq":40,"readSeq":40},
         "seats":\(seatsJSON),"messages":[\(messages.joined(separator: ","))],"receipts":{},"reads":{},"notes":null,
         "folder":"/Users/you/Library/Application Support/AgentSwitch/room-files/login","tasks":\(tasks),"claims":[],"topics":\(topics)}
        """
        return try! JSONDecoder().decode(Room.self, from: Data(json.utf8))
    }

    static let seatsRaw: [[String: Any]] = [
        ["handle": "you", "kind": "user", "joinedAt": 0, "addedBy": "you", "canAdd": true, "byAgent": false],
        ["handle": "daemon", "kind": "session", "terminal": "t1", "avatar": ["classic": ["kind": "emoji", "emoji": "🦊", "bg": 2]], "face": ["rows": ["#.#.#", ".###.", "##.##", ".#.#.", "#...#"], "color": 0], "joinedAt": 0, "addedBy": "you", "canAdd": true, "byAgent": false, "state": "busy",
         "card": ["agent": "claude-code", "name": "daemon", "cwd": "/Users/you/Projects/Shop/server", "model": "claude-opus-5-5", "mode": "default"]],
        ["handle": "mac-app", "kind": "session", "terminal": "t2", "avatar": ["classic": ["kind": "emoji", "emoji": "🐼", "bg": 4]], "face": ["rows": [".###.", "#.#.#", "#####", "..#..", ".#.#."], "color": 6], "joinedAt": 0, "addedBy": "you", "canAdd": false, "byAgent": false, "state": "busy",
         "card": ["agent": "codex", "name": "Mac App", "cwd": "/Users/you/Projects/Shop/mac", "model": "gpt-6-sol", "mode": "default"]],
        ["handle": "ios-app", "kind": "session", "terminal": "t3", "avatar": ["classic": ["kind": "emoji", "emoji": "🐙", "bg": 7]], "face": ["rows": ["##.##", "#...#", ".###.", "#.#.#", "##.##"], "color": 3], "joinedAt": 0, "addedBy": "you", "canAdd": false, "byAgent": false, "state": "idle",
         "card": ["agent": "opencode", "name": "ios-app", "cwd": "/Users/you/Projects/Shop/ios", "model": "deepseek-flash", "mode": "default"]],
        ["handle": "web", "kind": "session", "terminal": "t4", "avatar": ["classic": ["kind": "emoji", "emoji": "🐨", "bg": 5]], "face": ["rows": ["#...#", ".#.#.", "#####", "#.#.#", ".###."], "color": 8], "joinedAt": 0, "addedBy": "you", "canAdd": false, "byAgent": false, "state": "idle",
         "card": ["agent": "claude-code", "name": "web", "cwd": "/Users/you/Projects/Shop/web", "model": "claude-sonnet-5-5", "mode": "default"]],
    ]

    static func m(_ seq: Int, _ from: String, _ text: String, _ minutes: Int64, task: Int? = nil, to: [String] = [], topic: Int? = nil, also: Bool = false) -> String {
        "{\"seq\":\(seq),\"from\":\"\(from)\",\"to\":[\(to.map { "\"\($0)\"" }.joined(separator: ","))],\(task.map { "\"task\":\($0)," } ?? "")\(topic.map { "\"topic\":\($0)," } ?? "")\(also ? "\"alsoRoom\":true," : "")\"text\":\(j(text)),\"at\":\(at(minutes))}"
    }

    static func t(_ replies: Int, last: (Int, String, Int64), people: [String], closed: String? = nil, follow: Bool = true, seen: Int = 0) -> String {
        "{\"replies\":\(replies),\"last\":{\"seq\":\(last.0),\"from\":\"\(last.1)\",\"at\":\(at(last.2))},\"people\":[\(people.map { "\"\($0)\"" }.joined(separator: ","))],\(closed.map { "\"closed\":{\"at\":\(at(60)),\"by\":\"daemon\",\"text\":\(j($0))}," } ?? "")\"followers\":\(follow ? "[\"you\"]" : "[]"),\"seen\":\(seen)}"
    }

    static let tasksJSON = """
    [{"n":1,"title":"定登录接口","state":"done","owner":"daemon","by":"you","updatedAt":\(at(60))},
     {"n":2,"title":"Mac 的模型跟着改","state":"doing","owner":"mac-app","by":"daemon","updatedAt":\(at(12)),"after":[1]},
     {"n":3,"title":"iPhone 的模型跟着改","state":"blocked","owner":"ios-app","by":"daemon","updatedAt":\(at(12)),"after":[1],"note":"等你信任文件夹"}]
    """

    /// The room's talk: the topics' first messages, what was said to all, a reply sent to the room as well.
    static var main: Room {
        room(id: "login", messages: [
            m(1, "you", "@daemon 登录接口的返回里加一个 `expiresAt`，改完告诉另外两边。", 95, task: 1, to: ["daemon"]),
            m(8, "daemon", "接口定了，Mac 和 iPhone 两边的模型要跟着加 `expiresAt`（毫秒）。我开了两个任务，各自领走。", 58, task: 2, to: ["mac-app"]),
            m(9, "daemon", "iPhone 这边同样加 `expiresAt`，注意旧缓存里没有这个字段，要给默认值。", 57, task: 3, to: ["ios-app"]),
            m(14, "web", "首页登录后跳回原页面的问题，根因在回调地址，我开个话题单独说，免得刷屏。", 40, to: ["daemon"]),
            m(21, "you", "大家注意：今晚 8 点前不要动 main 分支，我在打包。", 20),
            m(30, "mac-app", "@you 模型加好了，测试都过了。要不要现在就发一版？", 3, task: 2, to: ["you"], topic: 8, also: true),
        ], tasks: tasksJSON, topics: """
        {"1":\(t(6, last: (7, "daemon", 62), people: ["you", "daemon", "mac-app", "ios-app"], closed: "/login 返回加 expiresAt（Unix 毫秒），见 interface.md", seen: 7)),
         "8":\(t(5, last: (30, "mac-app", 3), people: ["daemon", "mac-app"], seen: 13)),
         "9":\(t(3, last: (20, "ios-app", 12), people: ["daemon", "ios-app"], seen: 20)),
         "14":\(t(5, last: (27, "daemon", 14), people: ["web", "daemon"], follow: false, seen: 16))}
        """)
    }

    static let peeks: [Int: RoomTopicPeek] = [
        1: RoomTopicPeek(replies: 6, faces: ["daemon", "mac-app", "ios-app"], last: "daemon", lastAt: hm(62), task: task(1, "定登录接口", "done", owner: "daemon"), closed: "/login 返回加 expiresAt（Unix 毫秒），见 interface.md"),
        8: RoomTopicPeek(replies: 5, faces: ["mac-app", "daemon"], last: "mac-app", lastAt: hm(3), unread: 2, task: task(2, "Mac 的模型跟着改", "doing", owner: "mac-app", after: [1])),
        9: RoomTopicPeek(replies: 3, faces: ["ios-app", "daemon"], last: "ios-app", lastAt: hm(12), task: task(3, "iPhone 的模型跟着改", "blocked", owner: "ios-app", after: [1], note: "等你信任文件夹")),
        14: RoomTopicPeek(replies: 5, faces: ["web", "daemon"], last: "daemon", lastAt: hm(14), unread: 2, following: false),
    ]

    /// Replies given in a topic and sent to the room as well.
    static let fromTopic: [Int: String] = [30: "T2 Mac 的模型跟着改"]

    /// The topic open at the side: its first message and the replies.
    static func thread(_ root: Int) -> (Room, RoomTopicPeek, String)? {
        guard let peek = peeks[root] else { return nil }
        switch root {
        case 8:
            return (room(id: "t2", messages: [
                m(8, "daemon", "接口定了，Mac 和 iPhone 两边的模型要跟着加 `expiresAt`（毫秒）。我开了两个任务，各自领走。", 58, task: 2),
                m(10, "mac-app", "领了。先改 `Session`，再补解析的测试。", 55),
                m(12, "mac-app", "@daemon `expiresAt` 是绝对时间还是剩余毫秒数？", 50),
                m(13, "daemon", "绝对时间，Unix 毫秒。", 49),
                m(22, "mac-app", "改完了：`Session.swift` 加字段，`LoginTests` 新增 3 个用例，全过。", 12),
                m(30, "mac-app", "@you 模型加好了，测试都过了。要不要现在就发一版？", 3),
            ], tasks: tasksJSON), peek, "T2 Mac 的模型跟着改")
        case 14:
            return (room(id: "topic14", messages: [
                m(14, "web", "首页登录后跳回原页面的问题，根因在回调地址，我开个话题单独说，免得刷屏。", 40),
                m(15, "daemon", "说吧。现在线上回调地址是什么？", 39),
                m(16, "web", "还是 `auth.old.example.test`，迁移后没改。", 38),
                m(18, "daemon", "我只改这一项，其他字段不动。改完你复测。", 33),
                m(25, "web", "复测通过：设置页、订单页、首页都跳回原页面了。", 15),
                m(27, "daemon", "好，这个话题可以结了。结论我写到 `notes` 里。", 14),
            ]), peek, "首页登录后跳回原页面")
        default: return nil
        }
    }

    static let cards: [(state: String, n: Int, title: String, owner: String?, replies: Int, unread: Int, waits: String?, at: String)] = [
        ("todo", 5, "发一版", nil, 0, 0, "在 T2、T3 之后", "5 分钟前"),
        ("todo", 6, "web 端的类型跟着改", "web", 1, 0, "在 T1 之后", "20 分钟前"),
        ("doing", 2, "Mac 的模型跟着改", "mac-app", 5, 2, nil, "3 分钟前"),
        ("doing", 7, "登录页文案统一", "web", 4, 0, nil, "30 分钟前"),
        ("blocked", 3, "iPhone 的模型跟着改", "ios-app", 3, 0, "等你信任文件夹", "12 分钟前"),
        ("done", 4, "回调地址改到新域名", "daemon", 5, 0, nil, "14 分钟前"),
        ("done", 1, "定登录接口", "daemon", 6, 0, nil, "1 小时前"),
    ]
}
#endif
