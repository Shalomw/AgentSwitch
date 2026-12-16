import AgentSwitchLive
import SwiftUI

/// The Live Activity's views (assistant-v0 §4), in a package so the Mac can render them in tests (LiveRenderTests);
/// the widget extension places them in the Dynamic Island's regions and on the lock screen. Drawn in the app's own
/// language (ui-v0 §7, docs/design/implemented/island.html): the pixel mark as the identity and the state, status squares
/// and the spinner's first frame, tree lines and solid rules, short mono words in title case (§7.2.7), a bracket button. Everything is
/// drawn for a black background: the island is always black and the lock screen card gets a dark tint, so white text
/// reads on any wallpaper. The corners of the island clip, so nothing sits in them.
public enum LiveLook {
    public static let text = Color.white
    public static let secondary = Color.white.opacity(0.72)
    public static let faint = Color.white.opacity(0.5)
    /// The compact and minimal island's mark: `LiveMark` draws a cell of three quarters of this, 3 device pixels (every
    /// phone with a Dynamic Island draws at 3x) — the mark with its shadow 17 pt square, clear of the 37 pt circle's edge
    /// (2026-10-01, user: 太大、被圆圈裁切).
    public static let islandPixel: CGFloat = 4.0 / 3.0
    /// Dotted rules.
    static let rule = Color.white.opacity(0.16)
    public static let background = Color.black.opacity(0.82)

    /// docs/ui-v0.md §7.3's status colours (dark set: the island and the card are dark): waiting amber, busy cyan.
    public static let waiting = Color(red: 1, green: 0.69, blue: 0)
    public static let busy = Color(red: 0.18, green: 0.9, blue: 1)
    /// The open button's lower edge, a key cap's (§7).
    static let waitingEdge = Color(red: 0.64, green: 0.44, blue: 0)

    // The classic look's (docs/ui-v0.md §8): the system's status colours and its blue for what is at work.
    public static func waiting(in classic: Bool) -> Color { classic ? Color(red: 1, green: 0.62, blue: 0.04) : waiting }
    public static func busy(in classic: Bool) -> Color { classic ? Color(red: 0.04, green: 0.52, blue: 1) : busy }
    /// A turn that ended well, and one that did not (the app's Theme.done and Theme.failed, dark).
    public static func done(in classic: Bool) -> Color { classic ? Color(red: 0x30 / 255, green: 0xD1 / 255, blue: 0x58 / 255) : Color(red: 0x9B / 255, green: 0xE2 / 255, blue: 0x2D / 255) }
    public static func failed(in classic: Bool) -> Color { classic ? Color(red: 1, green: 0x45 / 255, blue: 0x3A / 255) : Color(red: 1, green: 0x4A / 255, blue: 0x3D / 255) }
    public static func ended(_ end: LiveState.End, classic: Bool) -> Color { end.ok ? done(in: classic) : failed(in: classic) }
    /// The end the island speaks of: the one on show, else the latest of the last minute's.
    public static func end(_ state: LiveState) -> LiveState.End? { state.result ?? state.endedList.first }
    /// The card's ground: near black; a dark grey in the classic look.
    public static func background(_ state: LiveState) -> Color {
        state.isClassic ? Color(red: 0.17, green: 0.17, blue: 0.19).opacity(0.86) : background
    }

    public static func tint(_ state: LiveState) -> Color {
        let classic = state.isClassic
        switch state.phase {
        case .needsYou: return waiting(in: classic)
        case .running: return busy(in: classic)
        case .result, .ended: return end(state).map { ended($0, classic: classic) } ?? text
        case .chat, .message: return text
        }
    }

    /// The status word (§7.2.7, the same as in the app; the classic look's own where it has one).
    public static func word(_ state: LiveState) -> String {
        let classic = state.isClassic
        switch state.phase {
        case .needsYou: return classic ? "Needs You" : "Waiting"
        case .running: return classic ? "Working" : "Busy"
        case .chat: return "Rooms"
        case .message: return "Message"
        // As the Mac's capsule says it.
        case .result, .ended: return end(state)?.ok == false ? "Incomplete" : "Done"
        }
    }

