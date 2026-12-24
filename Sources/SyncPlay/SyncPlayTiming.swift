import AVFoundation
import CoreMedia
import Foundation

// SyncPlay timing: start exactly on the group's clock, report Ready sooner.
// - Exact start: a scheduled Unpause used to sleep until its local time and then call play(); AVPlayer then took
//   ~0.3 s to actually start, so every Unpause was followed by a "300 ms behind, SpeedToSync" correction. Now the
//   player is prerolled while paused and started with setRate(_:time:atHostTime:) at the command's host time
//   (requires automaticallyWaitsToMinimizeStalling == false, set while in a group). The measured start lag is
//   logged once per start.
// - Ready: sent once the item is readyToPlay, the group seek has completed and ≥ 2 s are buffered (or the item is
//   likely to keep up), with a 10 s safety timeout.

extension SyncPlayGroup {
    /// How to start for an Unpause at `positionTicks` whose time is `delay` seconds from now (negative: late),
    /// with the player at `currentTicks`. Start from where the player is when that point of the group's timeline
    /// is still ahead (no seek, so the preroll stays valid); else seek to where the group is by then.
    nonisolated static func startPlan(positionTicks: Int64, delay: TimeInterval, currentTicks: Int64)
        -> (itemSeconds: Double?, hostDelay: TimeInterval) {
        let pos = Double(positionTicks) / ticksPerSecond, cur = Double(currentTicks) / ticksPerSecond
        let atCurrent = delay + (cur - pos)
        if abs(cur - pos) <= 0.5, atCurrent >= 0 { return (nil, atCurrent) }
        return (pos + max(0, -delay), max(0, delay))
    }

    /// The position a Ready reports after a group Seek to `target`: a player that can't stop exactly there but is
    /// within `landingSlack` reports the target. The timed start then begins at the group's position anyway, and the
    /// server doesn't repeat the Seek forever. Further off (the seek failed): the real position.
    nonisolated static func readyTicks(current: Int64, target: Int64?) -> Int64 {
        guard let target, abs(current - target) <= Int64(landingSlack * ticksPerSecond) else { return current }
        return target
    }
    /// Copied streams have keyframes up to ~15 s apart
    nonisolated static let landingSlack: Double = 15

    nonisolated static let readyBuffer: Double = 2
    nonisolated static let readyTimeout: TimeInterval = 10
    nonisolated static let readyPoll: TimeInterval = 0.1
    /// A far jump in a copied stream makes the server start again there and send segments of up to ~20 MB
    /// (4K original on a home line: 46 s, owner's log). Longer than the group can be held (holdAfter, maxHolds)
    nonisolated static let seekTimeout: TimeInterval = 110
    /// Once loaded, Ready waits this long at most for the preroll
    nonisolated static let prerollWait: TimeInterval = 3
    nonisolated static let restartAfter: TimeInterval = 1.5
    /// 50 ms (ticks): a player this close to a position is there
    nonisolated static let samePosition: Int64 = 500_000
    /// A timed start can't jump: with a later item time the player started from where it was (4.6 s behind)
    nonisolated static let timedJump: Double = 0.25

    /// Copied HEVC (4K): the picture stood still when it started with little loaded, whatever AVPlayer said
    nonisolated static let heavyBuffer: Double = 8
    /// ...but not longer than this once the stream is open: then the usual rule
    nonisolated static let heavyWait: TimeInterval = 20

    /// Ready to tell the group: the item is ready, the seek has landed and enough is loaded. `heavy`: copied HEVC;
    /// `waited`: how long it has been loading since the seek landed; `remaining`: what is left of the film.
    nonisolated static func readyToReport(ready: Bool, seeking: Bool, bufferedAhead: Double, likelyToKeepUp: Bool,
                                          heavy: Bool = false, remaining: Double = .infinity, waited: TimeInterval = 0) -> Bool {
        guard ready, !seeking else { return false }
        if heavy, waited < heavyWait { return bufferedAhead >= min(heavyBuffer, max(0, remaining - 1)) }
        return bufferedAhead >= readyBuffer || likelyToKeepUp
    }

