import AgentSwitchKit
import SwiftUI

// A member's turn on its card (#1045, as the Mac's thinking sheet, user #350: 这里有没有办法显示一个快捷的入口看思考过程，
// 然后网络失败的时候点一下重试): what it was last asked and all it did after — what it thought, the steps it took, what
// it said — and what it is at now, read again every two seconds while the card is up. A turn that failed says so, with
// Retry. On the card it is a few lines; tapped, its terminal's own page opens over the card, in the room (user #1522:
// every step in one row of the card's form could be neither tapped into nor scrolled to its end; #1525: a permission
// it waits for is answered there).

/// The card's This Turn: what it was last asked, the last thing it did, what it is doing now, and what waits for you.
struct SeatTurnSection: View {
    let model: RoomPageModel
    let seat: RoomSeat
    @Environment(AppModel.self) private var app
    /// Its last turn as read, with the session it is of (`TurnRead`): never shown under another session's terminal.
    @State private var read: TurnRead?
    @State private var info: TerminalInfo?
    @State private var problem: String?
    /// The last reading again failed: what is shown is from before (review #1205).
    @State private var stale: String?
    /// What became of the last Retry pressed here, when nothing went.
    @State private var said: String?

    /// The failure shown, as Retry would be pressed on it: its Mac, terminal, session and time (nil: not known well
    /// enough to press on).
    private var failureKey: RetryLedger.Key? {
        guard let terminal = seat.terminal, let at = seat.failedAt, let info, info.id == terminal, let session = info.agentSessionId else { return nil }
        return RetryLedger.Key(mac: model.mac, failure: RoomTurn.Failure(terminal: terminal, session: session, at: at))
    }

    /// What became of a Retry on this failure, from this card or an earlier one (review #1238): pressed once, not again.
    private var pressed: RetryLedger.State? { failureKey.flatMap { app.rooms.retries.state($0) } }

    private var pressedSays: String? {
        switch pressed {
        case .unsure: "未能确认 continue 是否已发送，请先打开终端查看。"
        case .sent: "已发送 continue。"
        case .sending, nil: said
        }
    }

    /// The turn read, while it is of the session its terminal is in now.
    private var shown: TurnRead? {
        guard let read, let info, read.isOf(harness: info.harness, session: info.agentSessionId) else { return nil }
        return read
    }
    private var turn: [RecordItem] { shown?.items ?? [] }
    private var working: Bool { info?.status == .working }
    /// The Mac's turn (`MacTurn`) when the card came up: once another Mac is chosen — or this one paired again —
    /// nothing more is read or sent from this card (review #1204).
    @State private var ticket: Int?

    private func live(_ ticket: Int?) -> Bool {
        guard let ticket else { return false }
        return app.rooms.turn.isNow(ticket) && app.profile?.fingerprint == model.mac
    }

    /// The connection to the Mac the card came up on; nil once that is not the one.
    private var api: AgentSwitchAPI? { live(ticket) ? app.api : nil }

    /// Retry can go: the Mac is still the one (the sample screens: shown as it would be, nothing sent).
    private var reachable: Bool {
        #if DEBUG
        if DemoRooms.isDemo { return true }
        #endif
        return api != nil
    }

    /// Its terminal as last read (or as the list has it), while the Mac is the one the card came up on: its own page
    /// opens from here (user #1522, #1525).
    private var terminal: TerminalInfo? {
        guard reachable, let id = seat.terminal else { return nil }
        if let info, info.id == id { return info }
        return app.terminals.terminals.first { $0.id == id }
    }

    /// What waits for the user in its terminal (a permission, a question), as last read.
    private var asks: [TerminalPermission] {
        guard let info, info.id == seat.terminal else { return [] }
        return info.permissions
    }

    var body: some View {
        Section {
            if let line = seat.failedLine, seat.state != .exited {
                FailedTurnRow(line: line, said: pressedSays, busy: failureKey == nil || pressed != nil || !reachable) { retry() }
            }
            // Waiting for the user: said first, answered at the end of its terminal's page (user #1525: 群里不能批准权限).
            if let first = asks.first {
                opening { AsksRow(permission: first, more: asks.count - 1) }
            }
            // The turn in a few lines; the whole of it is its terminal's page, pushed here (user #1522: one row of a
            // form holding every step could be neither tapped into nor scrolled to its end).
            opening { preview }
        } header: {
            SectionLabel("This Turn")
        }
        // Bound to the Mac the room was opened on: another chosen ends the reading, it does not move to that one.
        .task(id: seat.terminal) { await follow() }
        .onChange(of: seat.failedAt) { said = nil }
    }

