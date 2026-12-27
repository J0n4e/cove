import AVFoundation
import Foundation

// SyncPlay phase 2: the bridge between a group and the player. The group only sees this protocol, so its
// scheduling and reports are tested with a fake player. These calls act on the player directly: they are the
// group's commands, never routed back to the group (PlayerModel.togglePlay / seek do that for the user's own).

@MainActor
protocol SyncPlayPlayback: AnyObject {
    /// Position in ticks (100 ns)
    var syncPlayTicks: Int64 { get }
    var syncPlayIsPlaying: Bool { get }
    /// The item playing (nil while nothing is loaded)
    var syncPlayItemId: String? { get }
    /// The stream is ready to play
    var syncPlayReady: Bool { get }
    func syncPlayPlay()
    func syncPlayPause()
    func syncPlaySeek(ticks: Int64)
    /// The group starts on the item this player already has: go there, exactly
    func syncPlayRestart(ticks: Int64)
    /// A jump is opening the stream again
    var syncPlayReopening: Bool { get }
    /// The film is still being opened (and hasn't failed)
    var syncPlayLoading: Bool { get }
    /// Phase 3: the player is waiting for data while it should be playing (a mid-playback stall)
    var syncPlayStalled: Bool { get }
    /// Phase 3: drift correction's playback rate (1.0 = normal); only while playing
    func syncPlaySetRate(_ rate: Double)
    // MARK: Timing (exact start, Ready sooner) ↓
    /// Starts playback on the group's clock: at item time `atItemSeconds` (nil = from where the player is) exactly
    /// `hostDelay` seconds from now on the host clock (AVPlayer.setRate(_:time:atHostTime:)). False = not possible
    /// right now (item not ready, stalling-avoidance on): the caller falls back to play() at the scheduled time.
    func syncPlayPlay(atItemSeconds: Double?, hostDelay: TimeInterval) -> Bool
    /// In a group (true) the player starts exactly when told (no automatic waiting to minimise stalls)
    func syncPlaySetGroupMode(_ on: Bool)
    /// A group seek hasn't completed yet
    var syncPlaySeeking: Bool { get }
    /// Preloaded for a start on time
    var syncPlayPrerolled: Bool { get }
    /// Preload now, unless that is done or running
    func syncPlayPreroll()
    /// Seconds loaded past the current position
    var syncPlayBufferedAhead: Double { get }
    var syncPlayLikelyToKeepUp: Bool { get }
    /// Copied 4K-type video: the start needs more loaded than usual
    var syncPlayHeavy: Bool { get }
    /// Seconds left of the film (infinite while unknown)
    var syncPlayRemaining: Double { get }
    /// Stalled because nothing is loaded where the clock is, while the clock runs on
    var syncPlayRanDry: Bool { get }
    /// What is loaded (seconds)
    var syncPlayLoaded: [ClosedRange<Double>] { get }
    /// Ready while the group still waits (true): don't load far ahead meanwhile. False: as usual again
    func syncPlayHoldLookAhead(_ on: Bool)
    /// What was loaded and how fast, for the log
    var syncPlayLoadInfo: String { get }
    // ↑ timing
}

extension SyncPlayPlayback {
    func syncPlayRestart(ticks: Int64) { syncPlaySeek(ticks: ticks) }
    var syncPlayReopening: Bool { false }
    var syncPlayLoading: Bool { false }
    var syncPlayStalled: Bool { false }
    func syncPlaySetRate(_ rate: Double) {}
    // Timing ↓
    func syncPlayPlay(atItemSeconds: Double?, hostDelay: TimeInterval) -> Bool { false }
    func syncPlaySetGroupMode(_ on: Bool) {}
    var syncPlaySeeking: Bool { false }
    var syncPlayPrerolled: Bool { true }
    func syncPlayPreroll() {}
    var syncPlayBufferedAhead: Double { .infinity }
    var syncPlayLikelyToKeepUp: Bool { true }
    var syncPlayHeavy: Bool { false }
    var syncPlayRemaining: Double { .infinity }
    var syncPlayRanDry: Bool { false }
    var syncPlayLoaded: [ClosedRange<Double>] { [-Double.infinity ... Double.infinity] }
    func syncPlayHoldLookAhead(_ on: Bool) {}
    var syncPlayLoadInfo: String { "" }
    // ↑ timing
}

