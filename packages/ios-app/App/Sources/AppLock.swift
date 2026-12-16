import AgentSwitchKit
import LocalAuthentication
import SwiftUI

/// The Face ID gate in front of the whole app (app-v0 §6: a lost phone must not send tasks). Off by default; when on,
/// the app locks at launch and whenever it goes to the background. Locked, it shows in a window over the app
/// (LockCover).
@MainActor
@Observable
final class AppLock {
    private static let key = "faceIDLockEnabled"

    private(set) var enabled: Bool
    private(set) var locked: Bool
    var lastError: String?
    /// A check is on the screen: a second one would make the system cancel the first.
    private var checking = false
    /// The lock asked by itself once since it locked (a cancel does not ask again; the button is there).
    private var askedOnArrival = false
    /// Each lock's number: a check begun before the app locked again opens nothing (review #2975).
    private var times = 0

    init() {
        let on = UserDefaults.standard.bool(forKey: Self.key)
        enabled = on
        locked = on
        LockCover.shared.follow(on)
    }

    /// "Face ID", "Touch ID" or the passcode, for labels.
    var biometryName: String {
        let context = LAContext()
        _ = context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: nil)
        switch context.biometryType {
        case .faceID: return "Face ID"
        case .touchID: return "Touch ID"
        case .opticID: return "Optic ID"
        default: return "设备密码"
        }
    }

    func lockIfEnabled() {
        if enabled { times += 1; set(true); askedOnArrival = false }
    }

    func unlock() async {
        let times = times
        if await authenticate(reason: "解锁 AgentSwitch"), times == self.times { set(false) }
    }

    private func set(_ on: Bool) {
        locked = on
        LockCover.shared.follow(on)
    }

    /// Face ID as soon as the locked app is in front, as Telegram does (user #208/#210, 2026-12-04). Asked from the
    /// lock view's `.task` before, it could start while the app was still coming to the front: the system refused it
    /// (com.apple.LocalAuthentication 错误 6 on the screen) and only the button worked. Now asked when the scene is
    /// active, once per lock, and a failure here says nothing: the button is there. The scene says it is active
    /// (LockCover), as the lock's window has no SwiftUI phase of its own.
    func unlockOnArrival() async {
        guard locked, !askedOnArrival, !checking else { return }
        askedOnArrival = true
        let times = times
        if await authenticate(reason: "解锁 AgentSwitch", quiet: true), times == self.times { set(false) }
    }

    /// Turning the lock on or off both need the owner, so a borrowed unlocked phone cannot switch it off.
    func setEnabled(_ on: Bool) async {
        guard on != enabled else { return }
        guard await authenticate(reason: on ? "开启解锁保护" : "关闭解锁保护") else { return }
        enabled = on
        UserDefaults.standard.set(on, forKey: Self.key)
    }

    private func authenticate(reason: String, quiet: Bool = false) async -> Bool {
        guard !checking else { return false }
        checking = true
        defer { checking = false }
        let context = LAContext()
        var error: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error) else {
            lastError = quiet ? nil : Self.said(error)
            return false
        }
        do {
            let ok = try await context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason)
            lastError = nil
            return ok
        } catch {
            lastError = quiet ? nil : Self.said(error)
            return false
        }
    }

    /// A failed check in words, not the system's own (`未能完成操作。(com.apple.LocalAuthentication 错误 6。)`); nil
    /// when the user or the system just stopped it.
    nonisolated static func said(_ error: Error?) -> String? {
        guard let error else { return "没能解锁，再点一次试试。" }
        switch (error as? LAError)?.code {
        case .userCancel?, .appCancel?, .systemCancel?, .notInteractive?: return nil
        case .authenticationFailed?: return "没有认出来，再点一次试试。"
        case .biometryLockout?: return "面容 ID 试错太多次，暂时被锁了，请用设备密码解锁。"
        case .biometryNotAvailable?: return "AgentSwitch 现在用不了面容 ID：到 设置 › AgentSwitch 里打开“面容 ID”。"
        case .passcodeNotSet?: return "这台设备没设密码，开不了解锁保护。"
        default: return "没能解锁，再点一次试试。"
        }
    }
}

