import Foundation
import XCTest
@testable import Cove

// SyncPlay timing: exact starts on the group's clock, Ready sooner, capabilities retried on 5xx.

@MainActor
final class TimingFakePlayback: SyncPlayPlayback {
    var ticks: Int64 = 0
    var playing = false
    var itemId: String? = "film42"
    var ready = true
    var seeking = false
    var reopening = false
    var loading = false
    var prerolled = true
    /// Prerolls that fail before one works (nil: none ever does)
    var failingPrerolls: Int?
    var prerolls = 0
    var buffered: Double = 10
    var keepUp = false
    var heavy = false
    var ranDry = false
    /// The player accepts a timed start
    var canTimedStart = true
    var calls: [String] = []
    var timed: [(item: Double?, delay: TimeInterval)] = []
    var groupMode: [Bool] = []

    var syncPlayTicks: Int64 { ticks }
    var syncPlayIsPlaying: Bool { playing }
    var syncPlayItemId: String? { itemId }
    var syncPlayReady: Bool { ready }
    var syncPlaySeeking: Bool { seeking }
    var syncPlayReopening: Bool { reopening }
    var syncPlayLoading: Bool { loading }
    var syncPlayPrerolled: Bool { prerolled }
    func syncPlayPreroll() {
        prerolls += 1
        if let f = failingPrerolls, prerolls > f { prerolled = true }
    }
    var syncPlayBufferedAhead: Double { buffered }
    var syncPlayLikelyToKeepUp: Bool { keepUp }
    var syncPlayHeavy: Bool { heavy }
    var syncPlayRanDry: Bool { ranDry }
    var loaded: [ClosedRange<Double>] = [-Double.infinity ... Double.infinity]
    var syncPlayLoaded: [ClosedRange<Double>] { loaded }
    var syncPlayStalled: Bool { ranDry }
    func syncPlayPlay() { playing = true; calls.append("play") }
    func syncPlayPause() { playing = false; calls.append("pause") }
    func syncPlaySeek(ticks: Int64) { self.ticks = ticks; calls.append("seek") }
    func syncPlaySetGroupMode(_ on: Bool) { groupMode.append(on) }
    var holds: [Bool] = []
    func syncPlayHoldLookAhead(_ on: Bool) { if holds.last != on { holds.append(on) } }
    func syncPlayPlay(atItemSeconds: Double?, hostDelay: TimeInterval) -> Bool {
        guard canTimedStart else { return false }
        timed.append((atItemSeconds, hostDelay)); playing = true; calls.append("timed")
        return true
    }
}

