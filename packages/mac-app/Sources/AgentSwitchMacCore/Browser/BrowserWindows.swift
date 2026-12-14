import Foundation

/// The Browser page when the browser's tabs have windows of their own (docs/browser-v0.md §7.2; design page
/// `docs/design/implemented/browser-window.html`): the page is the list of tabs and what AgentSwitch adds to the one
/// selected — whose it is, what an agent does in it, taking over and handing back. The page itself
/// is in the window.
public enum BrowserWindowText {
    public enum State: Sendable, Equatable {
        /// A tab of yours.
        case yours
        /// An agent's, in its hands.
        case agent
        /// An agent's that you acted in: yours until you hand it back (or two minutes pass without input).
        case steppedIn
        /// Held by another screen (a phone): its window has that screen's size meanwhile.
        case elsewhere
    }

    public enum Action: Sendable, Equatable {
        case show, handBack, copy, close
    }

    public static func state(_ tab: BrowserTab) -> State {
        if tab.heldBy == BrowserDefaults.windowScreen { return tab.owner.isAgent ? .steppedIn : .yours }
        if tab.heldBy != nil, tab.heldBy != BrowserDefaults.screen { return .elsewhere }
        return tab.owner.isAgent ? .agent : .yours
    }

    /// Whose the tab is now: `You`, the agent's label, `You · Taken Over from Codex`.
    public static func who(_ tab: BrowserTab) -> String {
        switch state(tab) {
        case .steppedIn: BrowserTabText.heldHere(tab)
        default: BrowserTabText.group(tab.owner)
        }
    }

    /// What goes on in it, beside whose it is: the agent's last step or what it waits for; where it is held.
    public static func doing(_ tab: BrowserTab) -> String? {
        switch state(tab) {
        case .elsewhere: return holder(tab.heldBy ?? "", sized: true)
        case .agent:
            if let waiting = BrowserTabText.waiting(tab) { return waiting }
            let said = tab.action.map { $0.description.isEmpty ? $0.tool : $0.description } ?? ""
            return said.isEmpty ? nil : said
        default: return nil
        }
    }

    /// The buttons, in order; `primary` is the one drawn as the main one.
    public static func buttons(_ tab: BrowserTab) -> [Action] {
        switch state(tab) {
        case .yours, .agent: [.show, .copy, .close]
        case .steppedIn: [.handBack, .show, .copy]
        case .elsewhere: [.show, .copy]
        }
    }

    public static func primary(_ tab: BrowserTab) -> Action {
        state(tab) == .steppedIn ? .handBack : .show
    }

    public static func word(_ action: Action) -> String {
        switch action {
        case .show: "Show Window"
        case .handBack: "Hand Back"
        case .copy: "Copy URL"
        case .close: "Close Tab"
        }
    }

    /// The sentence under the buttons.
    public static func hint(_ tab: BrowserTab) -> String {
        switch state(tab) {
        case .yours: ""
        case .agent: "在它的窗口里操作即视为接手。"
        case .steppedIn: "2 分钟无操作将自动交还。agent 排队等待的操作在交还后继续。"
        case .elsewhere: (tab.heldBy ?? "").hasPrefix("phone") ? "正在 iPhone 上使用。手机交还后窗口恢复原来的大小。" : "正在其他设备上使用。交还后窗口恢复原来的大小。"
        }
    }

    /// The word at the end of the tab's row for who holds it: `You` once you stepped in, `On iPhone`; nil for nobody.
    public static func tag(_ tab: BrowserTab) -> String? {
        switch state(tab) {
        case .steppedIn: "You"
        case .elsewhere: holder(tab.heldBy ?? "", sized: false)
        default: nil
        }
    }

    private static func holder(_ id: String, sized: Bool) -> String {
        id.hasPrefix("phone") ? (sized ? "On iPhone · Phone Size" : "On iPhone") : "On Another Device"
    }
}

