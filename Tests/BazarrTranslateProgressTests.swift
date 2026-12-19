import XCTest
@testable import Cove

/// Live Translate progress in the Subtitles window (Bazarr's /api/system/jobs progress fields).
final class BazarrTranslateProgressTests: XCTestCase {
    func testDecodeWithProgressFields() {
        let json = """
        {"data":[{"job_id":70,"job_name":"Translating from EN to RO using Gemini","status":"running",
                  "is_progress":true,"progress_value":120,"progress_max":840,"progress_message":"/movies/X/X.en.srt"}]}
        """
        let j = BazarrDecode.jobs(Data(json.utf8))
        XCTAssertEqual(j.count, 1)
        XCTAssertEqual(j[0].progressValue, 120)
        XCTAssertEqual(j[0].progressMax, 840)
        XCTAssertEqual(j[0].progressMessage, "/movies/X/X.en.srt")
        XCTAssertEqual(BazarrJobs.state(j), .running)
    }

    func testDecodeWithoutProgressFields() {
        let json = #"{"data":[{"job_id":71,"job_name":"Translated from EN to RO using Google","status":"completed"}]}"#
        let j = BazarrDecode.jobs(Data(json.utf8))
        XCTAssertNil(j[0].progressValue)
        XCTAssertNil(j[0].progressMax)
        XCTAssertEqual(j[0].progressMessage, "")
        XCTAssertEqual(BazarrJobs.state(j), .done)
        // Older shape still equal to the plain init
        XCTAssertEqual(j[0], BazarrJob(id: 71, name: "Translated from EN to RO using Google", status: "completed"))
    }

    func testDecodeNullProgress() {
        let json = #"{"data":[{"job_id":72,"job_name":"Translating from EN to RO","status":"pending","progress_value":null,"progress_max":0}]}"#
        let j = BazarrDecode.jobs(Data(json.utf8))
        XCTAssertNil(j[0].progressValue)
        XCTAssertEqual(j[0].progressMax, 0)
        XCTAssertNil(TranslateProgress.fraction(value: j[0].progressValue, max: j[0].progressMax))
    }

    func testStatuses() {
        XCTAssertEqual(BazarrJobs.state([BazarrJob(id: 1, name: "t", status: "failed")]), .failed)
        XCTAssertEqual(BazarrJobs.state([BazarrJob(id: 1, name: "t", status: "canceled")]), .failed)
        XCTAssertEqual(BazarrJobs.state([BazarrJob(id: 1, name: "t", status: "pending")]), .running)
    }

    func testFractionAndText() {
        XCTAssertEqual(TranslateProgress.fraction(value: 210, max: 840)!, 0.25, accuracy: 0.0001)
        XCTAssertEqual(TranslateProgress.fraction(value: 900, max: 840), 1)
        XCTAssertNil(TranslateProgress.fraction(value: 5, max: nil))
        XCTAssertEqual(TranslateProgress.statusText(language: "Romanian", value: 120, max: 840, elapsed: 30),
                       "Translating to Romanian\u{2026} 120 of 840 lines")
        // Lingarr (max 1) and no progress: elapsed time instead
        XCTAssertEqual(TranslateProgress.statusText(language: "Romanian", value: 0, max: 1, elapsed: 125),
                       "Translating to Romanian\u{2026} running for 2 min")
        XCTAssertEqual(TranslateProgress.statusText(language: "Romanian", value: nil, max: nil, elapsed: 45),
                       "Translating to Romanian\u{2026} running for 45 s")
        XCTAssertEqual(TranslateProgress.doneText(language: "Romanian"), "Romanian ready")
    }

    func testSmoothCreepStaysBelowNextUpdate() {
        let at0 = TranslateProgress.smoothed(value: 100, max: 1000, since: 0, secondsPerLine: 0.2)!
        let later = TranslateProgress.smoothed(value: 100, max: 1000, since: 60, secondsPerLine: 0.2)!
        XCTAssertEqual(at0, 0.1, accuracy: 0.0001)
        XCTAssertGreaterThan(later, at0)
        XCTAssertLessThan(later, 0.15)       // never more than one batch (5 %) ahead
        XCTAssertEqual(TranslateProgress.smoothed(value: 1000, max: 1000, since: 5, secondsPerLine: nil), 1)
        XCTAssertNil(TranslateProgress.smoothed(value: nil, max: nil, since: 5, secondsPerLine: nil))
    }

    func testMissingLineWhileTranslating() {
        let ro = BazarrLanguage(name: "Romanian", code2: "ro", code3: "rum")
        let fr = BazarrLanguage(name: "French", code2: "fr", code3: "fre")
        let both = TranslateProgress.missingLines([ro, fr], translating: ["ro"])
        XCTAssertEqual(both.missing, "Missing: French")
        XCTAssertEqual(both.translating, "Romanian: translating\u{2026}")
        let only = TranslateProgress.missingLines([ro], translating: ["RO"])
        XCTAssertNil(only.missing)
        XCTAssertEqual(only.translating, "Romanian: translating\u{2026}")
        let none = TranslateProgress.missingLines([ro], translating: [])
        XCTAssertEqual(none.missing, "Missing: Romanian")
        XCTAssertNil(none.translating)
    }

    func testTimeoutAndFailureText() {
        XCTAssertEqual(TranslateProgress.timeoutText(), "Still running in Bazarr \u{2014} check later")
        XCTAssertEqual(TranslateProgress.limit, 30 * 60)
        let f = BazarrJob(id: 3, name: "Translated from EN to RO", status: "failed",
                          progressMessage: "Google translation failed: quota exceeded")
        XCTAssertEqual(TranslateProgress.failureText(f), "Google translation failed: quota exceeded")
        // A file name as the message is not a reason
        let g = BazarrJob(id: 3, name: "x", status: "failed", progressMessage: "/movies/X/X.en.srt")
        XCTAssertTrue(TranslateProgress.failureText(g).hasPrefix("Bazarr couldn't translate"))
        XCTAssertEqual(TranslateProgress.failureText(BazarrJob(id: 3, name: "x", status: "canceled")),
                       "The translation was cancelled in Bazarr.")
    }

    func testKeyAndLogLine() {
        XCTAssertEqual(TranslateProgress.key(itemId: "abc", language: "RO"), "abc|ro")
        XCTAssertEqual(TranslateProgress.logLine(jobId: 9, value: 12, max: 80), "translate: job 9 progress 12/80")
        XCTAssertEqual(TranslateProgress.elapsedText(59), "running for 59 s")
        XCTAssertEqual(TranslateProgress.elapsedText(60), "running for 1 min")
    }

    func testWindowUsesTheQueue() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let w = try String(contentsOf: root.appendingPathComponent("Sources/Classic/Glass3DBazarrWindow.swift"), encoding: .utf8)
        XCTAssertTrue(w.contains("TranslateQueue.shared.start("))
        XCTAssertTrue(w.contains("BazarrTranslateProgressView(run:"))
        XCTAssertTrue(w.contains("TranslateProgress.missingLines("))
    }
}
