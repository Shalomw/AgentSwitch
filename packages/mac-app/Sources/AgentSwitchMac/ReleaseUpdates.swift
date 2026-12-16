import AgentSwitchMacCore
import AppKit
import Observation

/// The newest GitHub release and this Mac's way to it, one for Settings › General › App Updates, the main window's
/// strip and the menu bar (lead #3512, user #3522): this Mac's service looks when the app starts and every six hours
/// (`ReleaseOffer`), downloads and verifies on `Update…`, and installs once the user confirms. `Skip This Version`
/// keeps that version quiet; `Don't Remind Me` turns the looking off, as the toggle in Settings does.
@MainActor @Observable
final class ReleaseUpdates {
    /// What this Mac's service last said (`/update/release`).
    private(set) var state: NodeReleaseUpdate?
    /// A call of the user's is on its way.
    private(set) var busy = false
    /// What that call got back, when it was refused.
    private(set) var problem: String?
    /// The last look that got an answer.
    private(set) var checkedAt: Date?
    private(set) var skipped: String?
    var autoCheck: Bool {
        didSet {
            guard autoCheck != oldValue else { return }
            defaults?.set(autoCheck, forKey: ReleaseOffer.autoCheckKey)
            if started { watch() }
        }
    }

    /// This Mac's service; nil before the app has one.
    @ObservationIgnored var client: @MainActor () -> DaemonClient? = { nil }
    /// The service answers: the first look waits for it.
    @ObservationIgnored var ready: @MainActor () -> Bool = { false }
    /// Asks before installing `version`; true: install.
    @ObservationIgnored var confirm: @MainActor (String) -> Bool = ReleaseUpdates.ask
    /// The app is in front: a download `Update…` started asks to install as soon as it is verified.
    @ObservationIgnored var inFront: @MainActor () -> Bool = { NSApp.isActive }
    /// Off for the design preview's made-up service (`loadDemo`): nothing is offered.
    @ObservationIgnored var offers = true

    @ObservationIgnored private let defaults: UserDefaults?
    @ObservationIgnored private var started = false
    @ObservationIgnored private var looking: Task<Void, Never>?
    @ObservationIgnored private var following: Task<Void, Never>?
    /// `Update…` started this download: it asks to install once the package is verified.
    @ObservationIgnored private var askWhenReady: String?

    /// `defaults` nil: the two choices are kept only while the app runs (probes).
    init(defaults: UserDefaults?) {
        self.defaults = defaults
        autoCheck = defaults?.object(forKey: ReleaseOffer.autoCheckKey) as? Bool ?? true
        skipped = defaults?.string(forKey: ReleaseOffer.skippedKey)
    }

    /// The version the window and the menu offer, nil: nothing to say.
    var offer: String? { offers && autoCheck ? ReleaseOffer.offered(state, skipped: skipped) : nil }

    /// What the strip and the menu say of `offer`.
    var line: ReleaseOffer.Line? { offer.map { ReleaseOffer.line(state, offered: $0, problem: problem) } }

    /// Downloaded and verified: `Update…` asks to install at once.
    var readyToInstall: Bool { offer != nil && state?.phase == "ready" && state?.staged == offer }

    static let confirmText = "AgentSwitch 将退出并换成新版本，正在运行的任务会中断，新版本 \(AppUpdate.healthWait) 秒内未启动时，自动恢复当前版本，macOS 请求文件夹访问权限时，请选择允许"

    private static func ask(_ version: String) -> Bool {
        let alert = NSAlert()
        alert.messageText = "安装 AgentSwitch \(version)？"
        alert.informativeText = confirmText
        alert.addButton(withTitle: "Install & Restart")
        alert.addButton(withTitle: "Cancel")
        return alert.runModal() == .alertFirstButtonReturn
    }

    // MARK: looking

    /// From the app's launch: the first look once the service answers, then every six hours while `autoCheck` is on.
    func start() {
        started = true
        watch()
    }