/// Where the browser engine's files are on this Mac (the daemon's `src/browser/engine/store.ts`).
public enum BrowserEngineLocation {
    /// Camoufox's app as installed now: the running one is known, and brought before other apps, by this path. The
    /// engine's `active.json` names the version's folder (`{"camoufox":{"folder":"<version>-<random>",…},…}`, the
    /// daemon's store.ts, e2217da7), read afresh each time — an update starts the browser again from the new folder.
    /// No such file: the older layout's `camoufox/current`. One there that cannot be read, or a folder name the
    /// daemon would not have made: nil — better not to know the browser than to take another app for it (#1270).
    public static func camoufoxApp(agentswitchHome: URL) -> URL? {
        let engine = agentswitchHome.appendingPathComponent("browser/engine", isDirectory: true)
        let active = engine.appendingPathComponent("active.json")
        var st = stat()
        if lstat(active.path, &st) != 0 {
            return errno == ENOENT ? engine.appendingPathComponent("camoufox/current/Camoufox.app") : nil
        }
        guard let data = try? Data(contentsOf: active), let folders = engineFolders(data) else { return nil }
        // No Camoufox entry: its `current`, as before the list.
        return engine.appendingPathComponent("camoufox", isDirectory: true).appendingPathComponent(folders["camoufox"] ?? "current", isDirectory: true)
            .appendingPathComponent("Camoufox.app")
    }

    /// The list read as the daemon reads it (store.ts `read`, review #1288): an object of its two parts alone, each an
    /// object with a folder it would make and `installed` either null or a note with a version — the whole list, or
    /// nothing: the parts' folders by name; nil when any of it is not so.
    public static func engineFolders(_ data: Data) -> [String: String]? {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              root.keys.allSatisfy({ $0 == "camoufox" || $0 == "playwright" }) else { return nil }
        var folders: [String: String] = [:]
        for (part, value) in root {
            guard let entry = value as? [String: Any], let folder = entry["folder"] as? String, isEngineFolder(folder) else { return nil }
            switch entry["installed"] {
            case is NSNull: break
            case let note as [String: Any]:
                guard let version = note["version"] as? String, !version.isEmpty else { return nil }
            default: return nil
            }
            folders[part] = folder
        }
        return folders
    }

    /// A version's folder name as the daemon makes them (store.ts FOLDER): `^[A-Za-z0-9._-]{1,120}$`, not `.` nor `..`.
    public static func isEngineFolder(_ name: String) -> Bool {
        guard (1...120).contains(name.count), name != ".", name != ".." else { return false }
        return name.unicodeScalars.allSatisfy { ("A"..."Z").contains($0) || ("a"..."z").contains($0) || ("0"..."9").contains($0) || $0 == "." || $0 == "_" || $0 == "-" }
    }

    /// Whether `pid` was started by `ancestor` (the service), however many programs between — `parent` gives each one's
    /// parent. A browser the person opened themselves has launchd for its parent, never the service (audit #1069).
    public static func isStarted(_ pid: Int32, by ancestor: Int32, parent: (Int32) -> Int32?) -> Bool {
        guard ancestor > 1 else { return false }
        var at = pid
        for _ in 0..<16 {
            guard let up = parent(at), up > 1 else { return false }
            if up == ancestor { return true }
            at = up
        }
        return false
    }

    /// The folder a browser's Camoufox keeps its cookies in, as it stands in the program's arguments: `main` for the
    /// shared browser, a profile's key for its own (docs/profiles-v0.md §5.1). Several Camoufox run at once, all the
    /// same app; this tells them apart.
    public static func camoufoxProfile(_ browser: String?, agentswitchHome: URL) -> String {
        agentswitchHome.appendingPathComponent("browser-profiles/\(browser ?? "main")-camoufox").path
    }

    /// Of the programs' command lines (`pid` → what `ps` prints), the one started on `browser`'s folder: the browser
    /// itself. The helper programs it starts (its content, graphics and network processes) are given the same folder
    /// and name their parent (`-parentPid`); macOS lists them as apps too, and none of them can be brought forward.
    public static func process(of browser: String?, among commands: [Int32: String], agentswitchHome: URL) -> Int32? {
        let folder = camoufoxProfile(browser, agentswitchHome: agentswitchHome)
        // The folder as a whole argument — it has spaces of its own (`Application Support`), so the line is not cut at
        // spaces: what follows it is a space or nothing (`…/main-camoufox` is not `…/main-camoufox-2`).
        return commands.filter { _, line in
            guard !line.contains(" -parentPid ") else { return false }
            var from = line.startIndex
            while let found = line.range(of: folder, range: from..<line.endIndex) {
                if found.upperBound == line.endIndex || line[found.upperBound] == " " { return true }
                from = found.upperBound
            }
            return false
        }.keys.min()
    }

