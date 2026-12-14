import AgentSwitchKit
import Foundation
import UserNotifications

/// Notifications the phone posts itself (docs/app-v0.md §5 “通知”, 2026-11-11): a terminal that newly waits for you,
/// a terminal whose turn ended. There were none at all before — only the Live Activity — so nothing ever came, with
/// the app open or not (user: 就算我开着app 也不会给我推送通知).
///
/// Local ones: the app posts them when it learns of the change, which it does while it runs — in front, and for the
/// short while iOS lets it go on behind. With the app closed nothing is learnt here: the Mac pushes them, through its
/// relay (push-v2-plan.md; the notification extension opens them), and while it does the app does not post them too.
///
/// Shown as a banner with the app in front too (`willPresent`) — not one about the terminal or the room on screen;
/// tapping one opens its terminal or its room.
final class Notifier: NSObject, UNUserNotificationCenterDelegate, @unchecked Sendable {
    static let terminalKey = "terminal"
    /// A notification was tapped: its terminal's id.
    var opened: (@MainActor (String) -> Void)?
    static let roomKey = "room"
    /// A room's notification was tapped (等你处理): the room, and where in it — a task, a message, a member's card.
    var openedRoom: (@MainActor (_ room: String, _ topic: Int?, _ seq: Int?, _ card: String?) -> Void)?
    /// A pushed notification of another paired Mac than the current one was tapped (its `mac`, lead #1662): that
    /// Mac made the current one first; true when it was.
    var openedOnMac: (@MainActor (String) -> Bool)?
    /// The terminal and the room on screen with the app in front: nothing about them pops up.
    var onScreen: (@MainActor () -> (terminal: String?, room: String?))?
    private let center: UNUserNotificationCenter?

    override init() {
        // No notification centre in a test host or a preview without a bundle.
        center = Bundle.main.bundleIdentifier == nil ? nil : .current()
        super.init()
        center?.delegate = self
    }

    /// Asked once, the first time there is something to say (the system remembers the answer).
    private func allowed() async -> Bool {
        guard let center else { return false }
        #if DEBUG
        // The sample screens (`-uiDemo YES`) never ask: the system's question would stand over the picture.
        if UserDefaults.standard.bool(forKey: "uiDemo") { return false }
        // Quiet notifications without the system's question, for a push tried in the simulator: `-notifyQuietly YES`.
        if UserDefaults.standard.bool(forKey: "notifyQuietly") {
            return (try? await center.requestAuthorization(options: [.alert, .sound, .provisional])) ?? false
        }
        #endif
        let settings = await center.notificationSettings()
        switch settings.authorizationStatus {
        case .authorized, .provisional, .ephemeral: return true
        case .notDetermined: return (try? await center.requestAuthorization(options: [.alert, .sound, .badge])) ?? false
        default: return false
        }
    }

    /// The system's question is put now, not at the first thing to say (a terminal's page was opened).
    func prepare() { Task { _ = await allowed() } }

    /// One notification about terminal `id`; a later one about the same terminal takes its place.
    func post(terminal id: String, title: String, body: String) {
        Task {
            guard await allowed(), let center else { return }
            let content = UNMutableNotificationContent()
            content.title = title
            content.body = body
            content.sound = .default
            content.userInfo = [Self.terminalKey: id]
            content.threadIdentifier = id
            try? await center.add(UNNotificationRequest(identifier: "terminal:\(id)", content: content, trigger: nil))
        }
    }

    /// Something in a room newly waits on the user (等你处理): `id` its identity — one notification for each, kept
    /// until another of the same takes its place.
    func post(room: String, id: String, title: String, body: String, topic: Int?, seq: Int?, card: String?) {
        Task {
            guard await allowed(), let center else { return }
            let content = UNMutableNotificationContent()
            content.title = title
            content.body = body
            content.sound = .default
            var info: [String: Any] = [Self.roomKey: room]
            if let topic { info["topic"] = topic }
            if let seq { info["seq"] = seq }
            if let card { info["card"] = card }
            content.userInfo = info
            content.threadIdentifier = "room:\(room)"
            try? await center.add(UNNotificationRequest(identifier: "room:\(id)", content: content, trigger: nil))
        }
    }

    /// What was said about terminal `id` is taken back (it is on screen now).
    func clear(terminal id: String) {
        center?.removeDeliveredNotifications(withIdentifiers: ["terminal:\(id)"])
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        let info = notification.request.content.userInfo
        if let onScreen {
            let shown = await MainActor.run { onScreen() }
            if let terminal = info[Self.terminalKey] as? String, terminal == shown.terminal { return [] }
            if let room = info[Self.roomKey] as? String, room == shown.room { return [] }
        }
        return [.banner, .list, .sound]
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        let info = response.notification.request.content.userInfo
        if let mac = info["mac"] as? String {
            let switched = await MainActor.run { openedOnMac?(mac) ?? false }
            // Its connection begun and its pages let go before the terminal or the room is opened there.
            if switched { try? await Task.sleep(for: .milliseconds(800)) }
        }
        if let room = info[Self.roomKey] as? String {
            let topic = info["topic"] as? Int, seq = info["seq"] as? Int, card = info["card"] as? String
            await MainActor.run { openedRoom?(room, topic, seq, card) }
            return
        }
        guard let id = info[Self.terminalKey] as? String else { return }
        await MainActor.run { opened?(id) }
    }
}