    // MARK: Holding the group
    // Jellyfin (Group.cs, GroupWaitTimeout) waits 30 s for the slowest member, then starts without it. Reporting
    // Buffering again doesn't extend that, a Seek does (WaitingGroupState: SetAllBuffering(true)), and whether the
    // group plays afterwards is kept. So a Mac still loading asks for the same position again before the 30 s are over.

    /// What the group waits for
    struct Wait: Equatable {
        var target: Int64
        /// When the server's 30 s began (our clock)
        var since: Date
        /// How often this Mac asked for more time
        var holds = 0
    }
    nonisolated static let holdAfter: TimeInterval = 22
    /// Later than this the server may have given up: a Seek would pull a playing group back
    nonisolated static let holdBefore: TimeInterval = 28
    nonisolated static let maxHolds = 3

    nonisolated static func shouldHold(_ w: Wait?, state: String?, ignoreWait: Bool, now: Date) -> Bool {
        guard let w, state == "Waiting", !ignoreWait, w.holds < maxHolds else { return false }
        let waited = now.timeIntervalSince(w.since)
        return waited >= holdAfter && waited < holdBefore
    }

    /// A group Seek to `target` arrived: a new wait, or (the same target, asked by this or another Mac) more time for
    /// the running one.
    nonisolated static func waitAfterSeek(_ w: Wait?, target: Int64, at: Date) -> Wait {
        guard let w, abs(w.target - target) <= samePosition else { return Wait(target: target, since: at) }
        return Wait(target: w.target, since: max(w.since, at), holds: w.holds)
    }

    /// The group paused at `target`: the running wait goes on, or it moved.
    nonisolated static func waitAfterPause(_ w: Wait?, target: Int64, at: Date) -> Wait {
        guard let w, abs(w.target - target) <= samePosition else { return Wait(target: target, since: at) }
        return w
    }

    // MARK: Play while the group waits
    // Jellyfin (WaitingGroupState.cs): the group plays by itself once everyone is ready if it was playing before
    // (ResumePlaying). An Unpause then means "start now without whoever isn't ready", and the group ignores their
    // Buffering from there on. If it was paused before, the first Unpause only says "play once everyone is ready".

    enum PlayStep: Equatable { case send, wait }

    /// Play pressed. `resumes`: the waiting group will play by itself (nil: not known, e.g. just joined).
    nonisolated static func playStep(waiting: Bool, resumes: Bool?, loadingWhilePlaying: Bool) -> PlayStep {
        if waiting { return resumes == false ? .send : .wait }
        return loadingWhilePlaying ? .wait : .send   // it plays already: this Mac joins in once it has loaded
    }

    /// Whether a waiting group will play once everyone is ready, after a state update (`was`: before it).
    nonisolated static func resumes(after state: String, reason: String?, from old: String, was: Bool?) -> Bool? {
        guard state == "Waiting" else { return nil }
        switch reason {
        case "Pause": return false
        case "Unpause": return true
        default: break
        }
        switch old {
        case "Waiting": return was
        case "Paused": return false
        default: return true   // it played, or a new queue started
        }
    }

    /// Start anyway is offered after this long; later while this Mac is itself the one loading.
    nonisolated static let offerStart: TimeInterval = 10
    nonisolated static let offerStartLoading: TimeInterval = 45
    nonisolated static func offersStart(waited: TimeInterval?, resumes: Bool?, loading: Bool) -> Bool {
        guard let waited, resumes != false else { return false }
        return waited >= (loading ? offerStartLoading : offerStart)
    }

    // MARK: Behind the group
    // Opening a copied 4K stream further ahead takes about as long as the group moves on meanwhile, so a slow Mac never
    // got there (owner's log: 40 s to load, then 37 s behind, then loading again). In the Playing state the server
    // ignores Buffering after a forced start, but always honours a Seek: everybody waits again, at that position.

