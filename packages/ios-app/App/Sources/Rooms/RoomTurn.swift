import AgentSwitchKit
import SwiftUI

// A member's turn on its card (#1045, as the Mac's thinking sheet, user #350: 这里有没有办法显示一个快捷的入口看思考过程，
// 然后网络失败的时候点一下重试): what it was last asked and all it did after — what it thought, the steps it took, what
// it said — and what it is at now, read again every two seconds while the card is up. A turn that failed says so, with
// Retry.

/// The card's This Turn: its session's record from the last thing it was asked, then what it is doing now.
struct SeatTurnSection: View {
    let seat: RoomSeat
    /// Retry pressed: `continue` typed into its terminal.
    let retry: () -> Void
    let busy: Bool
    @Environment(AppModel.self) private var app
    @State private var record: SessionRecord?
    @State private var info: TerminalInfo?
    @State private var problem: String?

    private var turn: [RecordItem] { RoomTurn.last(record?.items ?? []) }
    private var working: Bool { info?.status == .working }

    var body: some View {
        Section {
            if let line = seat.failedLine, seat.state != .exited { FailedTurnRow(line: line, busy: busy, retry: retry) }
            VStack(alignment: .leading, spacing: Theme.Space.m) {
                if let problem {
                    Text(problem).font(.footnote).foregroundStyle(Theme.failed)
                } else if record == nil {
                    BrailleSpinner().frame(maxWidth: .infinity, alignment: .center)
                } else if turn.isEmpty {
                    Text("它还没有做过什么。").font(.footnote).foregroundStyle(.secondary)
                }
                let running = working ? turn.last(where: { $0.kind == .work })?.id : nil
                ForEach(turn) { item in
                    RecordItemRow(item: item, verbose: true, running: item.id == running, pictures: source)
                }
                now
            }
            .padding(.vertical, Theme.Space.xs)
        } header: {
            SectionLabel("This Turn")
        }
        .task(id: Follow(terminal: seat.terminal, mac: app.profile?.fingerprint)) { await follow() }
    }

    private var source: RecordPictureSource? {
        guard let info, let session = info.agentSessionId else { return nil }
        return RecordPictureSource(harness: info.harness, session: session)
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

    private struct Follow: Equatable { let terminal: String?; let mac: String? }

    /// Read again every two seconds while the card is up; what came back for another Mac, or another terminal, is
    /// not kept.
    private func follow() async {
        record = nil
        info = nil
        problem = nil
        #if DEBUG
        if DemoRooms.isDemo {
            if let demo = DemoRooms.turn(seat.handle) { info = demo.info; record = demo.record }
            return
        }
        #endif
        guard let id = seat.terminal else { problem = "它在这个节点上没有终端。"; return }
        let mac = app.profile?.fingerprint
        while !Task.isCancelled {
            guard let api = app.api, app.profile?.fingerprint == mac else { return }
            do {
                let now = try await api.terminal(id)
                guard !Task.isCancelled, app.profile?.fingerprint == mac else { return }
                info = now
                if let session = now.agentSessionId {
                    let read = try await api.sessionRecord(harness: now.harness, id: session, limit: 40)
                    guard !Task.isCancelled, app.profile?.fingerprint == mac else { return }
                    record = read
                    problem = nil
                } else if record == nil {
                    problem = "它的会话还没开始。"
                }
            } catch {
                if !Task.isCancelled, record == nil { problem = error.localizedDescription }
            }
            try? await Task.sleep(for: .seconds(2))
        }
    }
}

/// Its last turn ended on an error: what the error said, and Retry.
private struct FailedTurnRow: View {
    let line: String
    let busy: Bool
    let retry: () -> Void
    @Environment(\.interfaceLook) private var look

    var body: some View {
        HStack(alignment: .center, spacing: Theme.Space.m) {
            VStack(alignment: .leading, spacing: 2) {
                Text("上一轮出错结束").font(.system(size: 14, weight: .semibold, design: look.isClassic ? .default : .monospaced)).foregroundStyle(Theme.failed)
                if !line.isEmpty { Text(line).font(.footnote).foregroundStyle(Theme.ink).lineLimit(3).fixedSize(horizontal: false, vertical: true) }
            }
            Spacer(minLength: Theme.Space.s)
            Button(action: retry) { Text("Retry") }
                .buttonStyle(SquareButtonStyle(prominent: true, expand: false))
                .disabled(busy)
                .accessibilityHint("让它接着做：在它的终端里发一句 continue。")
        }
    }
}