@MainActor
final class SyncPlayTimingTests: XCTestCase {
    private func waitUntil(_ timeout: TimeInterval = 3, _ cond: () -> Bool) async -> Bool {
        let end = Date().addingTimeInterval(timeout)
        while Date() < end {
            if cond() { return true }
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
        return cond()
    }

    private func msg(_ s: String) -> SocketMessage {
        guard let m = SocketEnvelope.decode(s)?.message else { XCTFail("didn't decode: \(s)"); return .other("") }
        return m
    }

    private func group(_ rec: GroupRecorder, _ fake: TimingFakePlayback, sleep: ((TimeInterval) async throws -> Void)? = nil) -> SyncPlayGroup {
        let g = SyncPlayGroup()
        g.runsDriver = false
        g.available = { true }
        g.send = { path, body, post in
            let o = body.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
            rec.requests.append((path, o, post))
            return rec.answers[path] ?? Data()
        }
        g.playback = { fake }
        g.opener = { id, start in rec.opened.append((id, start)) }
        g.log = { _ in }
        if let sleep { g.sleep = sleep }
        g.handle(msg(GroupFixtures.groupJoined))
        return g
    }

    // MARK: Start math

    func testOnTimeStartsFromTheCurrentPositionAtTheCommandsTime() {
        // At the command's position, 0.45 s ahead: start from here in 0.45 s, no seek
        let p = SyncPlayGroup.startPlan(positionTicks: 600_000_000, delay: 0.45, currentTicks: 600_000_000)
        XCTAssertNil(p.itemSeconds)
        XCTAssertEqual(p.hostDelay, 0.45, accuracy: 1e-9)
        // 0.2 s behind the command's position: that point of the group's timeline comes 0.2 s earlier
        let b = SyncPlayGroup.startPlan(positionTicks: 600_000_000, delay: 0.45, currentTicks: 598_000_000)
        XCTAssertNil(b.itemSeconds)
        XCTAssertEqual(b.hostDelay, 0.25, accuracy: 1e-9)
    }

    func testLateCommandJumpsAheadByTheTimeMissed() {
        let p = SyncPlayGroup.startPlan(positionTicks: 600_000_000, delay: -0.3, currentTicks: 600_000_000)
        XCTAssertEqual(p.itemSeconds ?? -1, 60.3, accuracy: 1e-9)
        XCTAssertEqual(p.hostDelay, 0)
    }

    func testFarFromThePositionSeeksThere() {
        let p = SyncPlayGroup.startPlan(positionTicks: 600_000_000, delay: 0.4, currentTicks: 0)
        XCTAssertEqual(p.itemSeconds ?? -1, 60, accuracy: 1e-9)
        XCTAssertEqual(p.hostDelay, 0.4, accuracy: 1e-9)
    }

    func testHostTimeIsAheadByTheDelay() {
        let a = PlayerModel.hostTime(after: 0).seconds
        let b = PlayerModel.hostTime(after: 0.5).seconds
        XCTAssertEqual(b - a, 0.5, accuracy: 0.05)
    }

    // MARK: Unpause

    func testUnpauseUsesTheTimedStartWithoutSleeping() async {
        let rec = GroupRecorder(), fake = TimingFakePlayback()
        fake.ticks = 1_000_000_000
        var slept: [TimeInterval] = []
        let g = group(rec, fake, sleep: { slept.append($0); try await Task.sleep(nanoseconds: 30_000_000_000) })
        XCTAssertEqual(fake.groupMode, [true])
        g.handle(msg(GroupFixtures.command("Unpause", when: Date().addingTimeInterval(0.4))))
        XCTAssertEqual(fake.timed.count, 1)
        XCTAssertNil(fake.timed.first?.item)
        XCTAssertEqual(fake.timed.first?.delay ?? 0, 0.4, accuracy: 0.1)
        XCTAssertFalse(fake.calls.contains("play"))
        XCTAssertNotNil(g.driver.anchor)
        XCTAssertFalse(slept.contains { $0 > 0.3 && $0 < 0.5 }, "no sleep until the command's time")
        g.reset()
        XCTAssertEqual(fake.groupMode, [true, false])
    }

    func testFallsBackToTheScheduledPlayWhenTheTimedStartIsNotPossible() async {
        let rec = GroupRecorder(), fake = TimingFakePlayback()
        fake.ticks = 1_000_000_000
        fake.canTimedStart = false
        let g = group(rec, fake)
        g.handle(msg(GroupFixtures.command("Unpause", when: Date().addingTimeInterval(0.05))))
        XCTAssertTrue(fake.timed.isEmpty)
        XCTAssertFalse(fake.playing)
        let ok = await waitUntil { fake.calls.contains("play") }
        XCTAssertTrue(ok)
        XCTAssertNotNil(g.driver.anchor)
    }

    func testPauseIsUnchanged() {
        let rec = GroupRecorder(), fake = TimingFakePlayback()
        fake.playing = true
        let g = group(rec, fake)
        g.handle(msg(GroupFixtures.command("Pause", when: Date().addingTimeInterval(-0.01))))
        XCTAssertEqual(fake.calls, ["pause", "seek"])
        XCTAssertTrue(fake.timed.isEmpty)
    }

    // MARK: Ready

    func testReadyConditions() {
        XCTAssertTrue(SyncPlayGroup.readyToReport(ready: true, seeking: false, bufferedAhead: 2, likelyToKeepUp: false))
        XCTAssertTrue(SyncPlayGroup.readyToReport(ready: true, seeking: false, bufferedAhead: 0.5, likelyToKeepUp: true))
        XCTAssertFalse(SyncPlayGroup.readyToReport(ready: false, seeking: false, bufferedAhead: 10, likelyToKeepUp: true))
        XCTAssertFalse(SyncPlayGroup.readyToReport(ready: true, seeking: true, bufferedAhead: 10, likelyToKeepUp: true))
        XCTAssertFalse(SyncPlayGroup.readyToReport(ready: true, seeking: false, bufferedAhead: 1.9, likelyToKeepUp: false))
    }

    func testReadyWaitsForTheSeekAndTheBuffer() async {
        let rec = GroupRecorder(), fake = TimingFakePlayback()
        fake.seeking = true; fake.buffered = 0
        let g = group(rec, fake)
        g.handle(msg(GroupFixtures.playQueue(start: 600_000_000)))
        let buffering = await waitUntil { rec.paths.contains("/SyncPlay/Buffering") }
        XCTAssertTrue(buffering)
        try? await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertFalse(rec.paths.contains("/SyncPlay/Ready"), "seek still running")
        fake.seeking = false
        try? await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertFalse(rec.paths.contains("/SyncPlay/Ready"), "nothing buffered yet")
        fake.buffered = 2.5
        let ok = await waitUntil { rec.paths.contains("/SyncPlay/Ready") }
        XCTAssertTrue(ok)
    }

    /// Owner's logs from both Macs: a jump took 12 s to load, Ready went out after 10 s
    func testASlowSeekIsNotReportedReadyAfterTenSeconds() async {
        let rec = GroupRecorder(), fake = TimingFakePlayback()
        fake.seeking = true
        var waits = 0
        let g = group(rec, fake, sleep: { t in
            guard t == SyncPlayGroup.readyPoll else { try await Task.sleep(nanoseconds: 30_000_000_000); return }
            waits += 1
            if waits == 150 { fake.seeking = false }
            await Task.yield()
        })
        g.handle(msg(GroupFixtures.playQueue(reason: "Queue")))   // reports need the queue's playlist item
        g.handle(msg(GroupFixtures.command("Seek", when: Date().addingTimeInterval(-0.01))))
        let ok = await waitUntil { rec.paths.contains("/SyncPlay/Ready") }
        XCTAssertTrue(ok)
        XCTAssertEqual(waits, 150)
    }

    func testReadyWaitsOnlyBrieflyForThePreroll() async {
        let rec = GroupRecorder(), fake = TimingFakePlayback()
        fake.prerolled = false
        var waits = 0
        let g = group(rec, fake, sleep: { t in
            guard t == SyncPlayGroup.readyPoll else { try await Task.sleep(nanoseconds: 30_000_000_000); return }
            waits += 1; await Task.yield()
        })
        g.handle(msg(GroupFixtures.playQueue(reason: "Queue")))   // reports need the queue's playlist item
        g.handle(msg(GroupFixtures.command("Seek", when: Date().addingTimeInterval(-0.01))))
        let ok = await waitUntil { rec.paths.contains("/SyncPlay/Ready") }
        XCTAssertTrue(ok)
        XCTAssertEqual(waits, Int(SyncPlayGroup.prerollWait / SyncPlayGroup.readyPoll))
    }

    func testAFailedPrerollIsTriedAgainBeforeReady() async {
        let rec = GroupRecorder(), fake = TimingFakePlayback()
        fake.prerolled = false; fake.failingPrerolls = 2
        var waits = 0
        let g = group(rec, fake, sleep: { t in
            guard t == SyncPlayGroup.readyPoll else { try await Task.sleep(nanoseconds: 30_000_000_000); return }
            waits += 1; await Task.yield()
        })
        g.handle(msg(GroupFixtures.playQueue(reason: "Queue")))
        g.handle(msg(GroupFixtures.command("Seek", when: Date().addingTimeInterval(-0.01))))
        let ok = await waitUntil { rec.paths.contains("/SyncPlay/Ready") }
        XCTAssertTrue(ok)
        XCTAssertEqual(fake.prerolls, 3)
        XCTAssertEqual(waits, 3)
    }

    /// Copied video: a jump past what is loaded opens the stream again (segments shift after a seek)
    func testAFarJumpInACopiedVideoOpensTheStreamAgain() {
        XCTAssertTrue(PlayerModel.syncNeedsReopen(to: 4325.98, copied: true, playing: false, loaded: [1270...1400]))
        XCTAssertTrue(PlayerModel.syncNeedsReopen(to: 10, copied: true, playing: false, loaded: []))
        XCTAssertFalse(PlayerModel.syncNeedsReopen(to: 1300, copied: true, playing: false, loaded: [1270...1400]), "loaded")
        XCTAssertFalse(PlayerModel.syncNeedsReopen(to: 4325.98, copied: false, playing: false, loaded: []), "converted or direct")
        XCTAssertFalse(PlayerModel.syncNeedsReopen(to: 4325.98, copied: true, playing: true, loaded: []), "drift correction")
    }

    func testALateUnpauseDoesNotJumpAgainWhileTheStreamOpens() {
        let rec = GroupRecorder(), fake = TimingFakePlayback()
        fake.canTimedStart = false; fake.seeking = true; fake.reopening = true
        let g = group(rec, fake)
        g.handle(msg(GroupFixtures.command("Unpause", when: Date().addingTimeInterval(-3))))
        XCTAssertEqual(fake.calls, [])
    }

    func testPauseAtTheSamePositionKeepsThePreroll() {
        let rec = GroupRecorder(), fake = TimingFakePlayback()
        fake.ticks = 999_900_000   // 10 ms before the command's position
        let g = group(rec, fake)
        g.handle(msg(GroupFixtures.command("Pause", when: Date().addingTimeInterval(-0.01))))
        XCTAssertEqual(fake.calls, ["pause"])
    }

    func testUnpauseDuringASeekPlaysOnceItHasLanded() async {
        let rec = GroupRecorder(), fake = TimingFakePlayback()
        fake.canTimedStart = false; fake.seeking = true
        let g = group(rec, fake)
        g.handle(msg(GroupFixtures.command("Unpause", when: Date().addingTimeInterval(-0.01))))
        try? await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertFalse(fake.calls.contains("play"))
        fake.seeking = false
        let ok = await waitUntil { fake.calls.contains("play") }
        XCTAssertTrue(ok)
    }

    func testAStoppedPlayerIsStartedAgainWhileTheGroupPlays() {
        let rec = GroupRecorder(), fake = TimingFakePlayback()
        fake.ticks = 1_000_000_000
        let g = group(rec, fake)
        g.handle(msg(GroupFixtures.command("Unpause", when: Date())))
        fake.playing = false; fake.calls = []
        g.driverStep()
        XCTAssertEqual(fake.calls, [], "just started")
        g.now = { Date().addingTimeInterval(3) }
        fake.buffered = 0
        g.driverStep()
        XCTAssertEqual(fake.calls, [], "nothing loaded, or the end of the film")
        fake.buffered = 10
        g.driverStep()
        XCTAssertEqual(fake.calls, ["play"])
    }

    func testTheGroupWaitsWhileTheFilmIsStillOpening() async {
        let rec = GroupRecorder(), fake = TimingFakePlayback()
        fake.ready = false; fake.loading = true
        var waits = 0
        let g = group(rec, fake, sleep: { t in
            guard t == SyncPlayGroup.readyPoll else { try await Task.sleep(nanoseconds: 30_000_000_000); return }
            waits += 1
            if waits == 460 { fake.loading = false; fake.ready = true }   // 46 s, as for the 4K film
            await Task.yield()
        })
        g.handle(msg(GroupFixtures.playQueue(start: 600_000_000)))
        let ok = await waitUntil { rec.paths.contains("/SyncPlay/Ready") }
        XCTAssertTrue(ok)
        XCTAssertGreaterThanOrEqual(waits, 460, "not after 10 s with nothing loaded")
    }

    func testReloadingAfterAnErrorMakesTheGroupWait() async {
        let rec = GroupRecorder(), fake = TimingFakePlayback()
        let g = group(rec, fake)
        g.handle(msg(GroupFixtures.playQueue(start: 600_000_000)))
        let first = await waitUntil { rec.paths.filter { $0 == "/SyncPlay/Ready" }.count == 1 }
        XCTAssertTrue(first)
        g.playerReloading()
        let again = await waitUntil { rec.paths.filter { $0 == "/SyncPlay/Ready" }.count == 2 }
        XCTAssertTrue(again)
        XCTAssertEqual(rec.paths.filter { $0 == "/SyncPlay/Buffering" }.count, 2)
    }

    func testReadyIsSentAnywayAfterTheTimeout() async {
        let rec = GroupRecorder(), fake = TimingFakePlayback()
        fake.ready = false
        var waits = 0
        let g = group(rec, fake, sleep: { t in
            // Only the Ready polls pass at once (the ping loop waits "forever")
            guard t == SyncPlayGroup.readyPoll else { try await Task.sleep(nanoseconds: 30_000_000_000); return }
            waits += 1; await Task.yield()
        })
        g.handle(msg(GroupFixtures.playQueue(start: 600_000_000)))
        let ok = await waitUntil { rec.paths.contains("/SyncPlay/Ready") }
        XCTAssertTrue(ok)
        XCTAssertEqual(waits, Int(SyncPlayGroup.readyTimeout / SyncPlayGroup.readyPoll))
    }

    // MARK: Copied 4K needs more loaded

    func testCopiedHEVCNeedsMoreLoadedBeforeReady() {
        func ready(_ ahead: Double, keepUp: Bool = true, remaining: Double = 3000, waited: TimeInterval = 0) -> Bool {
            SyncPlayGroup.readyToReport(ready: true, seeking: false, bufferedAhead: ahead, likelyToKeepUp: keepUp,
                                        heavy: true, remaining: remaining, waited: waited)
        }
        XCTAssertFalse(ready(5), "likelyToKeepUp alone is not enough")
        XCTAssertTrue(ready(8))
        XCTAssertTrue(ready(3, remaining: 4), "the end of the film")
        XCTAssertFalse(ready(2.5, waited: SyncPlayGroup.heavyWait - 0.1))
        XCTAssertTrue(ready(2.5, waited: SyncPlayGroup.heavyWait), "a bounded wait")
        XCTAssertFalse(SyncPlayGroup.readyToReport(ready: true, seeking: true, bufferedAhead: 20, likelyToKeepUp: true, heavy: true))
    }

    func testCopiedHEVCReadyGoesOutAfterTheBoundedWait() async {
        let rec = GroupRecorder(), fake = TimingFakePlayback()
        fake.heavy = true; fake.buffered = 3
        var waits = 0
        let g = group(rec, fake, sleep: { t in
            guard t == SyncPlayGroup.readyPoll else { try await Task.sleep(nanoseconds: 30_000_000_000); return }
            waits += 1; await Task.yield()
        })
        g.handle(msg(GroupFixtures.playQueue(reason: "Queue")))
        g.handle(msg(GroupFixtures.command("Seek", when: Date().addingTimeInterval(-0.01))))
        let ok = await waitUntil { rec.paths.contains("/SyncPlay/Ready") }
        XCTAssertTrue(ok)
        XCTAssertEqual(waits, Int(SyncPlayGroup.heavyWait / SyncPlayGroup.readyPoll))
    }

    // MARK: Holding the group (Jellyfin starts it without a slow member after 30 s)

    func testWhenTheGroupIsHeld() {
        let t = Date(timeIntervalSince1970: 1_800_000_000)
        func hold(_ s: TimeInterval, state: String? = "Waiting", ignore: Bool = false, holds: Int = 0) -> Bool {
            SyncPlayGroup.shouldHold(.init(target: 1, since: t, holds: holds), state: state, ignoreWait: ignore,
                                     now: t.addingTimeInterval(s))
        }
        XCTAssertFalse(hold(21))
        XCTAssertTrue(hold(22.5))
        XCTAssertFalse(hold(29), "the server may have started the group")
        XCTAssertFalse(hold(23, state: "Playing")); XCTAssertFalse(hold(23, state: nil))
        XCTAssertFalse(hold(23, ignore: true))
        XCTAssertTrue(hold(23, holds: 2)); XCTAssertFalse(hold(23, holds: 3))
        XCTAssertFalse(SyncPlayGroup.shouldHold(nil, state: "Waiting", ignoreWait: false, now: t), "unknown target")
        // The last hold's 30 s end before Ready goes out anyway
        XCTAssertGreaterThan(SyncPlayGroup.seekTimeout, SyncPlayGroup.holdAfter * Double(SyncPlayGroup.maxHolds) + 30)
    }

    func testTheSameTargetKeepsTheCountAnotherStartsOver() {
        let t = Date(timeIntervalSince1970: 1_800_000_000), later = t.addingTimeInterval(22)
        let w = SyncPlayGroup.Wait(target: 1_000_000_000, since: t, holds: 2)
        let echo = SyncPlayGroup.waitAfterSeek(w, target: 1_000_000_000, at: later)
        XCTAssertEqual(echo, .init(target: 1_000_000_000, since: later, holds: 2))
        XCTAssertEqual(SyncPlayGroup.waitAfterSeek(w, target: 2_000_000_000, at: later), .init(target: 2_000_000_000, since: later))
        XCTAssertEqual(SyncPlayGroup.waitAfterPause(w, target: 1_000_000_000, at: later), w, "a Pause gives no more time")
        XCTAssertEqual(SyncPlayGroup.waitAfterPause(w, target: 1_300_000_000, at: later).target, 1_300_000_000)
    }

    /// A player that never finishes loading; the clock follows the polls. Echoes each hold as the server does.
    private func holding(_ rec: GroupRecorder, _ fake: TimingFakePlayback, polls: Int,
                         at poll: @escaping @MainActor (SyncPlayGroup, Int) -> Void = { _, _ in }) async -> SyncPlayGroup {
        fake.seeking = true
        var clock = Date(), waits = 0, echoed = 0
        let g = group(rec, fake)
        g.now = { clock }
        g.sleep = { [weak g] t in
            guard t == SyncPlayGroup.readyPoll, waits < polls, let g else { try await Task.sleep(nanoseconds: 30_000_000_000); return }
            waits += 1
            clock = clock.addingTimeInterval(t)
            let sent = rec.paths.filter { $0 == "/SyncPlay/Seek" }.count
            if sent > echoed {
                echoed = sent
                g.handle(self.msg(GroupFixtures.command("Seek", when: clock.addingTimeInterval(-0.01))))
            }
            poll(g, waits)
            await Task.yield()
        }
        g.handle(msg(GroupFixtures.playQueue(reason: "Queue")))
        g.handle(msg(GroupFixtures.command("Seek", when: clock.addingTimeInterval(-0.01))))
        g.handle(msg(GroupFixtures.waiting))
        let done = await waitUntil(10) { waits >= polls }
        XCTAssertTrue(done)
        return g
    }

    func testALoadingMacAsksForMoreTimeThreeTimes() async {
        let rec = GroupRecorder(), fake = TimingFakePlayback()
        let g = await holding(rec, fake, polls: 1000)
        XCTAssertEqual(rec.paths.filter { $0 == "/SyncPlay/Seek" }.count, 3)
        XCTAssertEqual((rec.body("/SyncPlay/Seek")?["PositionTicks"] as? NSNumber)?.int64Value, 1_000_000_000)
        XCTAssertEqual(fake.calls.filter { $0 == "seek" }.count, 1, "the echo doesn't start the loading over")
        XCTAssertEqual(rec.paths.filter { $0 == "/SyncPlay/Buffering" }.count, 1)
        XCTAssertFalse(rec.paths.contains("/SyncPlay/Ready"))
        XCTAssertEqual(g.wait?.holds, 3)
        g.reset()
    }

    func testNoHoldOnceTheGroupPlaysOrMovedOn() async {
        let rec = GroupRecorder(), fake = TimingFakePlayback()
        let g = await holding(rec, fake, polls: 400) { g, n in
            if n == 100 { g.handle(self.msg(GroupFixtures.command("Unpause", when: g.now().addingTimeInterval(-0.01)))) }
        }
        XCTAssertFalse(rec.paths.contains("/SyncPlay/Seek"))
        XCTAssertNil(g.wait)
        _ = g.intercept(.seek(ticks: 5))
        XCTAssertNil(g.wait)
        g.reset()
    }

    func testAMacAlreadyThereOnlyAnswersReadyAgain() async {
        let rec = GroupRecorder(), fake = TimingFakePlayback()
        fake.ticks = 1_000_000_000
        let g = group(rec, fake)
        g.handle(msg(GroupFixtures.playQueue(reason: "Queue")))
        g.handle(msg(GroupFixtures.command("Seek", when: Date().addingTimeInterval(-0.01))))
        let ok = await waitUntil { rec.paths.contains("/SyncPlay/Ready") }
        XCTAssertTrue(ok)
        XCTAssertFalse(fake.calls.contains("seek"))
        XCTAssertFalse(SyncPlayGroup.alreadyThere(current: 0, target: 10_000_000, ready: true, seeking: false, playing: false))
        XCTAssertFalse(SyncPlayGroup.alreadyThere(current: 5, target: 5, ready: true, seeking: false, playing: true))
    }

    /// The group paused a little further on while this Mac was loading: Ready answers that position
    func testReadyReportsThePositionThePauseMovedTo() async {
        let rec = GroupRecorder(), fake = TimingFakePlayback()
        fake.seeking = true
        let g = group(rec, fake)
        g.handle(msg(GroupFixtures.playQueue(reason: "Queue")))
        g.handle(msg(GroupFixtures.command("Seek", when: Date().addingTimeInterval(-0.01))))
        let loading = await waitUntil { g.loading }
        XCTAssertTrue(loading)
        g.handle(msg(GroupFixtures.command("Pause", when: Date().addingTimeInterval(-0.01), ticks: 1_100_000_000)))
        fake.ticks = 1_101_000_000   // 0.1 s off, 10 s after the first position
        fake.seeking = false
        let ok = await waitUntil { rec.paths.contains("/SyncPlay/Ready") }
        XCTAssertTrue(ok)
        XCTAssertEqual((rec.body("/SyncPlay/Ready")?["PositionTicks"] as? NSNumber)?.int64Value, 1_100_000_000)
    }

    func testAnEmptyBufferStopsTheClockAndIsNotRestartedHere() async {
        let rec = GroupRecorder(), fake = TimingFakePlayback()
        fake.ticks = 1_000_000_000
        let g = group(rec, fake)
        g.handle(msg(GroupFixtures.playQueue(reason: "Queue")))
        let t = Date()
        g.handle(msg(GroupFixtures.command("Unpause", when: t)))
        fake.calls = []; fake.ranDry = true; fake.buffered = 0
        g.now = { t.addingTimeInterval(5) }; g.driverStep()
        g.now = { t.addingTimeInterval(8.5) }; g.driverStep()
        XCTAssertEqual(fake.calls, ["pause"])
        fake.buffered = 5
        g.now = { t.addingTimeInterval(12) }; g.driverStep()
        fake.ranDry = false; fake.buffered = 9
        g.now = { t.addingTimeInterval(13) }; g.driverStep()
        g.now = { t.addingTimeInterval(13.5) }; g.driverStep()
        XCTAssertEqual(fake.calls, ["pause"], "the server's Unpause starts it")
        let ok = await waitUntil { rec.paths.contains("/SyncPlay/Ready") }
        XCTAssertTrue(ok)
        XCTAssertTrue(rec.paths.contains("/SyncPlay/Buffering"))
    }

    // MARK: Play while the group waits

    private func state(_ s: String, _ reason: String) -> SocketMessage {
        msg(GroupFixtures.update("StateUpdate", "{\"State\":\"\(s)\",\"Reason\":\"\(reason)\"}"))
    }
    private func sent(_ rec: GroupRecorder, _ path: String) -> Int { rec.paths.filter { $0 == path }.count }

    func testWhatAWaitingGroupDoesWhenEveryoneIsReady() {
        func r(_ s: String, _ reason: String, from: String, was: Bool? = nil) -> Bool? {
            SyncPlayGroup.resumes(after: s, reason: reason, from: from, was: was)
        }
        XCTAssertEqual(r("Waiting", "Seek", from: "Playing"), true)
        XCTAssertEqual(r("Waiting", "Seek", from: "Paused"), false)
        XCTAssertEqual(r("Waiting", "Buffer", from: "Idle"), true, "a new queue")
        XCTAssertEqual(r("Waiting", "Buffer", from: "Waiting", was: false), false)
        XCTAssertEqual(r("Waiting", "Pause", from: "Waiting", was: true), false)
        XCTAssertEqual(r("Waiting", "Unpause", from: "Waiting", was: false), true)
        XCTAssertNil(r("Playing", "Ready", from: "Waiting", was: true))
    }

    /// Owner's log: the M5's Unpause 9 s after the Seek started the group without the M2
    func testPlayDoesNotForceTheStart() async {
        let rec = GroupRecorder(), fake = TimingFakePlayback()
        let g = group(rec, fake)
        g.handle(state("Playing", "Unpause"))
        _ = g.intercept(.seek(ticks: 5))
        XCTAssertTrue(g.intercept(.play), "right after the Seek, before the server's answer")
        g.handle(state("Waiting", "Seek"))
        XCTAssertTrue(g.intercept(.play)); XCTAssertTrue(g.intercept(.play))
        let seek = await waitUntil { sent(rec, "/SyncPlay/Seek") == 1 }
        XCTAssertTrue(seek)
        try? await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertEqual(sent(rec, "/SyncPlay/Unpause"), 0)
        // Pause still works, and Play then says "go on after all", once
        _ = g.intercept(.pause)
        let paused = await waitUntil { sent(rec, "/SyncPlay/Pause") == 1 }
        XCTAssertTrue(paused)
        _ = g.intercept(.play); _ = g.intercept(.play)
        let play = await waitUntil { sent(rec, "/SyncPlay/Unpause") == 1 }
        XCTAssertTrue(play)
        try? await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertEqual(sent(rec, "/SyncPlay/Unpause"), 1)
    }

    func testPlayAfterASeekInAPausedGroupIsSentOnce() async {
        let rec = GroupRecorder(), fake = TimingFakePlayback()
        let g = group(rec, fake)
        g.handle(state("Paused", "Pause")); g.handle(state("Waiting", "Seek"))
        _ = g.intercept(.play); _ = g.intercept(.play)
        let play = await waitUntil { sent(rec, "/SyncPlay/Unpause") == 1 }
        XCTAssertTrue(play)
        try? await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertEqual(sent(rec, "/SyncPlay/Unpause"), 1, "a second one would force the start")
    }

    func testStartAnywayIsOfferedAfterAWhile() async {
        XCTAssertFalse(SyncPlayGroup.offersStart(waited: 5, resumes: true, loading: false))
        XCTAssertTrue(SyncPlayGroup.offersStart(waited: 11, resumes: true, loading: false))
        XCTAssertFalse(SyncPlayGroup.offersStart(waited: 11, resumes: true, loading: true), "this Mac is the slow one")
        XCTAssertTrue(SyncPlayGroup.offersStart(waited: 46, resumes: nil, loading: true))
        XCTAssertFalse(SyncPlayGroup.offersStart(waited: 60, resumes: false, loading: false), "it stays paused: Play does it")
        XCTAssertFalse(SyncPlayGroup.offersStart(waited: nil, resumes: true, loading: false))

        let rec = GroupRecorder(), fake = TimingFakePlayback()
        let g = group(rec, fake)
        g.handle(state("Playing", "Unpause")); g.handle(state("Waiting", "Seek"))
        g.driverStep()
        XCTAssertFalse(g.canStartAnyway)
        g.now = { Date().addingTimeInterval(12) }
        g.driverStep()
        XCTAssertTrue(g.canStartAnyway)
        g.startAnyway()
        let forced = await waitUntil { sent(rec, "/SyncPlay/Unpause") == 1 }
        XCTAssertTrue(forced)
        g.handle(state("Playing", "Unpause"))
        XCTAssertFalse(g.canStartAnyway)
    }

    // MARK: Behind the group

    func testCatchUp() {
        func step(here: Double = 100, start: Double? = nil, group: Double, loaded: [ClosedRange<Double>] = [100...120],
                  ignore: Bool = false, may: Bool = true) -> SyncPlayGroup.CatchUp {
            SyncPlayGroup.catchUp(here: here, start: start, group: group, loaded: loaded, ignoreWait: ignore, mayPull: may)
        }
        XCTAssertEqual(step(group: 110), .go)
        XCTAssertEqual(step(group: 137), .pull)
        XCTAssertEqual(step(start: 100, group: 137), .pull)
        XCTAssertEqual(step(start: 2000, group: 2003), .jump, "this Mac stood somewhere else")
        XCTAssertEqual(step(group: 137, ignore: true), .jump)
        XCTAssertEqual(step(group: 137, may: false), .play, "no loading further ahead either")
        XCTAssertEqual(step(group: 104, loaded: [100...103]), .play)
        XCTAssertEqual(step(group: 50), .jump, "ahead of the group")
    }

    func testPullsAreLimited() {
        let t = Date()
        XCTAssertTrue(SyncPlayGroup.mayPull([], now: t))
        XCTAssertFalse(SyncPlayGroup.mayPull([t.addingTimeInterval(-30)], now: t))
        XCTAssertTrue(SyncPlayGroup.mayPull([t.addingTimeInterval(-90)], now: t))
        XCTAssertFalse(SyncPlayGroup.mayPull([t.addingTimeInterval(-200), t.addingTimeInterval(-90)], now: t))
        XCTAssertTrue(SyncPlayGroup.mayPull([t.addingTimeInterval(-400), t.addingTimeInterval(-90)], now: t))
    }

    /// Owner's log: an Unpause 36.9 s late made the M2 open its stream again further on
    func testAVeryLateUnpauseBringsTheGroupHereOnce() async {
        let rec = GroupRecorder(), fake = TimingFakePlayback()
        fake.canTimedStart = false; fake.ticks = 1_000_000_000; fake.loaded = [100...115]
        let g = group(rec, fake)
        g.handle(state("Playing", "Unpause"))
        for _ in 0..<3 { g.handle(msg(GroupFixtures.command("Unpause", when: Date().addingTimeInterval(-36.9)))) }
        let ok = await waitUntil { sent(rec, "/SyncPlay/Seek") == 1 }
        XCTAssertTrue(ok)
        XCTAssertEqual((rec.body("/SyncPlay/Seek")?["PositionTicks"] as? NSNumber)?.int64Value, 1_000_000_000)
        XCTAssertEqual(fake.calls, [], "no new load, no start on its own")
        // Everyone comes here: this Mac is there already
        g.handle(msg(GroupFixtures.playQueue(reason: "Queue")))
        g.handle(msg(GroupFixtures.command("Seek", when: Date().addingTimeInterval(-0.01))))
        let ready = await waitUntil { rec.paths.contains("/SyncPlay/Ready") }
        XCTAssertTrue(ready)
        XCTAssertFalse(fake.calls.contains("seek"))
        XCTAssertEqual(sent(rec, "/SyncPlay/Seek"), 1)
    }

    func testStillLoadingWhenTheGroupStartsPullsItOnceLoaded() async {
        let rec = GroupRecorder(), fake = TimingFakePlayback()
        fake.canTimedStart = false; fake.seeking = true; fake.reopening = true
        fake.ticks = 1_000_000_000; fake.loaded = []
        let g = group(rec, fake)
        g.handle(state("Playing", "Unpause"))
        g.handle(msg(GroupFixtures.command("Unpause", when: Date().addingTimeInterval(-20))))
        for _ in 0..<3 { XCTAssertTrue(g.intercept(.play)) }   // pressed again and again meanwhile
        try? await Task.sleep(nanoseconds: 250_000_000)
        XCTAssertEqual(rec.paths, [], "nothing sent, nothing loaded again")
        fake.seeking = false; fake.reopening = false; fake.loaded = [100...110]
        let ok = await waitUntil { sent(rec, "/SyncPlay/Seek") == 1 }
        XCTAssertTrue(ok)
        XCTAssertEqual(fake.calls, [])
    }

    func testWithoutWaitingItJumpsAheadInstead() async {
        let rec = GroupRecorder(), fake = TimingFakePlayback()
        fake.canTimedStart = false; fake.ticks = 1_000_000_000; fake.loaded = [100...115]
        let g = group(rec, fake)
        await g.setIgnoreWait(true)
        g.handle(msg(GroupFixtures.command("Unpause", when: Date().addingTimeInterval(-36.9))))
        XCTAssertTrue(fake.calls.contains("seek"))
        XCTAssertFalse(rec.paths.contains("/SyncPlay/Seek"))
    }

    func testAFailedPullPlaysOnFromHere() async {
        let rec = GroupRecorder(), fake = TimingFakePlayback()
        fake.canTimedStart = false; fake.ticks = 1_000_000_000; fake.loaded = [100...115]
        let g = group(rec, fake)
        g.send = { _, _, _ in nil }
        g.handle(msg(GroupFixtures.command("Unpause", when: Date().addingTimeInterval(-36.9))))
        let ok = await waitUntil { fake.calls == ["play"] }
        XCTAssertTrue(ok)
    }

    // MARK: Less data for converted video

    func testConvertedVideoInAGroupTakesLess() {
        XCTAssertEqual(Emby.groupConversionBitrate(width: 1920), 12_000_000)
        XCTAssertEqual(Emby.groupConversionBitrate(width: 1280), 12_000_000)
        XCTAssertEqual(Emby.groupConversionBitrate(width: nil), 12_000_000)
        XCTAssertEqual(Emby.groupConversionBitrate(width: 2560), 18_000_000)
        XCTAssertEqual(Emby.groupConversionBitrate(width: 3840), 33_000_000)
        XCTAssertEqual(Emby.groupConversionBitrate(width: 7680), Emby.defaultConversionBitrate)
        XCTAssertNil(Emby.groupConversionLimit(inGroup: false, converts: true, userQuality: 0, width: 1920), "alone: as before")
        XCTAssertNil(Emby.groupConversionLimit(inGroup: true, converts: false, userQuality: 0, width: 1920), "copied video stays copied")
        XCTAssertNil(Emby.groupConversionLimit(inGroup: true, converts: true, userQuality: 8_000_000, width: 1920), "the user's choice")
        XCTAssertEqual(Emby.groupConversionLimit(inGroup: true, converts: true, userQuality: 0, width: 1920), 12_000_000)
        let u = "https://h/videos/1/master.m3u8?VideoBitrate=100000000"
        XCTAssertTrue(Emby.capIfWanted(u, maxWidth: nil, maxBitrate: nil, forcedConversion: true, groupLimit: 12_000_000).contains("VideoBitrate=12000000"))
        XCTAssertEqual(Emby.capIfWanted(u, maxWidth: nil, maxBitrate: nil, forcedConversion: false, groupLimit: 12_000_000), u)
        XCTAssertEqual(Emby.videoBitrate(u), 100_000_000)
        XCTAssertNil(Emby.videoBitrate("https://h/videos/1/master.m3u8?VideoCodec=h264"))
    }

    // MARK: The limit for a stream that started before the group

    /// Owner's log: the M5 started the film alone (40 Mbps), made the group, and jumped from 41 s to 3950 s
    func testAJumpBringsTheLimitToAStreamStartedBeforeTheGroup() {
        let alone = PlayerModel.unlimited(converts: true, groupLimit: nil, userQuality: 0, bitrate: 40_000_000, width: 1920)
        func limit(_ u: PlayerModel.Unlimited?, group: Bool = true, to t: Double = 3950.25, playing: Bool = false,
                   loaded: [ClosedRange<Double>] = [14...92]) -> Int? {
            PlayerModel.limitOnJump(u, inGroup: group, from: 40.98, to: t, playing: playing, loaded: loaded)
        }
        XCTAssertEqual(limit(alone), 12_000_000)
        XCTAssertNil(limit(alone, group: false), "alone")
        XCTAssertNil(limit(alone, to: 80), "loaded")
        XCTAssertNil(limit(alone, playing: true), "drift correction")
        XCTAssertNil(limit(alone, to: 42, loaded: []), "the group's position corrected, no jump")
        XCTAssertNil(limit(nil), "copied, or limited already")
    }

    func testOnlyAConvertedStreamWithoutTheLimitIsRemembered() {
        func u(converts: Bool = true, limit: Int? = nil, quality: Int = 0, bitrate: Int? = 40_000_000) -> PlayerModel.Unlimited? {
            PlayerModel.unlimited(converts: converts, groupLimit: limit, userQuality: quality, bitrate: bitrate, width: 1920)
        }
        XCTAssertNotNil(u())
        XCTAssertNil(u(converts: false), "copied video")
        XCTAssertNil(u(limit: 12_000_000), "once per stream: opened again it has the limit")
        XCTAssertNil(u(quality: 8_000_000), "the user's choice")
        XCTAssertNil(u(bitrate: nil))
        // Nothing to gain: it already takes no more than the limit
        XCTAssertNil(PlayerModel.limitOnJump(u(bitrate: 9_000_000), inGroup: true, from: 0, to: 900, playing: false, loaded: []))
    }

    // MARK: Look-ahead while the group waits

    func testWhenTheLookAheadIsHeld() {
        func holds(_ ahead: Double, held: Bool = false, state: String? = "Waiting", since: TimeInterval? = 5, ready: Bool = true,
                   seeking: Bool = false, playing: Bool = false, heavy: Bool = false) -> Bool {
            SyncPlayGroup.holdsLookAhead(held: held, state: state, sinceReady: since, ready: ready, seeking: seeking,
                                         playing: playing, bufferedAhead: ahead, heavy: heavy)
        }
        XCTAssertTrue(holds(12)); XCTAssertFalse(holds(11.9), "first enough for a clean start")
        XCTAssertTrue(holds(18, heavy: true)); XCTAssertFalse(holds(17.9, heavy: true))
        XCTAssertTrue(holds(5, held: true)); XCTAssertFalse(holds(1.9, held: true)); XCTAssertFalse(holds(7.9, held: true, heavy: true))
        for held in [false, true] {
            XCTAssertFalse(holds(50, held: held, state: "Playing")); XCTAssertFalse(holds(50, held: held, state: "Paused"))
            XCTAssertFalse(holds(50, held: held, state: nil), "not in a group")
            XCTAssertFalse(holds(50, held: held, since: nil), "not reported ready")
            XCTAssertFalse(holds(50, held: held, since: 0.5), "the group usually starts at once")
            XCTAssertFalse(holds(50, held: held, ready: false)); XCTAssertFalse(holds(50, held: held, seeking: true))
            XCTAssertFalse(holds(50, held: held, playing: true))
        }
        // Never below what Ready and the end of a stall need
        XCTAssertGreaterThan(SyncPlayGroup.heldAhead(heavy: false), SyncPlayGroup.readyBuffer)
        XCTAssertGreaterThan(SyncPlayGroup.heldAhead(heavy: true), SyncPlayGroup.heavyBuffer)
    }

    /// A Mac that is ready in a waiting group, with its look-ahead held
    private func held(_ rec: GroupRecorder, _ fake: TimingFakePlayback) async -> SyncPlayGroup {
        fake.ticks = 1_000_000_000; fake.buffered = 20
        let g = group(rec, fake)
        g.handle(msg(GroupFixtures.playQueue(reason: "Queue")))
        g.handle(state("Waiting", "Seek"))
        g.handle(msg(GroupFixtures.command("Seek", when: Date().addingTimeInterval(-0.01))))
        let ready = await waitUntil { sent(rec, "/SyncPlay/Ready") == 1 && !g.busy }
        XCTAssertTrue(ready)
        g.driverStep()
        XCTAssertEqual(fake.holds, [], "not in the first second")
        g.now = { Date().addingTimeInterval(3) }
        g.driverStep()
        XCTAssertEqual(fake.holds, [true])
        XCTAssertTrue(g.holdsAhead)
        return g
    }

    func testTheHoldEndsWhenTheGroupPlaysPausesMovesOrIsLeft() async {
        let ends: [(String, @MainActor (SyncPlayGroup, TimingFakePlayback) -> Void)] = [
            ("Unpause", { g, _ in g.handle(self.msg(GroupFixtures.command("Unpause", when: g.now().addingTimeInterval(0.4)))) }),
            ("Stop", { g, _ in g.handle(self.msg(GroupFixtures.command("Stop", when: g.now()))) }),
            ("Playing", { g, _ in g.handle(self.state("Playing", "Ready")) }),
            ("Paused", { g, _ in g.handle(self.state("Paused", "Ready")) }),
            ("Seek", { g, _ in g.handle(self.msg(GroupFixtures.command("Seek", when: g.now().addingTimeInterval(-0.01), ticks: 9_000_000_000))) }),
            ("new item", { g, _ in g.handle(self.msg(GroupFixtures.playQueue(start: 0))) }),
            ("reload", { g, _ in g.playerReloading() }),
            ("left", { g, _ in g.reset() }),
            ("plays by itself", { g, f in f.playing = true; g.driverStep() }),
        ]
        for (name, end) in ends {
            let rec = GroupRecorder(), fake = TimingFakePlayback()
            let g = await held(rec, fake)
            end(g, fake)
            XCTAssertEqual(fake.holds, [true, false], name)
            XCTAssertFalse(g.holdsAhead, name)
            g.reset()
        }
    }

    /// The server pauses whoever is ready, and a slow Mac asks for the same position again: neither ends the wait
    func testTheHoldStaysWhileTheOthersLoad() async {
        let rec = GroupRecorder(), fake = TimingFakePlayback()
        let g = await held(rec, fake)
        g.handle(msg(GroupFixtures.command("Pause", when: g.now().addingTimeInterval(-0.01))))
        g.driverStep()
        g.handle(msg(GroupFixtures.command("Seek", when: g.now().addingTimeInterval(-0.01))))
        g.driverStep()
        let again = await waitUntil { sent(rec, "/SyncPlay/Ready") == 2 && !g.busy }
        XCTAssertTrue(again)
        g.driverStep()
        XCTAssertEqual(fake.holds, [true])
        XCTAssertFalse(fake.calls.contains("seek"), "nothing is loaded again")
        XCTAssertEqual(sent(rec, "/SyncPlay/Buffering"), 2, "one per Seek")
        g.reset()
        XCTAssertEqual(fake.holds.last, false)
    }

    // MARK: Log

    func testTheLoadLine() {
        let s = PlayerModel.LoadStats(requests: 5, bytes: 304_000_000, transfer: 60.5, observed: 40_200_000, indicated: 64_000_000, startup: -1)
        XCTAssertEqual(PlayerModel.loadLine(loaded: 38, keepUp: true, full: false, stats: s),
                       "loaded 38.0 s, keep up yes, net 304.0 MB in 5 requests over 60.5 s, measured 40.2 Mbps, stream 64.0 Mbps")
        XCTAssertEqual(PlayerModel.loadLine(loaded: 0, keepUp: false, full: true, stats: nil),
                       "loaded 0.0 s, keep up no, buffer full, no access log")
    }
}

// MARK: Capabilities retry

final class CapabilitiesHTTP: @unchecked Sendable {
    private let lock = NSLock()
    private var codes: [Int]
    private var _caps: [URLRequest] = []
    init(codes: [Int]) { self.codes = codes }
    var caps: [URLRequest] { lock.withLock { _caps } }

