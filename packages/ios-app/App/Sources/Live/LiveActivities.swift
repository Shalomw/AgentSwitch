import ActivityKit
import AgentSwitchKit
import AgentSwitchLive
import Foundation
import os

/// The one summary Live Activity (assistant-v0 §4) — lock screen and Dynamic Island — kept by the app while it runs:
/// started when a terminal is at work or waits for you, updated when the summary changes, and gone once none is. Once
/// iOS suspends the app the activity keeps its last state, its clocks keep counting, and after `staleAfter` it says to
/// open the app — unless the Mac pushes to it: in a build that may receive pushes (`PushTokens.enabled`) it is started
/// with a push token, and its token and the start token are handed on (`tokens`, `startToken`) for the Mac.
///
/// Not on the main actor: ActivityKit's `Activity` values are not Sendable, so they are fetched and used in the same
/// nonisolated call and never handed across an isolation boundary. The one piece of state is behind a lock.
final class LiveActivities: @unchecked Sendable {
    private static let log = Logger(subsystem: "com.agentswitch.ios", category: "live")
    static let staleAfter: TimeInterval = 10 * 60
    private static let enabledKey = "liveActivities"

    private let lock = NSLock()
    /// The state last handed to ActivityKit: an unchanged summary is not sent again.
    private var shownState: LiveState?
    private var shown: LiveState? {
        get { lock.lock(); defer { lock.unlock() }; return shownState }
        set { lock.lock(); shownState = newValue; lock.unlock() }
    }
    /// The activity the state last went to: another one is sent it though it is unchanged.
    private var shownTo: String?
    /// Which card is kept, and how long it has had nothing to show (`LiveCardKeeping`).
    private var keeping = LiveCardKeeping()
    /// The activities whose token is being watched.
    private var watching: Set<String> = []
    private var tokenSink: (@Sendable (_ activity: String, _ token: Data?) -> Void)?
    private var startSink: (@Sendable (Data) -> Void)?

    /// An activity's push token as it comes and changes; nil once it has ended.
    var tokens: (@Sendable (_ activity: String, _ token: Data?) -> Void)? {
        get { lock.lock(); defer { lock.unlock() }; return tokenSink }
        set { lock.lock(); tokenSink = newValue; lock.unlock() }
    }
    /// The start token (iOS 17.2 on), as it comes and changes.
    var startToken: (@Sendable (Data) -> Void)? {
        get { lock.lock(); defer { lock.unlock() }; return startSink }
        set { lock.lock(); startSink = newValue; lock.unlock() }
    }

    /// Settings › 提示与朗读 › 实时活动. Off ends what is showing.
    var enabled: Bool {
        get { UserDefaults.standard.object(forKey: Self.enabledKey) as? Bool ?? true }
        set {
            UserDefaults.standard.set(newValue, forKey: Self.enabledKey)
            if !newValue { Task { await self.endAll() } }
        }
    }

    /// Whether iOS lets this app show Live Activities (the user can turn them off per app).
    var allowed: Bool { ActivityAuthorizationInfo().areActivitiesEnabled }

    /// The cards on show, by id.
    var cardIDs: [String] { Self.onShow().map(\.id) }

    /// What each card on show says now — the Mac's pushes included.
    var states: [LiveState] { Self.onShow().map(\.content.state) }

    private static func onShow() -> [Activity<AgentActivityAttributes>] {
        Activity<AgentActivityAttributes>.activities.filter { $0.activityState == .active || $0.activityState == .stale }
    }

    /// What the island says as it expands for a room's message (an update's alert: shown while the phone is in use,
    /// on a lit lock screen as a banner).
    struct Alert: Sendable {
        let title: String
        let body: String
    }

    /// Who keeps the card now: the card the Mac said it keeps (its id), and whether the app is behind — the card the Mac
    /// keeps is then the Mac's alone to update and end (lead #2160).
    struct Owner: Sendable {
        let kept: String?
        let behind: Bool
    }

