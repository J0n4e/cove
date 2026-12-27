import XCTest
@testable import Cove

/// Settings redesign: 7 tabs, every one of the 106 settings still reachable (inventory + search index), search
/// behaviour, admin-only results, window size tokens, About Cove, and Help naming only tabs that exist.
final class SettingsRedesignTests: XCTestCase {
    private let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    private func src(_ f: String) throws -> String { try String(contentsOf: root.appendingPathComponent(f), encoding: .utf8) }

    // MARK: Tabs

    func testSevenTabsInOrder() {
        XCTAssertEqual(SettingsTab.allCases.map(\.title),
                       ["General", "Home & Libraries", "Playback", "Subtitles", "Servers", "Integrations", "Maintenance"])
        for t in SettingsTab.allCases {
            XCTAssertFalse(t.subtitle.isEmpty, t.title)
            XCTAssertFalse(t.icon.isEmpty, t.title)
        }
    }

    func testStoredTabFallsBackToGeneral() {
        XCTAssertEqual(SettingsTab.from(stored: nil), .general)
        XCTAssertEqual(SettingsTab.from(stored: "about"), .general)     // the old tab names
        XCTAssertEqual(SettingsTab.from(stored: "Connect"), .general)
        XCTAssertEqual(SettingsTab.from(stored: "playback"), .playback)
        XCTAssertEqual(SettingsTab.from(stored: SettingsTab.maintenance.rawValue), .maintenance)
    }

    // MARK: Inventory (plan: 102 settings + 2 from beta 15 + 2 taste recommendations = 106)

    func testEveryInventorySettingIsIndexedOnce() {
        let ns = SettingsIndex.all.map(\.n)
        XCTAssertEqual(ns.count, 108)   // + Weekly rating refresh (beta 4), Clear saved lists (1.20.6 beta 13)
        XCTAssertEqual(Set(ns), Set(1...108))
    }

    func testPerTabCounts() {
        func count(_ t: SettingsTab) -> Int { SettingsIndex.all.filter { $0.tab == t && !$0.aboutWindow }.count }
        XCTAssertEqual(count(.general), 19)
        XCTAssertEqual(count(.homeLibraries), 31)
        XCTAssertEqual(count(.playback), 12)
        XCTAssertEqual(count(.subtitles), 10)
        XCTAssertEqual(count(.servers), 6)
        XCTAssertEqual(count(.integrations), 17)
        XCTAssertEqual(count(.maintenance), 10)
        XCTAssertEqual(SettingsIndex.all.filter(\.aboutWindow).map(\.n).sorted(), [92, 96, 97])   // Cove → About Cove
    }

    func testEveryEntryHasAnAnchorInTheViews() throws {
        let settings = try SettingsSource.all()
        let others = try ["Sources/Notifications/NotificationsSettings.swift", "Sources/Classic/Glass3DBazarrSettings.swift",
                          "Sources/Classic/Glass3DDeleteEverywhere.swift", "Sources/Classic/Glass3DNexviewSettings.swift",
                          "Sources/Classic/Glass3DSignInSecurity.swift"].map(src).joined(separator: "\n")
        let all = settings + others
        for e in SettingsIndex.all where !e.aboutWindow {
            XCTAssertFalse(e.title.isEmpty)
            XCTAssertFalse(e.hint.isEmpty, e.title)
            XCTAssertTrue(all.contains("settingsAnchor(\"\(e.anchor)\")") || all.contains("anchor: \"\(e.anchor)\""),
                          "\(e.title): no view carries anchor \(e.anchor)")
        }
    }

    func testAdvancedCounts() {
        XCTAssertEqual(SettingsIndex.advancedCount(.general, admin: true), 8)
        XCTAssertEqual(SettingsIndex.advancedCount(.general, admin: false), 7)   // Server alerts: admins only
        XCTAssertEqual(SettingsIndex.advancedCount(.maintenance, admin: false), 1)
    }

    // MARK: Search

    func testSearchFindsBySynonym() {
        func first(_ q: String) -> SettingsEntry? { SettingsSearch.results(q, admin: true).first }
        XCTAssertEqual(first("keychain")?.anchor, "keychain")
        XCTAssertEqual(first("debug")?.anchor, "debugLog")
        XCTAssertEqual(first("debug")?.advanced, true)
        XCTAssertEqual(first("gemini")?.tab, .subtitles)
        XCTAssertEqual(first("chromecast")?.anchor, "tvTarget")
        XCTAssertEqual(first("cache")?.tab, .maintenance)
        XCTAssertEqual(first("backup")?.anchor, "backup")
        XCTAssertTrue(SettingsSearch.results("", admin: true).isEmpty)
        XCTAssertTrue(SettingsSearch.results("xyzzy-nothing", admin: true).isEmpty)
        XCTAssertEqual(SettingsSearch.results("AUDIO language", admin: false).first?.anchor, "audioLang")
    }

