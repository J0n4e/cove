import Foundation

// AirPlay and playback failures: what a failure means and what to do about it. Pure, tested in
// Tests/AirPlayFailureTests.swift; PlayerModel.playbackFailed and moveToAirPlay (AirPlay.swift) act on it.
//
// AVFoundation -11870 (externalPlaybackNotSupportedForAsset) says the AirPlay device can't open what the Mac plays,
// not that the video can't be decoded. The stream with only the original video (OriginalVariant.swift) is such a case:
// its playlist exists only inside Cove. So the film first goes the normal AirPlay way (the relay, an ordinary http link)
// in its original quality, then converted by the server, each once, and only then is the error shown.

/// An AVPlayer error as it is logged and judged: domains and codes only (error texts can contain links).
struct PlaybackFailure: Equatable, Sendable {
    var domain: String
    var code: Int
    /// The errors underneath, outermost first, as "domain code"
    var underlying: [String] = []

    static let unknown = PlaybackFailure(domain: "", code: 0)

    /// "AVFoundationErrorDomain -11870"
    var text: String { domain.isEmpty ? "unknown error" : "\(domain) \(code)" }
    /// The same with the errors underneath, for the log
    var detail: String { underlying.isEmpty ? text : "\(text); underlying: \(underlying.joined(separator: " < "))" }

    /// AirPlay refused the stream (AVError.externalPlaybackNotSupportedForAsset)
    var refusedByAirPlay: Bool {
        let refused = "AVFoundationErrorDomain -11870"
        return text == refused || underlying.contains(refused)
    }

    static func from(_ error: NSError?) -> PlaybackFailure {
        guard let e = error else { return .unknown }
        var out = PlaybackFailure(domain: e.domain, code: e.code)
        var next = e.userInfo[NSUnderlyingErrorKey] as? NSError
        while let n = next, out.underlying.count < 4 {
            out.underlying.append("\(n.domain) \(n.code)")
            next = n.userInfo[NSUnderlyingErrorKey] as? NSError
        }
        return out
    }
}

enum AirPlayFailure {
    enum Step: Equatable {
        case notAirPlay    // nothing to do with AirPlay: the usual handling
        case normalPath    // open the film again on the normal AirPlay path, quality unchanged
        case convert       // the same path once more, converted by the server
        case showError
    }

    /// What a failure leads to. `relayed`: the stream already was on the normal AirPlay path. `triedNormal`: that path
    /// was used since a device was last picked. `converted`: the server converts the video, or did since that pick.
    nonisolated static func step(refused: Bool, airPlayActive: Bool, relayed: Bool, triedNormal: Bool, converted: Bool) -> Step {
        guard refused || airPlayActive else { return .notAirPlay }
        if !relayed, !triedNormal { return .normalPath }
        return converted ? .showError : .convert
    }

    /// A try counts only since the AirPlay menu was last opened: a new pick starts afresh.
    nonisolated static func triedSincePick(at: Date?, lastPick: Date?) -> Bool {
        guard let at else { return false }
        return lastPick.map { $0 <= at } ?? true
    }

    /// Seconds a stream opened for AirPlay after a failure may load before its route counts as not coming.
    nonisolated static let routeWait: TimeInterval = 20

    /// The route isn't up yet, and the stream opened for it is still loading: don't give AirPlay up.
    nonisolated static func waitForRoute(waited: TimeInterval, ready: Bool) -> Bool { !ready && waited < routeWait }

    /// AVPlayer's own remark for the log, left out when it holds a link (which could carry the sign-in).
    nonisolated static func safeComment(_ s: String?) -> String {
        guard let s, !s.contains("://"), !AirPlayRelay.carriesKey(s) else { return "" }
        return s
    }

    /// The width a video is converted to for an AirPlay device; nil: no change. Every 4K video goes there in 1080p, as with
    /// Cast, also when 4K is chosen: 4K HDR stuttered on the owner's TV even over a cable (his decision). Jellyfin labels a 4K conversion H.264 level
    /// 4.1 (avc1.424029), which ends at about 1080p, and the TV refused it after reading only that label (owner's log).
    nonisolated static func conversionWidth(airPlay: Bool, sourceWidth: Int?) -> Int? {
        airPlay && (sourceWidth ?? 0) > 1920 ? 1920 : nil
    }

    /// The bitrate limit that goes with it: plenty for 1080p.
    nonisolated static let conversionBitrate = 20_000_000

    /// The TV refused the original after reading only its master playlist, also a correctly labelled 4K one without HDR
    /// (owner's log). So the same original is offered once more before anything is converted, in a master that names no
    /// size, codec or frame rate and a modest bandwidth: the device then has to look at the video itself.
    nonisolated static func tryBareMaster(refused: Bool, relayed: Bool, converted: Bool, triedBare: Bool) -> Bool {
        refused && relayed && !converted && !triedBare
    }

