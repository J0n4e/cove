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
    /// (4K original on a home line: 46 s, owner's log)
    nonisolated static let seekTimeout: TimeInterval = 60
    /// Once loaded, Ready waits this long at most for the preroll
    nonisolated static let prerollWait: TimeInterval = 3
    nonisolated static let restartAfter: TimeInterval = 1.5
    /// 50 ms (ticks): a player this close to a position is there
    nonisolated static let samePosition: Int64 = 500_000
    /// A timed start can't jump: with a later item time the player started from where it was (4.6 s behind)
    nonisolated static let timedJump: Double = 0.25

    /// Ready to tell the group: the item is ready, the seek has landed and enough is loaded.
    nonisolated static func readyToReport(ready: Bool, seeking: Bool, bufferedAhead: Double, likelyToKeepUp: Bool) -> Bool {
        ready && !seeking && (bufferedAhead >= readyBuffer || likelyToKeepUp)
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

    /// What the player has loaded (seconds)
    var syncLoadedRanges: [ClosedRange<Double>] {
        (player?.currentItem?.loadedTimeRanges ?? []).compactMap { v -> ClosedRange<Double>? in
            let a = v.timeRangeValue.start.seconds, b = CMTimeRangeGetEnd(v.timeRangeValue).seconds
            return a.isFinite && b.isFinite && a <= b ? a...b : nil
        }
    }

    func syncPlaySeek(ticks: Int64) {
        let t = max(0, Double(ticks) / SyncPlayGroup.ticksPerSecond)
        if let r = syncReopening {   // the same jump again (the server repeats positions): already on its way
            if abs(r - t) > 0.5 { reopenStream(at: t, solo: false) }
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
        guard let p = player, syncGroupMode, !p.automaticallyWaitsToMinimizeStalling, p.rate == 0,
              p.currentItem?.status == .readyToPlay, syncSeeks == 0 else { return false }
        // Starting from the current position needs the preroll; a jump (late command) accepts the seek's latency
        if item == nil, !syncPrerolled { return false }
        if let item, abs(item - p.currentTime().seconds) > SyncPlayGroup.timedJump { return false }
        let host = Self.hostTime(after: hostDelay)
        let itemTime = item.map { CMTime(seconds: $0, preferredTimescale: 600) } ?? .invalid
        let startItem = item ?? p.currentTime().seconds
        p.setRate(speed, time: itemTime, atHostTime: host)
        syncPrerolled = false
        syncTimedStartBegan()
        dlog("SyncPlay: timed start at \(String(format: "%.2f", startItem)) s in \(Int(hostDelay * 1000)) ms")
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