    func testAdminOnlyResultsHiddenForOthers() {
        let user = SettingsSearch.results("bazarr", admin: false) + SettingsSearch.results("gemini", admin: false)
            + SettingsSearch.results("nexcrate", admin: false) + SettingsSearch.results("server alerts", admin: false)
        XCTAssertTrue(user.allSatisfy { !$0.admin })
        XCTAssertFalse(SettingsSearch.results("bazarr", admin: true).isEmpty)
    }

    func testDuplicateNamesAreRenamed() {
        let titles = SettingsIndex.all.map(\.title)
        XCTAssertTrue(titles.contains("App text size"))
        XCTAssertTrue(titles.contains("Subtitle size"))
        XCTAssertTrue(titles.contains("Subtitle background"))
        XCTAssertFalse(titles.contains("Text size"))
    }

    // MARK: Window, About, clean-up, admin gate

    @MainActor func testWindowSizeTokens() throws {
        typealias W = Glass3DTokens.Window
        XCTAssertEqual(W.settingsWidth, 900); XCTAssertEqual(W.settingsHeight, 680)
        XCTAssertEqual(W.settingsMinWidth, 760); XCTAssertEqual(W.settingsMinHeight, 520)
        XCTAssertEqual(W.settingsContent, 680)
        let s = try src("Sources/Settings.swift")
        XCTAssertTrue(s.contains("setFrameAutosaveName(Self.frameName)"))
        XCTAssertTrue(s.contains("static let frameName = \"CoveSettings\""))
        XCTAssertTrue(s.contains(".resizable"))
        XCTAssertEqual(SettingsNav.lastTabKey, "settingsLastTab")
    }

    func testAboutCoveHasWhatsNewAndNoAboutTab() throws {
        XCTAssertTrue(try src("Sources/AboutWindow.swift").contains("WhatsNew.show()"))
        XCTAssertFalse(try src("Sources/Updater.swift").contains("Button(\"What's New in Cove…\")"))
        XCTAssertTrue(try src("Sources/Settings/SettingsSidebar.swift").contains("static var versionLine"))
    }

    func testDeadSettingsRemoved() throws {
        let s = try SettingsSource.all()
        XCTAssertFalse(s.contains("hoverZoom"))
        XCTAssertFalse(s.contains("struct SeriesSettings"))
        XCTAssertEqual(SeriesSettings.languages.count, 23)
    }

    func testNexcrateAndNexviewAreAdminOnly() throws {
        let s = try src("Sources/Settings/IntegrationsTab.swift")
        XCTAssertTrue(s.contains("SettingsAdminOnly { NexcrateSettingsSection() }"))
        XCTAssertTrue(s.contains("SettingsAdminOnly { NexviewSettingsSection() }"))
        XCTAssertTrue(try src("Sources/Settings/SettingsModel.swift").contains("if profile.admin == true { content }"))
    }

    // MARK: Help

    /// Every "Settings → X" in Help names a tab that exists (other apps' settings excluded).
    func testHelpSettingsPathsNameExistingTabs() {
        let tabs = SettingsTab.allCases.map(\.title)
        for t in HelpTopics.all {
            let text = t.title + "\n" + t.bodyText
            var search = text.startIndex
            while let r = text.range(of: "Settings \u{2192} ", range: search..<text.endIndex) {
                search = r.upperBound
                let from = text.index(r.lowerBound, offsetBy: -12, limitedBy: text.startIndex) ?? text.startIndex
                let before = text[from..<r.lowerBound]
                if before.hasSuffix("Apple TV: ") || before.hasSuffix("System ") { continue }
                let rest = text[r.upperBound...]
                XCTAssertTrue(tabs.contains { rest.hasPrefix($0) }, "\(t.id): Settings → \(rest.prefix(30))")
            }
        }
    }

    func testHelpHasSettingsSections() {
        let t = HelpTopics.all.first { $0.id == "settings" }
        XCTAssertNotNil(t)
        let headings = t?.sections.map(\.heading) ?? []
        for h in ["Tabs", "Search", "Advanced", "About Cove"] { XCTAssertTrue(headings.contains(h), h) }
        for tab in SettingsTab.allCases { XCTAssertTrue(t?.bodyText.contains(tab.title + ":") == true, tab.title) }
    }
}