    enum CatchUp: Equatable {
        /// Go to the group's position: it is loaded
        case go
        /// Only a little behind (or no second pull yet): play from here
        case play
        /// Bring the group here
        case pull
        /// Go there although it has to be loaded
        case jump
    }
    /// Up to this far behind, the drift correction gets there as more loads
    nonisolated static let pullAfter: Double = 5
    nonisolated static let pullGap: TimeInterval = 60
    nonisolated static let pullWindow: TimeInterval = 300
    nonisolated static let maxPulls = 2

    /// `here`: this Mac's position; `start`: the position of the Unpause it answers (nil: already playing), `group`: where
    /// the group is now.
    nonisolated static func catchUp(here: Double, start: Double?, group: Double, loaded: [ClosedRange<Double>],
                                    ignoreWait: Bool, mayPull: Bool) -> CatchUp {
        if loaded.contains(where: { $0.contains(group) && $0.upperBound - group >= 1 }) { return .go }
        let behind = group - here
        if behind < -0.5 { return .jump }
        if behind <= pullAfter { return .play }
        // Never was where the group started (it stood somewhere else in the film)
        if let start, abs(here - start) > landingSlack { return .jump }
        if ignoreWait { return .jump }
        return mayPull ? .pull : .play
    }

    /// Two slow Macs must not pull the group back and forth: a minute between two pulls, two in five minutes.
    nonisolated static func mayPull(_ pulls: [Date], now: Date) -> Bool {
        if let l = pulls.last, now.timeIntervalSince(l) < pullGap { return false }
        return pulls.filter { now.timeIntervalSince($0) < pullWindow }.count < maxPulls
    }

    /// Already at the Seek's position, paused and loaded: nothing to do but answer Ready again.
    nonisolated static func alreadyThere(current: Int64, target: Int64, ready: Bool, seeking: Bool, playing: Bool) -> Bool {
        ready && !seeking && !playing && abs(current - target) <= Int64(0.5 * ticksPerSecond)
    }
}

extension PlayerModel {
    /// Host-clock time `delay` seconds from now
    nonisolated static func hostTime(after delay: TimeInterval) -> CMTime {
        CMTimeAdd(CMClockGetTime(CMClockGetHostTimeClock()), CMTime(seconds: max(0, delay), preferredTimescale: 1_000_000_000))
    }

    func syncPlaySetGroupMode(_ on: Bool) {
        syncGroupMode = on
        guard let p = player else { return }
        p.automaticallyWaitsToMinimizeStalling = !on
        if on { syncPreroll() } else { syncPrerolled = false }
    }

    var syncPlaySeeking: Bool { syncSeeks > 0 || syncReopening != nil }
    var syncPlayReopening: Bool { syncReopening != nil }
    var syncPlayLoading: Bool { currentItemId != nil && !isReady && error.isEmpty }

    /// Whether a group's jump to `t` needs the stream opened again: copied video, paused, and not loaded yet
    /// (what is loaded is already in the right place).
    nonisolated static func syncNeedsReopen(to t: Double, copied: Bool, playing: Bool, loaded: [ClosedRange<Double>]) -> Bool {
        copied && !playing && !loaded.contains { $0.contains(t) }
    }

    /// Closer than this counts as the same spot (seconds; the server's own tolerance)
    nonisolated static let sameSpot: Double = 0.5
    /// This far ahead of where the stream opens, loading up to there beats opening it again
    nonisolated static let keepLoadingAhead: Double = 60
    /// How long an open stream may take to load up to the group's new position
    nonisolated static let settleWait: TimeInterval = 30

    /// How long a stream may take to open. In a group as long as the group can be made to wait.
    nonisolated static func openLimit(group: Bool) -> TimeInterval { group ? SyncPlayGroup.seekTimeout : 60 }

    /// A failed stream is opened again (converted) like a jump: the picture stays and a group waits. Before anything
    /// was shown it is a plain new start.
    nonisolated static func retryAsJump(airPlay: Bool, ready: Bool, jumping: Bool) -> Bool { !airPlay && (ready || jumping) }

