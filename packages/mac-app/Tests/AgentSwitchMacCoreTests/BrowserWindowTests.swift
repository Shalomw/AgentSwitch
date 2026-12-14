import XCTest
@testable import AgentSwitchMacCore

/// The Browser page when the browser's tabs have windows of their own (docs/browser-v0.md §7.2; design page
/// implemented/browser-window.html): the list says so, a window is brought forward and pictured, and the detail pane's
/// words and buttons for a tab of yours, an agent's, one you stepped into, one a phone holds.
final class BrowserWindowTests: XCTestCase {
    func testABrowserThatWasJustStartedGivesTheFrontBackUnlessItWasAskedFor() {
        // Started by the service (an agent opened a tab) while the person works elsewhere.
        XCTAssertTrue(BrowserFrontPolicy.givesBack(sinceStarted: 0.4, sinceAsked: nil, hasPrevious: true, done: 0))
        XCTAssertTrue(BrowserFrontPolicy.givesBack(sinceStarted: 3, sinceAsked: 60, hasPrevious: true, done: 1))
        // Asked for here a moment ago: Show Window, a tab opened on the Browser page.
        XCTAssertFalse(BrowserFrontPolicy.givesBack(sinceStarted: 0.4, sinceAsked: 1, hasPrevious: true, done: 0))
        // Still coming up with its tabs, twenty seconds in.
        XCTAssertTrue(BrowserFrontPolicy.givesBack(sinceStarted: 20, sinceAsked: nil, sinceInput: 40, hasPrevious: true, done: 0))
        // The person clicked it forward (its window, its Dock icon) a moment before.
        XCTAssertFalse(BrowserFrontPolicy.givesBack(sinceStarted: 3, sinceAsked: nil, sinceInput: 0.2, hasPrevious: true, done: 0))
        // It has been up for a while: whoever brings it forward now means it.
        XCTAssertFalse(BrowserFrontPolicy.givesBack(sinceStarted: 45, sinceAsked: nil, hasPrevious: true, done: 0))
        XCTAssertFalse(BrowserFrontPolicy.givesBack(sinceStarted: nil, sinceAsked: nil, hasPrevious: true, done: 0))
        // Brought forward again and again right after: the person insists.
        XCTAssertFalse(BrowserFrontPolicy.givesBack(sinceStarted: 2, sinceAsked: nil, hasPrevious: true, done: 2))
        XCTAssertFalse(BrowserFrontPolicy.givesBack(sinceStarted: 0.4, sinceAsked: nil, hasPrevious: false, done: 0))
    }

