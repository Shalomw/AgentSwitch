import AgentSwitchLive
import SwiftUI

// The rooms in the Live Activity (2026-12-11, user #418: 聊天风格的群聊列表和群消息弹窗 改进胶囊里和iPhone的灵动岛里; the Mac's
// capsule card, LiveChat.swift there). Drawn as a chat app's: faces in circles, names in full weight, what was said in the
// system font, counts as badges. A room's message for you is a banner by itself; otherwise the list — what waits for you,
// the rooms (the room's faces, who said what last, the unread, who is at work or that it waits for your answer), what is
// at work.

extension LiveLook {
    /// An unread badge's red, a chat app's.
    public static let unreadRed = Color(red: 1, green: 0.27, blue: 0.23)

    /// The rooms' ten face colours on a dark ground (RoomFace.colorsDark).
    static let faceColors: [UInt32] = [0xB18CFF, 0xE2C48D, 0x7FE3C0, 0xE08CE8, 0xC3C95A, 0x9DB2D9, 0xF0A585, 0xA3A9F5, 0xEDA0B8, 0x86BFC9]

    static func faceColor(_ index: Int) -> Color {
        let rgb = faceColors[((index % faceColors.count) + faceColors.count) % faceColors.count]
        return Color(red: Double(rgb >> 16 & 0xFF) / 255, green: Double(rgb >> 8 & 0xFF) / 255, blue: Double(rgb & 0xFF) / 255)
    }

    /// `@alpha`, or `你` for the user.
    static func who(_ handle: String) -> String { handle == "you" ? "你" : "@\(handle)" }
}

/// A member's face in a circle: its 5 × 5 face lit in its colour on a dark ground, else its letter on the colour.
public struct LiveAvatar: View {
    let avatar: LiveState.Avatar
    let side: CGFloat
    var bordered = true
    @Environment(\.liveClassic) private var classic

    public init(avatar: LiveState.Avatar, side: CGFloat = 28) {
        self.avatar = avatar
        self.side = side
    }

    init(avatar: LiveState.Avatar, side: CGFloat = 28, bordered: Bool) {
        self.avatar = avatar
        self.side = side
        self.bordered = bordered
    }

    public var body: some View {
        let color = LiveLook.faceColor(avatar.color)
        Group {
            if classic {
                Group {
                    if let picture = LiveAvatar.picture(avatar.pic) {
                        // The member as the app drew it, as the rooms do (user #432, #944); the face where it is not there.
                        picture.resizable().interpolation(.high).scaledToFill().background(Color.white.opacity(0.1))
                    } else if avatar.bits != nil {
                        Canvas { context, size in
                            let cell = (size.width * 0.62 / 5).rounded(.down)
                            let origin = CGPoint(x: ((size.width - 5 * cell) / 2).rounded(), y: ((size.height - 5 * cell) / 2).rounded())
                            for y in 0..<5 { for x in 0..<5 where avatar.lit(x, y) {
                                context.fill(Path(CGRect(x: origin.x + CGFloat(x) * cell, y: origin.y + CGFloat(y) * cell, width: cell, height: cell)), with: .color(color))
                            } }
                        }
                        .background(color.opacity(0.2))
                    } else {
                        Text(avatar.initial).font(.system(size: side * 0.5, weight: .bold)).foregroundStyle(.black.opacity(0.75))
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .background(color)
                    }
                }
                .frame(width: side, height: side)
                .clipShape(Circle())
            } else {
                Group {
                    if let picture = LiveAvatar.picture(avatar.pic) {
                        picture.resizable().interpolation(.none).scaledToFill().background(Rectangle().fill(Color.white.opacity(0.1)))
                    } else if avatar.bits != nil {
                        Canvas { context, size in
                            let cell = (size.width * 0.62 / 5).rounded(.down)
                            let origin = CGPoint(x: ((size.width - 5 * cell) / 2).rounded(), y: ((size.height - 5 * cell) / 2).rounded())
                            for y in 0..<5 { for x in 0..<5 where avatar.lit(x, y) {
                                context.fill(Path(CGRect(x: origin.x + CGFloat(x) * cell, y: origin.y + CGFloat(y) * cell, width: cell, height: cell)), with: .color(color))
                            } }
                        }
                        .background(Rectangle().fill(color.opacity(0.2)))
                    } else {
                        Text(avatar.initial).font(LiveLook.mono(side * 0.5, .bold, classic: false)).foregroundStyle(.black.opacity(0.75))
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .background(Rectangle().fill(color))
                    }
                }
                .frame(width: side, height: side)
                .clipShape(Rectangle())
                .overlay {
                    if bordered {
                        Rectangle().strokeBorder(Color.white.opacity(0.16), lineWidth: 1)
                    }
                }
            }
        }
        .accessibilityLabel(LiveLook.who(avatar.handle))
    }
}

