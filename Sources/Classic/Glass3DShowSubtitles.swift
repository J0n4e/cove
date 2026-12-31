import SwiftUI

// A show's or season's ⋯ → Subtitles… (admins): all episodes with their subtitle languages, the ones without yours
// marked (ShowSubtitles.swift). A click opens the episode's own Subtitles window; its row is read again after a change.

@MainActor
enum ShowSubtitlesWindow {
    static func open(_ item: Item, emby: Emby, onChange: @escaping () -> Void) {
        ItemAdminWindows.show("show-subtitles-" + item.id, title: "Subtitles \u{2014} \(item.Name)", size: NSSize(width: 640, height: 680),
                              emby: emby, ShowSubtitlesView(item: item, onChange: onChange))
    }
}

struct ShowSubtitlesView: View {
    let item: Item
    let onChange: () -> Void
    @EnvironmentObject var emby: Emby
    /// The language to look for; empty: the subtitle language from Settings
    @AppStorage("showSubtitlesLanguage") private var chosen = ""
    @AppStorage("subLang") private var subLang = "english"
    @State private var episodes: [EpisodeSubtitles] = []
    @State private var loading = true
    @State private var error: String?
    @State private var onlyMissing = false
    @State private var opening: String?

    private var language: String { (chosen.isEmpty ? subLang : chosen).capitalized }
    /// The episodes without the language, except those spoken in it
    private var missing: [EpisodeSubtitles] {
        let spoken = ShowSubtitles.spoken(episodes, in: language)
        return episodes.filter { ShowSubtitles.mark($0, language, spoken: spoken) == .missing }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Glass3DTokens.Space.l) {
            ItemAdminHeader(title: "Subtitles", subtitle: item.`Type` == "Season" ? (item.SeriesName ?? "") + " · " + item.Name : item.Name)
            if !episodes.isEmpty { filters }
            if let error { Text(error).cvFont(12).foregroundColor(Glass3DTokens.Status.warning) }
            if loading, episodes.isEmpty {
                Spinner().frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                list
            }
        }
        .padding(.horizontal, Glass3DTokens.Space.xxl).padding(.bottom, Glass3DTokens.Space.xl)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .foregroundColor(.white)
        .task { await load() }
    }

    private var filters: some View {
        HStack(spacing: Glass3DTokens.Space.m) {
            CleanupMenu(symbol: "captions.bubble", value: language, options: SeriesSettings.languages.map { ($0, $0) },
                        selected: language, help: "Language to look for") { chosen = $0.lowercased() }
            Toggle(isOn: $onlyMissing) { Text("Only without \(language) (\(missing.count))").cvFont(12) }.toggleStyle(.checkbox)
            Spacer(minLength: 0)
        }
    }

    private var list: some View {
        let spoken = ShowSubtitles.spoken(episodes, in: language)
        let shown = onlyMissing ? missing : episodes
        return ScrollView {
            LazyVStack(alignment: .leading, spacing: Glass3DTokens.Space.s) {
                ForEach(ShowSubtitles.seasons(shown)) { s in
                    Text(s.title.uppercased()).cvFont(11, weight: .semibold).foregroundColor(Glass3DTokens.Grey.secondary)
                        .padding(.top, Glass3DTokens.Space.s)
                    ForEach(s.episodes) { row($0, mark: ShowSubtitles.mark($0, language, spoken: spoken)) }
                }
                if shown.isEmpty, error == nil {
                    EmptyState(symbol: episodes.isEmpty ? "captions.bubble" : "checkmark.circle",
                               title: episodes.isEmpty ? "No episodes." : "No episode is missing \(language) subtitles.")
                }
            }
            .padding(.bottom, Glass3DTokens.Space.s)
        }
    }

    private func row(_ e: EpisodeSubtitles, mark: ShowSubtitles.Mark) -> some View {
        Button { open(e) } label: {
            HStack(spacing: Glass3DTokens.Space.m) {
                VStack(alignment: .leading, spacing: Glass3DTokens.Space.xs) {
                    Text(e.title).cvFont(13, weight: .semibold).lineLimit(1).truncationMode(.tail)
                    Text(ShowSubtitles.line(e, first: language)).cvFont(12).foregroundColor(Glass3DTokens.Grey.secondary)
                        .lineLimit(1).truncationMode(.tail)
                }
                Spacer(minLength: Glass3DTokens.Space.s)
                if mark == .missing {
                    Text("No \(language)").cvFont(12, weight: .semibold).foregroundColor(Glass3DTokens.Status.warning)
                } else if mark == .audio {
                    Text("\(language) audio").cvFont(12).foregroundColor(Glass3DTokens.Grey.secondary)
                }
                if opening == e.id { Spinner().controlSize(.small) }
                Image(systemName: "chevron.right").cvFont(11, weight: .bold).foregroundColor(Glass3DTokens.Grey.tertiary)
            }
            .itemAdminCard()
            .contentShape(Rectangle())
        }
        .buttonStyle(.plainHand)
        .focusEffectDisabled()
        .disabled(opening != nil)
        .help(ShowSubtitles.hint(e, first: language))
    }

    private func load() async {
        loading = true
        defer { loading = false }
        var all: [EpisodeSubtitles] = [], start = 0
        while true {
            let (d, st) = await emby.adminCall("GET", ShowSubtitles.listPath(userId: emby.userId, parent: item.id, start: start))
            if Task.isCancelled { return }
            guard st == 200, let d, let p = await Task.detached(operation: { ShowSubtitles.decode(d) }).value else {
                error = "The server didn't send the episodes. Close this window and try again."; return
            }
            all += p.episodes
            start += p.items
            episodes = all
            if p.items == 0 || start >= p.total { break }
        }
        error = nil
    }

    private func open(_ e: EpisodeSubtitles) {
        opening = e.id; error = nil
        Task { @MainActor in
            defer { opening = nil }
            guard let episode: Item = try? await emby.get("/Users/\(emby.userId)/Items/\(e.id)") else {
                error = "Couldn't open \u{201C}\(e.title)\u{201D}. It may have been deleted."; return
            }
            let changed: () -> Void = { Task { @MainActor in await reload(e.id) }; onChange() }
            if BazarrConnection.shared.configured { BazarrWindow.open(episode, emby: emby, onChange: changed) }
            else { SubtitleFilesWindow.open(episode, emby: emby, onChange: changed) }
        }
    }

    private func reload(_ id: String) async {
        let (d, st) = await emby.adminCall("GET", SubtitleFilesAPI.itemPath(itemId: id, userId: emby.userId))
        guard st == 200, let d, let o = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any],
              let fresh = ShowSubtitles.episode(o), let i = episodes.firstIndex(where: { $0.id == id }) else { return }
        episodes[i] = fresh
    }
}
