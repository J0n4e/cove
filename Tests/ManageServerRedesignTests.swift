import XCTest
@testable import Cove

/// Manage server in the Settings layout, the scroll-to-top rule on tab/section change, and the form cards.
final class ManageServerRedesignTests: XCTestCase {
    private var root: URL { URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent() }
    private func src(_ p: String) throws -> String { try String(contentsOf: root.appendingPathComponent(p), encoding: .utf8) }

    // MARK: Scroll to top on selection change

    @MainActor func testSettingsTabChangeScrollsToTop() {
        let nav = SettingsNav()
        let tick = nav.scrollTick
        nav.select(.playback)
        XCTAssertEqual(nav.scrollTarget, SidebarScroll.topID)
        XCTAssertEqual(nav.scrollTick, tick + 1)
        nav.select(.general)
        XCTAssertEqual(nav.scrollTarget, SidebarScroll.topID)
        UserDefaults.standard.removeObject(forKey: SettingsNav.lastTabKey)
    }

    @MainActor func testManageServerSectionChangeScrollsToTopAndIsRemembered() {
        let nav = ServerAdminNav()
        let tick = nav.scrollTick
        nav.select(.logs)
        XCTAssertEqual(nav.tab, ServerAdmin.Tab.logs.rawValue)
        XCTAssertEqual(nav.scrollTarget, SidebarScroll.topID)
        XCTAssertEqual(nav.scrollTick, tick + 1)
        XCTAssertEqual(UserDefaults.standard.object(forKey: ServerAdminNav.lastTabKey) as? Int, ServerAdmin.Tab.logs.rawValue)
        UserDefaults.standard.removeObject(forKey: ServerAdminNav.lastTabKey)
        XCTAssertEqual(ServerAdmin.Tab.from(stored: nil), .overview)
        XCTAssertEqual(ServerAdmin.Tab.from(stored: 999), .overview)
    }

    func testContentViewsResetScrollOnSelection() throws {
        let s = try src("Sources/Settings.swift")
        XCTAssertTrue(s.contains(".id(SidebarScroll.topID)"), "top anchor above the header padding")
        XCTAssertTrue(s.contains(".id(nav.tab)"), "a fresh scroll view per tab")
        let m = try src("Sources/Classic/Glass3DServerWindow.swift")
        XCTAssertTrue(m.contains(".id(tab)"), "a fresh section view (and scroll position) per section")
    }

    // MARK: Sections

    @MainActor func testSectionOrderTrashLastCoveHelperConditional() {
        let plain = ServerAdmin.Tab.visible(kind: .jellyfin, isAdmin: true, helper: nil)
        XCTAssertEqual(ServerAdminSidebar.order(plain), [.overview, .users, .libraries, .subtitles, .tasks, .devices, .plugins, .logs, .trash])
        XCTAssertEqual(ServerAdminSidebar.groups(plain).bottom, [.trash])
        XCTAssertFalse(ServerAdminSidebar.groups(plain).main.contains(.trash))
        XCTAssertFalse(plain.contains(.coveHelper))
        let all = Array(ServerAdmin.Tab.allCases)
        let withHelper: [ServerAdmin.Tab] = [.overview, .coveHelper] + all.filter { $0 != .overview && $0 != .coveHelper }
        XCTAssertEqual(ServerAdminSidebar.order(withHelper).first, .overview)
        XCTAssertEqual(ServerAdminSidebar.order(withHelper)[1], .coveHelper)
        XCTAssertEqual(ServerAdminSidebar.order(withHelper).last, .trash)
        for t in all { XCTAssertFalse(t.subtitle.isEmpty); XCTAssertFalse(t.icon.isEmpty) }
    }

    // MARK: Search

    @MainActor func testSearchFindsSectionsAndCards() {
        let visible = ServerAdmin.Tab.visible(kind: .jellyfin, isAdmin: true, helper: nil)
        for t in visible {
            XCTAssertTrue(ServerAdminIndex.results(t.title, visible: visible).contains { $0.tab == t && $0.anchor == nil }, t.title)
        }
        let restart = ServerAdminIndex.results("restart", visible: visible)
        XCTAssertEqual(restart.first?.tab, .overview)
        XCTAssertEqual(restart.first?.anchor, ServerAdminIndex.anchor("Power"))
        XCTAssertTrue(ServerAdminIndex.results("pause keeper", visible: visible).isEmpty, "Cove Helper hidden → no results")
        let withHelper = visible + [.coveHelper]
        XCTAssertEqual(ServerAdminIndex.results("pause keeper", visible: withHelper).first?.tab, .coveHelper)
        XCTAssertTrue(ServerAdminIndex.results("", visible: visible).isEmpty)
    }

