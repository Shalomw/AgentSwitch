import AgentSwitchMacCore
import SwiftUI

/// Who is answering now and what the user just sent (user #543: 加一个发送消息的动画，和输入中的提示; #547: 三个点上下跳).
/// A member is "typing" while its session works: it was woken by the room or is at its own task, and has not spoken
/// yet. Its face and three dots that hop in turn stand at the timeline's end; a line over the box names them.

/// Three dots hopping one after another, as a chat's "typing…" (the classic look's round dots, the pixel look's
/// squares). Still where motion is turned down or the page is away.
struct TypingDots: View {
    var dot: CGFloat = 6
    var color: Color = Look.ink2
    /// Lit one after another in place, not hopping (RoomTypingStyle.glow).
    var glow = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.onScreen) private var onScreen
    @Environment(\.interfaceLook) private var look

    var body: some View {
        if reduceMotion || !onScreen {
            dots(at: nil)
        } else {
            TimelineView(.animation) { t in dots(at: t.date.timeIntervalSinceReferenceDate) }
        }
    }

    /// One hop every 1.2 s, each dot 0.15 s after the one before; a dot is lifted and full while it hops, else low and faint.
    private func dots(at time: Double?) -> some View {
        HStack(spacing: dot * 0.7) {
            ForEach(0..<3, id: \.self) { i in
                let lift = time.map { Self.lift(($0 - Double(i) * 0.15).truncatingRemainder(dividingBy: 1.2) / 1.2) } ?? 0.5
                Group {
                    if look.isClassic { Circle().fill(color) } else { Rectangle().fill(color) }
                }
                .frame(width: dot, height: dot)
                .opacity(glow ? 0.25 + 0.75 * lift : 0.4 + 0.6 * lift)
                .offset(y: glow ? 0 : -dot * 0.8 * lift)
            }
        }
        .frame(height: dot * 2)
    }

    /// 0…1 over a cycle: up and down in its first 60 %, at rest after (the web demo's `bounce`).
    static func lift(_ phase: Double) -> Double {
        let p = phase < 0 ? phase + 1 : phase
        guard p < 0.6 else { return 0 }
        return sin(p / 0.6 * .pi)
    }
}

/// The members working now at the timeline's end: each one's face and a bubble of hopping dots, laid as a message is.
struct RoomTypingRows: View {
    let seats: [RoomSeat]
    @Environment(\.interfaceLook) private var look
    @AppStorage(RoomTypingStyle.key) private var styleWord = RoomTypingStyle.hop.rawValue

    var body: some View {
        let classic = look.isClassic
        let style = RoomTypingStyle.load(styleWord)
        let seats = style == .off ? [] : seats
        VStack(alignment: .leading, spacing: classic ? 6 : 4) {
            ForEach(seats) { seat in
                HStack(alignment: .center, spacing: 12) {
                    RoomFaceView(seat: seat, side: classic ? 30 : 26, cell: classic ? 5 : 4)
                    TypingMark(style: style)
                        .padding(.horizontal, 12).padding(.vertical, 9)
                        .background(RoundedRectangle(cornerRadius: classic ? Look.cardRadius : 0, style: .continuous).fill(Look.panel))
                        .help("@\(seat.handle) 正在输入…")
                }
                .padding(.horizontal, classic ? 18 : 14)
                .transition(.asymmetric(insertion: .opacity.combined(with: .offset(y: 6)), removal: .opacity.combined(with: .scale(scale: 0.9, anchor: .leading))))
            }
        }
        .padding(.top, seats.isEmpty ? 0 : 8)
        .animation(.easeOut(duration: 0.25), value: seats.map(\.handle))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(RoomTyping.line(seats.map(\.handle)) ?? "")
    }
}

/// The line over the box: who is typing.
struct RoomTypingLine: View {
    let handles: [String]
    @AppStorage(RoomTypingStyle.key) private var styleWord = RoomTypingStyle.hop.rawValue

    var body: some View {
        let style = RoomTypingStyle.load(styleWord)
        // Its room kept whether anyone is answering or not (user #702: 有时候会遮挡说话气泡): the line coming and going
        // made the timeline shorter and longer, its last message cut under it while the timeline caught up.
        if style != .off {
            HStack(spacing: 6) {
                if let line = RoomTyping.line(handles) {
                    // The words say it already: the shimmer is the line's own, the dots a mark before it.
                    if style != .shimmer { TypingDots(dot: 3.5, color: Look.faint, glow: style == .glow) }
                    if style == .shimmer { ShimmerText(text: line, size: 11.5).lineLimit(1) } else {
                        Text(line).font(.system(size: 11.5)).foregroundStyle(Look.ink2).lineLimit(1).truncationMode(.middle)
                    }
                }
                Spacer(minLength: 0)
            }
            .frame(height: 15)
            .padding(.horizontal, 16).padding(.vertical, 4)
            .transition(.opacity)
        }
    }
}

enum RoomTyping {
    /// `@a 正在输入…`, `@a、@b 都在输入…`, past three `@a、@b 等 4 人都在输入…`; nil: nobody.
    static func line(_ handles: [String]) -> String? {
        switch handles.count {
        case 0: return nil
        case 1: return "@\(handles[0]) 正在输入…"
        case 2, 3: return handles.map { "@\($0)" }.joined(separator: "、") + " 都在输入…"
        default: return handles.prefix(2).map { "@\($0)" }.joined(separator: "、") + " 等 \(handles.count) 人都在输入…"
        }
    }
}

/// A message the user just sent rises from the box into the timeline with a small spring (the web demo's `rise`); as
/// it is where motion is turned down.
struct RiseIn: ViewModifier {
    /// false: shown as it is (a row that only rises when it is the one just sent).
    var on = true
    @State private var shown = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content
            .opacity(shown || reduceMotion || !on ? 1 : 0)
            .offset(y: shown || reduceMotion || !on ? 0 : 40)
            .scaleEffect(shown || reduceMotion || !on ? 1 : 0.94, anchor: .bottomLeading)
            .onAppear { withAnimation(.spring(response: 0.38, dampingFraction: 0.72)) { shown = true } }
    }
}

/// How tightly a room's messages are laid (user #548: 群聊信息密度很大): `roomy` as it was — the answered message on
/// a line of its own, bubbles as wide as the page, 12 lines before folding; `compact` — the answered one named in the
/// head's line (↩ who #n), bubbles at most 680 wide, a size smaller, `@names` without their tint, 6 lines; `digest` —
/// compact, and a message of several paragraphs shows its first in bold, the rest behind 展开全文.
enum RoomLayout: String, CaseIterable {
    case roomy, compact, digest
    static let key = "rooms.layout"
    /// Until one is chosen: the digest (user #554, after the three were shown in #553).
    static let standard = RoomLayout.digest

    var title: String {
        switch self {
        case .roomy: "Roomy"
        case .compact: "Compact"
        case .digest: "Compact with Summaries"
        }
    }

    /// The lead paragraph and how many follow, for a message long enough to be worth it: two paragraphs or more and
    /// over 160 characters. A table or a list does not lead: then nil, and it folds by lines.
    static func digest(_ text: String) -> (lead: String, more: Int)? {
        let paragraphs = text.components(separatedBy: "\n\n").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        guard paragraphs.count >= 2, text.count > 160, let lead = paragraphs.first, !lead.hasPrefix("|"), !lead.hasPrefix("- "), !lead.hasPrefix("```") else { return nil }
        return (lead, paragraphs.count - 1)
    }
}