extension LiveAvatar {
    /// The picture the app drew into the app group, if it is there and has something on it — redrawn in the form the
    /// widget is sure to draw (`LivePicture`, user #1418).
    static func picture(_ name: String?, in folder: URL? = LivePictures.folder) -> Image? {
        guard let name, let url = LivePictures.url(name, in: folder), let image = LivePicture.read(url) else { return nil }
        return Image(decorative: image, scale: LivePicture.scale)
    }
}

/// A room's picture: its one face, or its first four in a square, as a chat app draws a group.
struct LiveRoomPicture: View {
    let room: LiveState.Room
    var side: CGFloat = 30
    @Environment(\.liveClassic) private var classic

    var body: some View {
        let faces = Array(room.faces.prefix(4))
        if faces.count <= 1 {
            LiveAvatar(avatar: faces.first ?? LiveState.Avatar(handle: room.name, bits: nil, color: 5), side: side)
        } else {
            let cell = (side - 2) / 2
            let grid = VStack(spacing: 2) {
                HStack(spacing: 2) { tile(faces, 0, cell); tile(faces, 1, cell) }
                HStack(spacing: 2) { tile(faces, 2, cell); tile(faces, 3, cell) }
            }
            .frame(width: side, height: side)

            Group {
                if classic {
                    grid.clipShape(RoundedRectangle(cornerRadius: side * 0.28, style: .continuous))
                } else {
                    grid
                        .clipShape(Rectangle())
                        .overlay(Rectangle().strokeBorder(Color.white.opacity(0.16), lineWidth: 1))
                }
            }
            .accessibilityHidden(true)
        }
    }

    @ViewBuilder private func tile(_ faces: [LiveState.Avatar], _ i: Int, _ cell: CGFloat) -> some View {
        if i < faces.count, let picture = LiveAvatar.picture(faces[i].pic) {
            // Whole, as the Mac's island draws a room (user #944): the rooms' picture of the member in its square.
            let img = picture.resizable().interpolation(classic ? .high : .none).scaledToFit().frame(width: cell, height: cell)
            if classic {
                img.clipShape(RoundedRectangle(cornerRadius: cell * 0.22, style: .continuous))
            } else {
                img.clipShape(Rectangle())
            }
        } else if i < faces.count {
            // Not drawn (no app group, or not yet): the face whole in its square too (review #979).
            LiveAvatar(avatar: faces[i], side: cell, bordered: false)
        } else {
            Color.white.opacity(0.08).frame(width: cell, height: cell)
        }
    }
}

/// A count as a chat app's badge: red when it is for you, grey otherwise; sharp square in Pixel mode.
struct LiveBadge: View {
    let count: Int
    var hot = true
    @Environment(\.liveClassic) private var classic

    var body: some View {
        let fill = hot ? LiveLook.unreadRed : Color.white.opacity(0.22)
        let label = Text(count > 99 ? "99+" : "\(count)")
            .font(LiveLook.mono(11, .bold, classic: classic)).monospacedDigit()
            .foregroundStyle(.white)
            .padding(.horizontal, count > 9 ? 5 : 0)
            .frame(minWidth: 17, minHeight: 17)
        if classic {
            label.background(Capsule().fill(fill))
        } else {
            label.background(Rectangle().fill(fill))
        }
    }
}

/// A count beside its mark in the tallies: a raised hand for what waits for you, a chat bubble for what is unread
/// (user #2461). Not a dot of its colour: by the camera an amber or a red dot reads as the phone's own light that the
/// microphone or the camera is on (user #2440, #2454). No count: the mark alone.
struct TallyMark: View {
    let symbol: String
    let color: Color
    var count: Int?

    static let waiting = "hand.raised.fill"
    static let unread = "bubble.left.fill"

    var body: some View {
        HStack(spacing: 2) {
            Image(systemName: symbol).font(.system(size: 11)).foregroundStyle(color)
            if let count { Text(count > 99 ? "99+" : "\(count)") }
        }
    }
}

/// With the rooms on: how many wait for you, how many run and how many are unread, each beside its mark; the red
/// bubble alone while a message is on show and nothing is unread. The island's right says it in
/// `IslandCompactTrailing.marks`.
struct ChatTally: View {
    let state: LiveState