    /// Audit #1069: only a browser seen starting is looked after, until the person has a hand in it — the keyboard as
    /// much as the mouse; and a give-back on its way stops when they do something meanwhile.
    func testOnlyABrowserSeenStartingIsSentBackAndThePersonsOwnSwitchStands() {
        let t0 = Date(timeIntervalSince1970: 1_000_000)
        var tracker = BrowserFrontTracker()
        // Running before the app watched, first seen when the person ⌘-Tabs to it: theirs.
        XCTAssertFalse(tracker.activated(7, at: t0, sinceAsked: nil, sinceInput: 5, hasPrevious: true))

        // Started by the service in the background, comes forward by itself: sent back.
        tracker.launched(9, at: t0)
        XCTAssertTrue(tracker.activated(9, at: t0.addingTimeInterval(4), sinceAsked: nil, sinceInput: 12, hasPrevious: true))
        // The person ⌘-Tabs to it a moment later (a key, 0.2 s before): it stays, and is theirs from then on.
        XCTAssertFalse(tracker.activated(9, at: t0.addingTimeInterval(6), sinceAsked: nil, sinceInput: 0.2, hasPrevious: true))
        XCTAssertNil(tracker.started[9])
        XCTAssertFalse(tracker.activated(9, at: t0.addingTimeInterval(8), sinceAsked: nil, sinceInput: 9, hasPrevious: true),
                       "coming forward later without a key is not taken for the service's start again")

        // Clicked forward (its Dock icon) while still starting: theirs.
        tracker.launched(11, at: t0)
        XCTAssertFalse(tracker.activated(11, at: t0.addingTimeInterval(2), sinceAsked: nil, sinceInput: 0.1, hasPrevious: true))
        XCTAssertNil(tracker.started[11])

        // Asked for here (Show Window): theirs.
        tracker.launched(13, at: t0)
        XCTAssertFalse(tracker.activated(13, at: t0.addingTimeInterval(1), sinceAsked: 1, sinceInput: 9, hasPrevious: true))
        XCTAssertNil(tracker.started[13])

        // Long started: no longer looked after.
        tracker.launched(15, at: t0)
        XCTAssertFalse(tracker.activated(15, at: t0.addingTimeInterval(45), sinceAsked: nil, sinceInput: 50, hasPrevious: true))
        XCTAssertNil(tracker.started[15])

        // At most two give-backs for one start; an ended process forgotten.
        tracker.launched(17, at: t0)
        XCTAssertTrue(tracker.activated(17, at: t0.addingTimeInterval(1), sinceAsked: nil, sinceInput: 9, hasPrevious: true))
        XCTAssertTrue(tracker.activated(17, at: t0.addingTimeInterval(3), sinceAsked: nil, sinceInput: 9, hasPrevious: true))
        XCTAssertFalse(tracker.activated(17, at: t0.addingTimeInterval(5), sinceAsked: nil, sinceInput: 9, hasPrevious: true))
        tracker.ended(17)
        XCTAssertNil(tracker.started[17])

        // The give-back's second step: on only if nothing was pressed since it began.
        XCTAssertTrue(BrowserFrontPolicy.goesOn(sinceInput: 5, sinceBegun: 0.4))
        XCTAssertFalse(BrowserFrontPolicy.goesOn(sinceInput: 0.1, sinceBegun: 0.4), "the person switched meanwhile")
        XCTAssertTrue(BrowserFrontPolicy.goesOn(sinceInput: nil, sinceBegun: 0.4))
    }

    private func tab(_ owner: BrowserOwner = .you, held: String? = nil, url: String = "https://github.com/l0tk3/AgentSwitch/pulls",
                     status: BrowserTabStatus = .idle, action: BrowserAction? = nil) -> BrowserTab {
        BrowserTab(id: "t1", owner: owner, title: "Pull requests", url: url, site: "github.com", kind: .web, status: status, heldBy: held, action: action)
    }

    private let codex = BrowserOwner(kind: .terminal, id: "k1", label: "codex · AgentSwitch")