    /// The group goes to `t` while the stream opens at `a`: true = keep loading, false = open it at `t`.
    nonisolated static func keepsOpening(at a: Double, target t: Double) -> Bool {
        t >= a - sameSpot && t <= a + keepLoadingAhead
    }

    enum SettleStep: Equatable { case there, seek, wait, reopen }
    /// The stream opened at `a`, the group is at `t` by now. Copied video is only sought where it is loaded.
    nonisolated static func settleStep(openedAt a: Double, target t: Double, copied: Bool, loaded: [ClosedRange<Double>],
                                       waited: TimeInterval) -> SettleStep {
        if abs(t - a) <= sameSpot { return .there }
        if !copied || loaded.contains(where: { $0.contains(t) }) { return .seek }
        return waited < settleWait ? .wait : .reopen
    }

    /// Nothing loaded where the clock is, while playing. Over again only once there is enough for a fresh start, so it
    /// doesn't flap; not in the film's last seconds, where nothing more comes.
    nonisolated static func ranDry(was: Bool, playing: Bool, ahead: Double, remaining: Double, heavy: Bool) -> Bool {
        guard remaining > 3 else { return false }
        if was { return ahead < min(heavy ? SyncPlayGroup.heavyBuffer : SyncPlayGroup.readyBuffer, remaining - 1) }
        return playing && ahead < 0.2
    }

    /// What the player has loaded (seconds)
    var syncLoadedRanges: [ClosedRange<Double>] {
        (player?.currentItem?.loadedTimeRanges ?? []).compactMap { v -> ClosedRange<Double>? in
            let a = v.timeRangeValue.start.seconds, b = CMTimeRangeGetEnd(v.timeRangeValue).seconds
            return a.isFinite && b.isFinite && a <= b ? a...b : nil
        }
    }

    func syncPlaySeek(ticks: Int64) {
        let t = max(0, Double(ticks) / SyncPlayGroup.ticksPerSecond)
        if syncStreamOpening, let a = syncOpenAt {
            // The same jump again (the server repeats positions), or a pause a little further on: already on its way
            if syncSoloJump { if abs((syncReopening ?? a) - t) > Self.sameSpot { reopenStream(at: t, solo: false) } }
            else if Self.keepsOpening(at: a, target: t) { syncMoveOpening(to: t) }
            else { reopenStream(at: t, solo: false) }
            return
        }
        if syncGroupMode, Self.syncNeedsReopen(to: t, copied: syncPlayCopiedVideo, playing: syncPlayIsPlaying, loaded: syncLoadedRanges) {
            reopenStream(at: t, solo: false)
        } else {
            syncPlayTimedSeek(to: t)
        }
    }

    /// A group starts on what is already playing: earlier jumps may have shifted a copied stream, so open it afresh
    func syncPlayRestart(ticks: Int64) {
        guard syncReopening == nil, syncPlayCopiedVideo else { syncPlaySeek(ticks: ticks); return }
        reopenStream(at: max(0, Double(ticks) / SyncPlayGroup.ticksPerSecond), solo: false)
    }
    var syncPlayPrerolled: Bool { syncPrerolled || !syncGroupMode }

    var syncPlayBufferedAhead: Double {
        guard let it = player?.currentItem else { return 0 }
        let t = it.currentTime().seconds
        guard t.isFinite else { return 0 }
        for v in it.loadedTimeRanges {
            let r = v.timeRangeValue
            let s = r.start.seconds, e = CMTimeRangeGetEnd(r).seconds
            if s.isFinite, e.isFinite, t >= s - 0.5, t <= e { return e - t }
        }
        return 0
    }

    var syncPlayLikelyToKeepUp: Bool { player?.currentItem?.isPlaybackLikelyToKeepUp ?? false }

