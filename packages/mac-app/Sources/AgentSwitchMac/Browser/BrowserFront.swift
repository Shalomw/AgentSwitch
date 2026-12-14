import AgentSwitchMacCore
import AppKit
import OSLog

private let frontLog = Logger(subsystem: "com.agentswitch.mac", category: "browser-front")

/// The browser's own app among the Mac's apps (docs/browser-v0.md §7.3 窗口): the service brings a tab's window before
/// the browser's other windows; before the other apps is this app's to do, as the person asked for it here.
@MainActor
enum BrowserFront {
    /// The running Camoufox that was started from the engine's folder for `browser` (nil: the shared one; else a
    /// profile's own, by its key). With one Camoufox running it is that one; with several — the shared browser and
    /// profiles' own — the one started on that browser's folder.
    static func running(agentswitchHome: URL, browser: String? = nil) -> NSRunningApplication? {
        // The engine's list read once for the whole look (review #1288).
        let engine = engineApp(agentswitchHome: agentswitchHome)
        let all = NSWorkspace.shared.runningApplications.filter { isBrowser($0, engine: engine) }
        guard all.count > 1 || browser != nil else { return all.first }
        let commands = Dictionary(uniqueKeysWithValues: all.map { ($0.processIdentifier, commandLine(of: $0.processIdentifier)) })
        let pid = BrowserEngineLocation.process(of: browser, among: commands, agentswitchHome: agentswitchHome)
        return all.first { $0.processIdentifier == pid } ?? (browser == nil ? all.first : nil)
    }

    /// A program's command line, as `ps` prints it; empty when it cannot be read.
    private static func commandLine(of pid: pid_t) -> String {
        let ps = Process(), out = Pipe()
        ps.executableURL = URL(fileURLWithPath: "/bin/ps")
        ps.arguments = ["-ww", "-o", "command=", "-p", String(pid)]
        ps.standardOutput = out
        ps.standardError = FileHandle.nullDevice
        do { try ps.run() } catch { return "" }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        ps.waitUntilExit()
        return String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }

    /// The browser itself: not one of the helper programs it starts, which macOS lists among the running apps too.
    static func isBrowser(_ app: NSRunningApplication, agentswitchHome: URL) -> Bool {
        isBrowser(app, engine: engineApp(agentswitchHome: agentswitchHome))
    }

    /// The engine's app as installed now, its links followed; nil when it cannot be told.
    static func engineApp(agentswitchHome: URL) -> URL? {
        BrowserEngineLocation.camoufoxApp(agentswitchHome: agentswitchHome)?.resolvingSymlinksInPath().standardizedFileURL
    }

    static func isBrowser(_ app: NSRunningApplication, engine: URL?) -> Bool {
        guard let engine else { return false }
        return BrowserEngineLocation.isBrowserItself(bundle: app.bundleURL?.resolvingSymlinksInPath().standardizedFileURL,
                                                     executable: app.executableURL?.resolvingSymlinksInPath().standardizedFileURL, engine: engine)
    }

    /// `browser`'s window is the one in front of the Mac.
    static func isFront(agentswitchHome: URL, browser key: String? = nil) -> Bool {
        guard let browser = running(agentswitchHome: agentswitchHome, browser: key) else { return false }
        return NSWorkspace.shared.frontmostApplication?.processIdentifier == browser.processIdentifier
    }

    /// The browser before the other apps, asked for from this app while it is the one in front: the system lets the
    /// app in front hand its place over.
    @discardableResult
    static func activate(agentswitchHome: URL, browser key: String? = nil) -> Bool {
        guard let browser = running(agentswitchHome: agentswitchHome, browser: key) else {
            frontLog.notice("no running browser found to bring forward (\(key ?? "shared", privacy: .public))")
            return false
        }
        NSApp.yieldActivation(to: browser)
        let asked = browser.activate(from: .current, options: [])
        frontLog.notice("asked the browser forward (\(key ?? "shared", privacy: .public), pid \(browser.processIdentifier)): \(asked)")
        return asked
    }
}

/// Keeps the browser from taking the front when the service starts it (BrowserFrontPolicy): it remembers which app was
/// in front, and when a browser it saw being started (BrowserFrontTracker) comes forward just after — nobody having
/// asked for its window here, clicked or pressed a key — it puts that app back. The browser's windows stay where they
/// are, behind. A browser it did not see start, or one the person has had a hand in, is left alone (audit #1069).
@MainActor
final class BrowserFrontKeeper {
    private let home: URL
    /// The service's pid file: a browser is looked after only when the service started it.
    private let daemonPidFile: URL
    private var previous: NSRunningApplication?
    private var tracker = BrowserFrontTracker()
    private var askedAt: Date?
    private var observers: [NSObjectProtocol] = []
    /// The give-back on its way (the browser hidden and shown again a moment later): one at a time.
    private var giving: Task<Void, Never>?
    /// What was done, in words (the probe's log).
    var onNote: (String) -> Void = { _ in }

    init(agentswitchHome: URL, daemonPidFile: URL) {
        home = agentswitchHome
        self.daemonPidFile = daemonPidFile
    }