    func testEveryCardAnchorExistsInTheViews() throws {
        let views = try ["Sources/Classic/Glass3DServerTabs.swift", "Sources/Classic/Glass3DServerCoveHelper.swift",
                         "Sources/Classic/Glass3DCoveHelperCard.swift", "Sources/Classic/Glass3DSubtitleCheck.swift"].map(src).joined(separator: "\n")
        for e in ServerAdminIndex.all {
            guard let a = e.anchor else { continue }
            let title = String(a.dropFirst("srv.".count))
            XCTAssertTrue(views.contains("ServerAdminCard(title: \"\(title)\"")
                          || (title == ServerTaskGrouping.commonSection && views.contains("ServerAdminCard(title: s.title)")),
                          "\(e.title): no card titled \(title)")
        }
    }

    // MARK: Overview

    func testNowTilesDropMissingData() {
        XCTAssertEqual(ServerNowCard.tiles(streams: 2, transcoding: 1, tasksRunning: 3, users: 14).map(\.1),
                       ["Playing now", "Transcoding", "Tasks running", "Users"])
        XCTAssertEqual(ServerNowCard.tiles(streams: 2, transcoding: nil, tasksRunning: 0, users: nil).map(\.1),
                       ["Playing now", "Tasks running"])
        XCTAssertTrue(ServerNowCard.tiles(streams: nil, transcoding: nil, tasksRunning: nil, users: nil).isEmpty)
    }

    func testSessionsTranscodingAndUserCount() {
        let sessions = #"[{"NowPlayingItem":{},"PlayState":{"PlayMethod":"Transcode"}},{"NowPlayingItem":{},"PlayState":{"PlayMethod":"DirectPlay"}},{"PlayState":{"PlayMethod":"Transcode"}}]"#
        XCTAssertEqual(ServerAdminSessions.transcoding(Data(sessions.utf8)), 1)
        XCTAssertEqual(ServerAdminSessions.activeStreams(Data(sessions.utf8)), 2)
        XCTAssertEqual(ServerAdminSessions.userCount(Data(#"[{"Id":"a"},{"Id":"b"}]"#.utf8)), 2)
        XCTAssertNil(ServerAdminSessions.userCount(Data("{}".utf8)))
    }

    // MARK: Form cards

    func testTestedText() {
        XCTAssertEqual(FormKit.testedText("Connected", minutesAgo: nil), "Connected")
        XCTAssertEqual(FormKit.testedText("Connected", minutesAgo: 0), "Connected \u{00B7} tested just now")
        XCTAssertEqual(FormKit.testedText("Connected", minutesAgo: 2), "Connected \u{00B7} tested 2 min ago")
        let now = Date()
        XCTAssertEqual(FormKit.minutes(since: now.addingTimeInterval(-150), now: now), 2)
        XCTAssertNil(FormKit.minutes(since: nil, now: now))
    }

    func testIntegrationAndServerCardsUseTheFormLook() throws {
        for f in ["Sources/Classic/Glass3DBazarrSettings.swift", "Sources/Classic/Glass3DNexviewSettings.swift",
                  "Sources/Classic/Glass3DDeleteEverywhere.swift", "Sources/Settings/IntegrationsTab.swift",
                  "Sources/Settings/ServersTab.swift", "Sources/Classic/Glass3DSignInSecurity.swift"] {
            let s = try src(f)
            XCTAssertTrue(s.contains("FormCard(title:"), f)
            XCTAssertFalse(s.contains(".textFieldStyle(.roundedBorder).frame(width: 260)"), "\(f): fixed narrow field")
        }
        let nexcrate = try src("Sources/Classic/Glass3DDeleteEverywhere.swift")
        XCTAssertTrue(nexcrate.contains("Signed in with nexcrate"))
        XCTAssertTrue(nexcrate.contains("Enter key instead\\u{2026}"))
        XCTAssertTrue(try src("Sources/Shared/GlassFormKit.swift").contains("Replace\\u{2026}"))
    }

    func testHelpDescribesTheNewLayout() throws {
        let h = try src("Sources/Help/HelpTopics.swift")
        XCTAssertTrue(h.contains("Search server"))
        XCTAssertTrue(h.contains("Trash: at the bottom of the sidebar"))
        XCTAssertTrue(h.contains("Manage server → Cove Helper tab"))
    }
}
