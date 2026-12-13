import XCTest
import AppKit
@testable import Cove

/// Subtitle Repair review: ticked changes, the ca / că check after Gemini, the busy backoff, the summary words,
/// and the quit question sized to its content.
final class RepairReviewTests: XCTestCase {
    private func cue(_ n: Int, _ lines: [String]) -> RepairCue {
        RepairCue(number: "\(n)", timing: "00:00:0\(n % 10),000 --> 00:00:0\(n % 10),900", lines: lines)
    }

    // MARK: ca … să guard

    /// Gemini's answer run through validate(): what ends up in the cue.
    private func afterGemini(_ original: [String], _ ai: [String]) -> GeminiAPI.BatchResult {
        GeminiAPI.validate([(1, cue(1, original))], answer: [1: ai.joined(separator: GeminiAPI.lineBreak)])
    }

    func testCaBeforeLaterSaStaysCa() {
        // the owner's '2 Guns' line: "ca nimic din asta să nu fie" needs ca
        let r = afterGemini(["Ca sa facem ca nimic din asta", "sa nu fie problema marinei."],
                            ["Ca să facem că nimic din asta", "să nu fie problema marinei."])
        XCTAssertEqual(r.cues[0].lines, ["Ca să facem ca nimic din asta", "să nu fie problema marinei."])
        XCTAssertEqual(r.unsure, 1)
        XCTAssertEqual(r.fixed, 2, "sa → să twice; the reverted că doesn't count as fixed")
    }

    func testThatCaBeforeOSaStaysCa() {
        // "Prima este că o să poți": "o să" is the future, so că is right
        let r = afterGemini(["Prima este ca o sa poti."], ["Prima este că o să poți."])
        XCTAssertEqual(r.cues[0].lines, ["Prima este că o să poți."])
        XCTAssertEqual(r.unsure, 0)
    }

    func testMustStayCaRules() {
        func stays(_ s: String) -> Bool {
            let w = s.lowercased().split(separator: " ").map(String.init)
            return RomanianCa.mustStayCa(w, at: w.firstIndex(of: "ca")!)
        }
        XCTAssertTrue(stays("e ca un copil"), "comparison")
        XCTAssertTrue(stays("zboară ca o pasăre"), "comparison, no să")
        XCTAssertTrue(stays("ca și cum"), "comparison")
        XCTAssertTrue(stays("mai mult ca noi"), "comparison")
        XCTAssertTrue(stays("vreau ca tu să vii"), "ca + X + să")
        XCTAssertTrue(stays("ca să plecăm"), "ca să")
        XCTAssertFalse(stays("este ca o să poți"), "că o să")
        XCTAssertFalse(stays("știu ca tu o să vii"), "future o să is not ca … să")
        XCTAssertFalse(stays("cred ca el trebuie să plece"), "after a 'that' verb")
        XCTAssertFalse(stays("ca nu"), "nothing after it says ca")
    }

    func testGuardOnlyTouchesGeminisCa() {
        // the original already had "că": never changed back
        let (out, n) = RomanianCa.guardCa(original: ["vreau că tu să vii"], merged: ["vreau că tu să vii"])
        XCTAssertEqual(out, ["vreau că tu să vii"]); XCTAssertEqual(n, 0)
        // capitalised Ca keeps its capital
        let (out2, n2) = RomanianCa.guardCa(original: ["Ca un rege"], merged: ["Că un rege"])
        XCTAssertEqual(out2, ["Ca un rege"]); XCTAssertEqual(n2, 1)
    }

    func testPromptCarriesTheCaRule() {
        let p = GeminiAPI.prompt([(1, cue(1, ["x"]))])
        XCTAssertTrue(p.contains("ca ... să"))
        XCTAssertTrue(p.contains("ca un"))
        XCTAssertTrue(p.contains("only restore missing diacritics"))
    }

    // MARK: Ticked changes

    private func plan() -> RepairPlan {
        let base = [cue(1, ["Dupa ce"]), cue(2, ["Șase"]), cue(3, ["si apoi", "cand"])]
        var fixed = base
        fixed[0].lines = ["După ce"]
        fixed[2].lines = ["și apoi", "când"]
        return RepairPlan(text: RepairSRT.serialize(fixed), summary: "", preview: RepairPipeline.changes(base, fixed),
                          method: "", baseline: RepairSRT.serialize(base), base: base, fixed: fixed)
    }