    var body: some View {
        let classic = state.isClassic
        let waiting = state.waiting + state.questions
        HStack(spacing: 6) {
            if waiting > 0 { TallyMark(symbol: TallyMark.waiting, color: LiveLook.waiting(in: classic), count: waiting) }
            if state.running > 0 {
                HStack(spacing: 3) {
                    BusyDot(classic: classic)
                    Text("\(state.running)")
                }
            }
            if state.unread > 0 {
                TallyMark(symbol: TallyMark.unread, color: LiveLook.unreadRed, count: state.unread)
            } else if state.message != nil {
                TallyMark(symbol: TallyMark.unread, color: LiveLook.unreadRed)
            } else if waiting == 0 && state.running == 0 {
                TallyMark(symbol: TallyMark.unread, color: LiveLook.faint)
            }
        }
        .font(LiveLook.mono(12, .medium, classic: classic))
        .foregroundStyle(LiveLook.secondary)
        .fixedSize()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel([waiting > 0 ? "\(waiting) waiting" : nil, state.running > 0 ? "\(state.running) busy" : nil,
                             state.unread > 0 ? "\(state.unread) unread" : nil].compactMap { $0 }.joined(separator: ", "))
    }
}

/// A tap target in the activity: a link, or only its face for a picture.
struct LiveTap<Content: View>: View {
    let link: URL
    let linked: Bool
    @ViewBuilder let content: Content

    var body: some View {
        if linked { Link(destination: link) { content } } else { content }
    }
}

/// A room's new message for you, by itself (Discord's, WeChat's notification): who said it, the room, `@who`, what was
/// said in up to two lines (three cut the lock screen's title, user #445), and how many more are unread.
struct MessageBanner: View {
    let room: LiveState.Room
    let linked: Bool

