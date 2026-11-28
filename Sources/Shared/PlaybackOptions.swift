import SwiftUI
import AppKit

// Settings → Playback: "Are you still watching?", "Cinema mode" and "MKV files" (logic + the player's prompt).

// MARK: - Are you still watching?

/// The two limits (0 = off). Stored as `stillWatchingEpisodes` / `stillWatchingHours`.
struct StillWatchingPrefs: Equatable {
    var episodes: Int = 0
    var hours: Int = 0
    static var current: StillWatchingPrefs {
        let d = UserDefaults.standard
        return StillWatchingPrefs(episodes: d.integer(forKey: "stillWatchingEpisodes"), hours: d.integer(forKey: "stillWatchingHours"))
    }
}

enum StillWatching {
    static let episodeChoices: [(Int, String)] = [(0, "Off"), (2, "2 episodes"), (3, "3 episodes"), (4, "4 episodes"), (5, "5 episodes")]
    static let hourChoices: [(Int, String)] = [(0, "Off"), (1, "1 h"), (2, "2 h"), (3, "3 h")]

    /// Whether to pause and ask: `autoEpisodesInRow` episodes started by themselves (autoplay) in a row, or
    /// `playedSeconds` of episodes played, both since the last key press or click in the player.
    static func shouldAsk(autoEpisodesInRow: Int, playedSeconds: Double, prefs: StillWatchingPrefs) -> Bool {
        if prefs.episodes > 0, autoEpisodesInRow >= prefs.episodes { return true }
        if prefs.hours > 0, playedSeconds >= Double(prefs.hours) * 3600 { return true }
        return false
    }
}

/// The counter behind the prompt (pure, for the tests). Each episode gets a fresh player view, so it lives in
/// `StillWatchingSession.shared` across them.
struct StillWatchingCounter: Equatable {
    var autoEpisodesInRow = 0
    var playedSeconds: Double = 0

    /// Any key press or click in the player.
    mutating func reset() { self = StillWatchingCounter() }

    /// A new item starts in the player. Only an episode started by autoplay counts; anything else (a movie,
    /// an episode the user picked) starts over. Returns whether to ask right away.
    mutating func began(episode: Bool, auto: Bool, prefs: StillWatchingPrefs) -> Bool {
        guard episode else { reset(); return false }
        if auto { autoEpisodesInRow += 1 } else { reset() }
        return auto && prefs.episodes > 0 && autoEpisodesInRow >= prefs.episodes
    }

    /// Time spent playing an episode. Returns whether the time limit has now passed.
    mutating func played(_ seconds: Double, prefs: StillWatchingPrefs) -> Bool {
        playedSeconds += max(0, seconds)
        return prefs.hours > 0 && playedSeconds >= Double(prefs.hours) * 3600
    }

    static func isUserInput(_ type: NSEvent.EventType) -> Bool {
        [.keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown].contains(type)
    }
}

@MainActor final class StillWatchingSession {
    static let shared = StillWatchingSession()
    var counter = StillWatchingCounter()
    /// Set by the autoplay path just before the next episode's request; read once by the new player.
    var pendingAuto = false
    func takeAuto() -> Bool { defer { pendingAuto = false }; return pendingAuto }
}

/// The player side: counts, watches for input, pauses and shows the card. One `.modifier` line in the player.
struct StillWatchingHook: ViewModifier {
    @ObservedObject var model: PlayerModel
    @ObservedObject var ui: PlayerUIModel
    let item: Item
    let stop: () -> Void
    @State private var monitor: Any?

    func body(content: Content) -> some View {
        content
            .overlay { if ui.stillWatchingAsk { StillWatchingCard(onContinue: { resume() }, onStop: { stop() }).transition(.coveGlassPopIn) } }
            .coveGlassPopIn(value: ui.stillWatchingAsk)
            .onAppear {
                let auto = StillWatchingSession.shared.takeAuto()
                if StillWatchingSession.shared.counter.began(episode: item.isEpisode, auto: auto, prefs: .current) { ui.stillWatchingAsk = true }
                let win = ui.playerWin
                monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown]) { ev in
                    if let w = win.window, ev.window === w, StillWatchingCounter.isUserInput(ev.type) {
                        MainActor.assumeIsolated { StillWatchingSession.shared.counter.reset() }
                    }
                    return ev
                }
            }
            .onDisappear { if let m = monitor { NSEvent.removeMonitor(m); monitor = nil } }
            // Asking: keep it paused (also when the stream gets ready after the card came up)
            .onChange(of: model.playing) { _, on in if on && ui.stillWatchingAsk { model.togglePlay() } }
            .onChange(of: ui.stillWatchingAsk) { _, on in if on && model.playing { model.togglePlay() } }
            .task(id: model.playing) {
                guard item.isEpisode else { return }
                while model.playing && !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(5))
                    guard model.playing, !Task.isCancelled, !ui.stillWatchingAsk else { continue }
                    if StillWatchingSession.shared.counter.played(5, prefs: .current) { ui.stillWatchingAsk = true }
                }
            }
    }

    private func resume() {
        StillWatchingSession.shared.counter.reset()
        ui.stillWatchingAsk = false
        if !model.playing { model.togglePlay() }
    }
}

