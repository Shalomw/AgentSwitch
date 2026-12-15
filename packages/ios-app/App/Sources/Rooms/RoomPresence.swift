import AgentSwitchKit
import SwiftUI

// Who is in the room and what each is at (#1045, as the Mac's room page, user #543): the members' faces under the
// room's name, a dot on each for its state — at work, waiting for the user, ready, ended — a tap opening its card; and
// at the timeline's end each one answering now, its face and three dots hopping in a bubble.

/// The members' faces under the room's name: those that need the user first, then those at work (`RoomDetail.strip`).
/// It folds (user #1434: 成员列表应该可以关闭): closed, one short line — `Members`, how many, how many need the user and
/// how many are at work — and open, the faces; the fold at the start of either opens or closes it. Each room keeps
/// its own on the phone, closed until opened: the faces are a row off every room's timeline, and what needs the user
/// still shows closed, as a count in its colour.
struct RoomMemberStrip: View {
    let seats: [RoomSeat]
    /// A face tapped: its card.
    let open: (String) -> Void
    @AppStorage private var shown: Bool
    @Environment(\.interfaceLook) private var look

    init(room: String, seats: [RoomSeat], open: @escaping (String) -> Void) {
        self.seats = seats
        self.open = open
        _shown = AppStorage(wrappedValue: false, Self.key(room))
    }

    /// Where a room's fold is kept.
    static func key(_ room: String) -> String { "roomMembersShown.\(room)" }