    /// `continue` typed into its terminal — only if, read again just before, it is still the failure Retry was
    /// pressed on: the same terminal and session, at rest, the room still saying that failure; and the Mac still the
    /// one (review #1204). Otherwise nothing goes and the card shows what is there now.
    private func retry() {
        // Pressed on what the card has read: its terminal as it was, the failure the room said — both known, and not
        // pressed on before (here or on a card opened earlier).
        guard let api, let ticket, let key = failureKey, app.rooms.retries.begin(key) else { return }
        let failure = key.failure
        let terminal = failure.terminal
        let handle = seat.handle
        let room = model.id
        said = nil
        Task {
            guard live(ticket) else { app.rooms.retries.end(key, nil); return }
            // Past this, `continue` may have reached it even if no answer came back.
            var sending = false
            do {
                // The room and the terminal as the Mac says them now — this reading's own, not the page's copy, which
                // another reading may have left behind (review #1216). Either not read: nothing goes.
                guard let fresh = try await api.room(room, etag: nil)?.room else { throw RetryNotRead() }
                guard live(ticket) else { app.rooms.retries.end(key, nil); return }
                let now = try await api.terminal(terminal)
                guard live(ticket) else { app.rooms.retries.end(key, nil); return }
                info = now
                guard RoomTurn.mayRetry(failure, seat: fresh.seat(handle), terminal: now) else {
                    app.rooms.retries.end(key, nil)
                    said = "它已经不在这次出错的状态了，没有发送。"
                    return
                }
                sending = true
                _ = try await api.sendTerminalInput(terminal, text: RoomTurn.retry, sealed: false)
                app.rooms.retries.end(key, .sent)
                guard live(ticket) else { return }
                await model.refresh(api)
            } catch {
                // A send with no answer may still have gone: kept as such, so this failure is not pressed on again —
                // its terminal is where to look (review #1230, #1238). Nothing went: free again.
                app.rooms.retries.end(key, sending ? .unsure : nil)
                guard live(ticket) else { return }
                if !sending { said = "没重试：读不到它现在的状态（\(error.localizedDescription)）。" }
            }
        }
    }

    private struct RetryNotRead: LocalizedError { var errorDescription: String? { "群没有读到" } }

    /// A row that opens its terminal's page — the simple view the Terminals tab opens, with its permissions, questions
    /// and reply box — over the card; as it is when there is no terminal here to open.
    @ViewBuilder private func opening<Label: View>(@ViewBuilder _ label: () -> Label) -> some View {
        if let terminal {
            NavigationLink { TerminalPage(terminal: terminal) } label: { label() }
        } else {
            label()
        }
    }

    /// The turn in a few lines: what it was asked, the last thing it did or said, what it is at now.
    private var preview: some View {
        VStack(alignment: .leading, spacing: Theme.Space.s) {
            if let problem {
                Text(problem).font(.footnote).foregroundStyle(Theme.failed)
            } else if shown == nil {
                BrailleSpinner().frame(maxWidth: .infinity, alignment: .center)
            } else if turn.isEmpty {
                Text("它还没有做过什么。").font(.footnote).foregroundStyle(.secondary)
            }
            if let stale { Text(stale).font(.footnote).foregroundStyle(Theme.waiting).fixedSize(horizontal: false, vertical: true) }
            if let asked = turn.first(where: { $0.kind == .user }), !asked.text.isEmpty {
                Text(Self.flat(asked.text)).font(.subheadline).foregroundStyle(Theme.ink).lineLimit(2)
            }
            if let last = turn.last(where: { $0.kind == .answer || $0.kind == .work }) {
                if last.kind == .work {
                    Text(RecordDisplay.summary(last, running: working && last.id == turn.last?.id)).mono(12).foregroundStyle(.secondary).lineLimit(1)
                } else {
                    Text(Self.flat(last.text)).font(.footnote).foregroundStyle(Theme.secondaryInk).lineLimit(3)
                }
            }
            now
            if terminal != nil, shown != nil {
                Text(turn.count > 2 ? "这一轮共 \(turn.count) 项 · 点开看全部" : "点开看它的终端").mono(11).foregroundStyle(.tertiary)
            }
        }
        .padding(.vertical, Theme.Space.xs)
    }

    /// Text on one line: a few lines of a preview are not the place for its breaks.
    private static func flat(_ text: String) -> String {
        text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.joined(separator: " ")
    }