/// The lock over the whole app, in a window of its own above everything (lead #2859, user #2858; as Telegram does).
/// What is under it stays as it was — a session pushed in a terminal, a room, a topic, an open sheet or box, a draft —
/// unseen and out of reach, and is there again on unlock. Before, the app's views were taken out while locked and built
/// anew on unlock: a terminal's session went back to the list.
/// Above PixelBox's `.alert` window (review #2860). The windows under it let go of the keyboard (no key types or sends
/// into a draft while locked) and are hidden from VoiceOver.
/// The pages under it go on, so what they do only for a user who sees them waits for the unlock (review #2969): marking
/// a room or a topic read, an @ fading, a terminal's size or a browser tab taken for the phone, a notification held back
/// as on screen (`locked`, `Seen`).
@MainActor
@Observable
final class LockCover {
    static let shared = LockCover()

    /// The app is locked: nothing in it is seen.
    private(set) var locked = false

    @ObservationIgnored private weak var scene: UIWindowScene?
    @ObservationIgnored private weak var lock: AppLock?
    @ObservationIgnored private var window: UIWindow?
    @ObservationIgnored private weak var keyBefore: UIWindow?
    @ObservationIgnored private var watching: [NSObjectProtocol] = []
    /// The cover is up: a box shown now stays out of VoiceOver's way (PixelBoxWindow).
    @ObservationIgnored private(set) var up = false
    /// The app was locked and is not any more: what waited for the user to see it goes now (AppModel).
    @ObservationIgnored var unlocked: (@MainActor () -> Void)?

    /// The scene the app's window is in, handed over by the root once it is on the screen. Another scene (the system
    /// let the last one go and made a new one): the old one's window goes, and the lock is put up anew in this one as
    /// it stands now (review #2975).
    func attach(_ scene: UIWindowScene, lock: AppLock) {
        guard self.scene !== scene else { return }
        for watch in watching { NotificationCenter.default.removeObserver(watch) }
        window?.isHidden = true
        window?.rootViewController = nil
        (window, keyBefore, up) = (nil, nil, false)
        (self.scene, self.lock) = (scene, lock)
        let center = NotificationCenter.default
        watching = [
            // Locked as the app goes behind, before the system takes its picture for the app switcher: the SwiftUI
            // phase may come a turn later.
            center.addObserver(forName: UIScene.didEnterBackgroundNotification, object: scene, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.lock?.lockIfEnabled() }
            },
            center.addObserver(forName: UIScene.didActivateNotification, object: scene, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.arrived() }
            },
        ]
        follow(lock.locked)
        if scene.activationState == .foregroundActive { arrived() }
    }

    private func arrived() {
        guard let lock, lock.locked else { return }
        Task { await lock.unlockOnArrival() }
    }

    /// Up when locked, away when unlocked.
    func follow(_ locked: Bool) {
        let was = self.locked
        self.locked = locked
        if was, !locked { unlocked?() }
        guard let scene, let lock, locked != up else { return }
        up = locked
        if locked {
            let cover = window ?? UIWindow(windowScene: scene)
            cover.windowLevel = .alert + 1
            // Built each time: in the look the settings keep now.
            let look = InterfaceLook.current
            let host = UIHostingController(rootView: LockView().environment(lock).environment(\.interfaceLook, look)
                .tint(look.isClassic ? Theme.signal : nil))
            host.view.backgroundColor = look.isClassic ? .systemBackground : UIColor(Theme.base)
            host.view.accessibilityViewIsModal = true
            cover.rootViewController = host
            keyBefore = scene.keyWindow
            for under in scene.windows where under !== cover {
                under.endEditing(true)
                under.accessibilityElementsHidden = true
            }
            cover.makeKeyAndVisible()
            cover.layoutIfNeeded()
            window = cover
            UIAccessibility.post(notification: .screenChanged, argument: host.view)
        } else {
            let cover = window
            cover?.isHidden = true
            cover?.rootViewController = nil
            window = nil
            for under in scene.windows where under !== cover { under.accessibilityElementsHidden = false }
            (keyBefore ?? scene.windows.first { $0.windowLevel == .normal })?.makeKey()
            UIAccessibility.post(notification: .screenChanged, argument: nil)
        }
    }
}

/// Where the app stands for a page that streams, takes a size or marks things seen: behind (the scene in the
/// background), seen (in front and unlocked), or neither (in front but locked, or the scene between the two). Under the
/// lock nothing is seen (review #2969).
enum Seen {
    case behind, seen, between

    @MainActor static func of(_ phase: ScenePhase) -> Seen {
        switch phase {
        case .background: return .behind
        case .active: return LockCover.shared.locked ? .between : .seen
        default: return .between
        }
    }
}
