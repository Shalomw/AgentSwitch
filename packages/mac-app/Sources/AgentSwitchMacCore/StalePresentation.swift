import Foundation

/// Only full screen asks the system to hide the menu bar and the Dock while AgentSwitch is in front: AppKit sets the
/// app's presentation options for a window that is full screen and takes them back when it leaves. The app sets none of
/// its own. On 2026-10-05 the menu bar hid whenever the app came to the front, in an ordinary window on an ordinary
/// desktop, until the app was restarted; how it got there was not found (closing the window in, into and out of full
/// screen did not do it in a stand-in). So a request that still stands when no window is full screen is taken back.
public enum StalePresentation {
    /// What full screen asks for (AppKit's own): full screen, the menu bar and the Dock hiding themselves, the toolbar
    /// too — `NSApplication.PresentationOptions`' fullScreen, autoHideMenuBar, autoHideDock, autoHideToolbar. 1029 was
    /// the left-over request seen. Only these are ever taken back: anything else set is someone's own (audit #1069).
    public static let fullScreenFlags: UInt = (1 << 10) | (1 << 2) | (1 << 0) | (1 << 11)

    /// `options`: `NSApplication.presentationOptions`' raw value (0: the default).
    public static func isStale(options: UInt, anyWindowFullScreen: Bool) -> Bool {
        options & fullScreenFlags != 0 && !anyWindowFullScreen
    }

    /// The options with full screen's taken back, the rest as they were. (The menu bar's hiding goes with the Dock's,
    /// so what is left is as allowed as before.)
    public static func cleared(_ options: UInt) -> UInt { options & ~fullScreenFlags }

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