    /// What it is at now: trying its service again, compacting, or the tool in hand — nothing once it has stopped.
    @ViewBuilder private var now: some View {
        if let info, working {
            if seat.compacting && info.retry == nil {
                HStack(spacing: 7) {
                    BrailleSpinner()
                    Text("正在压缩上下文…").font(.footnote).foregroundStyle(Theme.secondaryInk)
                }
            } else {
                NowLine(activity: info.activity, subagents: info.subagents,
                        since: info.statusSince.map { Date(timeIntervalSince1970: TimeInterval($0) / 1000) }, progress: info.progress, retry: info.retry)
            }
        }
    }

    /// Read again every two seconds while the card is up; what came back for another Mac, or another terminal, is
    /// not kept.
    private func follow() async {
        read = nil
        info = nil
        problem = nil
        stale = nil
        #if DEBUG
        if DemoRooms.isDemo {
            if let demo = DemoRooms.turn(seat.handle) {
                info = demo.info
                read = TurnRead(harness: demo.info.harness, session: demo.record.session.sessionId, items: RoomTurn.last(demo.record.items), cut: false)
            }
            return
        }
        #endif
        guard let id = seat.terminal else { problem = "它在这个节点上没有终端。"; return }
        // The Mac the card came up on: once it is not the one any more, reading stops.
        if ticket == nil, app.profile?.fingerprint == model.mac { ticket = app.rooms.turn.ticket }
        let ticket = self.ticket ?? (app.profile?.fingerprint == model.mac ? app.rooms.turn.ticket : nil)
        guard let ticket, live(ticket), let api = app.api else { return }
        while !Task.isCancelled, live(ticket) {
            do {
                let now = try await api.terminal(id)
                guard !Task.isCancelled, live(ticket) else { return }
                info = now
                // Another session in the terminal (a /resume): the other's turn goes at once, before this one is read.
                if let read, !read.isOf(harness: now.harness, session: now.agentSessionId) { self.read = nil; stale = nil }
                if let session = now.agentSessionId {
                    let fresh = try await api.lastTurn(harness: now.harness, session: session, previous: read)
                    guard !Task.isCancelled, live(ticket) else { return }
                    // Kept only while its terminal is still in that session.
                    if info?.agentSessionId == session {
                        read = fresh
                        problem = nil
                        stale = nil
                    }
                } else {
                    problem = "它的会话还没开始。"
                    stale = nil
                }
            } catch {
                if !Task.isCancelled, live(ticket) {
                    if shown == nil { problem = error.localizedDescription } else { stale = "刷新失败，显示的是上次读到的：\(error.localizedDescription)" }
                }
            }
            try? await Task.sleep(for: .seconds(2))
        }
    }
}

/// Its last turn ended on an error: what the error said, and Retry.
private struct FailedTurnRow: View {
    let line: String
    /// What became of the last Retry, when it did not go.
    let said: String?
    let busy: Bool
    let retry: () -> Void
    @Environment(\.interfaceLook) private var look

    var body: some View {
        HStack(alignment: .center, spacing: Theme.Space.m) {
            VStack(alignment: .leading, spacing: 2) {
                Text("上一轮出错结束").font(.system(size: 14, weight: .semibold, design: look.isClassic ? .default : .monospaced)).foregroundStyle(Theme.failed)
                if !line.isEmpty { Text(line).font(.footnote).foregroundStyle(Theme.ink).lineLimit(3).fixedSize(horizontal: false, vertical: true) }
                if let said { Text(said).font(.footnote).foregroundStyle(Theme.waiting).fixedSize(horizontal: false, vertical: true) }
            }
            Spacer(minLength: Theme.Space.s)
            Button(action: retry) { Text("Retry") }
                .buttonStyle(SquareButtonStyle(prominent: true, expand: false))
                .disabled(busy)
                .accessibilityHint("让它接着做：在它的终端里发一句 continue。")
        }
    }
}

/// Its terminal waits for the user (user #1525): what it asks, on its terminal's page to be answered — allowed or denied,
/// or the question's picks.
private struct AsksRow: View {
    let permission: TerminalPermission
    /// How many more wait after it.
    let more: Int
    @Environment(\.interfaceLook) private var look

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(permission.isQuestion ? "等你回答" : "等你确认权限")
                .font(.system(size: 14, weight: .semibold, design: look.isClassic ? .default : .monospaced)).foregroundStyle(Theme.waiting)
            if !permission.summary.isEmpty {
                Text(permission.summary).font(.footnote).foregroundStyle(Theme.ink).lineLimit(3)
            }
            Text(more > 0 ? "还有 \(more) 个 · 点开处理" : "点开处理").mono(11).foregroundStyle(.tertiary)
        }
        .padding(.vertical, Theme.Space.xs)
        .accessibilityElement(children: .combine)
    }
}
