import Combine
import XCTest
@testable import Cove

@MainActor
private final class OneRepair: RepairWork {
    var outcome: RepairOutcome
    var saveError: String?
    init(_ outcome: RepairOutcome, saveError: String? = nil) { self.outcome = outcome; self.saveError = saveError }
    func run(progress: @escaping @MainActor (String) -> Void) async -> RepairOutcome { outcome }
    func save(_ plan: RepairPlan) async -> String? { saveError }
    func cancelled() async {}
    func discard() {}
    func openReview() {}
}

/// The repair options close once a repair is saved, and the AI switch.
@MainActor
final class RepairOptionsTests: XCTestCase {
    private let plan = RepairPlan(text: "x", summary: "s", preview: [], method: "m")
    private let key = RepairJob.key(server: "s", itemId: "1", subtitleId: "x")

    private func spin() async { for _ in 0..<20 { await Task.yield() } }

    private func start(_ w: OneRepair) async -> (RepairQueue, UUID, () -> [String]) {
        let q = RepairQueue()
        q.onEvent = { _ in }
        let box = Box()
        box.watch = q.saved.sink { box.keys.append($0) }
        let id = q.enqueue(server: "s", itemId: "1", itemName: "A", subtitleId: "x", work: w)
        await spin()
        return (q, id, { box.keys })
    }

    private final class Box { var keys: [String] = []; var watch: AnyCancellable? }

    func testSavedRepairIsAnnouncedOnce() async {
        let (q, id, keys) = await start(OneRepair(.ready(plan)))
        XCTAssertEqual(keys(), [], "a review that waits keeps its options")
        q.save(id); await spin()
        XCTAssertEqual(keys(), [key])
        XCTAssertTrue(q.jobs.isEmpty)
    }

    func testRepairWithoutReviewIsAnnounced() async {
        let (_, _, keys) = await start(OneRepair(.finished(nil)))
        XCTAssertEqual(keys(), [key])
    }

    func testFailedOrCancelledStaysOpen() async {
        let (q, id, keys) = await start(OneRepair(.ready(plan), saveError: "no"))
        q.save(id); await spin()
        XCTAssertEqual(keys(), [])
        XCTAssertEqual(q.job(id)?.state, .failed("no"))
        let (q2, id2, keys2) = await start(OneRepair(.ready(plan)))
        q2.cancel(id2); await spin()
        XCTAssertEqual(keys2(), [])
        let (_, _, keys3) = await start(OneRepair(.finished("Nothing to fix.")))
        XCTAssertEqual(keys3(), [], "its line stays to be read")
    }

    func testAIChoiceIsOnUntilSwitchedOff() throws {
        let name = "cove.tests.ai.\(UUID().uuidString)"
        let d = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { d.removePersistentDomain(forName: name) }
        XCTAssertTrue(GeminiChoice.isOn(d))
        d.set(false, forKey: GeminiChoice.name)
        XCTAssertFalse(GeminiChoice.isOn(d))
    }

    func testWithoutAIThePlanUsesTheWordList() async throws {
        let srt = "1\n00:00:01,000 --> 00:00:02,000\nVin dupa tine\n"
        let result = await SubtitleRepairModel.plan(srt, useAI: false)
        let p = try XCTUnwrap(result)
        XCTAssertEqual(p.method, RepairPipeline.methodList)
        XCTAssertEqual(p.kind, .wordList)
    }
}