    func testReviewListsEveryChangedCue() {
        let p = plan()
        XCTAssertEqual(p.preview.map(\.id), [0, 2])
        XCTAssertEqual(p.preview[1].before, "si apoi / cand")
        XCTAssertEqual(p.preview[1].after, "și apoi / când")
        XCTAssertEqual(p.preview[1].number, "3")
        let many = (1...300).map { cue($0, ["linia \($0)"]) }
        var b = many; for i in b.indices { b[i].lines = ["linía \(i)"] }
        XCTAssertEqual(RepairPipeline.changes(many, b).count, 300, "no 5-line cap in the review")
    }

    func testOnlyTickedChangesAreSaved() {
        let p = plan()
        XCTAssertEqual(p.text(unticked: []), p.text)
        let t = p.text(unticked: [2])
        XCTAssertTrue(t.contains("După ce"))
        XCTAssertTrue(t.contains("si apoi\ncand"), "unticked cue keeps its original words")
        XCTAssertTrue(t.contains("Șase"), "the auto-fixed text (ș) stays for every cue")
        XCTAssertNil(RepairGuard.saveProblem(original: p.baseline, new: t), "the save guard still passes")
        XCTAssertEqual(p.text(unticked: [0, 2]), p.baseline)
    }

    @MainActor
    func testQueueKeepsTicksAndSavesOnlyTicked() async {
        let q = RepairQueue()
        q.onEvent = { _ in }
        let expected = plan().baseline
        let w = TickWork(plan())
        let id = q.enqueue(server: "s", itemId: "i", itemName: "Film", subtitleId: "1", work: w)
        do {
            for _ in 0..<1000 where !(q.job(id)?.isReady ?? false) { await Task.yield() }
            XCTAssertTrue(q.job(id)?.isReady ?? false)
            XCTAssertTrue(q.isTicked(id, cue: 2))
            q.setTicked(id, cue: 2, false)
            XCTAssertFalse(q.isTicked(id, cue: 2))
            XCTAssertTrue(q.planToSave(id)?.text.contains("si apoi") ?? false)
            q.setAll(id, cues: [0, 2], true)
            XCTAssertTrue(q.planToSave(id)?.text.contains("și apoi") ?? false)
            q.setAll(id, cues: [0, 2], false)
            XCTAssertEqual(q.unticked[id], [0, 2])
            q.save(id)
            for _ in 0..<1000 where w.saved == nil { await Task.yield() }
            XCTAssertEqual(w.saved?.text, expected)
        }
    }

    func testChangedWordsOnlyAreMarked() {
        let (b, a) = RepairReview.pieces(before: "Dupa ce am plecat, si", after: "După ce am plecat, și")
        XCTAssertEqual(b.filter(\.changed).map(\.text), ["Dupa", "si"])
        XCTAssertEqual(a.filter(\.changed).map(\.text), ["După", "și"])
        XCTAssertEqual(a.map(\.text).joined(), "După ce am plecat, și")
        XCTAssertEqual(b.map(\.text).joined(), "Dupa ce am plecat, si")
    }

    func testCountLineAndTime() {
        XCTAssertEqual(RepairReview.countLine(total: 5, unticked: 0), "5 changes")
        XCTAssertEqual(RepairReview.countLine(total: 1, unticked: 0), "1 change")
        XCTAssertEqual(RepairReview.countLine(total: 5, unticked: 2), "3 of 5 changes ticked")
        XCTAssertEqual(RepairReview.shortTime("00:01:02,500 --> 00:01:04,000"), "00:01:02")
    }

    // MARK: Busy Gemini: backoff + Retry-After

    func testBackoffSchedule() {
        XCTAssertEqual(GeminiAPI.retryDelay(status: 503, attempt: 0, retryAfter: nil), 2)
        XCTAssertEqual(GeminiAPI.retryDelay(status: 503, attempt: 1, retryAfter: nil), 6)
        XCTAssertEqual(GeminiAPI.retryDelay(status: 502, attempt: 2, retryAfter: nil), 15)
        XCTAssertNil(GeminiAPI.retryDelay(status: 503, attempt: 3, retryAfter: nil), "3 retries, then the word list")
        XCTAssertEqual(GeminiAPI.retryDelay(status: 429, attempt: 0, retryAfter: nil), 2)
        XCTAssertNil(GeminiAPI.retryDelay(status: 400, attempt: 0, retryAfter: nil))
        XCTAssertNil(GeminiAPI.retryDelay(status: 200, attempt: 0, retryAfter: nil))
        XCTAssertEqual(GeminiAPI.retryDelay(status: -1, attempt: 0, retryAfter: nil), 2, "a timeout: once more")
        XCTAssertNil(GeminiAPI.retryDelay(status: -1, attempt: 1, retryAfter: nil))
    }

