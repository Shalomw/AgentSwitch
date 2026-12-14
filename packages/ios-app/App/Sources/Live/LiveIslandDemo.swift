#if DEBUG
import AgentSwitchKit
import AgentSwitchLive
import AgentSwitchLiveUI
import SwiftUI

/// The rooms on the island as the app makes them (user #944): a made-up `GET /live` whose members chose an avatar or
/// none, drawn by `LivePictureDrawer` into the app group and named in the state, as `syncLive` does — without taking
/// away the pictures the activity names (the next `syncLive` takes the demo's).
@MainActor
enum LiveIslandDemo {
    static func state(classic: Bool, now: Date = Date()) -> LiveState? {
        func face(_ rows: [String], _ color: Int) -> RoomFace { RoomFace(rows: rows, color: color) }
        let audit = LiveFeed.Room.Member(handle: "审校", face: face(["#.#.#", ".###.", "##.##", ".###.", "#.#.#"], 0))
        let lead = LiveFeed.Room.Member(handle: "ops", face: face([".###.", "#.#.#", "#####", ".#.#.", "#...#"], 4))
        let api = LiveFeed.Room.Member(handle: "api", face: face(["..#..", ".###.", "#####", "#.#.#", ".#.#."], 2))
        let fox = LiveFeed.Room.Member(handle: "web", face: face(["#...#", ".###.", "##.##", ".###.", "..#.."], 6),
                                       avatar: RoomAvatar(classic: RoomClassicAvatar(emoji: "🦊", bg: 6)))
        let docs = LiveFeed.Room.Member(handle: "docs", face: face(["..#..", ".###.", "#####", "#.#.#", ".#.#."], 8))
        let launch = LiveFeed.Room(id: "r-launch", name: "接口联调", unread: 3, forYou: true, working: 2,
                                   last: .init(seq: 9, from: "api", text: "登录接口改好了，@你 看一下返回的字段名要不要改成驼峰？", at: now.addingTimeInterval(-40),
                                               toYou: true, face: api.face),
                                   faces: [audit, lead, api, fox])
        let docsRoom = LiveFeed.Room(id: "r-docs", name: "文档整理", unread: 1, questions: 1,
                                     last: .init(seq: 4, from: "docs", text: "目录分三级还是两级？", at: now.addingTimeInterval(-300), face: docs.face),
                                     faces: [docs, lead])
        let feed = LiveFeed(rooms: [launch, docsRoom], now: now)
        let drawn = LivePictureDrawer.draw(LiveSummary.pictures(feed, classic: classic), classic: classic, prune: false)
        return LiveSummary.state(terminals: [], feed: feed, now: now, classic: classic, drawn: drawn)?.looking(classic: classic)
    }

    /// The same rooms with a member at work in one (`-liveDemo YES -liveDemoChat pictures`): a real activity whose faces
    /// are the pictures in the app group, for looking at what the widget extension draws of them.
    static func seated(classic: Bool, now: Date = Date()) -> LiveState? {
        guard let rooms = state(classic: classic, now: now)?.roomList, let room = rooms.first, let face = room.faces.dropFirst().first else { return nil }
        let row = LiveState.Row(id: "demo-seat", title: "ops", step: "运行 npm test", model: "Claude Code", startedAt: now.addingTimeInterval(-14),
                                needsYou: false, doing: "Run", seat: .init(room: room.id, roomName: room.name, face: face))
        return LiveState(rows: [row], running: 1, waiting: 0, rooms: rooms).looking(classic: classic)
    }
}

/// `-uiDemo YES -uiDemoScreen island`: the expanded island and the lock screen card of `LiveIslandDemo`, in the look
/// `-appearance` picks, for a picture of them.
struct LiveIslandDemoView: View {
    @State private var state: LiveState?

    var body: some View {
        VStack(spacing: 28) {
            if let state {
                VStack(spacing: 4) {
                    HStack(alignment: .top) { IslandLeading(state: state); Spacer(); IslandTrailing(state: state) }
                    IslandBottom(state: state, linked: false)
                }
                .padding(.horizontal, 14).padding(.top, 16).padding(.bottom, 12)
                .background(.black, in: RoundedRectangle(cornerRadius: 44, style: .continuous))
                .padding(.horizontal, 10)
                LockScreenCard(state: state, mac: "Studio Mac", stale: false, linked: false)
                    .padding(14)
                    .background(Color(white: 0.12), in: RoundedRectangle(cornerRadius: 24, style: .continuous))
                    .padding(.horizontal, 10)
            } else {
                Text("No app group: nothing drawn").foregroundStyle(.white)
            }
            Spacer()
        }
        .padding(.top, 70)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(LinearGradient(colors: [Color(red: 0.16, green: 0.2, blue: 0.32), Color(red: 0.36, green: 0.24, blue: 0.3)], startPoint: .top, endPoint: .bottom))
        .environment(\.colorScheme, .dark)
        .task { state = LiveIslandDemo.state(classic: InterfaceLook.current.isClassic) }
    }
}
#endif