extension PlayerModel: SyncPlayPlayback {
    var syncPlayTicks: Int64 {
        let t = now
        return Int64((t.isFinite ? max(0, t) : 0) * SyncPlayGroup.ticksPerSecond)
    }
    var syncPlayIsPlaying: Bool { (player?.rate ?? 0) > 0 }
    var syncPlayItemId: String? { currentItemId }
    var syncPlayReady: Bool { isReady }
    func syncPlayPlay() {
        guard !syncPlayIsPlaying else { return }
        syncPrerolled = false
        dlog("SyncPlay: starting with \(String(format: "%.1f", syncPlayBufferedAhead)) s loaded")
        localTogglePlay()
    }
    func syncPlayPause() {
        let was = syncPlayIsPlaying
        if was { localTogglePlay() }
        if was || !syncPrerolled { syncPreroll() }   // timing: preload the next start
    }
    /// (in a group AVPlayer doesn't wait for data: the clock and the subtitles ran on over a frozen picture, and
    /// timeControlStatus showed no stall)
    var syncPlayStalled: Bool {
        let dry = syncGroupMode && isReady && !syncPlaySeeking
            && Self.ranDry(was: syncRanDry, playing: syncPlayIsPlaying, ahead: syncPlayBufferedAhead,
                           remaining: syncPlayRemaining, heavy: syncPlayHeavy)
        if dry != syncRanDry {
            syncRanDry = dry
            if !syncPlaySeeking { dlog("SyncPlay: \(dry ? "nothing left to play" : "enough loaded again") at \(String(format: "%.2f", now)) s, \(String(format: "%.1f", syncPlayBufferedAhead)) s loaded") }
        }
        return dry || player?.timeControlStatus == .waitingToPlayAtSpecifiedRate
    }
    var syncPlayRanDry: Bool { syncRanDry }
    var syncPlayLoaded: [ClosedRange<Double>] { syncLoadedRanges }
    var syncPlayLoadInfo: String { loadInfo }
    var syncPlayHeavy: Bool { sourceIsHEVC && syncPlayCopiedVideo }
    var syncPlayRemaining: Double { duration > 0 && now.isFinite ? max(0, duration - now) : .infinity }
    func syncPlaySetRate(_ rate: Double) {
        guard let p = player, p.rate > 0 else { return }
        p.rate = speed * Float(rate)
    }
}

extension Emby {
    /// A group's PlayQueue points at an item: open the player on it, paused at `start` seconds (the group
    /// starts it with an Unpause once everyone is ready).
    func syncPlayOpen(_ itemId: String, start: Double) async {
        guard let it: Item = try? await get("/Users/\(userId)/Items/\(itemId)") else {
            DebugLog.write("SyncPlay: couldn't load the group's item")
            return
        }
        // The group moved to the next episode while a player is open: no controls on the new one either
        if let cur = playing, cur.item.SeriesId != nil, cur.item.SeriesId == it.SeriesId { PlayerUIModel.quietNextStart = true }
        // Play collection in a group: the queue started here stays in collection mode while the group plays it
        let coll = CollectionPlay.groupCollection(CollectionPlay.groupQueue, playlist: syncPlay.group.playlist.map(\.ItemId),
                                                  itemId: itemId)
        if coll != nil, playing?.collection != nil { PlayerUIModel.quietNextStart = true }
        playing = PlayRequest(item: it, start: start > 0 ? start : nil, startPaused: true, collection: coll)
    }
}
