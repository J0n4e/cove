import XCTest
@testable import Cove

/// Beta 13: "Sync Bazarr now" (task ids, request), server Repair on Jellyfin (upload body, delete-only-after-success
/// ordering, button visibility + one-line hints) and the Help text's limits.
final class ServerSubtitleRepairTests: XCTestCase {
    private let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    private func src(_ f: String) throws -> String { try String(contentsOf: root.appendingPathComponent(f), encoding: .utf8) }

    private func file(_ i: Int, _ path: String, codec: String? = "subrip", lang: String? = "rum") -> ServerSubtitleFile {
        ServerSubtitleFile(index: i, path: path, language: lang, title: "", forced: false, hi: false, codec: codec)
    }

    // MARK: Sync Bazarr now

    func testSyncTaskIdPerKind() {
        XCTAssertEqual(BazarrAPI.syncTaskId(series: false), "update_movies")
        XCTAssertEqual(BazarrAPI.syncTaskId(series: true), "update_series")
        let r = BazarrAPI.runSyncTask(series: false)
        XCTAssertEqual(r.method, "POST")
        XCTAssertEqual(r.path, "/api/system/tasks")
        XCTAssertEqual(r.form.map { $0.0 + "=" + $0.1 }, ["taskid=update_movies"])
        XCTAssertEqual(String(data: BazarrAPI.runSyncTask(series: true).body ?? Data(), encoding: .utf8), "taskid=update_series")
    }

    func testResyncTimingAndTexts() {
        XCTAssertEqual(BazarrWindowText.resyncAttempts(), 12)   // every 5 s for 60 s
        XCTAssertEqual(BazarrWindowText.syncing, "Bazarr is syncing\u{2026}")
        XCTAssertTrue(BazarrWindowText.stillMissing.hasPrefix("Still not in Bazarr."))
        XCTAssertTrue(BazarrWindowText.stillMissing.contains("Repair below works without Bazarr"))
        XCTAssertEqual(BazarrWindowText.resyncLog(series: false, found: true, seconds: 10),
                       "bazarr: sync now (update_movies): found after 10 s")
    }

    // MARK: Upload request

    func testUploadBody() throws {
        let r = ServerRepairAPI.upload(itemId: "abc", language: "rum", forced: true, hi: false, text: "1\nș")
        XCTAssertEqual(r.method, "POST")
        XCTAssertEqual(r.path, "/Videos/abc/Subtitles")
        XCTAssertEqual(r.contentType, "application/json")
        let b = try JSONDecoder().decode(ServerRepairAPI.UploadBody.self, from: XCTUnwrap(r.body))
        XCTAssertEqual(b.Language, "ro")
        XCTAssertEqual(b.Format, "srt")
        XCTAssertTrue(b.IsForced)
        XCTAssertFalse(b.IsHearingImpaired)
        XCTAssertEqual(b.Data, Data("1\nș".utf8).base64EncodedString())
        XCTAssertEqual(String(data: try XCTUnwrap(Data(base64Encoded: b.Data)), encoding: .utf8), "1\nș")
    }

    func testLanguageCodes() {
        XCTAssertEqual(ServerRepairAPI.language3("ron"), "ron")
        XCTAssertEqual(ServerRepairAPI.language3("RUM"), "rum")
        for c in ["ron", "rum", "ro"] { XCTAssertEqual(ServerRepairAPI.language2(c), "ro") }
        XCTAssertEqual(ServerRepairAPI.language2("eng"), "en")
        XCTAssertEqual(ServerRepairAPI.language2(nil), "und")
        XCTAssertEqual(ServerRepairAPI.uploadLanguage("ron", forced: false, hi: false, existing: ["/m/F.ron.srt"]), "ro")
        XCTAssertEqual(ServerRepairAPI.uploadLanguage("ron", forced: false, hi: false, existing: ["/m/F.RO.srt"]), "ron")
        XCTAssertEqual(ServerRepairAPI.uploadLanguage("ron", forced: true, hi: false, existing: ["/m/F.ro.srt"]), "ro")
        XCTAssertEqual(ServerRepairAPI.language3("ro"), "rum")
        XCTAssertEqual(ServerRepairAPI.language3("en"), "eng")
        XCTAssertEqual(ServerRepairAPI.language3(nil), "und")
        XCTAssertEqual(ServerRepairAPI.language3(""), "und")
    }

    // MARK: Delete only after a successful upload

    func testDeleteOnlyAfterUploadAndNewFileListed() {
        let old = file(3, "/m/RED 2 (2013).rum.srt")
        let before = [old]
        let after = [file(3, "/m/RED 2 (2013).rum.srt"), file(4, "/m/RED 2 (2013).rum.0.srt")]
        XCTAssertNil(ServerRepairAPI.indexToDelete(uploadOK: false, oldPath: old.path, before: before, after: after))
        XCTAssertNil(ServerRepairAPI.indexToDelete(uploadOK: true, oldPath: old.path, before: before, after: before))   // not listed yet
        XCTAssertEqual(ServerRepairAPI.indexToDelete(uploadOK: true, oldPath: old.path, before: before, after: after), 3)
        // the old file's index moved after the rescan: the CURRENT index is deleted
        let moved = [file(5, "/m/RED 2 (2013).rum.0.srt"), file(6, "/m/RED 2 (2013).rum.srt")]
        XCTAssertEqual(ServerRepairAPI.indexToDelete(uploadOK: true, oldPath: old.path, before: before, after: moved), 6)
        XCTAssertEqual(ServerRepairAPI.newFile(before: before, after: moved)?.path, "/m/RED 2 (2013).rum.0.srt")
    }

