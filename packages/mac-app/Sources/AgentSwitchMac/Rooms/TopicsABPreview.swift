import AgentSwitchMacCore
import AppKit
import SwiftUI

/// `-designPreviewOnly topicsab` (lead #1461, user #1463): the two ways replies and topics could be told apart, drawn
/// on one made-up talk — the user asks, two members answer, one answer is replied to, and a topic with a state is
/// opened. A: a reply is a quote in the timeline, a topic only when opened as one. B: every reply goes into the topic
/// of what it answers; the timeline shows the first message and its count. Pictures only: nothing here is the page.
@MainActor
enum TopicsABPreview {
    private static func message(_ seq: Int, _ from: String, _ text: String, at minutes: Int64, replyTo: Int? = nil, topic: Int? = nil) -> String {
        """
        {"seq":\(seq),"from":"\(from)","to":[],"text":\(RoomTopicDesign.j(text)),"at":\(RoomTopicDesign.at(minutes))\(replyTo.map { ",\"replyTo\":\($0)" } ?? "")\(topic.map { ",\"topic\":\($0)" } ?? "")}
        """
    }

    static let texts: [Int: (String, String, Int64)] = [
        1: ("you", "@daemon @mac-app 登录过期后跳回了首页，不是原来的页面。谁先看一下？", 30),
        2: ("daemon", "服务端查过了：回调地址还是迁移前的旧域名。我只把这一项改成了新域名，密钥没动，也没重启服务。", 27),
        3: ("mac-app", "Mac 这边过期后回到登录页，登录完回到原来的页面，测了三次都对。", 25),
        4: ("ios-app", "新域名 iPhone 这边也要改吗？还是只改服务端就行？", 22),
        5: ("daemon", "@ios-app 只改服务端，手机不用动。", 21),
        6: ("you", "上线前回归测试：三端各跑一遍登录相关的用例，结果发在这里。", 15),
        7: ("web", "网页跑完了，`npm test` 41 个全过。", 9),
        8: ("mac-app", "Mac 还剩“登录过期”那一条，十分钟内给结果。", 4),
    ]

    /// The room as both ways hold it: 4 answers 2, 5 answers 4; 7 and 8 are said in 6's topic.
    static let room: Room = RoomTopicDesign.room(id: "ab", messages: [
        message(1, "you", texts[1]!.1, at: 30), message(2, "daemon", texts[2]!.1, at: 27), message(3, "mac-app", texts[3]!.1, at: 25),
        message(4, "ios-app", texts[4]!.1, at: 22, replyTo: 2), message(5, "daemon", texts[5]!.1, at: 21, replyTo: 4),
        message(6, "you", texts[6]!.1, at: 15), message(7, "web", texts[7]!.1, at: 9, topic: 6), message(8, "mac-app", texts[8]!.1, at: 4, topic: 6),
    ])

    private static func m(_ seq: Int) -> RoomMessage { room.messages.first { $0.seq == seq }! }
    private static func reply(_ seq: Int) -> RoomTopicInfo.Reply {
        let x = m(seq)
        return RoomTopicInfo.Reply(seq: seq, from: x.from, text: x.text, at: x.at)
    }

    /// The topic with a state: 回归测试, Busy, @web's.
    static var testing: RoomTopicPeek {
        RoomTopicPeek(replies: 2, faces: ["web", "mac-app"], last: "mac-app", lastAt: RoomTopicDesign.hm(4), task: RoomTopicDesign.task(1, "上线前回归测试", "doing", owner: "web"))
    }

    enum Way { case a, b }

    struct Page: View {
        let way: Way
        let panel: Bool

        private var title: String {
            switch (way, panel) {
            case (.a, false): return "A · 时间线：回复只是引用，留在时间线上；话题要明确“开话题”，时间线上只留一张卡片"
            case (.a, true): return "A · 话题面板：打开“上线前回归测试”这个话题"
            case (.b, false): return "B · 时间线：回复一律进话题，时间线上只有原消息和“N 条回复”"
            case (.b, true): return "B · 话题面板：打开 @daemon 那条消息的话题（两条回复都在这里）"
            }
        }

