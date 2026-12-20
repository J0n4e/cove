import XCTest
@testable import Cove

/// A fake repair: finishes when the test says so, and records what happened.
@MainActor
private final class FakeWork: RepairWork {
    let name: String
    var log: [String]
    var outcome: RepairOutcome = .ready(RepairPlan(text: "x", summary: "s", preview: [], method: "m"))
    private var gate: CheckedContinuation<Void, Never>?
    var started = false
    var cancelledCalls = 0
    var discarded = 0
    init(_ name: String, log: [String] = []) { self.name = name; self.log = log }
    func run(progress: @escaping @MainActor (String) -> Void) async -> RepairOutcome {
        started = true
        FakeWork.order.append(name)
        progress("Gemini: batch 1 of 2")
        await withCheckedContinuation { gate = $0 }
        return outcome
    }
    func finish() { gate?.resume(); gate = nil }
    func save(_ plan: RepairPlan) async -> String? { nil }
    func cancelled() async { cancelledCalls += 1 }
    func discard() { discarded += 1 }
    func openReview() {}
    static var order: [String] = []
}

@MainActor
final class RepairQueueTests: XCTestCase {
    private func spin() async { for _ in 0..<20 { await Task.yield() } }

    private func queue(_ events: @escaping @MainActor (RepairJob) -> Void = { _ in }) -> RepairQueue {
        let q = RepairQueue()
        q.onEvent = events
        return q
    }

    func testRepairsRunOneAfterTheOther() async {
        FakeWork.order = []
        let q = queue()
        let a = FakeWork("a"), b = FakeWork("b")
        q.enqueue(server: "s", itemId: "1", itemName: "A", subtitleId: "x", work: a)
        q.enqueue(server: "s", itemId: "2", itemName: "B", subtitleId: "y", work: b)
        await spin()
        XCTAssertTrue(a.started)
        XCTAssertFalse(b.started, "the second repair waits for the first")
        XCTAssertEqual(q.jobs.map(\.state), [.working("Gemini: batch 1 of 2"), .waiting])
        a.finish(); await spin()
        XCTAssertTrue(b.started)
        XCTAssertEqual(FakeWork.order, ["a", "b"])
        XCTAssertTrue(q.jobs[0].isReady)
        b.finish(); await spin()
        XCTAssertTrue(q.jobs.allSatisfy(\.isReady))
    }

