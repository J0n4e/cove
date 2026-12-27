import XCTest
@testable import Cove

/// Bazarr UI rules as source guards: admin-only menu entry and card, the delete confirmation, delete blocked for
/// files outside the title's folder, and the reload pipeline after every action.
final class BazarrUITests: XCTestCase {
    private func source(_ path: String) throws -> String {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        return try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)
    }

    // MARK: Menu

    func testMenuEntryAdminsWithBazarrOnly() {
        XCTAssertEqual(ItemAdminAPI.Action.bazarr.title, "Subtitles (Bazarr)\u{2026}")
        for t in ["Movie", "Episode"] {
            XCTAssertTrue(ItemAdminAPI.detailMenu(type: t, admin: true, bazarr: true).contains(.bazarr), t)
            // Always there for admins: its name says whether Bazarr is connected (delete works without it)
            XCTAssertTrue(ItemAdminAPI.detailMenu(type: t, admin: true, bazarr: false).contains(.bazarr), t)
            XCTAssertEqual(ItemAdminAPI.detailMenu(type: t, admin: false, bazarr: true), [], t)
            XCTAssertEqual(ItemAdminAPI.detailMenu(type: t, admin: nil, bazarr: true), [], t)
        }
        for t in ["Series", "Season", "BoxSet"] {
            XCTAssertFalse(ItemAdminAPI.detailMenu(type: t, admin: true, bazarr: true).contains(.bazarr), t)
        }
        // Right after Look for new subtitles
        let m = ItemAdminAPI.detailMenu(type: "Movie", admin: true, bazarr: true)
        XCTAssertEqual(m.firstIndex(of: .bazarr), m.firstIndex(of: .subtitles).map { $0 + 1 })
    }

    func testMenuIsWired() throws {
        let s = try source("Sources/Classic/Glass3DItemAdminMenu.swift")
        XCTAssertTrue(s.contains("bazarr: bazarr.configured"))
        XCTAssertTrue(s.contains("BazarrWindow.open(item, emby: emby, onChange: onChange)"))
        XCTAssertTrue(s.contains("SubtitleFilesWindow.open(item, emby: emby, onChange: onChange)"))
        XCTAssertTrue(s.contains("ItemAdminAPI.menuTitle($0, bazarr: bazarr.configured)"))
        XCTAssertTrue(s.contains("BazarrPageWatch(item: item, onChange: onChange)"))
    }

    func testSettingsCardAdminsOnly() throws {
        let s = try source("Sources/Classic/Glass3DBazarrSettings.swift")
        XCTAssertTrue(s.contains("if profile.admin == true {"))
        XCTAssertTrue(s.contains("Follow Bazarr changes live"))
        XCTAssertTrue(s.contains("Test connection"))
        XCTAssertTrue(try SettingsSource.all().contains("BazarrSettingsSection()"))
        // Live status line words
        XCTAssertTrue(try source("Sources/Integrations/Bazarr/BazarrLive.swift").contains("\"Checking every 30 s\""))
    }

    // MARK: Delete

    func testDeleteNeedsConfirmation() throws {
        let s = try source("Sources/Classic/Glass3DBazarrWindow.swift")
        // The 🗑 only opens the confirmation; model.delete is only called from the confirmation's Delete button
        XCTAssertTrue(s.contains("model.toggle(.delete(sub.id), sub: sub)"))
        XCTAssertEqual(s.components(separatedBy: "model.delete(").count - 1, 1)
        XCTAssertTrue(s.contains("Button(\"Delete\") { model.delete(sub) }"))
        let confirm = s.components(separatedBy: "private struct BazarrDeleteConfirm").last ?? ""
        XCTAssertTrue(confirm.contains("model.delete(sub)"))
        XCTAssertTrue(confirm.contains("Button(\"Cancel\")"))
        XCTAssertEqual(BazarrDeleteText.question(BazarrSubtitle(name: "Romanian", code2: "ro", code3: "rum", path: "/m/a.ro.srt",
                                                                forced: false, hi: false, fileSize: nil, embeddedTrackId: nil), title: "X"),
                       "Delete the Romanian subtitle of \u{201C}X\u{201D}? The file is removed from the disk.")
    }

    func testDeleteBlockedForForeignPath() throws {
        let s = try source("Sources/Classic/Glass3DBazarrWindow.swift")
        // The 🗑 is only drawn for deletable files, and the request itself refuses foreign files
        XCTAssertTrue(s.contains("if BazarrMatcher.canDelete(sub, mediaPath: model.mediaPath) {"))
        XCTAssertTrue(s.contains("BazarrAPI.delete(t, s, mediaPath: mediaPath)"))
        let foreign = BazarrSubtitle(name: "English", code2: "en", code3: "eng", path: "/movies/Mortal Engines (2018)/ME.en.srt",
                                     forced: false, hi: false, fileSize: nil, embeddedTrackId: nil)
        XCTAssertNil(BazarrAPI.delete(.movie(radarrId: 1), foreign, mediaPath: "/movies/1408 (2007)/1408.mkv"))
        // The list itself only holds own-folder files
        XCTAssertTrue(s.contains("BazarrMatcher.ownSubtitles(all, mediaPath: path)"))
    }

    // MARK: Reload after every action

    func testEveryActionRunsTheReloadPipeline() throws {
        let s = try source("Sources/Classic/Glass3DBazarrWindow.swift")
        // All actions go through perform(), which ends with BazarrReload.run
        // Translate runs in TranslateQueue (live progress), which ends with the same BazarrReload.run
        XCTAssertTrue(s.contains("TranslateQueue.shared.start("))
        XCTAssertTrue(try source("Sources/Integrations/Bazarr/BazarrTranslateProgress.swift").contains("await BazarrReload.run(item, emby: emby"))
        for a in ["perform(s.id, .sync,", "perform(s.id, .delete,", "perform(c.id, .download,",
                  "perform(a.rawValue,"] {
            XCTAssertTrue(s.contains(a), a)
        }
        let perform = s.components(separatedBy: "private func perform(").last?.components(separatedBy: "func toggle(").first ?? ""
        XCTAssertTrue(perform.contains("BazarrReload.run(item, emby: emby, deleted: deleted"))
        XCTAssertTrue(perform.contains("if let err = await conn.run(req, action) { rowError[key] = err; ended(false); return }"))
        let store = try source("Sources/Integrations/Bazarr/BazarrStore.swift")
        XCTAssertTrue(store.contains("ItemAdminService.scanSubtitles(item, emby: emby)"))
        XCTAssertTrue(store.contains("await p.setSub(emby, nil)"))   // a deleted subtitle on screen is switched off
        XCTAssertEqual(BazarrReload.message(.download, name: "X"), "Subtitle downloaded for \u{201C}X\u{201D}")
        XCTAssertEqual(BazarrReload.message(.sync, name: "X"), "Subtitle synced for \u{201C}X\u{201D}")
        XCTAssertEqual(BazarrReload.message(.translate, name: "X"), "Subtitle translated for \u{201C}X\u{201D}")
        XCTAssertEqual(BazarrReload.message(.delete, name: "X"), "Subtitle deleted for \u{201C}X\u{201D}")
        XCTAssertEqual(BazarrReload.liveMessage(name: "X"), "Subtitles changed in Bazarr for \u{201C}X\u{201D}")
    }

    func testLiveStopsOnSignOut() throws {
        XCTAssertTrue(try source("Sources/Emby+Auth.swift").contains("BazarrLive.shared.stop(\"signed out\")"))
        XCTAssertTrue(try source("Sources/Classic/Glass3DProfileModel.swift").contains("BazarrLive.shared.install(emby)"))
    }

    func testHelpTopic() {
        let t = HelpTopics.all.first { $0.id == "bazarr" }
        XCTAssertEqual(t?.group, .admin)
        let body = t?.bodyText ?? ""
        for w in ["Settings → Integrations → Bazarr", "Subtitles (Bazarr)…", "Sync…", "Translate…", "Search missing", "Scan disk",
                  "Manual search", "Not in Bazarr", "own folder", "Checking every 30 s"] {
            XCTAssertTrue(body.contains(w), w)
        }
    }
}