    /// `owner`: asked as the sync runs and again after each wait in it (review #2164), not as it was queued; none (the
    /// connection changed meanwhile, review #2170) stops it there. The card the
    /// Mac keeps, nothing to show, is not ended here at once — the Mac ends it (lead #2017); after
    /// `LiveCardKeeping.keepFor` with nothing to show the app ends it all the same. Any other (one of the app's own
    /// without a token, one the Mac has not yet said it keeps) the app ends (review #2036).
    func sync(_ summary: LiveState?, macName: String, alert: Alert? = nil, owner: @Sendable () async -> Owner? = { Owner(kept: nil, behind: false) }) async {
        // The look rides with the state: the widget extension reads none of the app's settings (docs/ui-v0.md §8).
        let classic = InterfaceLook.current.isClassic
        let state = summary?.looking(classic: classic)
        guard enabled else { return }
        guard allowed else { Self.log.notice("Live Activities are off for this app in iOS settings"); return }
        // One summary: the one the Mac keeps, else the first; another (left from an earlier launch, or the app's own
        // beside one the Mac started) goes (review #2060). Picked and ended from one read: a card the Mac pushes
        // meanwhile is not ended with them (review #2067).
        let cards = Self.onShow()
        guard let first = await owner() else { return }
        let kept = LiveCardKeeping.pick(cards.map(\.id), keptByMac: first.kept)
        for extra in cards where extra.id != kept {
            // Taken by the Mac meanwhile: left, the next sync keeps it.
            guard let now = await owner() else { return }
            if now.kept == extra.id { continue }
            await extra.end(nil, dismissalPolicy: .immediate); ended(extra.id)
        }
        let current = cards.first { $0.id == kept }
        if let current { watch(current.id) }
        // An update of the app's behind, in the same second as the Mac's push, had the system drop the push as obsolete
        // (lead #2160: "Event is obsolete") — and the card's lighting with it. Asked after the waits above; nothing
        // waited on from here to the update or the end.
        guard let now = await owner() else { return }
        if now.behind, let current, current.id == now.kept { return }
        guard let state else {
            let end = lock.withLock { keeping.endsWithNothing(current?.id, keptByMac: now.kept, now: Date()) }
            if end, let current { await current.end(nil, dismissalPolicy: .immediate); ended(current.id) }
            shown = nil
            return
        }
        let unchanged = lock.withLock {
            keeping.showing()
            return current != nil && current?.id == shownTo && state == shownState
        }
        guard !unchanged else { return }
        shown = state
        lock.withLock { shownTo = current?.id }
        let content = ActivityContent(state: state, staleDate: Date().addingTimeInterval(Self.staleAfter))
        if let current {
            if let alert {
                await current.update(content, alertConfiguration: AlertConfiguration(title: LocalizedStringResource(stringLiteral: alert.title),
                                                                                     body: LocalizedStringResource(stringLiteral: alert.body), sound: .default))
            } else {
                await current.update(content)
            }
        } else {
            // Only allowed while the app is in the foreground; otherwise the next sync in the foreground starts it.
            do {
                let started: Activity<AgentActivityAttributes>
                do {
                    started = try Activity.request(attributes: AgentActivityAttributes(macName: macName), content: content, pushType: PushTokens.enabled ? .token : nil)
                } catch where PushTokens.enabled {
                    // Not with a token (pushes not allowed after all): as before, the app updating it alone.
                    Self.log.error("Live Activity not started for pushes: \(error.localizedDescription, privacy: .public)")
                    started = try Activity.request(attributes: AgentActivityAttributes(macName: macName), content: content, pushType: nil)
                }
                Self.log.notice("Live Activity started: \(started.id, privacy: .public)")
                lock.withLock { shownTo = started.id }
                watch(started.id)
            } catch {
                shown = nil   // try again on the next sync
                Self.log.error("Live Activity not started: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    /// The start token, watched from launch (iOS 17.2 on): the Mac starts a card with it while the app is not running.
    /// A card it started (push-v2-plan.md §2.3, `input-push-token`) has a token of its own for the Mac's updates: watched
    /// as it comes, the app woken for it.
    func watchStart() {
        guard PushTokens.enabled else { return }
        if #available(iOS 17.2, *) {
            Task { [weak self] in
                for await data in Activity<AgentActivityAttributes>.pushToStartTokenUpdates { self?.startToken?(data) }
            }
            Task { [weak self] in
                for await activity in Activity<AgentActivityAttributes>.activityUpdates {
                    Self.log.notice("Live Activity came: \(activity.id, privacy: .public)")
                    self?.watch(activity.id)
                }
            }
        }
    }

    /// Hands on activity `id`'s push token as it comes and changes, and nil once it has ended: watched once. The
    /// activity is looked up again in the task (its value is not Sendable).
    private func watch(_ id: String) {
        guard PushTokens.enabled else { return }
        lock.lock()
        let new = watching.insert(id).inserted
        lock.unlock()
        guard new else { return }
        Task { [weak self] in
            if let activity = Activity<AgentActivityAttributes>.activities.first(where: { $0.id == id }) {
                for await data in activity.pushTokenUpdates { self?.tokens?(id, data) }
            }
            self?.ended(id)
        }
    }

    private func ended(_ id: String) {
        lock.lock()
        watching.remove(id)
        lock.unlock()
        tokens?(id, nil)
    }

    private func endAll() async {
        for activity in Activity<AgentActivityAttributes>.activities { await activity.end(nil, dismissalPolicy: .immediate); ended(activity.id) }
    }
}
