import XCTest
@testable import Cove

/// Repaired subtitles on every Mac: Repair's Save rescans that title only; a saved copy is replaced when the
/// server's copy changed, kept when it didn't or when the server is too slow; Reload all subtitles clears every one.
@MainActor
final class SubtitleSyncTests: XCTestCase {
    private let a = "1\n00:00:01,000 --> 00:00:02,000\nCa sa mearga\n\n2\n00:00:03,000 --> 00:00:04,000\nAsa e\n"
    private let b = "1\n00:00:01,000 --> 00:00:02,000\nCa s\u{0103} mearg\u{0103}\n\n2\n00:00:03,000 --> 00:00:04,000\nA\u{0219}a e\n"

    private func src(_ f: String) throws -> String {
        try String(contentsOfFile: #filePath.replacingOccurrences(of: "Tests/SubtitleSyncTests.swift", with: f), encoding: .utf8)
    }

    private func tempFile(_ text: String) throws -> URL {
        let u = FileManager.default.temporaryDirectory.appendingPathComponent("subsync-\(UUID().uuidString).srt")
        try text.write(to: u, atomically: true, encoding: .utf8)
        return u
    }

    // MARK: Repair save → rescan of that item only

    func testRepairSaveRescansThatItemOnly() async {
        var rescanned: [String] = []
        let err = await RepairSync.save(itemId: "m1", title: "Film", upload: { nil },
                                        rescan: { rescanned.append($0); return 204 })
        XCTAssertNil(err)
        XCTAssertEqual(rescanned, ["m1"])
    }

    func testFailedUploadDoesNotRescan() async {
        var rescanned: [String] = []
        let err = await RepairSync.save(itemId: "m1", title: "Film", upload: { "Bazarr said no" },
                                        rescan: { rescanned.append($0); return 204 })
        XCTAssertEqual(err, "Bazarr said no")
        XCTAssertTrue(rescanned.isEmpty)
    }

    func testRepairSaveUsesTheItemRefresh() throws {
        let rep = try src("Sources/Classic/Glass3DSubtitleRepair.swift")
        XCTAssertTrue(rep.contains("RepairSync.save(itemId: item.id"))
        let svc = try src("Sources/Admin/ItemAdminService.swift")
        XCTAssertTrue(svc.contains("ItemAdminAPI.refresh(itemId: item.id, mode: .scan"))
    }

    // MARK: Freshness check

    func testVerdict() {
        XCTAssertEqual(SubtitleFreshness.verdict(cached: a, server: a), .unchanged)
        XCTAssertEqual(SubtitleFreshness.verdict(cached: a, server: a.replacingOccurrences(of: "\n", with: "\r\n")), .unchanged)
        XCTAssertEqual(SubtitleFreshness.verdict(cached: a, server: b), .changed)
        XCTAssertEqual(SubtitleFreshness.verdict(cached: a, server: nil), .unknown)
        XCTAssertEqual(SubtitleFreshness.verdict(cached: a, server: "<html>error</html>"), .unknown)
    }

    func testChangedServerCopyReplacesCache() async throws {
        let f = try tempFile(a); defer { try? FileManager.default.removeItem(at: f) }
        let fx = SubtitleFreshness()
        let b = self.b
        let got = await fx.check(key: "k", cacheFile: f, fetch: { b })
        XCTAssertEqual(got, b)
        XCTAssertEqual(try String(contentsOf: f, encoding: .utf8), b)
    }

    func testUnchangedServerCopyKeepsCache() async throws {
        let f = try tempFile(a); defer { try? FileManager.default.removeItem(at: f) }
        let fx = SubtitleFreshness()
        let a = self.a
        let got = await fx.check(key: "k", cacheFile: f, fetch: { a })
        XCTAssertNil(got)
        XCTAssertEqual(try String(contentsOf: f, encoding: .utf8), a)
    }

    func testTimeoutFallsBackToCache() async throws {
        let f = try tempFile(a); defer { try? FileManager.default.removeItem(at: f) }
        let fx = SubtitleFreshness()
        fx.timeout = 0.2
        let b = self.b
        let t0 = Date()
        let got = await fx.check(key: "k", cacheFile: f, fetch: {
            try? await Task.sleep(for: .seconds(5)); return b
        })
        XCTAssertNil(got)
        XCTAssertLessThan(Date().timeIntervalSince(t0), 2)
        XCTAssertEqual(try String(contentsOf: f, encoding: .utf8), a)
    }

    func testCheckedOncePerWindow() async throws {
        let f = try tempFile(a); defer { try? FileManager.default.removeItem(at: f) }
        let fx = SubtitleFreshness()
        let a = self.a, b = self.b
        let t = Date()
        _ = await fx.check(key: "k", cacheFile: f, now: t, fetch: { a })
        // Within the window: no second request, even if the server changed
        let second = await fx.check(key: "k", cacheFile: f, now: t.addingTimeInterval(10), fetch: { b })
        XCTAssertNil(second)
        // After it: checked again
        let third = await fx.check(key: "k", cacheFile: f, now: t.addingTimeInterval(fx.checkValidity + 1), fetch: { b })
        XCTAssertEqual(third, b)
        fx.reset()
    }

    // MARK: Reload all subtitles

    func testReloadAllClearsEverySavedTrack() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("subsync-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let c = SubtitleCache(dir: dir)
        for k in ["https://a|m1|s1|2", "https://a|m2|s1|3|ext~srt~ron~RO~", "https://b|m9|s9|1"] {
            try a.write(to: c.file(k), atomically: true, encoding: .utf8)
        }
        XCTAssertGreaterThan(c.totalBytes(), 0)
        c.clear()
        XCTAssertEqual(c.totalBytes(), 0)
        let fresh = try src("Sources/Shared/SubtitleFreshness.swift")
        XCTAssertTrue(fresh.contains("SubtitleCache.shared.clear()") && fresh.contains("SubtitleFreshness.shared.reset()"))
        let tab = try src("Sources/Settings/MaintenanceTab.swift")
        XCTAssertTrue(tab.contains("emby.reloadAllSubtitles()"))
    }

    func testReloadIsFoundBySearch() {
        let e = SettingsIndex.all.first { $0.n == 99 }
        XCTAssertNotNil(e)
        for word in ["reload all subtitles", "refresh subtitles", "clear subtitle cache"] {
            XCTAssertTrue(e?.synonyms.contains(word) == true, word)
        }
    }
}