    /// Whether a running program is the browser itself, by where macOS says it is: the engine's app, or — started as
    /// a program, not through LaunchServices — a program directly in it. Not a program in an app inside the engine's
    /// app: those are its helpers (`…/Camoufox.app/Contents/MacOS/plugin-container.app/…`).
    public static func isBrowserItself(bundle: URL?, executable: URL?, engine: URL) -> Bool {
        if let bundle, bundle.path == engine.path { return true }
        guard let executable, executable.path.hasPrefix(engine.path + "/") else { return false }
        return !executable.path.dropFirst(engine.path.count).contains(".app/")
    }
}

/// The browser's app comes to the front of the Mac by itself when the service starts it (docs/browser-v0.md §7.3 窗口).
/// Unless the person asked for its window here a moment ago, the app that was in front gets its place back.
public enum BrowserFrontPolicy {
    /// A browser seen starting less than this ago came forward because it was just started (it takes about ten seconds
    /// to show its first window, longer with tabs to bring back).
    public static let startWindow: TimeInterval = 30
    /// A mouse button or a key pressed less than this before the browser came forward: the person brought it forward
    /// (a click on its window or Dock icon, ⌘-Tab, a shortcut). Audit #1069: the keyboard counts as much as the mouse.
    public static let inputWindow: TimeInterval = 0.6
    /// After `Show Window`, or a tab opened on the Browser page, the browser coming forward is what was asked for.
    public static let askedWindow: TimeInterval = 8
    /// No more than this many give-backs for one start.
    public static let attempts = 2

    public static func givesBack(sinceStarted: TimeInterval?, sinceAsked: TimeInterval?, sinceInput: TimeInterval? = nil, hasPrevious: Bool, done: Int) -> Bool {
        guard hasPrevious, done < attempts, let sinceStarted, sinceStarted < startWindow else { return false }
        if let sinceAsked, sinceAsked < askedWindow { return false }
        if let sinceInput, sinceInput < inputWindow { return false }
        return true
    }

    /// A give-back on its way (the browser hidden and shown again, a moment later) goes on only if the person has not
    /// touched the mouse or the keyboard since it began: they may have gone to the browser, or elsewhere, themselves.
    public static func goesOn(sinceInput: TimeInterval?, sinceBegun: TimeInterval) -> Bool {
        guard let sinceInput else { return true }
        return sinceInput >= sinceBegun
    }
}

/// Which browser processes the keeper looks after (audit #1069): only one it saw being started while it watched — the
/// service starting it in the background — and only until the person has had a hand in it. A browser already running,
/// one first seen when it came forward, or one the person brought forward (asked for here, clicked, a key) is theirs.
public struct BrowserFrontTracker: Sendable {
    public struct Started: Equatable, Sendable {
        public let at: Date
        public var done: Int
    }

    public private(set) var started: [Int32: Started] = [:]

    public init() {}

    /// A browser process was started while the keeper watched.
    public mutating func launched(_ pid: Int32, at: Date) {
        if started[pid] == nil { started[pid] = Started(at: at, done: 0) }
    }

    public mutating func ended(_ pid: Int32) { started[pid] = nil }

    /// Let go of `pid`: the person had a hand in it.
    public mutating func release(_ pid: Int32) { started[pid] = nil }

    /// The browser `pid` came forward: whether the front goes back to the app before it. The person's own doing lets
    /// the process go for good; so does its start being long past.
    public mutating func activated(_ pid: Int32, at now: Date, sinceAsked: TimeInterval?, sinceInput: TimeInterval?, hasPrevious: Bool) -> Bool {
        guard let entry = started[pid] else { return false }
        let sinceStarted = now.timeIntervalSince(entry.at)
        let theirs = (sinceAsked.map { $0 < BrowserFrontPolicy.askedWindow } ?? false) || (sinceInput.map { $0 < BrowserFrontPolicy.inputWindow } ?? false)
        if theirs || sinceStarted >= BrowserFrontPolicy.startWindow { started[pid] = nil; return false }
        guard BrowserFrontPolicy.givesBack(sinceStarted: sinceStarted, sinceAsked: sinceAsked, sinceInput: sinceInput, hasPrevious: hasPrevious, done: entry.done) else { return false }
        started[pid]?.done += 1
        return true
    }
}