    var body: some View {
        LiveTap(link: room.link, linked: linked) {
            HStack(alignment: .top, spacing: 11) {
                if let face = room.last?.face { LiveAvatar(avatar: face, side: 38) } else { LiveRoomPicture(room: room, side: 38) }
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(room.name).font(.system(size: 12, weight: .medium)).foregroundStyle(LiveLook.faint).lineLimit(1)
                        Spacer(minLength: 4)
                        if let at = room.last?.at { Text(at, style: .time).font(.system(size: 11.5)).foregroundStyle(LiveLook.faint) }
                    }
                    Text(LiveLook.who(room.last?.from ?? "")).font(.system(size: 14.5, weight: .semibold)).foregroundStyle(LiveLook.text).lineLimit(1)
                    Text(room.last?.text ?? "").font(.system(size: 13.5)).foregroundStyle(LiveLook.secondary).lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                    if room.unread > 1 {
                        Text("还有 \(room.unread - 1) 条未读").font(.system(size: 12)).foregroundStyle(LiveLook.faint).padding(.top, 1)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

/// A turn's end by itself for a few seconds (user #2012, lead #2017: as the Mac's capsule pops a result): how it ended,
/// the terminal's name, and the agent's last answer or what went wrong.
struct ResultBanner: View {
    let end: LiveState.End
    let linked: Bool
    @Environment(\.liveClassic) private var classic

    var body: some View {
        LiveTap(link: end.link, linked: linked) {
            HStack(alignment: .top, spacing: 11) {
                EndMark(end: end, side: 38)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(end.ok ? "完成了" : "出错了").font(.system(size: 12, weight: .medium)).foregroundStyle(LiveLook.ended(end, classic: classic))
                        Spacer(minLength: 4)
                        Text(end.at, style: .time).font(.system(size: 11.5)).foregroundStyle(LiveLook.faint)
                    }
                    Text(end.title).font(.system(size: 14.5, weight: .semibold)).foregroundStyle(LiveLook.text).lineLimit(1)
                    Text(end.line).font(.system(size: 13.5)).foregroundStyle(LiveLook.secondary).lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

/// How a turn ended: a round SF Symbol in Classic; a flat framed PixelIcon badge in Pixel mode.
struct EndMark: View {
    let end: LiveState.End
    let side: CGFloat
    @Environment(\.liveClassic) private var classic

    var body: some View {
        let tint = LiveLook.ended(end, classic: classic)
        Group {
            if classic {
                Image(systemName: end.ok ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                    .font(.system(size: side * 0.78)).foregroundStyle(tint)
            } else {
                ZStack {
                    Rectangle().fill(tint.opacity(0.16))
                    Rectangle().strokeBorder(tint, lineWidth: 1)
                    PixelIconView(icon: end.ok ? .check : .warning, tier: side >= 34 ? .nav : .inline, color: tint)
                }
            }
        }
        .frame(width: side, height: side)
        .accessibilityLabel(end.ok ? "Done" : "Incomplete")
    }
}

/// How a turn ended beside the camera: a tick in green, `!` in red. Not a dot of its colour, which there reads as the
/// phone's own light that the camera or the microphone is on (user #2440).
struct EndGlyph: View {
    let end: LiveState.End
    @Environment(\.liveClassic) private var classic

    var body: some View {
        Image(systemName: end.ok ? "checkmark" : "exclamationmark")
            .font(.system(size: 13, weight: .heavy)).foregroundStyle(LiveLook.ended(end, classic: classic))
            .accessibilityLabel(end.ok ? "Done" : "Incomplete")
    }
}

/// The card's list, as the Mac's capsule card (user #2012): how the last minute's turns ended (nothing at work nor
/// waiting then), what waits for you, the rooms, what is at work — two at most, on the lock screen as in the island (each
/// is 160 pt high at most; three cut the lock screen's title line, user #445); a room is never crowded out by terminals,
/// nor are they all by rooms.
struct ChatList: View {
    let state: LiveState
    /// The expanded island: a little tighter.
    let island: Bool
    let linked: Bool

    enum Entry: Identifiable {
        case ended(LiveState.End), asks(LiveState.Row), room(LiveState.Room), runs(LiveState.Row)
        var id: String {
            switch self {
            case .ended(let e): return "e:\(e.id)"
            case .asks(let r): return "a:\(r.id)"
            case .room(let r): return "r:\(r.id)"
            case .runs(let r): return "t:\(r.id)"
            }
        }
    }

    /// The first few of each, in order: at most one end, one waiting and one at work beside the rooms, the rest to the
    /// rooms. (Ends come only with nothing at work nor waiting.)
    static func entries(_ state: LiveState, limit: Int = 3) -> [Entry] {
        let waiting = state.rows.filter(\.needsYou)
        let running = state.rows.filter { !$0.needsYou }
        let rooms = state.roomList
        let ended = state.endedList
        let ends = min(ended.count, rooms.isEmpty ? limit : 1)
        let asks = min(waiting.count, rooms.isEmpty ? limit - ends : 1)
        let first = ends + asks
        let roomCount = min(rooms.count, max(limit - first - (running.isEmpty ? 0 : 1), limit > first ? 1 : 0))
        let runs = min(running.count, limit - first - roomCount)
        return ended.prefix(ends).map(Entry.ended) + waiting.prefix(asks).map(Entry.asks) + rooms.prefix(roomCount).map(Entry.room)
            + running.prefix(max(0, runs)).map(Entry.runs)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: island ? 8 : 10) {
            ForEach(Self.entries(state, limit: island ? 2 : LiveLook.lockEntries)) { entry in
                switch entry {
                case .ended(let end): endLine(end)
                case .asks(let row): rowLine(row, asks: true)
                case .room(let room): roomLine(room)
                case .runs(let row): rowLine(row, asks: false)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// A terminal: its member's face (`@handle · # room`), else its agent's mark and its name; what it asks in amber, or
    /// what it is doing; its clock.
    private func rowLine(_ row: LiveState.Row, asks: Bool) -> some View {
        let classic = state.isClassic
        return LiveTap(link: row.link, linked: linked) {
            HStack(alignment: .center, spacing: 10) {
                Group {
                    if let seat = row.seat {
                        LiveAvatar(avatar: seat.face, side: 28)
                    } else if let model = row.model, let harness = LiveArt.harness(named: model) {
                        if classic {
                            LiveSprite(harness: harness).frame(width: 28, height: 28).background(Circle().fill(Color.white.opacity(0.1)))
                        } else {
                            LiveSprite(harness: harness).frame(width: 28, height: 28)
                                .background(Rectangle().fill(Color.white.opacity(0.08)))
                                .overlay(Rectangle().strokeBorder(Color.white.opacity(0.16), lineWidth: 1))
                        }
                    } else {
                        RowGlyph(color: LiveLook.waiting(in: classic), busy: !asks).frame(width: 28, height: 28)
                    }
                }
                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 6) {
                        Text(row.seat.map { LiveLook.who($0.face.handle) } ?? row.title).font(.system(size: 13.5, weight: .semibold))
                            .foregroundStyle(LiveLook.text).lineLimit(1)
                        if let seat = row.seat, !seat.roomName.isEmpty {
                            let tag = Text("# \(seat.roomName)").font(LiveLook.mono(11, .medium, classic: classic)).foregroundStyle(LiveLook.secondary).lineLimit(1)
                                .padding(.horizontal, classic ? 6 : 5).padding(.vertical, 1)
                            if classic {
                                tag.background(Capsule().fill(Color.white.opacity(0.1)))
                            } else {
                                tag.background(Rectangle().fill(Color.white.opacity(0.1)))
                            }
                        }
                    }
                    Text(row.step).font(.system(size: 12.5)).foregroundStyle(asks ? LiveLook.waiting(in: classic) : LiveLook.secondary).lineLimit(1)
                }
                Spacer(minLength: 6)
                VStack(alignment: .trailing, spacing: 3) {
                    if asks {
                        let pill = Text(classic ? (row.doing ?? "Waiting") : "[\(row.doing ?? "Waiting")]")
                            .font(LiveLook.mono(classic ? 11 : 10.5, classic ? .semibold : .bold, classic: classic))
                            .foregroundStyle(.black)
                            .padding(.horizontal, classic ? 5 : 4).padding(.vertical, 1)
                        if classic {
                            pill.background(Capsule().fill(LiveLook.waiting(in: true)))
                        } else {
                            pill.background(Rectangle().fill(LiveLook.waiting(in: false)))
                        }
                    } else {
                        BusyDot(classic: classic)
                    }
                    LiveClock(since: row.startedAt, width: 44).font(.system(size: 11)).foregroundStyle(LiveLook.faint)
                }
            }
        }
    }

    /// A turn that ended (the Mac's capsule's): how, the terminal's name, the agent's last answer or what went wrong.
    private func endLine(_ end: LiveState.End) -> some View {
        LiveTap(link: end.link, linked: linked) {
            HStack(alignment: .center, spacing: 10) {
                EndMark(end: end, side: 28)
                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 6) {
                        Text(end.title).font(.system(size: 13.5, weight: .semibold)).foregroundStyle(LiveLook.text).lineLimit(1)
                        Text(end.ok ? "完成了" : "出错了").font(.system(size: 12)).foregroundStyle(LiveLook.ended(end, classic: state.isClassic)).fixedSize()
                        Spacer(minLength: 4)
                        Text(end.at, style: .time).font(.system(size: 11)).foregroundStyle(LiveLook.faint)
                    }
                    if !end.line.isEmpty {
                        Text(end.line).font(.system(size: 12.5)).foregroundStyle(LiveLook.secondary).lineLimit(1)
                    }
                }
            }
        }
    }

    /// A room: its picture, its name and when it was last spoken in; that it waits for your answer, or how many are at
    /// work; who said what last; the unread.
    private func roomLine(_ room: LiveState.Room) -> some View {
        let classic = state.isClassic
        return LiveTap(link: room.link, linked: linked) {
            HStack(alignment: .center, spacing: 10) {
                LiveRoomPicture(room: room, side: 28)
                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 6) {
                        Text(room.name).font(.system(size: 13.5, weight: .semibold)).foregroundStyle(LiveLook.text).lineLimit(1)
                        Spacer(minLength: 4)
                        if let at = room.last?.at { Text(at, style: .time).font(.system(size: 11)).foregroundStyle(LiveLook.faint) }
                    }
                    HStack(spacing: 6) {
                        if room.questions > 0 {
                            let badge = Text(classic ? "等你回答" : "[等你回答]")
                                .font(LiveLook.mono(classic ? 11 : 10.5, classic ? .semibold : .bold, classic: classic))
                                .foregroundStyle(.black).fixedSize()
                                .padding(.horizontal, classic ? 5 : 4).padding(.vertical, 1)
                            if classic {
                                badge.background(Capsule().fill(LiveLook.waiting(in: true)))
                            } else {
                                badge.background(Rectangle().fill(LiveLook.waiting(in: false)))
                            }
                        } else if room.working > 0 {
                            HStack(spacing: 3) {
                                BusyDot(classic: classic)
                                Text("\(room.working) 位成员工作中").font(.system(size: 11.5)).foregroundStyle(LiveLook.busy(in: classic))
                            }
                            .fixedSize()
                        }
                        if let last = room.last {
                            Text("\(LiveLook.who(last.from))：\(last.text)").font(.system(size: 12.5)).foregroundStyle(LiveLook.secondary).lineLimit(1)
                        }
                        Spacer(minLength: 4)
                        if room.unread > 0 { LiveBadge(count: room.unread, hot: room.forYou) }
                    }
                }
            }
        }
    }
}