    /// What one side of the camera may take in the expanded island, in points: the narrowest it is on a phone with an
    /// island, with a little to spare (about 110 on a 402 pt phone, measured from a screenshot of an iPhone 17 Pro).
    public static let islandSide: CGFloat = 104
    /// The expanded island's clock: room for `1:02:25` in either look's 13 pt digits.
    public static let islandClock: CGFloat = 57
    /// The lock screen's Live Activity: about 160 pt high at most, the rest cut at its top (user #445); as narrow as
    /// on a 375 pt phone, where text wraps the most.
    public static let lockHeight: CGFloat = 160
    public static let lockWidth: CGFloat = 343
    /// What the lock screen lists: two, each two lines high, under the title line.
    public static let lockEntries = 2

    /// A tap opens what matters most: the terminal waiting for you, else the newest.
    public static func link(_ state: LiveState) -> URL? {
        state.link
    }

    /// "+2 More" when the island shows one of several.
    public static func others(_ state: LiveState) -> String? {
        let more = state.running + state.waiting - 1
        return more > 0 ? "+\(more) More" : nil
    }

    /// Short words: monospaced; the system font in the classic look.
    static func mono(_ size: CGFloat, _ weight: Font.Weight = .regular, classic: Bool = false) -> Font {
        .system(size: size, weight: weight, design: classic ? .default : .monospaced)
    }

    /// The app's mark as lines (the classic look, docs/ui-v0.md §10): three windows one behind another, each with its
    /// title bar; the front one's — where a state shows — is in `end`, and it has its three dots, a prompt and a cursor.
    public static func drawClassicMark(_ context: inout GraphicsContext, in rect: CGRect, lit: Color, dim: Color, end: Color?) {
        // 14 × 11 cells: three windows one behind another, each with its title bar; the front one's is the lit part,
        // and it has its three dots, a prompt and a cursor.
        let u = min(rect.width / 14, rect.height / 11)
        let origin = CGPoint(x: rect.midX - 7 * u, y: rect.midY - 5.5 * u)
        let line = max(1, 0.95 * u)
        func window(_ x: CGFloat, _ y: CGFloat) -> CGRect { CGRect(x: origin.x + x * u, y: origin.y + y * u, width: 9 * u, height: 6.2 * u) }
        func shape(_ r: CGRect, grow: CGFloat = 0) -> Path {
            Path(roundedRect: r.insetBy(dx: -grow, dy: -grow), cornerRadius: 1.5 * u + grow, style: .continuous)
        }
        func band(_ r: CGRect, _ height: CGFloat) -> Path { Path(CGRect(x: r.minX, y: r.minY, width: r.width, height: height)) }
        let frames = [window(5, 0), window(2.5, 2.4), window(0, 4.8)]
        // A window behind shows its title bar and its edge where the one before it leaves it clear, a gap between
        // them; the furthest is the faintest.
        for (i, strength) in [(0, 0.62), (1, 1.0)] {
            var behind = context
            behind.clip(to: shape(frames[i + 1], grow: 0.8 * u), options: .inverse)
            behind.clip(to: shape(frames[i]))
            behind.fill(band(frames[i], 1.5 * u), with: .color(dim.opacity(strength)))
            behind.clip(to: band(frames[i], 1.5 * u), options: .inverse)
            behind.stroke(shape(frames[i], grow: -line / 2), with: .color(dim.opacity(strength)), lineWidth: line)
        }
        let front = frames[2]
        func at(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: front.minX + x * u, y: front.minY + y * u) }
        // Its edge below the title bar only: the bar's dots are holes, and nothing shows through them.
        var edge = context
        edge.clip(to: band(front, 2.2 * u), options: .inverse)
        edge.stroke(shape(front, grow: -line / 2), with: .color(lit), lineWidth: line)
        var prompt = Path()
        prompt.move(to: at(1.9, 2.9))
        prompt.addLine(to: at(2.95, 3.75))
        prompt.addLine(to: at(1.9, 4.6))
        prompt.move(to: at(4.0, 4.6))
        prompt.addLine(to: at(5.7, 4.6))
        context.stroke(prompt, with: .color(lit), style: StrokeStyle(lineWidth: 0.75 * u, lineCap: .round, lineJoin: .round))
        var title = band(front, 2.2 * u)
        for i in 0 ..< 3 {
            title.addEllipse(in: CGRect(origin: at(1.19 + 1.2 * CGFloat(i), 0.79), size: CGSize(width: 0.72 * u, height: 0.72 * u)))
        }
        var bar = context
        bar.clip(to: shape(front))
        bar.fill(title, with: .color(end ?? lit), style: FillStyle(eoFill: true))
    }
}