    func testStepOrder() {
        let old = file(3, "/m/a.rum.srt")
        let after = [old, file(4, "/m/a.rum.0.srt")]
        XCTAssertEqual(ServerRepairAPI.steps(uploadOK: false, oldPath: old.path, before: [old], after: after), [.upload])
        XCTAssertEqual(ServerRepairAPI.steps(uploadOK: true, oldPath: old.path, before: [old], after: after), [.upload, .rescan, .delete(3)])
        XCTAssertEqual(ServerRepairAPI.steps(uploadOK: true, oldPath: old.path, before: [old], after: [old]),
                       [.upload, .rescan, .keptOld("the new file isn't listed yet")])
        XCTAssertEqual(ServerRepairAPI.logLine([.upload, .rescan, .delete(3)]), "server repair: upload \u{2192} rescan \u{2192} delete old #3")
    }

    // MARK: Who sees Repair…

    func testButtonVisibility() {
        XCTAssertNil(ServerRepairAPI.block(isJellyfin: true, isAdmin: true, codec: "subrip", path: "/a.srt"))
        XCTAssertNil(ServerRepairAPI.block(isJellyfin: true, isAdmin: true, codec: "ass", path: "/a.ass"))
        XCTAssertNil(ServerRepairAPI.block(isJellyfin: true, isAdmin: true, codec: nil, path: "/a.vtt"))
        XCTAssertEqual(ServerRepairAPI.block(isJellyfin: false, isAdmin: true, codec: "subrip", path: "/a.srt"), .emby)
        XCTAssertEqual(ServerRepairAPI.block(isJellyfin: true, isAdmin: false, codec: "subrip", path: "/a.srt"), .notAdmin)
        XCTAssertEqual(ServerRepairAPI.block(isJellyfin: true, isAdmin: nil, codec: "subrip", path: "/a.srt"), .notAdmin)
        XCTAssertEqual(ServerRepairAPI.block(isJellyfin: true, isAdmin: true, codec: "PGSSUB", path: "/a.sup"), .picture)
        XCTAssertEqual(ServerRepairAPI.block(isJellyfin: true, isAdmin: true, codec: "dvdsub", path: "/a.sub"), .picture)
        XCTAssertEqual(ServerRepairAPI.block(isJellyfin: true, isAdmin: true, codec: "subrip", path: "/a.srt", external: false), .picture)
        XCTAssertEqual(ServerRepairAPI.Block.emby.hint, "Needs Jellyfin")
        XCTAssertEqual(ServerRepairAPI.Block.notAdmin.hint, "Admins only")
        XCTAssertEqual(ServerRepairAPI.Block.picture.hint, "Picture subtitles can't be repaired")
    }

    // MARK: Help

    func testHelpStatesTheLimits() throws {
        let help = try src("Sources/Help/HelpTopics.swift")
        XCTAssertTrue(help.contains("Limits of server Repair"))
        XCTAssertTrue(help.contains("Works only on Jellyfin (10.8 or newer)"))
        XCTAssertTrue(help.contains("Needs an admin account"))
        XCTAssertTrue(help.contains("Only text subtitles (SRT, ASS/SSA, VTT)"))
        XCTAssertTrue(help.contains("Sync Bazarr now only helps once nexcrate has sent the film to Bazarr"))
        let t = try XCTUnwrap(HelpTopics.all.first { $0.id == "subtitle-repair" })
        XCTAssertTrue(t.sections.contains { $0.heading == "Films Bazarr doesn't know" })
        XCTAssertTrue(t.sections.contains { $0.heading == "Limits of server Repair" })
    }

    func testBackupDecodesOlderFiles() throws {
        // Backups written before beta 13 have no viaServer / serverPath
        let old = #"{"server":"s","itemId":"i","itemName":"n","code2":"ro","forced":false,"hi":false,"fileName":"f","created":"2026-01-01T00:00:00Z","text":"t"}"#
        let dec = JSONDecoder(); dec.dateDecodingStrategy = .iso8601
        let b = try dec.decode(RepairBackup.self, from: Data(old.utf8))
        XCTAssertNil(b.viaServer)
        XCTAssertNil(b.serverPath)
    }

    func testNonRomanianPlanOnlyAutomaticFixes() throws {
        let cues = try XCTUnwrap(RepairSRT.parse("1\n00:00:01,000 --> 00:00:02,000\nHello there\n"))
        let p = ServerSubtitleRepairWork.encodingPlan(cues, convertedFrom: nil)
        XCTAssertTrue(p.preview.isEmpty)
        XCTAssertEqual(p.autoFixes, 0)
    }
}