    func handle(_ r: URLRequest) async throws -> (Data, URLResponse) {
        let path = r.url?.path ?? ""
        var code = 404
        if path == "/Sessions/Capabilities/Full" {
            code = lock.withLock { _caps.append(r); return codes.count > 1 ? codes.removeFirst() : (codes.first ?? 204) }
        }
        return (Data(), HTTPURLResponse(url: r.url!, statusCode: code, httpVersion: nil, headerFields: nil)!)
    }
}

@MainActor
final class SyncPlayCapabilitiesRetryTests: XCTestCase {
    private func waitUntil(_ timeout: TimeInterval = 3, _ cond: () -> Bool) async -> Bool {
        let end = Date().addingTimeInterval(timeout)
        while Date() < end {
            if cond() { return true }
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
        return cond()
    }

    private func creds(_ token: String) -> SyncPlayService.Credentials {
        .init(server: "http://jf.test:8096", token: token, userId: "u1", deviceId: "dev-1", authHeader: #"MediaBrowser Client="Cove""#)
    }

    func testRetriesOn503UntilAccepted() async {
        let http = CapabilitiesHTTP(codes: [503, 503, 204])
        let waits = SleepRecorderBox()
        var logs: [String] = []
        let svc = SyncPlayService(enabled: true, http: http.handle, makeTransport: { _ in StubTransport() },
                                  sleep: { t in
                                      waits.add(t)
                                      // Backoff waits pass at once; the time-sync poll waits "forever"
                                      if !SyncPlayService.capabilitiesBackoff.contains(t) { try await Task.sleep(nanoseconds: 30_000_000_000) }
                                  },
                                  log: { logs.append($0) }, liveSetting: { false })
        svc.update(creds("A"), isJellyfin: true)
        let ok = await waitUntil { http.caps.count == 3 }
        XCTAssertTrue(ok)
        try? await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertEqual(http.caps.count, 3, "no retry after the 204")
        XCTAssertEqual(waits.values.filter { SyncPlayService.capabilitiesBackoff.contains($0) }, [2, 4])
        XCTAssertTrue(logs.contains { $0.contains("HTTP 503 (try 1/5)") })
        XCTAssertTrue(logs.contains { $0.contains("HTTP 204 (try 3/5)") })
        svc.stop()
    }

    func testGivesUpAfterFiveTries() async {
        let http = CapabilitiesHTTP(codes: [502])
        let svc = SyncPlayService(enabled: true, http: http.handle, makeTransport: { _ in StubTransport() },
                                  sleep: { t in if !SyncPlayService.capabilitiesBackoff.contains(t) { try await Task.sleep(nanoseconds: 30_000_000_000) } },
                                  log: { _ in }, liveSetting: { false })
        svc.update(creds("A"), isJellyfin: true)
        let ok = await waitUntil { http.caps.count == 5 }
        XCTAssertTrue(ok)
        try? await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertEqual(http.caps.count, 5)
        svc.stop()
    }

    func testStopsWhenTheSessionChanges() async {
        let http = CapabilitiesHTTP(codes: [503])
        let gate = SleepRecorderBox()
        let svc = SyncPlayService(enabled: true, http: http.handle, makeTransport: { _ in StubTransport() },
                                  sleep: { t in
                                      gate.add(t)
                                      if SyncPlayService.capabilitiesBackoff.contains(t) {
                                          // Hold the first backoff until the test has switched the session
                                          while !gate.released { try await Task.sleep(nanoseconds: 5_000_000) }
                                      } else { try await Task.sleep(nanoseconds: 30_000_000_000) }
                                  },
                                  log: { _ in }, liveSetting: { false })
        svc.update(creds("A"), isJellyfin: true)
        let waiting = await waitUntil { gate.values.contains(2) }
        XCTAssertTrue(waiting)
        svc.update(creds("B"), isJellyfin: true)
        gate.release()
        try? await Task.sleep(nanoseconds: 200_000_000)
        let oldTries = http.caps.filter { $0.value(forHTTPHeaderField: "Authorization")?.contains("Token=\"A\"") ?? false }
        XCTAssertEqual(oldTries.count, 1, "the old session's post isn't retried")
        svc.stop()
    }
}

final class SleepRecorderBox: @unchecked Sendable {
    private let lock = NSLock()
    private var _values: [TimeInterval] = []
    private var _released = false
    var values: [TimeInterval] { lock.withLock { _values } }
    var released: Bool { lock.withLock { _released } }
    func add(_ t: TimeInterval) { lock.withLock { _values.append(t) } }
    func release() { lock.withLock { _released = true } }
}