extension EnvironmentValues {
    /// The classic look, handed from each of the activity's public views to the parts under it.
    @Entry var liveClassic = false
}

/// The app's mark as the activity's identity and its state (ui-v0 §10), drawn as the app draws it: the shaded picture —
/// tones of the one ink, a hard shadow a cell down and right — with the state on the front window's title bar. Busy
/// makes it cyan with a light block on it (a still frame: the island does not animate), waiting amber, and once all is
/// over it shows how it went (green done, red not). The compact and minimal island, the expanded island's leading
/// corner, the lock screen's header.
public struct LiveMark: View {
    let state: LiveState
    let pixel: CGFloat
    @Environment(\.displayScale) private var displayScale

    public init(state: LiveState, pixel: CGFloat = 2) {
        self.state = state
        self.pixel = pixel
    }

    public var body: some View {
        if state.isClassic { classicMark } else { pixelMark }
    }

    /// The classic look: the mark as lines, the front window's title bar in the state's colour.
    private var classicMark: some View {
        let end = LiveLook.tint(state)
        return Canvas { context, size in
            LiveLook.drawClassicMark(&context, in: CGRect(origin: .zero, size: size), lit: LiveLook.text, dim: Color.white.opacity(0.45), end: end)
        }
            .frame(width: CGFloat(LiveArt.markRows[0].count + 1) * pixel, height: CGFloat(LiveArt.markRows.count + 1) * pixel)
            .accessibilityElement()
            .accessibilityLabel("AgentSwitch · \(LiveLook.word(state))")
    }

    private var pixelMark: some View {
        let end: Color? = switch state.phase {
        case .needsYou: LiveLook.waiting
        case .running: LiveLook.busy
        case .result, .ended: LiveLook.end(state).map { LiveLook.ended($0, classic: false) }
        case .chat, .message: nil
        }
        // A whole number of pixels a cell: 3 in the island (17 pt with the shadow, clear of the 37 pt circle's edge),
        // 4 on the lock screen. The block where the app's mark has it on its fourth beat.
        let cell = CGFloat(ShadedSprite.cell(scale: Double(displayScale), points: Double(pixel) * 0.75))
        let paint = ShadedMarkPaint(depth: true, end: end, block: state.phase == .running ? [(step: LiveMark.stillStep, alpha: 1)] : [], busy: .white)
        let side = (CGFloat(ShadedMark.picture.width + 1) * cell).rounded(.up)
        return Canvas { context, _ in paint.draw(&context, cell: cell) }
            .frame(width: side, height: side, alignment: .topLeading)
            .accessibilityElement()
            .accessibilityLabel("AgentSwitch · \(LiveLook.word(state))")
    }

    static let stillStep = 3
}

/// A status square as a small key (§9): its colour, a light edge above and left, a dark one below and right.
struct LiveKey: View {
    let color: Color
    var side: CGFloat = 7

    var body: some View {
        let side = side
        Canvas { context, _ in
            context.fill(Path(CGRect(x: 0, y: 0, width: side, height: side)), with: .color(color))
            ShadedPaint.keyEdges(in: &context, side: side, edge: 1, raised: true)
        }
        .frame(width: side, height: side)
    }
}

/// An agent's mark: its shaded picture (§9), without the shadow, a little under full strength beside the text.
struct LiveSprite: View {
    let harness: String
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        if let sprite = ShadedSprite.agents[harness] {
            let cell = CGFloat(ShadedSprite.cell(scale: Double(displayScale)))
            Canvas { context, _ in ShadedPaint.draw(sprite, in: &context, cell: cell, dark: true, shadow: false) }
                .frame(width: (CGFloat(sprite.width) * cell).rounded(.up), height: (CGFloat(sprite.height) * cell).rounded(.up), alignment: .topLeading)
                .opacity(0.8)
                .accessibilityHidden(true)
        }
    }
}

/// A row's status: a dot of its state's colour, at work or waiting the same shape (user #1931: a spinner or bars that
/// stand still look stuck — the island does not animate).
struct RowGlyph: View {
    let color: Color
    let busy: Bool
    @Environment(\.liveClassic) private var classic

