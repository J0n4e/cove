import SwiftUI
import Combine

/// The Activity badge (number of streams playing now). One counting rule for the badge and the Now Playing
/// page, so the two can never disagree, and four ways the number reaches the badge:
/// - socket: Jellyfin's live Sessions messages (subscribed with SessionsStart while the socket is up)
/// - poll:   GET /Sessions every 20 s as a safety net (and the only source on Emby, which has no socket here)
/// - page:   every time the Now Playing page loads its sessions
/// - stop:   ~2 s after Cove's own player closes (the server needs a moment to drop the session)
enum ActivityBadge {
    enum Source: String { case socket, poll, page, stop }

    static let pollInterval: Double = 20
    /// Delay after Cove's playback stops before re-reading the sessions.
    static let stopRefreshDelay: Double = 2

    /// The badge's number for a session list: only sessions playing something (same filter as the page).
    nonisolated static func count(_ all: [ActiveSession]) -> Int { Emby.playingSessions(all).count }

    /// Whether a change of Cove's playback flag should refresh the badge (playing → stopped).
    nonisolated static func refreshOnPlaybackChange(was: Bool, now: Bool) -> Bool { was && !now }

    /// "activity badge: 2 (socket)".
    nonisolated static func logLine(_ n: Int, _ source: Source) -> String { "activity badge: \(n) (\(source.rawValue))" }

    /// Publishes the count; only real changes are published (and logged). Returns whether it changed.
    @MainActor @discardableResult
    static func publish(_ n: Int, _ source: Source, nav: ClassicNavState = .shared) -> Bool {
        guard nav.activeCount != n else { return false }
        nav.activeCount = n
        DebugLog.write(logLine(n, source))
        return true
    }
    /// Publishes the count of an already fetched list (`Emby.nowPlaying()` or a socket push).
    @MainActor @discardableResult
    static func publish(sessions: [ActiveSession], _ source: Source, nav: ClassicNavState = .shared) -> Bool {
        publish(count(sessions), source, nav: nav)
    }
}

/// Root-level feed for the badge: the Jellyfin Sessions subscription (kept for as long as the socket is up,
/// re-sent after every reconnect; a server switch replaces the socket, so the subscription goes with it) and
/// the refresh after Cove's own playback stops. The 20 s poll in ClassicRoot stays as the fallback.
struct ActivityBadgeFeed: ViewModifier {
    @EnvironmentObject var emby: Emby
    @ObservedObject private var playback = PlaybackFlag.shared
    @State private var wasPlaying = false

    func body(content: Content) -> some View {
        content
            .modifier(OpenGroupsFeed())   // Watch together groups: Activity's green dot and Now Playing
            .onReceive(emby.syncPlay.sessions) { all in
                guard live else { return }
                ActivityBadge.publish(sessions: all, .socket)
            }
            .onReceive(emby.syncPlay.$connected.removeDuplicates()) { up in
                guard up, live else { return }
                let sp = emby.syncPlay
                Task { await sp.sendSocketText(NowPlayingLive.startText) }
            }
            .onReceive(playback.$active.removeDuplicates()) { now in
                let refresh = ActivityBadge.refreshOnPlaybackChange(was: wasPlaying, now: now)
                wasPlaying = now
                guard refresh else { return }
                Task { @MainActor in
                    try? await Task.sleep(for: .seconds(ActivityBadge.stopRefreshDelay))
                    ActivityBadge.publish(sessions: await emby.nowPlaying(), .stop)
                }
            }
    }

    private var live: Bool {
        NowPlayingLive.source(isJellyfin: emby.isJellyfin, liveSetting: SyncPlayService.liveSocketDefault(),
                              socketConnected: emby.syncPlay.connected) == .socket
    }
}