    func testClosingTheWindowDoesNotCancel() async {
        let q = queue()
        let a = FakeWork("a")
        q.enqueue(server: "s", itemId: "1", itemName: "A", subtitleId: "x", work: a)
        await spin()
        XCTAssertTrue(q.jobs[0].isRunning, "the job lives in the queue, not in the window")
        a.finish(); await spin()
        XCTAssertTrue(q.job(key: RepairJob.key(server: "s", itemId: "1", subtitleId: "x"))?.isReady == true,
                      "a reopened window finds the ready preview")
        XCTAssertEqual(a.cancelledCalls, 0)
        // the window's onDisappear no longer stops anything
        let src = try? String(contentsOfFile: #filePath.replacingOccurrences(of: "Tests/RepairQueueTests.swift",
                                                                              with: "Sources/Classic/Glass3DSubtitleRepair.swift"))
        XCTAssertTrue(src?.contains("func cancelAll() {}") == true)
    }

    func testOnlyCancelStopsAndTheNextStarts() async {
        let q = queue()
        let a = FakeWork("a"), b = FakeWork("b")
        let ida = q.enqueue(server: "s", itemId: "1", itemName: "A", subtitleId: "x", work: a)
        q.enqueue(server: "s", itemId: "2", itemName: "B", subtitleId: "y", work: b)
        await spin()
        q.cancel(ida); await spin()
        XCTAssertEqual(a.cancelledCalls, 1)
        XCTAssertTrue(b.started)
        a.finish(); await spin()   // the cancelled run ending late changes nothing
        XCTAssertEqual(q.jobs.count, 1)
        XCTAssertTrue(q.jobs[0].isRunning)
    }

    func testReadyAndFailedAreAnnouncedNeverSaved() async {
        var seen: [RepairJob.State] = []
        let q = queue { seen.append($0.state) }
        let a = FakeWork("a"), b = FakeWork("b")
        b.outcome = .failed("Bazarr didn't answer.")
        q.enqueue(server: "s", itemId: "1", itemName: "A", subtitleId: "x", work: a)
        q.enqueue(server: "s", itemId: "2", itemName: "B", subtitleId: "y", work: b)
        await spin(); a.finish(); await spin(); b.finish(); await spin()
        XCTAssertEqual(seen.count, 2)
        XCTAssertTrue(q.jobs[0].isReady, "ready stays ready until Save")
        XCTAssertEqual(q.jobs[1].state, .failed("Bazarr didn't answer."))
    }

    func testPopupOverThePlayerWhilePlaying() {
        XCTAssertEqual(RepairDecision.alert(playing: true), .overPlayer)
        XCTAssertEqual(RepairDecision.alert(playing: false), .window)
        let a = RepairAnnouncer()
        a.isPlaying = { true }
        let j = RepairJob(id: UUID(), key: "k", server: "s", itemId: "1", itemName: "Heat", subtitleId: "x",
                          state: .ready(RepairPlan(text: "", summary: "3 words fixed", preview: [], method: "")))
        a.showPopup(j)
        XCTAssertEqual(a.overPlayer.map(\.id), [j.id])
        a.answerOverPlayer(j.id, review: false)   // Later
        XCTAssertTrue(a.overPlayer.isEmpty)
        XCTAssertEqual(RepairAnnouncer.readyTitle("Heat"), "Subtitle repair ready for \u{201C}Heat\u{201D}")
        // the card takes its own clicks (no pause) and sits in the player's overlay layer
        let player = try? String(contentsOfFile: #filePath.replacingOccurrences(of: "Tests/RepairQueueTests.swift",
                                                                                 with: "Sources/Classic/ClassicPlayer.swift"))
        XCTAssertTrue(player?.contains("RepairReadyPlayerCard()") == true)
    }

    func testQuitDecision() {
        func job(_ s: RepairJob.State) -> RepairJob {
            RepairJob(id: UUID(), key: "k", server: "s", itemId: "1", itemName: "A", subtitleId: "x", state: s)
        }
        let plan = RepairPlan(text: "", summary: "", preview: [], method: "")
        XCTAssertFalse(RepairDecision.mustAskBeforeQuit([]))
        XCTAssertTrue(RepairDecision.mustAskBeforeQuit([job(.working("x"))]))
        XCTAssertTrue(RepairDecision.mustAskBeforeQuit([job(.waiting)]))
        XCTAssertTrue(RepairDecision.mustAskBeforeQuit([job(.ready(plan))]))
        XCTAssertTrue(RepairDecision.mustAskBeforeQuit([job(.saving)]))
        XCTAssertFalse(RepairDecision.mustAskBeforeQuit([job(.failed("x")), job(.finished("x"))]))
        XCTAssertEqual(RepairDecision.quitList([job(.ready(plan))]), "\u{201C}A\u{201D} \u{2014} ready to review")
    }

    func testDropAllOnQuitAnyway() async {
        let q = queue()
        let a = FakeWork("a")
        q.enqueue(server: "s", itemId: "1", itemName: "A", subtitleId: "x", work: a)
        await spin()
        q.dropAll()
        XCTAssertTrue(q.jobs.isEmpty)
        XCTAssertEqual(a.discarded, 1)
        a.finish()
    }

    func testSummaryForNoChanges() {
        let enc = RepairEncoding.Result(cues: [], brokenLines: 0, cedillas: 0)
        XCTAssertEqual(RepairPipeline.summary(encoding: enc, words: 0, unclear: nil, kept: 0, ai: true), "No missing diacritics found")
        XCTAssertEqual(RepairPipeline.summary(encoding: enc, words: 2, unclear: nil, kept: 0, ai: true), "2 words fixed")
        XCTAssertEqual(GeminiAPI.batchTimeout, 150)
    }
}