    var body: some View {
        Group {
            if busy { BusyDot(classic: classic) } else { StateDot(color: color, classic: classic) }
        }
        .frame(width: 12)
    }
}

/// A state as a still dot, told by its colour only: in the classic look a round one, else a small key (§9).
struct StateDot: View {
    let color: Color
    let classic: Bool

    var body: some View {
        if classic { Circle().fill(color).frame(width: 8, height: 8).accessibilityHidden(true) } else { LiveKey(color: color).accessibilityHidden(true) }
    }
}

/// Terminals at work right of the camera with the rooms off and nothing waiting (user #3108, #3138): a terminal, solid
/// and in the grey bubble's grey, not the word `Working`, which was wider than the hand and loud for what needs nothing;
/// nor a lone dot, which reads as the phone's own light (user #2473). The system's in the classic look, drawn by cells
/// in the pixel one. Still: the island does not animate.
struct TerminalMark: View {
    let classic: Bool
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        Group {
            if classic {
                Image(systemName: "terminal.fill").font(.system(size: 11))
            } else {
                // Four device pixels a cell on a phone with an island (all 3x): about as big as the bubble and the hand.
                PixelRows(rows: LiveArt.terminal, cell: (displayScale >= 3 ? 4 : 2) / displayScale)
            }
        }
        .foregroundStyle(LiveLook.faint)
    }
}

/// A one-colour picture of cells (`#` drawn), in the foreground style.
struct PixelRows: View {
    let rows: [String]
    let cell: CGFloat

    var body: some View {
        let rows = rows, cell = cell
        Canvas { context, _ in
            for (y, row) in rows.enumerated() {
                for (x, c) in row.enumerated() where c == "#" {
                    context.fill(Path(CGRect(x: CGFloat(x) * cell, y: CGFloat(y) * cell, width: cell, height: cell)), with: .foreground)
                }
            }
        }
        .frame(width: CGFloat(rows.first?.count ?? 0) * cell, height: CGFloat(rows.count) * cell)
        .accessibilityHidden(true)
    }
}

/// At work: the state's dot in the working colour (user #1931).
struct BusyDot: View {
    let classic: Bool

    var body: some View { StateDot(color: LiveLook.busy(in: classic), classic: classic) }
}

/// Counts up from `since` on its own, also while the app is suspended. A timer text reserves room for its longest
/// form, so it gets a fixed width and an edge to keep to rather than growing into a clipped corner: the trailing
/// edge at the end of a row, the leading one after a mark.
public struct LiveClock: View {
    let since: Date
    let width: CGFloat
    let leading: Bool

    public init(since: Date, width: CGFloat = 52, leading: Bool = false) {
        self.since = since
        self.width = width
        self.leading = leading
    }

    public var body: some View {
        Text(timerInterval: since...Date.distantFuture, countsDown: false)
            .monospacedDigit()
            .lineLimit(1)
            .multilineTextAlignment(leading ? .leading : .trailing)
            .frame(width: width, alignment: leading ? .leading : .trailing)
    }
}

/// How many wait and how many run, by their marks (✋ 1 ■ 2, each in its colour); the island's right says it in
/// `IslandCompactTrailing.marks`.
struct Tally: View {
    let state: LiveState

    var body: some View {
        let classic = state.isClassic
        HStack(spacing: 8) {
            if state.waiting > 0 { TallyMark(symbol: TallyMark.waiting, color: LiveLook.waiting(in: classic), count: state.waiting) }
            if state.running > 0 {
                HStack(spacing: 3) {
                    BusyDot(classic: classic)
                    Text("\(state.running)")
                }
            }
        }
        .font(LiveLook.mono(12, .medium, classic: classic))
        .foregroundStyle(LiveLook.secondary)
        .fixedSize()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel([state.waiting > 0 ? "\(state.waiting) waiting" : nil, state.running > 0 ? "\(state.running) busy" : nil]
            .compactMap { $0 }.joined(separator: ", "))
    }
}

/// One point high, solid (2026-10-03, user: 分割线也别弄虚线了，改成实线吧，看着累人; two on, two off before).
struct HairRule: View {
    var body: some View {
        LiveLook.rule.frame(height: 1).accessibilityHidden(true)
    }
}

// MARK: - the island

/// Compact island, left of the camera; also the minimal island.
public struct IslandCompactLeading: View {
    let state: LiveState
    public init(state: LiveState) { self.state = state }

