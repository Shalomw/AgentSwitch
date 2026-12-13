import Foundation

// Topics found again (user #833, the Mac's 335fbcbc): the Topics page of the topics the user follows in every room,
// and a room's own topics listed from its bar.

/// The task a topic is the talk of. Tasks may go (#837: 取消任务，只留话题), so they are read for a topic here and
/// nowhere else: from the service's followed topics, and from a room's tasks.
public struct RoomTopicTask: Decodable, Sendable, Hashable {
    public let n: Int
    public let title: String
    /// `todo`, `doing`, `blocked`, `done`; one this app does not know reads as to do.
    public let state: RoomTaskState
    public let owner: String?

    private enum CodingKeys: String, CodingKey { case n, title, state, owner }

    public init(n: Int, title: String, state: RoomTaskState = .todo, owner: String? = nil) {
        self.n = n; self.title = title; self.state = state; self.owner = owner
    }

    public init(_ task: RoomTask) { self.init(n: task.n, title: task.title, state: task.state, owner: task.owner) }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        n = try c.decode(Int.self, forKey: .n)
        title = (try? c.decodeIfPresent(String.self, forKey: .title)).flatMap { $0 } ?? ""
        state = (try? c.decodeIfPresent(String.self, forKey: .state)).flatMap { $0 }.flatMap(RoomTaskState.init(rawValue:)) ?? .todo
        owner = (try? c.decodeIfPresent(String.self, forKey: .owner)).flatMap { $0 }
    }

    /// `T2 Mac 的模型跟着改`: a topic of a task is called by it.
    public var label: String { "T\(n) \(title)" }

    /// The state in a word, as the lists' tag says it.
    public var says: String {
        switch state {
        case .todo: return "待办"
        case .doing: return "进行中"
        case .blocked: return "卡住"
        case .done: return "完成"
        }
    }
}

extension RoomDetail {
    /// The task topic `n` is the talk of: the task whose topic it is, or the one its first message is about (`root`,
    /// where the page has it read above the room's last messages).
    public func topicTask(_ n: Int, root: RoomMessage? = nil) -> RoomTopicTask? {
        if let task = tasks.first(where: { $0.topic == n }) { return RoomTopicTask(task) }
        guard let t = (root ?? message(n))?.task, let task = tasks.first(where: { $0.n == t }) else { return nil }
        return RoomTopicTask(task)
    }
}

extension RoomFollowedTopic {
    /// It has replies the user has not read, and goes on: counted on the Topics entry.
    public var hasNews: Bool { unseen && !closed }
    /// What its card is called: its task's, or its first message's line.
    public var heading: String { task?.label ?? title }
    /// Replies before the last ones its card shows.
    public var earlier: Int { max(0, replies - recent.count) }
}

/// The Topics page's tabs: those with news, every one followed that goes on (the default), the closed.
public enum RoomFollowedFilter: String, CaseIterable, Sendable {
    case news, all, closed

    public var title: String {
        switch self {
        case .news: return "有新回复"
        case .all: return "全部关注"
        case .closed: return "已结束"
        }
    }

    public func passes(_ topic: RoomFollowedTopic) -> Bool {
        switch self {
        case .news: return topic.hasNews
        case .all: return !topic.closed
        case .closed: return topic.closed
        }
    }

    public func count(_ topics: [RoomFollowedTopic]) -> Int { topics.filter(passes).count }
}

/// A room's topics as its list shows them, from the 话题 button on its bar (user #833).
public struct RoomTopicListItem: Sendable, Hashable, Identifiable {
    public let n: Int
    public let info: RoomTopicInfo
    public let title: String
    public let task: RoomTopicTask?
    public var id: Int { n }
    public var closed: Bool { info.closed != nil }

    public init(n: Int, info: RoomTopicInfo, title: String, task: RoomTopicTask?) {
        self.n = n; self.info = info; self.title = title; self.task = task
    }
}

/// The room list's tabs.
public enum RoomTopicListFilter: String, CaseIterable, Sendable {
    case all, following, tasks, closed

    public var title: String {
        switch self {
        case .all: return "全部"
        case .following: return "我关注的"
        case .tasks: return "任务"
        case .closed: return "已结"
        }
    }

    public func passes(_ item: RoomTopicListItem) -> Bool {
        switch self {
        case .all: return true
        case .following: return item.info.following
        case .tasks: return item.task != nil
        case .closed: return item.closed
        }
    }
}

public enum RoomTopicList {
    /// Every topic of the room, the last answered first. Each is called by its task (`T2 …`); else by its first message
    /// when the page has it, else as the service has it, else by its number.
    public static func items(_ detail: RoomDetail, message: (Int) -> RoomMessage? = { _ in nil }) -> [RoomTopicListItem] {
        detail.topics.map { n, info in
            let root = message(n) ?? detail.message(n)
            let task = detail.topicTask(n, root: root)
            let head = root.flatMap { $0.deleted ? nil : RoomRow.quote($0.text) }.flatMap { $0.isEmpty ? nil : $0 }
            let title = task?.label ?? head ?? info.title.flatMap { $0.isEmpty ? nil : $0 } ?? "#\(n)"
            return RoomTopicListItem(n: n, info: info, title: title, task: task)
        }
        .sorted { a, b in
            let x = a.info.last?.at ?? 0, y = b.info.last?.at ?? 0
            return x != y ? x > y : a.n > b.n
        }
    }

    /// Those the tab passes, in two parts: going on, and closed.
    public static func sections(_ items: [RoomTopicListItem], _ filter: RoomTopicListFilter) -> (open: [RoomTopicListItem], closed: [RoomTopicListItem]) {
        let shown = items.filter(filter.passes)
        return (shown.filter { !$0.closed }, shown.filter(\.closed))
    }

    /// The bar's button: how many go on, and whether one the user follows has news.
    public static func badge(_ detail: RoomDetail) -> (open: Int, news: Bool) {
        (detail.topics.values.filter { $0.closed == nil }.count, detail.topics.values.contains { $0.news })
    }
}
