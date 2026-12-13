import os
import QuartzCore

/// How long a page takes to open, step by step, measured on the phone (user #617: 点开群聊要等 1 到 2 秒).
///
/// Every step is logged as `open +<ms> <step>` under the subsystem `com.agentswitch.ios`, category `open`, counted from
/// the moment the page was asked for (the tap: SwiftUI builds the page then), and marked on an `OSSignposter` interval
/// of the same name for Instruments. For the first three seconds a display link also logs every frame that came late
/// (`open +<ms> stall <ms>`): the main thread held up, which the user sees as the page not moving.
///
/// Only numbers and fixed words are logged — no room names, no messages.
@MainActor
enum OpenClock {
    private static let log = Logger(subsystem: "com.agentswitch.ios", category: "open")
    private static let signposter = OSSignposter(subsystem: "com.agentswitch.ios", category: "open")
    private static var page: String?
    private static var start: CFTimeInterval = 0
    private static var interval: OSSignpostIntervalState?
    private static var watcher: StallWatcher?

    /// A page asked for. Again for the same page while it is open (SwiftUI builds a page's view more than once) is nothing.
    static func begin(_ kind: StaticString, id: String) {
        guard page != id else { return }
        if let interval { signposter.endInterval("open", interval) }
        page = id
        start = CACurrentMediaTime()
        interval = signposter.beginInterval("open", id: signposter.makeSignpostID(), "\(kind, privacy: .public)")
        log.notice("open +0 \(kind, privacy: .public) asked for")
        watcher?.stop()
        watcher = StallWatcher(start: start)
    }

    /// A step of the page's opening, in its first five seconds (the page is drawn again as long as it is open).
    static func mark(_ step: String, late: Bool = false) {
        guard page != nil else { return }
        let ms = Int((CACurrentMediaTime() - start) * 1000)
        guard late || ms < 5000 else { return }
        signposter.emitEvent("step", "\(step, privacy: .public)")
        log.notice("open +\(ms) \(step, privacy: .public)")
    }

    /// The page is gone: the next ask is a new opening.
    static func end(_ id: String) {
        guard page == id else { return }
        mark("closed", late: true)
        if let interval { signposter.endInterval("open", interval) }
        interval = nil
        page = nil
        watcher?.stop()
        watcher = nil
    }

    /// Milliseconds since `since`, for a step that says how long it took.
    static func ms(since: CFTimeInterval) -> Int { Int((CACurrentMediaTime() - since) * 1000) }

    /// Frames that came late in the first seconds of an opening.
    @MainActor private final class StallWatcher: NSObject {
        private var link: CADisplayLink?
        private let start: CFTimeInterval
        private var last: CFTimeInterval = 0

        init(start: CFTimeInterval) {
            self.start = start
            last = start
            super.init()
            let link = CADisplayLink(target: self, selector: #selector(tick(_:)))
            link.add(to: .main, forMode: .common)
            self.link = link
        }

        @objc private func tick(_ link: CADisplayLink) {
            let now = link.timestamp
            if now - start > 3 { stop(); return }
            // Over 50 ms between frames (the first counted from the ask): at least three missed at 60 Hz.
            if now - last > 0.05 {
                OpenClock.log.notice("open +\(Int((now - OpenClock.start) * 1000)) stall \(Int((now - self.last) * 1000))ms")
            }
            last = now
        }

        func stop() { link?.invalidate(); link = nil }
    }
}