    var body: some View {
        HStack(spacing: 0) {
            Button { withAnimation(.easeOut(duration: 0.2)) { shown.toggle() } } label: {
                HStack(spacing: Theme.Space.s) {
                    LookGlyph.fold(open: shown, size: 12).foregroundStyle(Theme.secondaryInk).frame(width: 12)
                    if !shown { summary }
                }
                .padding(.leading, Theme.Space.l)
                .padding(.trailing, shown ? Theme.Space.xs : Theme.Space.l)
                .padding(.vertical, shown ? 6 : 7)
                .frame(maxWidth: shown ? nil : .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(shown ? "Hide Members" : "Show Members")
            .accessibilityValue(shown ? "" : summaryWords)
            if shown { faces }
        }
    }

    /// Closed: how many, and how many need the user and are at work, each by its mark.
    private var summary: some View {
        let needs = seats.filter { $0.dot == .amber || $0.dot == .red }, busy = seats.filter { $0.dot == .spinner }.count
        return HStack(spacing: Theme.Space.m) {
            Text("Members").mono(12.5, weight: .medium).foregroundStyle(Theme.secondaryInk)
            Text("\(seats.count)").mono(12.5).foregroundStyle(Theme.inkDim).padding(.leading, -Theme.Space.xs)
            if !needs.isEmpty { count(needs.contains { $0.dot == .red } ? .red : .amber, needs.count) }
            if busy > 0 { count(.spinner, busy) }
            Spacer(minLength: 0)
        }
    }

    private func count(_ mark: SeatState.Mark, _ n: Int) -> some View {
        HStack(spacing: 4) {
            RoomSeatDot(mark: mark)
            Text("\(n)").mono(12.5).foregroundStyle(Theme.secondaryInk)
        }
    }

    private var summaryWords: String {
        let needs = seats.filter { $0.dot == .amber || $0.dot == .red }.count, busy = seats.filter { $0.dot == .spinner }.count
        return (["\(seats.count)"] + (needs > 0 ? ["\(needs) Waiting"] : []) + (busy > 0 ? ["\(busy) Busy"] : [])).joined(separator: ", ")
    }

    private var faces: some View {
        ScrollView(.horizontal) {
            HStack(spacing: Theme.Space.m) {
                ForEach(seats) { seat in
                    Button { open(seat.handle) } label: {
                        RoomFaceView(seat: seat, handle: seat.handle, side: 28)
                            .overlay(alignment: .bottomTrailing) { RoomSeatDot(mark: seat.dot).offset(x: 3, y: 3) }
                            .padding(3)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("@\(seat.handle)，\(seat.state?.word(in: look) ?? "Ended")")
                }
            }
            .padding(.leading, Theme.Space.xs)
            .padding(.trailing, Theme.Space.l)
            .padding(.vertical, 6)
        }
        .scrollIndicators(.hidden)
    }
}

/// A member's state as the dot on its face: amber what needs the user, red what went wrong, the working colour while it
/// works, green ready; hollow once ended. A ring of the page around it keeps it off the face.
struct RoomSeatDot: View {
    let mark: SeatState.Mark
    @Environment(\.interfaceLook) private var look

    var body: some View {
        let side: CGFloat = look.isClassic ? 10 : 8
        Group {
            if look.isClassic {
                Circle().fill(color).overlay { if mark == .ended { Circle().strokeBorder(Theme.inkDim, lineWidth: 1.5).background(Circle().fill(Theme.base)) } }
            } else {
                Rectangle().fill(color).overlay { if mark == .ended { Rectangle().strokeBorder(Theme.inkDim, lineWidth: 1.5).background(Rectangle().fill(Theme.base)) } }
            }
        }
        .frame(width: side, height: side)
        .padding(look.isClassic ? 2 : 1.5)
        .background { if look.isClassic { Circle().fill(Theme.base) } else { Rectangle().fill(Theme.base) } }
        .accessibilityHidden(true)
    }

    private var color: Color {
        switch mark {
        case .spinner: Theme.busy
        case .amber: Theme.waiting
        case .ready: Theme.done
        case .red: Theme.failed
        case .held: Theme.secondaryInk
        case .ended: Theme.base
        }
    }
}

/// The members answering now at the timeline's end, laid as a message is: each one's face and a bubble of hopping dots.
/// A face opens its member's card as a message's does (lead #2443); with VoiceOver each row is that face's button.
struct RoomTypingRows: View {
    let seats: [RoomSeat]
    let openCard: (String) -> Void
    @Environment(\.interfaceLook) private var look
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let classic = look.isClassic
        VStack(alignment: .leading, spacing: 6) {
            ForEach(seats) { seat in
                HStack(alignment: .center, spacing: 10) {
                    Button { openCard(seat.handle) } label: { RoomFaceView(seat: seat, handle: seat.handle, side: 30) }
                        .buttonStyle(.plain)
                        .accessibilityLabel(RoomTyping.face(seat.handle))
                    TypingDots()
                        .padding(.horizontal, 12).padding(.vertical, 10)
                        .background {
                            if classic { RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous).fill(Theme.panel) } else { Rectangle().fill(Theme.panel) }
                        }
                        .accessibilityHidden(true)
                }
                .padding(.horizontal, 14)
                .transition(reduceMotion ? .opacity : .asymmetric(insertion: .opacity.combined(with: .offset(y: 6)), removal: .opacity.combined(with: .scale(scale: 0.9, anchor: .leading))))
            }
        }
        .padding(.top, seats.isEmpty ? 0 : 8)
        .animation(.easeOut(duration: 0.25), value: seats.map(\.handle))
    }
}

/// Three dots hopping one after another, as a chat's "typing…" (round in the classic look, square in the pixel one);
/// still where motion is turned down or the app is away.
struct TypingDots: View {
    var dot: CGFloat = 6
    var color: Color = Theme.secondaryInk
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var phase
    @Environment(\.interfaceLook) private var look

    var body: some View {
        if reduceMotion || phase != .active {
            dots(at: nil)
        } else {
            TimelineView(.animation) { t in dots(at: t.date.timeIntervalSinceReferenceDate) }
        }
    }

    /// One hop every 1.2 s, each dot 0.15 s after the one before; lifted and full while it hops, low and faint after.
    private func dots(at time: Double?) -> some View {
        HStack(spacing: dot * 0.7) {
            ForEach(0..<3, id: \.self) { i in
                let lift = time.map { Self.lift(($0 - Double(i) * 0.15).truncatingRemainder(dividingBy: 1.2) / 1.2) } ?? 0.5
                Group {
                    if look.isClassic { Circle().fill(color) } else { Rectangle().fill(color) }
                }
                .frame(width: dot, height: dot)
                .opacity(0.4 + 0.6 * lift)
                .offset(y: -dot * 0.8 * lift)
            }
        }
        .frame(height: dot * 2)
    }

    /// 0…1 over a cycle: up and down in its first 60 %, at rest after.
    static func lift(_ phase: Double) -> Double {
        let p = phase < 0 ? phase + 1 : phase
        guard p < 0.6 else { return 0 }
        return sin(p / 0.6 * .pi)
    }
}
