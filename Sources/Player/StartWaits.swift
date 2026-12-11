import AVFoundation
import Foundation

// Start never waits on subtitles, and restarts keep the CURRENT position. Pure decisions tested in
// Tests/StartWaitsTests.swift.
//
// Start hang (owner: every Harry Potter film froze ~15 s at the start, Jellyfin Direct Stream, Romanian in-stream
// subtitle): Jellyfin marks the requested subtitle rendition DEFAULT=YES in the HLS master playlist, so AVPlayer
// selects it on its own and, waiting to minimise stalls, holds the first frame until the subtitle playlist and its
// first WebVTT segment arrive. Jellyfin cuts those segments from the whole subtitle track (an ffmpeg pass over the
// file), so that takes long on a large film. Cove now deselects the rendition as soon as the stream's subtitle
// group is known and selects it only once the video actually plays (or is paused, or 10 s passed).
//
// AirPlay restart position: during the route change AVPlayer's clock can read 0 (or NaN), so a restart "keeping
// the position" fell back to the item's original resume point and the stop report saved 0 s. The last good
// position (ticks, seeks) is used instead whenever the player's clock reads ~0.

enum StartWaits {
    enum LegibleSelect: Equatable { case now, afterStart }

    /// Longest Cove keeps the subtitle rendition back while the video hasn't started (then it selects anyway).
    nonisolated static let legibleHoldMax: Double = 10

    /// When the in-stream subtitle rendition may be selected. `playing` / `paused`: AVPlayer's timeControlStatus
    /// (anything else = waiting to play). On AirPlay the TV draws it, as before: at once.
    nonisolated static func legibleSelect(airPlay: Bool, playing: Bool, paused: Bool, waited: Double) -> LegibleSelect {
        if airPlay || playing || paused || waited >= legibleHoldMax { return .now }
        return .afterStart
    }

    /// The last good playback position after one tick: a clock that drops to ~0 from a real position (route
    /// change, item swap) or isn't finite doesn't count. Seeks set it directly.
    nonisolated static func nextLastGood(prev: Double, tick: Double) -> Double {
        guard tick.isFinite, tick >= 0 else { return prev }
        if tick < 0.5 && prev > 2 { return prev }
        return tick
    }

    /// Where a restart that keeps the position starts, and what a stop report saves: the player's clock when it
    /// reads a real position, else the last good one (else a start still pending).
    nonisolated static func currentPosition(playerNow: Double?, lastGood: Double, pending: Double = 0) -> Double {
        if let n = playerNow, n.isFinite, n > 0.5 { return n }
        return max(lastGood, pending, 0)
    }

    nonisolated static func reason(_ r: AVPlayer.WaitingReason?) -> String {
        guard let r else { return "unknown" }
        switch r {
        case .toMinimizeStalls: return "buffering (to minimise stalls)"
        case .evaluatingBufferingRate: return "evaluating buffering rate"
        case .noItemToPlay: return "no item"
        default: return r.rawValue
        }
    }
}

extension PlayerModel {
    /// Logs every wait between "play" and the video actually running: what AVPlayer waits for and how long.
    func watchStartWaits(_ p: AVPlayer, gen: Int) {
        let t0 = playT0
        let box = StartWaitBox()
        startWaitObs = p.observe(\.timeControlStatus, options: [.initial, .new]) { [weak self] pl, _ in
            let st = pl.timeControlStatus
            let why = StartWaits.reason(pl.reasonForWaitingToPlay)
            let at = Date()
            Task { @MainActor [weak self] in
                guard let self, gen == self.startGen, !box.done else { return }
                let since = String(format: "%.1f", at.timeIntervalSince(t0))
                switch st {
                case .waitingToPlayAtSpecifiedRate:
                    if box.waitSince == nil { box.waitSince = at }
                    if why != box.reason { box.reason = why; self.dlog("start wait: AVPlayer waiting (\(why)), \(since)s after play") }
                case .playing:
                    box.done = true
                    let waited = box.waitSince.map { String(format: "%.1f", at.timeIntervalSince($0)) } ?? "0.0"
                    self.dlog("start: video playing \(since)s after play (AVPlayer waited \(waited)s, last reason: \(box.reason.isEmpty ? "none" : box.reason))")
                    self.startWaitObs = nil   // only the start is watched
                case .paused:
                    if box.waitSince != nil { self.dlog("start wait: paused \(since)s after play (by the user or a hold)") }
                @unknown default: break
                }
            }
        }
    }

    /// As soon as the stream's subtitle group is known: deselect the rendition the server marked DEFAULT, so
    /// AVPlayer doesn't hold the first frame for the subtitle segments (selectInStream picks it once playing).
    func holdBackLegible(_ item: AVPlayerItem, gen: Int) {
        guard !airPlayActive else { return }
        Task { @MainActor [weak self] in
            guard let g = try? await item.asset.loadMediaSelectionGroup(for: .legible) else { return }
            guard let self, gen == self.startGen, self.inStreamSub != nil, !self.inStreamSelected else { return }
            item.select(nil, in: g)
            self.dlog("start: in-stream subtitle rendition held back until the video plays (\(String(format: "%.1f", Date().timeIntervalSince(self.playT0)))s after play)")
        }
    }

    /// Selects the rendition once the video runs (StartWaits.legibleSelect); logs how long it was held.
    func selectLegibleWhenStarted(_ item: AVPlayerItem, _ option: AVMediaSelectionOption, in g: AVMediaSelectionGroup,
                                  idx: Int, gen: Int) {
        let t0 = Date()
        Task { @MainActor [weak self] in
            while true {
                guard let self, gen == self.startGen, self.inStreamSub == idx else { return }
                let st = self.player?.timeControlStatus
                let waited = Date().timeIntervalSince(t0)
                if StartWaits.legibleSelect(airPlay: self.airPlayActive, playing: st == .playing, paused: st == .paused,
                                            waited: waited) == .now {
                    item.select(option, in: g)
                    self.inStreamSelected = true
                    self.dlog("subs: in-stream rendition '\(option.displayName)' selected after waiting \(String(format: "%.1f", waited))s for the video to start (\(st == .playing ? "playing" : st == .paused ? "paused" : "still waiting"))")
                    return
                }
                try? await Task.sleep(for: .milliseconds(250))
            }
        }
    }
}

/// What the start watcher saw so far (main actor only).
@MainActor
final class StartWaitBox {
    var waitSince: Date?
    var reason = ""
    var done = false
}
