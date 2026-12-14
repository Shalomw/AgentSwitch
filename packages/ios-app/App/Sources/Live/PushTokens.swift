import Foundation
import Observation
import os
import UIKit

/// What Apple's push service knows this phone by (apns-push-plan.md, user #1416): the device's token, for the Mac's
/// alerts; the Live Activity's own, for the Mac's updates of the card; and the start token, for starting a card while
/// the app is not running (iOS 17.2 on). Only in a build that may receive pushes (a paid team's: `aps-environment`,
/// with `AgentSwitchPushEnvironment` in Info.plist saying which of Apple's services it is on); a free team's build
/// has none, and the card and the notifications go on as the app updates them itself.
///
/// The tokens are kept here, in memory, and never written to the log; handing them to the Mac (`POST /push/register`)
/// comes next, once its address and fields are settled (#1449).
@MainActor @Observable
final class PushTokens {
    private static let log = Logger(subsystem: "com.agentswitch.ios", category: "push")

    /// The Live Activity's token: for which activity.
    struct ActivityToken: Equatable, Sendable {
        let id: String
        let token: String
    }

    /// `sandbox` or `production`, as the build says; nil where it may not receive pushes.
    nonisolated static let environment: String? = {
        guard let value = Bundle.main.object(forInfoDictionaryKey: "AgentSwitchPushEnvironment") as? String,
              value == "sandbox" || value == "production" else { return nil }
        return value
    }()

    nonisolated static var enabled: Bool { environment != nil }

    private(set) var device: String?
    private(set) var start: String?
    private(set) var activity: ActivityToken?
    /// One of them changed: told to the Mac (next).
    @ObservationIgnored var changed: (() -> Void)?

    /// Asks for the device's token (no question to the user: alerts are asked for by the Notifier).
    func register() {
        guard Self.enabled else { return }
        #if DEBUG
        if UserDefaults.standard.bool(forKey: "uiDemo") { return }
        #endif
        UIApplication.shared.registerForRemoteNotifications()
        Self.log.notice("device token asked for (\(Self.environment ?? "", privacy: .public))")
    }

    func received(device data: Data) {
        let hex = Self.hex(data)
        guard hex != device else { return }
        device = hex
        Self.log.notice("device token received")
        changed?()
    }

    func failed(_ error: Error) {
        Self.log.error("no device token: \(error.localizedDescription, privacy: .public)")
    }

    func received(start data: Data) {
        let hex = Self.hex(data)
        guard hex != start else { return }
        start = hex
        Self.log.notice("push-to-start token received")
        changed?()
    }

    /// The activity's token, or nil once it has ended.
    func received(activity id: String, token data: Data?) {
        let now = data.map { ActivityToken(id: id, token: Self.hex($0)) }
        if now == nil, activity?.id != id { return }   // another activity ended
        guard now != activity else { return }
        activity = now
        Self.log.notice("activity token \(now == nil ? "gone" : "received", privacy: .public)")
        changed?()
    }

    nonisolated static func hex(_ data: Data) -> String { data.map { String(format: "%02x", $0) }.joined() }
}

/// The device's token comes to the app's delegate.
@MainActor
final class AppDelegate: NSObject, UIApplicationDelegate {
    var push: PushTokens?

    func application(_ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
        push?.received(device: deviceToken)
    }

    func application(_ application: UIApplication, didFailToRegisterForRemoteNotificationsWithError error: Error) {
        push?.failed(error)
    }
}