/// Centred glass card (the Up next card's panel and pills).
struct StillWatchingCard: View {
    let onContinue: () -> Void
    let onStop: () -> Void
    var body: some View {
        VStack(spacing: Glass3DTokens.Space.m) {
            Text("Are you still watching?").cvFont(18, weight: .semibold)
            HStack(spacing: Glass3DTokens.Space.s) {
                Button(action: onContinue) {
                    Text("Continue watching").cvFont(14, weight: .semibold)
                        .padding(.horizontal, Glass3DTokens.Space.l).padding(.vertical, Glass3DTokens.Space.s)
                        .classicGlassPill()
                }.buttonStyle(HoverButton())
                Button(action: onStop) {
                    Text("Stop").cvFont(14, weight: .semibold)
                        .padding(.horizontal, Glass3DTokens.Space.l).padding(.vertical, Glass3DTokens.Space.s)
                        .classicGlassPill()
                }.buttonStyle(HoverButton())
            }
        }
        .foregroundColor(.white)
        .modifier(Glass3DReadableText())
        .padding(Glass3DTokens.Space.l)
        .glassPanel()
        .environment(\.colorScheme, .dark)
        .contentShape(Rectangle())
        .onTapGesture {}   // a click on the card must not reach the video (play/pause)
    }
}

// MARK: - Cinema mode

/// Intros (trailers / pre-rolls from the server) played before a movie. A class: it holds the movie's request.
final class CinemaIntros {
    let intros: [Item]
    let index: Int
    let movie: PlayRequest
    init(intros: [Item], index: Int, movie: PlayRequest) { self.intros = intros; self.index = index; self.movie = movie }

    /// What plays after this intro: the next intro, else the movie.
    var next: PlayRequest {
        index + 1 < intros.count ? CinemaIntros.request(intros, index + 1, movie: movie) : movie
    }

    static func request(_ intros: [Item], _ i: Int, movie: PlayRequest) -> PlayRequest {
        var r = PlayRequest(item: intros[i])
        r.cinema = CinemaIntros(intros: intros, index: i, movie: movie)
        return r
    }
}

enum CinemaMode {
    /// Intros only for a movie started from the beginning (not a resume, not an episode, not a trailer, not a
    /// SyncPlay start, not collection mode, not a request that already had its intros).
    static func wantsIntros(enabled: Bool, type: String?, start: Double?, collection: Bool,
                                        trailer: Bool, startPaused: Bool, isIntro: Bool, introsDone: Bool) -> Bool {
        enabled && type == "Movie" && (start ?? 0) <= 0 && !collection && !trailer && !startPaused && !isIntro && !introsDone
    }

    @MainActor static func wantsIntros(_ req: PlayRequest) -> Bool {
        wantsIntros(enabled: UserDefaults.standard.bool(forKey: "cinemaIntros"), type: req.item.`Type`, start: req.start,
                    collection: req.collection != nil, trailer: req.trailer != nil, startPaused: req.startPaused,
                    isIntro: req.cinema != nil, introsDone: req.introsDone)
    }
}

// MARK: - MKV files

enum MKVStream {
    static let containers: Set<String> = ["mkv", "webm", "avi"]

    /// "Start MKV files as a stream" off: for MKV/WebM/AVI sources ask master.m3u8 for a full conversion
    /// (no video or audio copy). On (default), or for any other container, the URL is unchanged.
    static func apply(_ url: String, containers: [String], asStream: Bool) -> String {
        guard !asStream, containers.contains(where: { Self.containers.contains($0.lowercased()) }),
              var c = URLComponents(string: url) else { return url }
        let drop: Set<String> = ["allowvideostreamcopy", "allowaudiostreamcopy", "enableautostreamcopy"]
        var q = (c.queryItems ?? []).filter { !drop.contains($0.name.lowercased()) }
        q.append(URLQueryItem(name: "AllowVideoStreamCopy", value: "false"))
        q.append(URLQueryItem(name: "AllowAudioStreamCopy", value: "false"))
        q.append(URLQueryItem(name: "EnableAutoStreamCopy", value: "false"))
        c.queryItems = q
        c.percentEncodedQuery = c.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        return c.string ?? url
    }

    static var asStream: Bool { UserDefaults.standard.object(forKey: "mkvAsStream") as? Bool ?? true }
}
