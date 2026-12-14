import Foundation

/// Only full screen asks the system to hide the menu bar and the Dock while AgentSwitch is in front: AppKit sets the
/// app's presentation options for a window that is full screen and takes them back when it leaves. The app sets none of
/// its own. On 2026-10-05 the menu bar hid whenever the app came to the front, in an ordinary window on an ordinary
/// desktop, until the app was restarted; how it got there was not found (closing the window in, into and out of full
/// screen did not do it in a stand-in). So a request that still stands when no window is full screen is taken back.
public enum StalePresentation {
    /// What full screen asks for (AppKit's own): full screen, the menu bar and the Dock hiding themselves, the toolbar
    /// too — `NSApplication.PresentationOptions`' fullScreen, autoHideMenuBar, autoHideDock, autoHideToolbar. 1029 was
    /// the left-over request seen.
    public static let fullScreenFlags: UInt = (1 << 10) | (1 << 2) | (1 << 0) | (1 << 11)
    static let fullScreen: UInt = 1 << 10

    /// Left over from full screen, surely (audit #1069): the full-screen flag itself with nothing but full screen's
    /// own beside it, and no window full screen. Any other flag set — someone's own, or one AppKit ties to the Dock's
    /// hiding (taking that away alone would make AppKit refuse the rest and stop the app) — leaves the request alone.
    public static func isStale(options: UInt, anyWindowFullScreen: Bool) -> Bool {
        options & fullScreen != 0 && options & ~fullScreenFlags == 0 && !anyWindowFullScreen
    }

    /// What is set instead: nothing (the default — always allowed).
    public static func cleared(_ options: UInt) -> UInt { 0 }

    /// Looked at a moment apart: a window on its way into or out of full screen passes through such a state, so the
    /// request is taken back only when the same one was left over twice running.
    public struct Watch: Sendable {
        private var seen: UInt?

        public init() {}

        /// The options to set instead, when they are to be taken back; nil: left as they are.
        public mutating func reset(options: UInt, anyWindowFullScreen: Bool) -> UInt? {
            guard StalePresentation.isStale(options: options, anyWindowFullScreen: anyWindowFullScreen) else { seen = nil; return nil }
            if seen == options { seen = nil; return StalePresentation.cleared(options) }
            seen = options
            return nil
        }

        public mutating func shouldReset(options: UInt, anyWindowFullScreen: Bool) -> Bool {
            reset(options: options, anyWindowFullScreen: anyWindowFullScreen) != nil
        }
    }

    /// The time between the two looks.
    public static let interval: TimeInterval = 1.5
}