    public var body: some View {
        Group {
            // Who spoke or is at work (user #418), else the app's mark — in how a turn ended while that is on show.
            if state.chat, state.phase != .result, state.phase != .ended, let face = state.face {
                LiveAvatar(avatar: face, side: 21)
            } else {
                LiveMark(state: state, pixel: LiveLook.islandPixel)
            }
        }
        .padding(.leading, 4).environment(\.liveClassic, state.isClassic)
    }
}

/// Minimal island (beside another app's activity): the mark alone, small enough to sit clear of the circle's edge.
public struct IslandMinimal: View {
    let state: LiveState
    public init(state: LiveState) { self.state = state }

    public var body: some View {
        LiveMark(state: state, pixel: LiveLook.islandPixel)
    }
}

/// Compact island, right of the camera: marks, not words (user #3108, #3138; lead #3110), without counts (user #2469:
/// the lock screen card's title line says how many, the expanded island each room's unread in its row). `marks` says
/// which.
public struct IslandCompactTrailing: View {
    let state: LiveState
    public init(state: LiveState) { self.state = state }

    /// What stands right of the camera, in order.
    public enum Mark: Hashable, Sendable {
        /// How a turn ended, while that is on show or all of them are over (`end`).
        case end(LiveState.End)
        /// A terminal waits for you to allow or answer; only that (user #3108).
        case hand
        /// The red bubble: anything new in the rooms, a message on show, a question for you.
        case unread
        /// The grey bubble: the rooms are on and nothing is new, members at work or not (user #3138).
        case rooms
        /// The grey terminal: terminals at work, the rooms off.
        case terminal
    }

    /// The hand and the red bubble side by side when both are there; else the grey bubble with the rooms on, the grey
    /// terminal while one runs with them off. Before, a room's question raised the hand too, and what ran was a word
    /// (`Working`, `Allow?`, `Route`), wider than either mark and loud for what needs nothing.
    public static func marks(_ state: LiveState) -> [Mark] {
        if let end = end(state) { return [.end(end)] }
        let hand: [Mark] = state.waiting > 0 || state.lead?.needsYou == true ? [.hand] : []
        if state.chat {
            if state.unread > 0 || state.message != nil || state.questions > 0 { return hand + [.unread] }
            return hand.isEmpty ? [.rooms] : hand
        }
        return hand.isEmpty && (state.running > 0 || state.lead != nil) ? [.terminal] : hand
    }

    public var body: some View {
        let classic = state.isClassic
        let marks = Self.marks(state)
        HStack(spacing: 6) {
            ForEach(marks, id: \.self) { mark in
                switch mark {
                case .end(let end): EndGlyph(end: end)
                case .hand: TallyMark(symbol: TallyMark.waiting, color: LiveLook.waiting(in: classic))
                case .unread: TallyMark(symbol: TallyMark.unread, color: LiveLook.unreadRed)
                case .rooms: TallyMark(symbol: TallyMark.unread, color: LiveLook.faint)
                case .terminal: TerminalMark(classic: classic)
                }
            }
        }
        .fixedSize()
        .padding(.trailing, 4)
        .environment(\.liveClassic, classic)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Self.spoken(marks, state))
    }

    /// The marks in words, for VoiceOver.
    public static func spoken(_ marks: [Mark], _ state: LiveState) -> String {
        marks.map { mark in
            switch mark {
            case .end(let end): end.ok ? "Done" : "Incomplete"
            case .hand: "\(max(state.waiting, 1)) waiting"
            case .unread: state.unread > 0 ? "\(state.unread) unread" : "Message"
            case .rooms: "Rooms"
            case .terminal: state.isClassic ? "Working" : "Busy"
            }
        }
        .joined(separator: ", ")
    }

    /// The turn whose end is said here, as the capsule's: how it ended in its colour while one is on show or all of
    /// them are over; a tick or `!`, not a dot (user #2440). Not while a room's question waits for the user (review
    /// #2480): then the red bubble, as the expanded island says `Waiting` and the mark on the left is amber.
    public static func end(_ state: LiveState) -> LiveState.End? {
        state.phase == .result || state.phase == .ended ? LiveLook.end(state) : nil
    }
}

