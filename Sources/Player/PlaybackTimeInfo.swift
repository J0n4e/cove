import Foundation

/// The Playback info panel's time lines (owner): "1:34:12 of 2:33:18 (61%)" and "59:06 left · ends at 00:55".
enum PlaybackTimeInfo {
    nonisolated static func position(time: Double, duration: Double) -> String? {
        guard duration > 0, time.isFinite, duration.isFinite else { return nil }
        let t = min(max(0, time), duration)
        let pct = Int((t / duration * 100).rounded())
        return "\(CollectionPlay.clock(t)) of \(CollectionPlay.clock(duration)) (\(pct)%)"
    }

    /// Time left and the clock time the film ends if it plays on from now (follows pauses and seeks).
    nonisolated static func remaining(time: Double, duration: Double, now: Date,
                                      timeZone: TimeZone = .current) -> String? {
        guard duration > 0, time.isFinite, duration.isFinite else { return nil }
        let left = max(0, duration - max(0, time))
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_GB")
        f.timeZone = timeZone
        f.dateFormat = "HH:mm"
        return "\(CollectionPlay.clock(left)) left · ends at \(f.string(from: now.addingTimeInterval(left)))"
    }
}