    /// The service running now, as this app started it (its pid with the start time it had): nil when it is not, or
    /// the pid is another program's by now.
    private func service() -> Int32? {
        guard let record = Leftovers.readRecord(daemonPidFile), Leftovers.isSameProcess(record) else { return nil }
        return record.pid
    }

    /// A program's parent (`proc_pidinfo`), nil when it cannot be read.
    nonisolated static func parent(of pid: Int32) -> Int32? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard pid > 0, proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return nil }
        return Int32(bitPattern: info.pbi_ppid)
    }

    func start() {
        guard observers.isEmpty else { return }
        let center = NSWorkspace.shared.notificationCenter
        if let front = NSWorkspace.shared.frontmostApplication, !BrowserFront.isBrowser(front, agentswitchHome: home) { previous = front }
        // The process's number crosses to the main actor; the running app is looked up there.
        func observe(_ name: Notification.Name, _ body: @escaping @MainActor (BrowserFrontKeeper, pid_t) -> Void) {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                guard let pid = (note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.processIdentifier else { return }
                MainActor.assumeIsolated { if let self { body(self, pid) } }
            })
        }
        observe(NSWorkspace.didLaunchApplicationNotification) { keeper, pid in
            guard let app = NSRunningApplication(processIdentifier: pid), BrowserFront.isBrowser(app, agentswitchHome: keeper.home) else { return }
            // Only one the service started (review #1269): the person opening the same app has launchd for its parent.
            guard let service = keeper.service(), BrowserEngineLocation.isStarted(pid, by: service, parent: BrowserFrontKeeper.parent(of:)) else {
                keeper.note("a browser was started (pid \(pid)), not by the service: left alone")
                return
            }
            keeper.tracker.launched(pid, at: Date())
            keeper.note("the service started a browser (pid \(pid)): looked after until the person has a hand in it")
        }
        observe(NSWorkspace.didTerminateApplicationNotification) { keeper, pid in keeper.tracker.ended(pid) }
        observe(NSWorkspace.didActivateApplicationNotification) { keeper, pid in
            if let app = NSRunningApplication(processIdentifier: pid) { keeper.activated(app) }
        }
    }

    /// The person asked for the browser's window here (`Show Window`, a tab opened on the Browser page).
    func asked() { askedAt = Date() }

    /// Seconds since the person last pressed a mouse button or a key (⌘-Tab, a shortcut, typing) anywhere.
    static func sinceInput() -> TimeInterval {
        let kinds: [CGEventType] = [.leftMouseDown, .rightMouseDown, .otherMouseDown, .keyDown, .flagsChanged]
        return kinds.map { CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: $0) }.min() ?? .infinity
    }

    private func activated(_ app: NSRunningApplication) {
        guard BrowserFront.isBrowser(app, agentswitchHome: home) else { previous = app; return }
        let pid = app.processIdentifier, now = Date()
        let tracked = tracker.started[pid]
        let target = previous.flatMap { $0.isTerminated ? nil : $0 }
        let sinceAsked = askedAt.map { now.timeIntervalSince($0) }, sinceInput = Self.sinceInput()
        let gives = tracker.activated(pid, at: now, sinceAsked: sinceAsked, sinceInput: sinceInput, hasPrevious: target != nil)
        note(String(format: "the browser came forward (%@, asked here %@, last input %.1f s ago): %@",
                    tracked.map { String(format: "started %.1f s ago, sent back %d", now.timeIntervalSince($0.at), $0.done) } ?? "not one started while watched",
                    sinceAsked.map { String(format: "%.1f s ago", $0) } ?? "never", sinceInput,
                    gives ? "gives the front back to \(target?.localizedName ?? "?")" : "stays"))
        guard gives, let target else { return }
        giveBack(to: target, from: app)
    }

    /// The app that was in front, in front again. Asking it to come forward is refused by the system at times (this app
    /// is not the one in front); hiding the browser and showing it again hands the front back without asking — unless
    /// the person has pressed a key or a button since, or the browser is no longer in front.
    private func giveBack(to target: NSRunningApplication, from browser: NSRunningApplication) {
        let name = target.localizedName ?? "?"
        let begun = Date()
        let asked = target == NSRunningApplication.current ? { NSApp.activate(ignoringOtherApps: true); return true }() : target.activate()
        giving?.cancel()
        giving = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(350))
            if Task.isCancelled { return }
            if NSWorkspace.shared.frontmostApplication?.processIdentifier != browser.processIdentifier {
                note("front given back to \(name) (asked: \(asked))")
                return
            }
            guard BrowserFrontPolicy.goesOn(sinceInput: Self.sinceInput(), sinceBegun: Date().timeIntervalSince(begun)) else {
                // Theirs from now on (review #1269).
                tracker.release(browser.processIdentifier)
                note("the person did something meanwhile: the browser stays in front, and is theirs")
                return
            }
            browser.hide()
            try? await Task.sleep(for: .milliseconds(350))
            // Shown again whatever happened meanwhile: hidden, it would stay so.
            browser.unhide()
            try? await Task.sleep(for: .milliseconds(350))
            let front = NSWorkspace.shared.frontmostApplication
            note("front after hiding and showing the browser: \(front?.localizedName ?? "?") (wanted \(name))")
        }
    }

    private func note(_ text: String) {
        frontLog.info("\(text, privacy: .public)")
        onNote(text)
    }
}