    private func watch() {
        looking?.cancel()
        looking = nil
        guard autoCheck else { return }
        looking = Task { [weak self] in
            while !Task.isCancelled {
                guard let wait = await self?.lookWhenReady() else { return }
                try? await Task.sleep(for: .seconds(wait))
            }
        }
    }

    /// Seconds until the next try.
    private func lookWhenReady() async -> TimeInterval {
        guard ready(), let client = client() else { return 5 }
        // A call of the user's is on its way: it says what the service has.
        if busy { return 60 }
        do {
            state = try await client.nodeReleaseUpdate("check")
            checkedAt = Date()
            followIfDownloading()
            return ReleaseOffer.interval
        } catch {
            return ReleaseOffer.retry
        }
    }

    // MARK: the user's

    func refresh() async {
        guard let client = client() else { return }
        // The service is not up yet: the buttons say what they can.
        guard let next = try? await client.nodeReleaseUpdate() else { return }
        state = next
        followIfDownloading()
    }

    func check() { run("check") }

    /// Settings' `Download`: the package is fetched and verified; Settings' `Install…` asks.
    func prepare(_ version: String) { run("prepare", version: version) }

    func install(_ version: String) { run("install", version: version) }

    /// The strip's and the menu's `Update…`: asks to install what is downloaded; else downloads and verifies (the
    /// service is asked again first, for the release it offers since it last started), then asks.
    func update() {
        guard let version = offer, !busy else { return }
        if readyToInstall { return askToInstall(version) }
        busy = true
        problem = nil
        Task {
            let downloaded = await download(version)
            busy = false
            // Downloaded and verified already (Settings, or another node's update sheet): ask now.
            if downloaded { askToInstall(version) }
        }
    }

    /// True: `version` is downloaded and verified already; else its download is under way, or `problem` says why not.
    private func download(_ version: String) async -> Bool {
        do {
            guard let client = client() else { throw DaemonError.unreachable("服务还没有启动") }
            let looked = try await client.nodeReleaseUpdate("check")
            state = looked
            checkedAt = Date()
            // A newer one since: the strip now offers that one.
            guard looked.available == version else { return false }
            if looked.phase == "ready", looked.staged == version { return true }
            if looked.phase != "downloading" { state = try await client.nodeReleaseUpdate("prepare", version: version) }
            askWhenReady = version
            followIfDownloading()
        } catch {
            problem = (error as? DaemonError)?.reason ?? error.localizedDescription
        }
        return false
    }

    func skip() {
        guard let version = offer else { return }
        skipped = version
        defaults?.set(version, forKey: ReleaseOffer.skippedKey)
    }

    func dontRemind() { autoCheck = false }

    func askToInstall(_ version: String) {
        if confirm(version) { install(version) }
    }

    private func run(_ action: String, version: String? = nil) {
        busy = true
        problem = nil
        Task {
            defer { busy = false }
            do {
                guard let client = client() else { throw DaemonError.unreachable("服务还没有启动") }
                state = try await client.nodeReleaseUpdate(action, version: version)
                if action == "check" { checkedAt = Date() }
                followIfDownloading()
            } catch {
                problem = (error as? DaemonError)?.reason ?? error.localizedDescription
            }
        }
    }

    /// Every two seconds while the package is being downloaded and verified.
    private func followIfDownloading() {
        guard state?.phase == "downloading", following == nil else { return }
        following = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(2))
                guard await self?.followed() == true else { return }
            }
        }
    }

    /// True: still downloading.
    private func followed() async -> Bool {
        guard let client = client(), let next = try? await client.nodeReleaseUpdate() else { return true }
        state = next
        guard next.phase != "downloading" else { return true }
        following = nil
        let asked = askWhenReady
        askWhenReady = nil
        // Asked only while the app is in front; else the strip says it is ready and `Update…` asks.
        if let asked, next.phase == "ready", next.staged == asked, offer == asked, inFront() { askToInstall(asked) }
        return false
    }
}