/// Expanded island, left of the camera: the mark, and how long the lead has run (a terminal: has waited).
///
/// Each side of the camera is about 110 pt wide on a 402 pt phone and what does not fit is cut off (2026-10-07, user:
/// 灵动岛有点遮挡问题 — `Working` had lost the start of its W): the word and the clock together are wider than that
/// (`Needs You` with a clock by 8 pt and more), so each has a side of its own. `LiveLook.islandSide` is what either
/// side may take; LiveRenderTests measures both against it.
public struct IslandLeading: View {
    let state: LiveState
    public init(state: LiveState) { self.state = state }

    public var body: some View {
        let classic = state.isClassic
        HStack(spacing: 8) {
            LiveMark(state: state)
            if state.message == nil, let lead = state.lead {
                // Wide enough for hours (`1:02:25`), so it is never cut between two updates; it keeps to the mark.
                LiveClock(since: lead.startedAt, width: LiveLook.islandClock, leading: true)
                    .font(LiveLook.mono(13, .medium, classic: classic)).foregroundStyle(LiveLook.secondary)
            }
        }
        .padding(.leading, 8).padding(.top, 2)
        .environment(\.liveClassic, classic)
    }
}

/// Expanded island, right of the camera: the status word alone.
public struct IslandTrailing: View {
    let state: LiveState
    public init(state: LiveState) { self.state = state }

    public var body: some View {
        let classic = state.isClassic
        Text(LiveLook.word(state)).font(LiveLook.mono(13, .semibold, classic: classic)).foregroundStyle(LiveLook.tint(state)).lineLimit(1).fixedSize()
            .padding(.trailing, 8).padding(.top, 2)
            .environment(\.liveClassic, classic)
    }
}

/// Expanded island, the wide bottom, aligned left: the title, `└─` what it is doing or asks, then under a rule
/// who works on it, how many more, and `[ Open ]` when it waits for you.
public struct IslandBottom: View {
    let state: LiveState
    let linked: Bool
    /// `linked` false: the open button without its link, for a picture of the island (LiveRenderTests).
    public init(state: LiveState, linked: Bool = true) {
        self.state = state
        self.linked = linked
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let message = state.message {
                MessageBanner(room: message, linked: linked)
            } else if let result = state.result {
                ResultBanner(end: result, linked: linked)
            } else {
                ChatList(state: state, island: true, linked: linked)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 8)
        .padding(.bottom, 6)
        .environment(\.liveClassic, state.isClassic)
    }
}

// MARK: - the lock screen

/// The lock screen: the mark, `AgentSwitch · <Mac>` and the counts (or the word); a rule; then up to three
/// rows — the terminals waiting for you first, what they ask in amber, then the ones at work.
public struct LockScreenCard: View {
    let state: LiveState
    let mac: String
    let stale: Bool
    let linked: Bool

    /// `linked` false: rows without their links, for a picture of the card (LiveRenderTests).
    public init(state: LiveState, mac: String, stale: Bool, linked: Bool = true) {
        self.state = state
        self.mac = mac
        self.stale = stale
        self.linked = linked
    }

    public var body: some View {
        let classic = state.isClassic
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                LiveMark(state: state)
                // On one line whatever is beside it: the Mac's name is cut first (LiveRenderTests' longest tally).
                Text("AgentSwitch").font(LiveLook.mono(classic ? 13 : 12, .semibold, classic: classic)).foregroundStyle(LiveLook.text)
                    .lineLimit(1).layoutPriority(1)
                // Out of date: said here rather than on a line of its own, which the 160 pt had no room for (user #445).
                Text(stale ? "· 可能已过期" : "· \(mac)").font(LiveLook.mono(12, classic: classic))
                    .foregroundStyle(stale ? LiveLook.waiting(in: classic) : LiveLook.faint).lineLimit(1)
                Spacer(minLength: 4)
                if state.chat {
                    ChatTally(state: state)
                } else if state.running + state.waiting > 1 {
                    Tally(state: state)
                } else {
                    Text(LiveLook.word(state)).font(LiveLook.mono(13, .semibold, classic: classic)).foregroundStyle(LiveLook.tint(state)).fixedSize()
                }
            }
            HairRule().padding(.top, 11).padding(.bottom, 9)
            if let message = state.message {
                MessageBanner(room: message, linked: linked)
            } else if let result = state.result {
                ResultBanner(end: result, linked: linked)
            } else {
                ChatList(state: state, island: false, linked: linked)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .environment(\.liveClassic, classic)
    }
}