    /// A group seek, exact: with a 0.1 s tolerance AVPlayer landed 2.9 s late in a copied HLS stream (owner's log:
    /// asked 2577.78 s, got 2580.66 s), and the server answers a Ready more than 0.5 s off with the same Seek again.
    func syncPlayTimedSeek(to t: Double) {
        guard let p = player else { return }
        let c = max(0, duration > 0 ? min(t, duration - 1) : t)
        time = c
        syncPrerolled = false
        syncSeeks += 1
        let gen = syncSeekGen &+ 1
        syncSeekGen = gen
        let done = SyncOnce()
        p.seek(to: CMTime(seconds: c, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] _ in
            guard done.claim() else { return }
            Task { @MainActor in
                guard let self else { return }
                self.syncSeeks = max(0, self.syncSeeks - 1)
                guard gen == self.syncSeekGen else { return }
                let at = self.player?.currentTime().seconds ?? c
                self.dlog("SyncPlay: seek to \(String(format: "%.2f", c)) s landed at \(String(format: "%.2f", at)) s")
                self.syncPreroll()
            }
        }
        localSeekCaption(c)
    }

    /// Again after one that failed: right after a far seek there isn't enough loaded for it yet (owner's log: no exact
    /// start after any jump on the slower Mac)
    func syncPlayPreroll() {
        if !syncPrerolled, syncPrerollRun == nil { syncPreroll() }
    }

    /// Paused in a group with a ready item: preload so a timed start begins on time.
    func syncPreroll() {
        guard syncGroupMode, let p = player, p.rate == 0, p.currentItem?.status == .readyToPlay, syncSeeks == 0,
              !p.automaticallyWaitsToMinimizeStalling else { return }
        syncPrerolled = false
        let gen = syncSeekGen
        syncPrerollCount += 1
        let run = syncPrerollCount
        syncPrerollRun = run
        let done = SyncOnce()
        p.preroll(atRate: speed) { [weak self] finished in
            guard done.claim() else { return }
            Task { @MainActor in
                guard let self, run == self.syncPrerollRun else { return }
                self.syncPrerollRun = nil
                guard gen == self.syncSeekGen else { return }
                self.syncPrerolled = finished
                if !finished { self.dlog("SyncPlay: preloading the start didn't finish") }
            }
        }
    }

    func syncPlayPlay(atItemSeconds item: Double?, hostDelay: TimeInterval) -> Bool {
        guard let p = player, syncReopening == nil, syncGroupMode, !p.automaticallyWaitsToMinimizeStalling, p.rate == 0,
              p.currentItem?.status == .readyToPlay, syncSeeks == 0 else { return false }
        // Starting from the current position needs the preroll; a jump (late command) accepts the seek's latency
        if item == nil, !syncPrerolled { return false }
        if let item, abs(item - p.currentTime().seconds) > SyncPlayGroup.timedJump { return false }
        let host = Self.hostTime(after: hostDelay)
        let itemTime = item.map { CMTime(seconds: $0, preferredTimescale: 600) } ?? .invalid
        let startItem = item ?? p.currentTime().seconds
        let ahead = syncPlayBufferedAhead
        p.setRate(speed, time: itemTime, atHostTime: host)
        syncPrerolled = false
        syncTimedStartBegan()
        dlog("SyncPlay: timed start at \(String(format: "%.2f", startItem)) s in \(Int(hostDelay * 1000)) ms, \(String(format: "%.1f", ahead)) s loaded")
        // Measure once how far off the start was: item time vs. host time since the planned start
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64((max(0, hostDelay) + 1) * 1_000_000_000))
            guard let self, let p = self.player, p.rate > 0 else { return }
            let since = CMTimeSubtract(CMClockGetTime(CMClockGetHostTimeClock()), host).seconds
            let lag = since * Double(self.speed) - (p.currentTime().seconds - startItem)
            self.dlog("SyncPlay: start lag \(Int((lag * 1000).rounded())) ms")
        }
        return true
    }
}

/// Once-guard for AVFoundation completion handlers
final class SyncOnce: Sendable {
    private let done = Locked(false)
    func claim() -> Bool { done.withLock { d in if d { return false }; d = true; return true } }
}