    func testRetryAfterIsRespected() {
        XCTAssertEqual(GeminiAPI.retryDelay(status: 503, attempt: 0, retryAfter: "9"), 9)
        XCTAssertEqual(GeminiAPI.retryDelay(status: 429, attempt: 2, retryAfter: "600"), GeminiAPI.maxRetryAfter)
        XCTAssertNil(GeminiAPI.retryDelay(status: 503, attempt: 3, retryAfter: "1"), "Retry-After doesn't add retries")
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = TimeZone(identifier: "GMT")
        f.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        let date = f.string(from: now.addingTimeInterval(12))
        XCTAssertEqual(GeminiAPI.retryDelay(status: 503, attempt: 0, retryAfter: date, now: now), 12)
        XCTAssertEqual(GeminiAPI.retryDelay(status: 503, attempt: 1, retryAfter: "soon"), 6, "unreadable: the schedule")
    }

    // MARK: Summary words

    func testSummaryWording() {
        let enc = RepairEncoding.repair([cue(1, ["x"])])
        XCTAssertEqual(RepairPipeline.summary(encoding: enc, words: 7, unclear: 3, kept: 0, ai: false),
                       "7 words fixed, 3 words left as they were (unsure)")
        XCTAssertEqual(RepairPipeline.summary(encoding: enc, words: 1, unclear: 1, kept: 0, ai: true),
                       "1 word fixed, 1 word left as it was (unsure)")
        XCTAssertEqual(RepairPipeline.summary(encoding: enc, words: 0, unclear: 0, kept: 0, ai: false),
                       "No missing diacritics found")
        XCTAssertFalse(RepairPipeline.summary(encoding: enc, words: 2, unclear: 4, kept: 0, ai: false).contains("unclear"))
        let j = RepairJob(id: UUID(), key: "k", server: "s", itemId: "i", itemName: "2 Guns", subtitleId: "1",
                          state: .ready(RepairPlan(text: "", summary: "7 words fixed, 3 words left as they were (unsure)",
                                                   preview: [], method: "")))
        XCTAssertTrue(RepairAnnouncer.popupText(j).hasPrefix("7 words fixed, 3 words left as they were (unsure)"),
                      "the notification uses the same words")
    }

    // MARK: Quit question sized to its content

    func testContentHeightFollowsContent() {
        XCTAssertEqual(GlassMessage.contentHeight(measured: 312.4, screen: 900), 313)
        XCTAssertEqual(GlassMessage.contentHeight(measured: 50, screen: 900), 200, "a floor")
        XCTAssertEqual(GlassMessage.contentHeight(measured: 2000, screen: 900), 820, "never taller than the screen")
        XCTAssertEqual(GlassMessage.contentHeight(measured: .infinity, screen: 900), 200)
    }

    func testChoiceWindowIsMeasuredNotStretched() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let t = try String(contentsOf: root.appendingPathComponent("Sources/GlassMessage.swift"), encoding: .utf8)
        guard let r = t.range(of: "struct GlassChoiceView") else { return XCTFail("GlassChoiceView missing") }
        let view = String(t[r.lowerBound...].prefix(2600))
        XCTAssertFalse(view.contains("Spacer("), "no spacer pushing the buttons away from the text")
        XCTAssertTrue(t.contains("probe.fittingSize.height"), "the window height comes from the measured content")
        XCTAssertFalse(t.contains("1.2 + 0.18 * CGFloat(choices.count)"), "no fixed guessed height")
    }
}

/// A repair that is ready at once with a given plan and records what Save got.
@MainActor
private final class TickWork: RepairWork {
    let plan: RepairPlan
    var saved: RepairPlan?
    init(_ p: RepairPlan) { plan = p }
    func run(progress: @escaping @MainActor (String) -> Void) async -> RepairOutcome { .ready(plan) }
    func save(_ plan: RepairPlan) async -> String? { saved = plan; return nil }
    func cancelled() async {}
    func discard() {}
    func openReview() {}
}
