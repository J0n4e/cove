import AVFoundation

/// "The film ended" decides what plays next (Up next, collection, cinema mode), so it must be the real end.
/// AVPlayerItemDidPlayToEndTime is posted for EVERY AVPlayerItem in the app, and a resume stream that was just
/// seeked part-way can post it before playing a frame. Taking such a stray end as the end started the next film
/// of the collection from 0 instead of resuming the one asked for (Jellyfin, video copied).
enum PlaybackEnd {
    /// Seconds before the end that still count as the end (rounding of the stream's duration).
    static let slack: Double = 10

    /// Whether an end notification is the real end of what plays here: the same item, at its end.
    static func accept(sameItem: Bool, time: Double, duration: Double) -> Bool {
        guard sameItem else { return false }
        guard time.isFinite, duration.isFinite, duration > 0 else { return false }
        return time >= duration - slack
    }
}

@MainActor
extension PlayerModel {
    /// The player's end handler: true only for the current item at its end (stray ends are logged and ignored).
    func acceptEnd(_ object: AnyObject?) -> Bool {
        let cur = player?.currentItem
        let same = cur != nil && object === cur
        guard same else { return false }   // another item's end: not ours (not logged, it isn't news)
        let d = cur?.duration.seconds ?? 0
        let ok = PlaybackEnd.accept(sameItem: true, time: now, duration: d)
        if !ok { dlog("end ignored: player at \(String(format: "%.2f", now))s of \(String(format: "%.2f", d))s") }
        return ok
    }
}