        var body: some View {
            VStack(spacing: 0) {
                Text(title).font(.system(size: 15, weight: .semibold)).foregroundStyle(.white)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 18).padding(.vertical, 10)
                    .background(way == .a ? Color(red: 0.15, green: 0.39, blue: 0.92) : Color(red: 0.55, green: 0.24, blue: 0.78))
                HStack(spacing: 8) {
                    Text("# 重构登录模块").font(.system(size: 14, weight: .semibold)).foregroundStyle(Look.ink)
                    Text("接口先定，三端跟着改").font(.system(size: 12.5)).foregroundStyle(Look.faint)
                    Spacer()
                }
                .padding(.horizontal, 18).frame(height: 40)
                HairRule(color: Look.line)
                HStack(spacing: 0) {
                    timeline.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    if panel {
                        Rectangle().fill(Look.line).frame(width: 1)
                        side.frame(width: 420).frame(maxHeight: .infinity, alignment: .top).background(Look.panel)
                    }
                }
            }
            .frame(width: 1280, height: 860)
            .background(Look.ground)
        }

        private func row(_ seq: Int, day: String? = nil, actions: RoomRowActions = RoomRowActions()) -> some View {
            RoomMessageRow(row: RoomRow(message: TopicsABPreview.m(seq), continues: false, day: day), room: TopicsABPreview.room, actions: actions)
        }

        private func hanging(_ peek: RoomTopicPeek, lit: Bool) -> RoomRowActions {
            var a = RoomRowActions(lit: lit)
            a.topic = peek
            return a
        }

        @ViewBuilder
        private var timeline: some View {
            VStack(alignment: .leading, spacing: 0) {
                RoomDayLine(day: "Today")
                switch way {
                case .a:
                    row(1)
                    row(2)
                    row(3)
                    // Replies: quotes, in the timeline as they come; nothing counted under what they answer.
                    row(4)
                    row(5)
                    row(6, actions: hanging({ var p = TopicsABPreview.testing; p.recent = [TopicsABPreview.reply(7), TopicsABPreview.reply(8)]; return p }(), lit: panel))
                case .b:
                    row(1)
                    // 4 and 5 answer it: in its topic, not here.
                    row(2, actions: hanging(RoomTopicPeek(replies: 2, faces: ["ios-app", "daemon"], last: "daemon", lastAt: RoomTopicDesign.hm(21)), lit: panel))
                    row(3)
                    row(6, actions: hanging(TopicsABPreview.testing, lit: false))
                }
                Spacer(minLength: 0)
                composer("发消息到 重构登录模块… @ 唤醒成员").padding(.horizontal, 18).padding(.bottom, 14)
            }
            .padding(.top, 8)
        }

        @ViewBuilder
        private var side: some View {
            let (root, replies, name): (Int, [Int], String) = way == .a ? (6, [7, 8], "上线前回归测试") : (2, [4, 5], "服务端查过了：回调地址还是迁移前的旧域名…")
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 8) {
                    Text("话题").mono(12, weight: .semibold).foregroundStyle(Look.faint)
                    Text(name).font(.system(size: 13.5, weight: .semibold)).foregroundStyle(Look.ink).lineLimit(1)
                    Spacer(minLength: 4)
                    if way == .a { RoomTaskStateChip(state: "doing", menu: true); Text("@web").font(.system(size: 11.5)).foregroundStyle(Look.ink2) }
                }
                .padding(.horizontal, 16).frame(height: 44)
                HairRule(color: Look.line)
                RoomMessageRow(row: RoomRow(message: TopicsABPreview.m(root), continues: false), room: TopicsABPreview.room, actions: RoomRowActions(threadRoot: root))
                HStack(spacing: 8) {
                    Text("\(replies.count) 条回复").font(.system(size: 11.5, weight: .medium)).foregroundStyle(Look.faint)
                    Rectangle().fill(Look.line).frame(height: 1)
                }
                .padding(.horizontal, 18).padding(.vertical, 8)
                ForEach(replies, id: \.self) { seq in
                    RoomMessageRow(row: RoomRow(message: TopicsABPreview.m(seq), continues: false), room: TopicsABPreview.room, actions: RoomRowActions(threadRoot: root))
                }
                Spacer(minLength: 0)
                composer(way == .a ? "在话题里回复…（只在话题里）" : "回复…（进这个话题，不出现在时间线上）").padding(.horizontal, 14).padding(.bottom, 14)
            }
        }

        private func composer(_ placeholder: String) -> some View {
            Text(placeholder).font(.system(size: 13)).foregroundStyle(Look.faint)
                .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 12).frame(height: 38)
                .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Look.raised))
                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Look.line, lineWidth: 1))
        }
    }

    static func render(model: AppModel, into directory: URL) async throws {
        for (name, way, panel) in [("A-1-timeline", Way.a, false), ("A-2-panel", .a, true), ("B-1-timeline", .b, false), ("B-2-panel", .b, true)] {
            try await DesignPreview.renderSheet(Page(way: way, panel: panel), model: model, appearance: NSAppearance(named: .aqua), to: directory.appendingPathComponent("\(name).png"))
        }
    }
}