    /// Whether an HDR video may stay as it is: the Mac's screen shows HDR, or the film goes to an AirPlay device and the
    /// Mac's screen doesn't matter (a Mac with an SDR screen sent the TV a 1080p conversion, owner's log).
    nonisolated static func keepsHDR(screenIsHDR: Bool, airPlayActive: Bool) -> Bool { screenIsHDR || airPlayActive }

    /// The master form to start with. On a Mac without an HDR screen AVPlayer refuses a playlist that names nothing but
    /// HDR (-11868) before the device sees it, so an HDR original starts with form 2, which doesn't name it.
    nonisolated static func firstBare(worked: Int?, hdr: Bool, screenIsHDR: Bool, wide: Bool) -> Int {
        if hdr, !screenIsHDR { return 2 }
        return wide ? worked ?? 0 : 0
    }

    /// How bare the next try is: 1 still names HDR, 2 doesn't (the TV took a bare SDR 4K film and refused a bare HDR one,
    /// owner's logs). 0: nothing left to try. `tried`: the step already tried since a device was picked.
    nonisolated static func nextBare(tried: Int, hdr: Bool) -> Int {
        tried == 0 ? 1 : (tried == 1 && hdr ? 2 : 0)
    }

    /// `master` with every stream line cut down to its bandwidth, its links to audio and subtitles, and HDR.
    nonisolated static func bareMaster(_ master: String, keepRange: Bool = true) -> String {
        master.components(separatedBy: "\n").map { l in
            guard l.hasPrefix("#EXT-X-STREAM-INF:") else { return l }
            let kept = AirPlayHLS.splitAttrs(String(l.dropFirst("#EXT-X-STREAM-INF:".count))).filter { a in
                a.hasPrefix("AUDIO=") || a.hasPrefix("SUBTITLES=") || (keepRange && (a.hasPrefix("VIDEO-RANGE=PQ") || a.hasPrefix("VIDEO-RANGE=HLG")))
            }
            return "#EXT-X-STREAM-INF:" + (["BANDWIDTH=\(bareBandwidth)"] + kept).joined(separator: ",")
        }.joined(separator: "\n")
    }

    /// What the 1080p films the TV plays are listed with, roughly.
    nonisolated static let bareBandwidth = 15_000_000

    /// The streams a master playlist offers, for the log (its tag lines hold no links).
    nonisolated static func offered(_ master: String) -> String {
        master.split(whereSeparator: \.isNewline).filter { $0.hasPrefix("#EXT-X-STREAM-INF:") }
            .map { String($0.dropFirst("#EXT-X-STREAM-INF:".count)) }.joined(separator: " | ")
    }

    /// The stream only this Mac can open must be gone BEFORE a device is picked: picked while it played, the route came up
    /// broken and refused every later stream too (owner's logs; a film with an ordinary stream worked). So opening the
    /// AirPlay menu puts the server's ordinary stream in its place. Not in a group, which drives the player itself.
    nonisolated static func needsStandIn(originalOnly: Bool, airPlayActive: Bool, inGroup: Bool) -> Bool {
        originalOnly && !airPlayActive && !inGroup
    }

    /// Seconds after the menu closed in which the picked device may still come up.
    nonisolated static let pickGrace: TimeInterval = 5

    /// The menu closed and no device came: back to the original-only stream.
    nonisolated static func standInOver(menuClosedFor: TimeInterval?, airPlayActive: Bool) -> Bool {
        !airPlayActive && (menuClosedFor ?? 0) >= pickGrace
    }

    /// The stream didn't open in time.
    nonisolated static func timeoutMessage(airPlay: Bool) -> String {
        airPlay ? "The AirPlay device didn't start the video. Try again, or stop AirPlay and pick the device once more."
            : "The server didn't start the video. Try again, or choose a lower quality."
    }

    /// What was playing, for the log.
    nonisolated static func streamKind(originalOnly: Bool, relayed: Bool, directPlay: Bool, converted: Bool) -> String {
        let how = directPlay ? "the file itself" : converted ? "converted video" : "copied video"
        if originalOnly { return "original-only playlist (opens on this Mac only), \(how)" }
        return "\(relayed ? "stream relayed through this Mac" : "server stream"), \(how)"
    }

    /// The error card's text.
    nonisolated static func message(code: String, refused: Bool, hdr: Bool, film: Bool) -> String {
        if refused {
            return "Cove couldn't send this \(film ? "film" : "video") to the AirPlay device.\n(\(code))"
        }
        return "Cove couldn't play this video, even converted by the server.\n(\(code))"
            + (hdr ? "\nFor HDR videos, turn on tone mapping in the server's transcoding settings." : "")
    }
}

/// What the player shows over the video area. An error stands alone: a card behind it made both unreadable (owner).
enum PlayerStateOverlay: Equatable {
    case none, pictureInPicture, airPlay

    nonisolated static func pick(error: String, pip: Bool, airPlay: Bool) -> PlayerStateOverlay {
        guard error.isEmpty else { return .none }
        return pip ? .pictureInPicture : airPlay ? .airPlay : .none
    }
}