    func testTheListSaysWhichBrowserItIsAndWhetherItsTabsHaveWindows() throws {
        let with = try JSONDecoder().decode(BrowserTabList.self, from: Data(#"{"running":true,"groups":[],"engine":"camoufox","windows":true}"#.utf8))
        XCTAssertEqual(with.engine, "camoufox")
        XCTAssertTrue(with.windows)
        // A service from before windows: Chrome, pictures.
        let before = try JSONDecoder().decode(BrowserTabList.self, from: Data(#"{"running":true,"groups":[]}"#.utf8))
        XCTAssertEqual(before.engine, "chrome")
        XCTAssertFalse(before.windows)
        XCTAssertFalse(BrowserTabList.empty.windows)
    }

    func testAWindowIsBroughtForwardAndPicturedOverTheLocalAPI() async throws {
        let transport = StubTransport { request in
            request.url!.path.hasSuffix("/preview") ? (200, "JPEG") : (200, #"{"ok":true}"#)
        }
        let client = DaemonClient(port: 1, transport: transport)
        try await client.showTab(id: "a b")
        let picture = try await client.tabPreview(id: "t1")
        XCTAssertEqual(String(decoding: picture, as: UTF8.self), "JPEG")
        XCTAssertEqual(transport.requests.map { "\($0.httpMethod!) \($0.url!.path(percentEncoded: true))" }, ["POST /browser/tabs/a%20b/show", "GET /browser/tabs/t1/preview"])
    }

    func testWhoHasATabAndWhatCanBeDoneWithIt() {
        // Your own tab.
        let mine = tab()
        XCTAssertEqual(BrowserWindowText.state(mine), .yours)
        XCTAssertEqual(BrowserWindowText.who(mine), "You")
        XCTAssertEqual(BrowserWindowText.buttons(mine), [.show, .copy, .close])
        XCTAssertEqual(BrowserWindowText.primary(mine), .show)

        // An agent's, at work.
        let theirs = tab(codex, status: .busy, action: BrowserAction(tool: "browser_click", description: #"click "Merge pull request""#))
        XCTAssertEqual(BrowserWindowText.state(theirs), .agent)
        XCTAssertEqual(BrowserWindowText.who(theirs), "codex · AgentSwitch")
        XCTAssertEqual(BrowserWindowText.doing(theirs), #"click "Merge pull request""#)
        XCTAssertEqual(BrowserWindowText.buttons(theirs), [.show, .copy, .close])
        XCTAssertTrue(BrowserWindowText.hint(theirs).contains("在它的窗口里操作即视为接手"))

        // You acted in its window: yours until you hand it back.
        let took = tab(codex, held: BrowserDefaults.windowScreen)
        XCTAssertEqual(BrowserWindowText.state(took), .steppedIn)
        XCTAssertEqual(BrowserWindowText.who(took), "You · Taken Over from Codex")
        XCTAssertEqual(BrowserWindowText.buttons(took), [.handBack, .show, .copy])
        XCTAssertEqual(BrowserWindowText.primary(took), .handBack)
        XCTAssertEqual(BrowserWindowText.hint(took), "2 分钟无操作将自动交还。agent 排队等待的操作在交还后继续。")

        // A phone has it: its window is the phone's size meanwhile.
        let away = tab(codex, held: "phone-1a2b3c4d")
        XCTAssertEqual(BrowserWindowText.state(away), .elsewhere)
        XCTAssertEqual(BrowserWindowText.doing(away), "On iPhone · Phone Size")
        XCTAssertEqual(BrowserWindowText.buttons(away), [.show, .copy])
        XCTAssertEqual(BrowserWindowText.hint(away), "正在 iPhone 上使用。手机交还后窗口恢复原来的大小。")
        XCTAssertEqual(BrowserWindowText.doing(tab(held: "dev-9")), "On Another Device")
    }

    func testTheRowsTagSaysWhoHoldsATab() {
        XCTAssertNil(BrowserWindowText.tag(tab()))
        XCTAssertEqual(BrowserWindowText.tag(tab(codex, held: BrowserDefaults.windowScreen)), "You")
        XCTAssertEqual(BrowserWindowText.tag(tab(codex, held: "phone-1a2b3c4d")), "On iPhone")
    }

    /// #1270: the version's folder `active.json` names, read afresh; the older `current` only when there is no such file;
    /// nil when it cannot be read or names a folder the daemon would not make.
    func testWhereTheBrowsersOwnAppIs() throws {
        let fm = FileManager.default
        let home = fm.temporaryDirectory.appendingPathComponent("engine-\(UUID().uuidString.prefix(8))")
        defer { try? fm.removeItem(at: home) }
        let engine = home.appendingPathComponent("browser/engine")
        try fm.createDirectory(at: engine, withIntermediateDirectories: true)
        XCTAssertEqual(BrowserEngineLocation.camoufoxApp(agentswitchHome: home)?.path, engine.appendingPathComponent("camoufox/current/Camoufox.app").path, "no active.json: the older layout")
        let active = engine.appendingPathComponent("active.json")
        func write(_ text: String) throws { try Data(text.utf8).write(to: active) }
        try write(#"{"camoufox":{"folder":"135.0.1-beta.24-a1b2c3d4","installed":{"version":"135.0.1"}},"playwright":{"folder":"1.52.0-x","installed":{"version":"1.52.0"}}}"#)
        XCTAssertEqual(BrowserEngineLocation.camoufoxApp(agentswitchHome: home)?.path, engine.appendingPathComponent("camoufox/135.0.1-beta.24-a1b2c3d4/Camoufox.app").path)
        // An update: the next look finds the new folder.
        try write(#"{"camoufox":{"folder":"136.0-e5f6a7b8","installed":{"version":"136.0"}},"playwright":{"folder":"1.52.0-x","installed":null}}"#)
        XCTAssertEqual(BrowserEngineLocation.camoufoxApp(agentswitchHome: home)?.lastPathComponent, "Camoufox.app")
        XCTAssertEqual(BrowserEngineLocation.camoufoxApp(agentswitchHome: home)?.deletingLastPathComponent().lastPathComponent, "136.0-e5f6a7b8")
        let ok = #""installed":{"version":"1"}"#
        for bad in [#"{"camoufox":{"folder":"..",\#(ok)}}"#, #"{"camoufox":{"folder":".",\#(ok)}}"#, #"{"camoufox":{"folder":"a/b",\#(ok)}}"#,
                    #"{"camoufox":{"folder":"",\#(ok)}}"#, #"{"camoufox":{}}"#, #"{"camoufox":"x"}"#, #"{"camoufox":{"folder":"x",\#(ok)},"camoufx":{}}"#,
                    // Review #1288: as the daemon refuses them — no note, an empty one, a part that is not an object, the other part wrong.
                    #"{"camoufox":{"folder":"x"}}"#, #"{"camoufox":{"folder":"x","installed":{}}}"#, #"{"camoufox":{"folder":"x","installed":{"version":""}}}"#,
                    #"{"playwright":42}"#, #"{"camoufox":{"folder":"x",\#(ok)},"playwright":{"folder":"y"}}"#, "[]", "not json", ""] {
            try write(bad)
            XCTAssertNil(BrowserEngineLocation.camoufoxApp(agentswitchHome: home), bad)
        }
        // A list without Camoufox (only Playwright switched): its `current`, as the daemon has it.
        try write(#"{"playwright":{"folder":"1.52.0-x","installed":{"version":"1.52.0"}}}"#)
        XCTAssertEqual(BrowserEngineLocation.camoufoxApp(agentswitchHome: home)?.path, engine.appendingPathComponent("camoufox/current/Camoufox.app").path)
        try write("{\"camoufox\":{\"folder\":\"\(String(repeating: "a", count: 121))\",\(ok)}}")
        XCTAssertNil(BrowserEngineLocation.camoufoxApp(agentswitchHome: home), "longer than the daemon allows")
        // Unreadable (a folder where the file should be): not the older layout either.
        try fm.removeItem(at: active)
        try fm.createDirectory(at: active, withIntermediateDirectories: true)
        XCTAssertNil(BrowserEngineLocation.camoufoxApp(agentswitchHome: home))
        XCTAssertTrue(BrowserEngineLocation.isEngineFolder("1.2.3_beta-A"))
        XCTAssertFalse(BrowserEngineLocation.isEngineFolder("版本"))
    }

    /// Review #1269: a browser is the service's only when the service is among its parents; one the person opened has
    /// launchd for its parent.
    func testABrowserIsTheServicesOnlyWhenTheServiceStartedIt() {
        let parents: [Int32: Int32] = [500: 400, 400: 300, 300: 1, 600: 1, 700: 650]
        let parent: (Int32) -> Int32? = { parents[$0] }
        XCTAssertTrue(BrowserEngineLocation.isStarted(500, by: 300, parent: parent), "through Playwright's driver")
        XCTAssertTrue(BrowserEngineLocation.isStarted(500, by: 400, parent: parent))
        XCTAssertFalse(BrowserEngineLocation.isStarted(600, by: 300, parent: parent), "opened by the person: launchd's")
        XCTAssertFalse(BrowserEngineLocation.isStarted(700, by: 300, parent: parent), "a parent that cannot be read")
        XCTAssertFalse(BrowserEngineLocation.isStarted(500, by: 1, parent: parent))
        var tracker = BrowserFrontTracker()
        tracker.launched(500, at: Date())
        tracker.release(500)
        XCTAssertNil(tracker.started[500], "the person did something while it was being sent back: theirs")
    }
}
