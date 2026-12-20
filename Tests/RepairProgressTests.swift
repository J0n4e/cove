import XCTest
@testable import Cove

/// Subtitle Repair polish (beta 10): the progress bar's value, the method label (incl. old backups without a
/// method) and the Subtitles window's height fit.
final class RepairProgressTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_000_000)

    func testParseLines() {
        XCTAssertEqual(RepairProgressStep.parse("Gemini: batch 3 of 9\u{2026}"), RepairProgressStep(done: 2, total: 9))
        XCTAssertEqual(RepairProgressStep.parse("Gemini is busy: batch 3 of 9 again in 6 s\u{2026}"),
                       RepairProgressStep(done: 2, total: 9, waiting: true))
        XCTAssertEqual(RepairProgressStep.parse("Adding diacritics\u{2026}"), RepairProgressStep(done: 0, total: 1, quick: true))
        XCTAssertNil(RepairProgressStep.parse("Reading the subtitle\u{2026}"))
        XCTAssertNil(RepairProgressStep.parse("Gemini is adding diacritics\u{2026}"))
        XCTAssertNil(RepairProgressStep.parse("Bazarr: batch 1 of 2"))
    }

    func testValueIsDoneBatchesPlusCappedCreep() {
        XCTAssertEqual(RepairProgressTracker.value(done: 2, total: 4, elapsed: 0, expected: 20), 0.5, accuracy: 1e-9)
        // creep never reaches the next step, however long the batch takes
        let long = RepairProgressTracker.value(done: 2, total: 4, elapsed: 10_000, expected: 20)
        XCTAssertLessThan(long, 0.75)
        XCTAssertGreaterThan(long, 0.7)
        let mid = RepairProgressTracker.value(done: 2, total: 4, elapsed: 20, expected: 20)
        XCTAssertGreaterThan(mid, 0.5); XCTAssertLessThan(mid, long)
        XCTAssertEqual(RepairProgressTracker.value(done: 4, total: 4, elapsed: 0, expected: 20), 1)
        XCTAssertEqual(RepairProgressTracker.value(done: 0, total: 0, elapsed: 5, expected: 20), 0)
    }

    func testTrackerMovesOnPerBatchAndHoldsWhileBusy() throws {
        var t = RepairProgressTracker()
        t.update("Gemini: batch 1 of 4\u{2026}", now: t0)
        XCTAssertEqual(try XCTUnwrap(t.value(now: t0)), 0, accuracy: 1e-9)
        let a = try XCTUnwrap(t.value(now: t0.addingTimeInterval(10)))
        XCTAssertGreaterThan(a, 0); XCTAssertLessThan(a, 0.25)
        // busy: the bar holds where it was
        t.update("Gemini is busy: batch 1 of 4 again in 6 s\u{2026}", now: t0.addingTimeInterval(10))
        XCTAssertEqual(try XCTUnwrap(t.value(now: t0.addingTimeInterval(16))), a, accuracy: 1e-9)
        XCTAssertEqual(try XCTUnwrap(t.value(now: t0.addingTimeInterval(60))), a, accuracy: 1e-9)
        // the next batch starts at its step and never goes back
        t.update("Gemini: batch 2 of 4\u{2026}", now: t0.addingTimeInterval(30))
        let b = try XCTUnwrap(t.value(now: t0.addingTimeInterval(30)))
        XCTAssertEqual(b, 0.25, accuracy: 1e-9)
        XCTAssertGreaterThan(b, a)
        XCTAssertLessThan(try XCTUnwrap(t.value(now: t0.addingTimeInterval(3_000))), 0.5)
        // a line without a step (saving) hides the bar
        t.update("Saving through Bazarr\u{2026}", now: t0.addingTimeInterval(40))
        XCTAssertNil(t.value(now: t0.addingTimeInterval(40)))
    }

    func testWordListIsAQuickStep() throws {
        var t = RepairProgressTracker()
        t.update("Adding diacritics\u{2026}", now: t0)
        let v = try XCTUnwrap(t.value(now: t0.addingTimeInterval(3)))
        XCTAssertGreaterThan(v, 0.7)
        XCTAssertLessThan(v, 1)
    }

    func testMethodLabels() {
        XCTAssertEqual(RepairMethod.label(.gemini), "Repaired with Gemini")
        XCTAssertEqual(RepairMethod.label(.geminiAndWordList), "Repaired with Gemini + word list")
        XCTAssertEqual(RepairMethod.label(.wordList), "Repaired with word list")
        XCTAssertEqual(RepairMethod.label(nil), "Repaired")
        XCTAssertEqual(RepairMethod.badge(.gemini), "Repaired with Gemini \u{00B7} backup kept")
        XCTAssertEqual(RepairMethod.badge(nil), "Repaired \u{00B7} backup kept")
    }

    func testOldBackupWithoutMethodStillLoadsAndMethodIsSaved() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("cove-repair-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = RepairBackupStore(dir: dir)
        let b = RepairBackup(server: "https://s", itemId: "i1", itemName: "Film", code2: "ro", forced: false, hi: false,
                             fileName: "Film.ro.srt", created: Date(timeIntervalSince1970: 1_000_000), text: "ORIGINAL")
        // a backup written by an older Cove: no "method" key
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let legacy = #"{"server":"https://s","itemId":"i1","itemName":"Film","code2":"ro","forced":false,"hi":false,"fileName":"Film.ro.srt","created":"1970-01-12T13:46:40Z","text":"ORIGINAL"}"#
        try Data(legacy.utf8).write(to: dir.appendingPathComponent(b.key + ".json"))
        let old = try XCTUnwrap(store.load(b.key))
        XCTAssertNil(old.method)
        XCTAssertEqual(RepairMethod.badge(old.method), "Repaired \u{00B7} backup kept")
        store.setMethod(b.key, .geminiAndWordList)
        XCTAssertEqual(store.load(b.key)?.method, .geminiAndWordList)
        XCTAssertEqual(store.load(b.key)?.text, "ORIGINAL")
    }

    func testPlanKindDefaultsToWordList() {
        XCTAssertEqual(RepairPlan(text: "", summary: "", preview: [], method: "").kind, .wordList)
    }

    func testWindowFitGrowsShrinksAndClamps() {
        XCTAssertEqual(WindowFit.height(content: 500, screenFree: 1000), 500)
        XCTAssertEqual(WindowFit.height(content: 300.2, screenFree: 1000), 301)            // shrinks with the content
        XCTAssertEqual(WindowFit.height(content: 2000, screenFree: 1000), 940)            // never past the screen
        XCTAssertEqual(WindowFit.height(content: 50, screenFree: 1000), WindowFit.minHeight)
        XCTAssertEqual(WindowFit.height(content: 500, screenFree: 100), WindowFit.minHeight)
        XCTAssertFalse(WindowFit.shouldResize(from: 500, to: 501))
        XCTAssertTrue(WindowFit.shouldResize(from: 700, to: 500))
        XCTAssertTrue(WindowFit.shouldResize(from: 500, to: 700))
    }

    func testWindowFitFrameHeightAddsTitlebarInset() {
        XCTAssertEqual(WindowFit.frameHeight(content: 500, topInset: 28, screenFree: 1000), 528)   // content + inset exactly
        XCTAssertEqual(WindowFit.frameHeight(content: 300, topInset: 28, screenFree: 1000), 328)   // shrinks too
        XCTAssertEqual(WindowFit.frameHeight(content: 2000, topInset: 28, screenFree: 1000), 940)  // clamps to the screen
        XCTAssertEqual(WindowFit.frameHeight(content: 50, topInset: 28, screenFree: 1000), WindowFit.minHeight)
        XCTAssertEqual(WindowFit.frameHeight(content: 500, topInset: -5, screenFree: 1000), 500)   // never negative
    }

    func testOtherFilesHeadingAndHelp() throws {
        let src = try String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Sources/Classic/Glass3DSubtitleFiles.swift"), encoding: .utf8)
        XCTAssertTrue(src.contains("\"Other files on the server\""))
        XCTAssertFalse(src.contains("\"Subtitle files on the server\""))
        let help = HelpTopics.all.flatMap { $0.sections.flatMap { $0.blocks.map(\.plain) } }.joined(separator: " ")
        XCTAssertTrue(help.contains("Repaired with Gemini"))
        XCTAssertTrue(help.contains("progress bar"))
    }
}
