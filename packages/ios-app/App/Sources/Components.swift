import AgentSwitchKit
import SwiftUI
import UIKit

/// The connection line, on top of the lists and under the room's and the terminal's title (lead #2490, plan 1; the
/// same words on Android): Waiting for Network, Connecting, Updating — each only once the trouble has lasted a second,
/// gone the moment it is over (ConnectionLine) — and Mac Not Found, Unpaired, a certificate changed, at once. Normal
/// and Slow say nothing here (Settings › Mac says how it goes). The phone keeps trying by itself; Retry only does it
/// now.
struct ConnectionBanner: View {
    @Environment(AppModel.self) private var model
    /// The page shows what was kept from an earlier run, from then (ResponseCache): said after the state.
    var kept: Date? = nil

    private func said(_ phase: ConnectionPhase) -> String {
        guard let kept else { return phase.text }
        return "\(phase.text) · Saved \(kept.formatted(Calendar.current.isDateInToday(kept) ? .dateTime.hour().minute() : .dateTime.month().day().hour().minute()))"
    }

    var body: some View {
        if let phase = model.connectionLine { line(phase) }
    }

    @ViewBuilder
    private func line(_ phase: ConnectionPhase) -> some View {
        switch phase {
        case .connected, .slow:
            EmptyView()
        case .waitingForNetwork:
            // Nothing is being tried: a still mark that says no network, not a spinner (lead #2527; Android's is the same
            // mark, Material's WifiOff). The system's in both looks: a slashed fan drawn in pixels this small reads as noise.
            HStack(spacing: 6) {
                LookGlyph(icon: .wifiSlash, symbol: "wifi.slash", size: 11, tier: .inline)
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                Text(said(phase)).mono(12).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        case .connecting, .updating:
            HStack(spacing: 6) {
                BrailleSpinner(color: .secondary)
                Text(said(phase)).mono(12).foregroundStyle(.secondary)
            }
            // As wide as the page, like the other lines: alone in a scroll view this one line made the whole list as
            // narrow as itself, a grey band down the middle of the Terminals tab (2026-11-11, user: 这是个啥玩意).
            .frame(maxWidth: .infinity, alignment: .leading)
        case .lost:
            VStack(alignment: .leading, spacing: Theme.Space.xs) {
                HStack(spacing: 6) {
                    PixelSprite(rows: PixelArt.square, pixel: 2, color: Theme.waiting)
                    Text(said(phase)).mono(12).foregroundStyle(Theme.waiting)
                    Spacer()
                    Button("Retry") { model.reconnect() }.mono(12)
                }
                Text("Mac 可能处于睡眠状态或已离线。请查看 Settings › Mac › Troubleshooting。").font(.footnote).foregroundStyle(.secondary)
            }
        case .unpaired:
            HStack(spacing: 6) {
                PixelSprite(rows: PixelArt.square, pixel: 2, color: Theme.failed)
                Text(said(phase)).mono(12).foregroundStyle(Theme.failed)
                Spacer()
                Button("Pair Again") { model.pairAgain() }.mono(12)
            }
        case .certificateChanged:
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                PixelSprite(rows: PixelArt.square, pixel: 2, color: Theme.failed)
                Text("Mac 的证书与配对时不一致，已拒绝连接。").font(.footnote).foregroundStyle(Theme.failed)
            }
        }
    }
}

/// Dismissable error line.
struct ErrorText: View {
    @Binding var message: String?

    var body: some View {
        if let message {
            HStack(alignment: .top) {
                PixelSprite(rows: PixelArt.square, pixel: 2, color: Theme.failed).padding(.top, 4)
                Text(message).font(.footnote)
                Spacer()
                Button { self.message = nil } label: { LookGlyph(glyph: "×", symbol: "xmark", size: 15) }
                    .buttonStyle(.plain).foregroundStyle(.secondary)
                    .accessibilityLabel("close")
            }
        }
    }
}

enum Keyboard {
    /// Before a push or a sheet: a text field that is still first responder gets its focus back when the home screen
    /// returns, and the keyboard then comes up mid-transition with the input bar left underneath it.
    @MainActor
    static func dismiss() {
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
    }
}

enum Clipboard {
    static func pastedText() -> String? { UIPasteboard.general.string }
}

extension Date {
    /// Now · 3m ago · Today 14:20 · Yesterday 14:20 · 9/24 (docs/ui-v0.md §7.2.7, as on the Mac).
    var relative: String {
        let seconds = Date().timeIntervalSince(self)
        if seconds < 60 { return "Now" }
        if seconds < 3600 { return "\(Int(seconds / 60))m ago" }
        let calendar = Calendar.current
        let time = formatted(.dateTime.hour(.twoDigits(amPM: .omitted)).minute(.twoDigits))
        if calendar.isDateInToday(self) { return "Today \(time)" }
        if calendar.isDateInYesterday(self) { return "Yesterday \(time)" }
        let parts = calendar.dateComponents([.month, .day], from: self)
        return "\(parts.month ?? 0)/\(parts.day ?? 0)"
    }
}
