import Foundation

/// What the main window and the menu bar offer of the newest release (lead #3512). This Mac's service looks
/// (`POST /update/release/check`) when the app starts and every six hours while `autoCheckKey` is on; a version it
/// found newer than its own and can install here is offered, unless it is the one the user skipped — one newer than
/// that is offered again.
public enum ReleaseOffer {
    /// Between two looks.
    public static let interval: TimeInterval = 6 * 3600
    /// After a look that did not get an answer (the service not up yet, GitHub not answering).
    public static let retry: TimeInterval = 30 * 60
    /// On unless turned off in Settings › General › App Updates.
    public static let autoCheckKey = "updates.autoCheck"
    /// The version the user chose to skip.
    public static let skippedKey = "updates.skipped"

    /// The version to offer, or nil.
    public static func offered(_ state: NodeReleaseUpdate?, skipped: String?) -> String? {
        guard let state, state.supported, let version = state.available else { return nil }
        // A skipped version and any not newer than it stay quiet; versions that cannot be compared are offered.
        if let skipped, (try? ReleaseCheck.newer(version, than: skipped)) == false { return nil }
        return version
    }

    /// The line the window's strip and the menu say for `version`, offered, and whether `Update…` does something now.
    public struct Line: Equatable, Sendable {
        public let text: String
        /// Something went wrong (the failed colour).
        public let bad: Bool
        /// `Update…` downloads, or asks to install what is downloaded; not while either is under way.
        public let actionable: Bool
        /// Downloading or installing: a spinner instead of the buttons.
        public let busy: Bool
    }

    /// `problem`: what the last `Update…` got back, when it was refused.
    public static func line(_ state: NodeReleaseUpdate?, offered version: String, problem: String?) -> Line {
        if let problem { return Line(text: "AgentSwitch \(version) 没能更新：\(problem)", bad: true, actionable: true, busy: false) }
        switch state?.phase {
        case "downloading":
            return Line(text: "正在下载并校验 AgentSwitch \(version)", bad: false, actionable: false, busy: true)
        case "ready" where state?.staged == version:
            return Line(text: "AgentSwitch \(version) 已下载并校验，可以安装", bad: false, actionable: true, busy: false)
        case "installing":
            return Line(text: "正在安装 AgentSwitch \(version)，稍后会重新启动", bad: false, actionable: false, busy: true)
        case "failed":
            let why = state?.error.map { "：\($0)" } ?? ""
            return Line(text: "AgentSwitch \(version) 下载失败\(why)", bad: true, actionable: true, busy: false)
        default:
            return Line(text: "AgentSwitch \(version) 可以更新", bad: false, actionable: true, busy: false)
        }
    }
}
