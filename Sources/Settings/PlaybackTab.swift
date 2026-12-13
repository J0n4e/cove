import SwiftUI

// Settings → Playback: Player (click to pause, quality, skip, audio language), Automatically (next episode, skip
// intros), TV (Play on a TV with); Advanced: speed, Are you still watching?, Cinema mode, MKV files.

struct PlaybackTab: View {
    var body: some View {
        PlayerCard()
        AutomaticallyCard()
        TvCard()
        SettingsAdvanced(tab: .playback) {
            PlaybackSettings()
        }
    }
}

/// Click to pause, start quality, skip length, audio language.
private struct PlayerCard: View {
    @AppStorage("defaultQuality") private var quality = 0
    @AppStorage("skipSeconds") private var skip = 10
    @AppStorage("clickToPause") private var clickToPause = true
    @AppStorage("audioLang") private var audioLang = ""

    var body: some View {
        PrefSection(title: "Player") {
            PrefRow(label: "Clicking the video", hint: "Off: a click shows or hides the controls") { Toggle("Plays or pauses", isOn: $clickToPause) }
                .settingsAnchor("clickToPause")
            PrefRow(label: "Quality", hint: "What a video starts in") {
                menuPicker($quality, [(0, "Original"), (8_000_000, "1080p · 8 Mbps"), (4_000_000, "720p · 4 Mbps"), (1_500_000, "480p · 1.5 Mbps")])
            }.settingsAnchor("quality")
            PrefRow(label: "Skip back / forward") {
                menuPicker($skip, [(5, "5 s"), (10, "10 s"), (15, "15 s"), (30, "30 s")])
            }.settingsAnchor("skip")
            PrefRow(label: "Audio language", hint: "A track you pick in the player always wins") {
                menuPicker($audioLang, [("", "File's default")] + SeriesSettings.languages.map { ($0.lowercased(), $0) })
            }.settingsAnchor("audioLang")
        }
    }
}

/// Play the next episode, skip intros.
private struct AutomaticallyCard: View {
    @AppStorage("autoNext") private var autoNext = true
    @AppStorage("autoSkipIntro") private var autoSkipIntro = true
    var body: some View {
        PrefSection(title: "Automatically") {
            PrefRow { Toggle("Play the next episode", isOn: $autoNext) }.settingsAnchor("autoNext")
            PrefRow { Toggle("Skip intros", isOn: $autoSkipIntro) }.settingsAnchor("autoSkipIntro")
        }
    }
}

/// Play on a TV with: Google Cast or AirPlay (locked while casting).
private struct TvCard: View {
    @AppStorage(TvTarget.key) private var tvTarget = TvTarget.cast
    @ObservedObject private var castSession = CastSession.shared
    @ObservedObject private var tvRoute = TvRouteState.shared
    var body: some View {
        PrefSection(title: "TV") {
            TvTargetRow(tvTarget: $tvTarget, casting: castSession.isCasting, airPlayActive: tvRoute.airPlayActive)
                .settingsAnchor("tvTarget")
        }
    }
}

/// Advanced: start speed, Are you still watching?, Cinema mode, MKV files.
struct PlaybackSettings: View {
    @AppStorage("defaultSpeed") private var speed = 1.0
    @AppStorage("stillWatchingEpisodes") private var stillWatchingEpisodes = 0
    @AppStorage("stillWatchingHours") private var stillWatchingHours = 0
    @AppStorage("cinemaIntros") private var cinemaIntros = false
    @AppStorage("mkvAsStream") private var mkvAsStream = true

    var body: some View {
        PrefSection(title: "Player extras") {
            PrefRow(label: "Start speed") {
                menuPicker($speed, [0.5, 0.75, 1.0, 1.25, 1.5, 1.75, 2.0].map { ($0, $0 == 1 ? "Normal" : String(format: "%gx", $0)) })
            }.settingsAnchor("speed")
            PrefRow(label: "Are you still watching?", hint: "Ask after this many episodes in a row") {
                menuPicker($stillWatchingEpisodes, StillWatching.episodeChoices)
            }.settingsAnchor("stillWatching")
            PrefRow(label: "Or after playing", hint: "Movies are never interrupted") { menuPicker($stillWatchingHours, StillWatching.hourChoices) }
            PrefRow(label: "Cinema mode", hint: "Trailers and pre-rolls your server sets up") { Toggle("Play intros before a movie", isOn: $cinemaIntros) }
                .settingsAnchor("cinemaIntros")
            PrefRow(label: "MKV files", hint: "On (recommended): starts in a second or two") { Toggle("Start MKV files as a stream", isOn: $mkvAsStream) }
                .settingsAnchor("mkvAsStream")
        }
    }
}

/// Settings → Playback "Play on a TV with": greyed out (and changes ignored) while a cast or AirPlay runs.
private struct TvTargetRow: View {
    @Binding var tvTarget: String
    let casting: Bool
    let airPlayActive: Bool

    var body: some View {
        let reason = TvTarget.lockReason(casting: casting, airPlayActive: airPlayActive)
        let guarded = Binding<String>(get: { TvTarget.normalized(tvTarget) }, set: { new in
            tvTarget = TvTarget.apply(new, current: tvTarget, casting: casting, airPlayActive: airPlayActive)
        })
        PrefRow(label: "Play on a TV with", hint: reason ?? "Cast: the TV streams. AirPlay: the Mac sends it.") {
            menuPicker(guarded, TvTarget.options).disabled(reason != nil).help(reason ?? "")
        }
    }
}
