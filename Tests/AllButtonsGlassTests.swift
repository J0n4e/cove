import XCTest

/// Owner: every real action button in the app has the 3D glass look (GlassButtonStyle / AboutButton / HoverButton /
/// classicGlassPill). This scans Sources for flat system button styles and system alerts.
final class AllButtonsGlassTests: XCTestCase {
    private let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()

    private func sources() throws -> [(String, String)] {
        let base = root.appendingPathComponent("Sources")
        guard let e = FileManager.default.enumerator(at: base, includingPropertiesForKeys: nil) else { return [] }
        var out: [(String, String)] = []
        for case let u as URL in e where u.pathExtension == "swift" {
            let rel = String(u.path.dropFirst(base.path.count + 1))
            out.append((rel, try String(contentsOf: u, encoding: .utf8)))
        }
        XCTAssertGreaterThan(out.count, 50, "Sources scan found too few files")
        return out
    }
    private func src(_ f: String) throws -> String {
        try String(contentsOf: root.appendingPathComponent("Sources/" + f), encoding: .utf8)
    }

    /// Files allowed to keep a system NSAlert, with the reason. Empty: every message / confirm is a glass window.
    static let alertAllowlist: [String: String] = [:]

    func testNoFlatSystemButtonStyles() throws {
        for (name, text) in try sources() {
            for bad in [".buttonStyle(.bordered)", ".buttonStyle(.borderedProminent)", ".buttonStyle(.borderless)",
                        ".buttonStyle(BorderedButtonStyle", ".buttonStyle(BorderlessButtonStyle",
                        ".buttonStyle(BorderedProminentButtonStyle"] {
                XCTAssertFalse(text.contains(bad), "\(name): \(bad) is a flat system button; use GlassButtonStyle / AboutButton / HoverButton")
            }
        }
    }

    func testNoSystemAlertsOutsideAllowlist() throws {
        for (name, text) in try sources() where Self.alertAllowlist[name] == nil {
            XCTAssertFalse(text.contains("NSAlert("), "\(name): use GlassMessage.show / GlassMessage.confirm, not NSAlert")
        }
        for (_, reason) in Self.alertAllowlist { XCTAssertFalse(reason.isEmpty, "every allowlisted NSAlert needs a reason") }
    }

    func testGlassConfirmKeepsKeysAndRoles() throws {
        let t = try src("GlassMessage.swift")
        XCTAssertTrue(t.contains("struct GlassConfirmView"))
        XCTAssertTrue(t.contains("GlassButtonStyle(.destructive)"), "the confirm button is the red glass button")
        XCTAssertTrue(t.contains("Button(role: .destructive)"), "keeps the destructive role")
        XCTAssertTrue(t.contains(".keyboardShortcut(.defaultAction)"), "Return = Cancel, as the old alert")
        XCTAssertTrue(t.contains(".onExitCommand { answer(false) }"), "Esc cancels")
        XCTAssertTrue(try src("Security.swift").contains("await GlassMessage.confirm("))
        XCTAssertTrue(try src("Settings/ServersTab.swift").contains("GlassMessage.show(\"Couldn't reach"))
    }

    /// The buttons this round moved onto the glass family stay there.
    func testFormerlyFlatButtonsAreGlass() throws {
        let expect: [(String, String)] = [
            ("RatingButton.swift", "Button(\"Clear Rating\") { pick(0) }.buttonStyle(GlassButtonStyle(.secondary))"),
            ("Trailer.swift", "Label(\"Watch on YouTube\", systemImage: \"arrow.up.right.square\").classicGlassPill(size: 34, iconOnly: false)"),
            ("Settings/ServersTab.swift", ".buttonStyle(HoverButton(backing: true)).tip(\"Remove this server and its sign-in\")"),
            ("Settings/IntegrationsTab.swift", ".buttonStyle(HoverButton(backing: true)).tip(\"Copy\")"),
            ("Classic/Glass3DCast.swift", ".buttonStyle(HoverButton(backing: true)).helpLabel(\"Dismiss\")"),
            ("Classic/Glass3DPlayerPanels.swift", ".buttonStyle(HoverButton(backing: true)).helpLabel(\"Back\")"),
            ("Classic/Glass3DServerLibraries.swift", ".buttonStyle(HoverButton(backing: true)).help(\"Remove this folder from the library\")"),
            ("Classic/Glass3DMetadataEditor.swift", ".buttonStyle(HoverButton(backing: true)).helpLabel(\"Open on"),
            ("Classic/Glass3DMetadataEditor.swift", ".buttonStyle(HoverButton(backing: true)).helpLabel(\"Remove\")"),
            ("Classic/ClassicPlayer.swift", "label: { Image(systemName: \"plus.circle\") }.buttonStyle(HoverButton(backing: true))"),
            ("Classic/ClassicPlayer.swift", "Button(\"Retry with transcoding\") { Task { await model.retryTranscoded(emby) } }.buttonStyle(GlassButtonStyle(.secondary))"),
            ("Notifications/NotificationCenterViews.swift", "NotificationActionButton(title: \"Show all\")"),
            ("Notifications/NotificationCenterViews.swift", "NotificationActionButton(title: \"Clear all\", icon: \"trash\")"),
            ("Notifications/NotificationCenterViews.swift", ".buttonStyle(HoverButton(backing: true)).helpLabel(toast ? \"Close\" : \"Remove\")"),
        ]
        for (f, s) in expect { XCTAssertTrue(try src(f).contains(s), "\(f): \(s)") }
    }

    /// Unstyled Buttons in Settings pick up the glass secondary style from the section container.
    func testSettingsSectionsGiveButtonsTheGlassLook() throws {
        XCTAssertTrue(try src("Settings.swift").contains(".buttonStyle(GlassButtonStyle(.secondary))"))
    }
}
