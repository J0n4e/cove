import SwiftUI

// Manage server → Subtitles: checks the Romanian subtitle files of the whole library and lists the ones that need attention
// (SubtitleCheck.swift). Open… shows the title's Subtitles window; nothing is repaired or deleted from here.

struct ServerSubtitlesTab: View {
    @EnvironmentObject var emby: Emby
    @ObservedObject private var store = SubtitleCheckStore.shared
    @State private var only: SubtitleProblem?
    @State private var query = ""
    @State private var opening: String?
    @State private var openError: String?

    private var shown: [SubtitleCheckRow] {
        store.rows.filter { r in
            (only == nil || r.problem == only)
                && (query.isEmpty || r.title.localizedCaseInsensitiveContains(query) || r.fileName.localizedCaseInsensitiveContains(query))
        }
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: Glass3DTokens.Space.m) {
                status
                if !store.rows.isEmpty { filters }
                if let e = openError { Text(e).cvFont(12).foregroundColor(Glass3DTokens.Status.warning) }
                ForEach(shown) { row($0) }
                if store.rows.isEmpty, !store.running, let s = store.saved, !s.stopped {
                    EmptyState(symbol: "checkmark.circle", title: "No problems found.")
                } else if shown.isEmpty, !store.rows.isEmpty {
                    EmptyState(symbol: "line.3.horizontal.decrease.circle", title: "Nothing matches.")
                }
            }
            .padding(.bottom, Glass3DTokens.Space.s)
        }
        .task(id: emby.server) { await store.open(emby) }
    }

    private var status: some View {
        ServerAdminCard(title: "Romanian subtitle files") {
            Text("Reads the Romanian text subtitles next to your videos and lists the ones with a problem. Nothing is changed. Subtitles inside a video aren't checked.")
                .cvFont(12).foregroundColor(Glass3DTokens.Grey.secondary).fixedSize(horizontal: false, vertical: true)
            if store.running {
                ProgressView(value: Double(store.done), total: Double(max(store.total, 1)))
                HStack {
                    Text(progress).cvFont(12).monospacedDigit()
                    Spacer()
                    Button("Stop") { store.stop() }.buttonStyle(GlassButtonStyle(.secondary))
                }
            } else {
                HStack {
                    if let s = store.saved { Text(summary(s)).cvFont(12).foregroundColor(Glass3DTokens.Grey.secondary)
                        .fixedSize(horizontal: false, vertical: true) }
                    Spacer()
                    if store.saved?.stopped == true {
                        Button("Start over") { store.start(emby) }.buttonStyle(GlassButtonStyle(.secondary))
                            .help("Read every file again")
                        Button("Continue") { store.start(emby, resume: true) }.buttonStyle(GlassButtonStyle(.primary))
                            .help("Go on where the check stopped")
                    } else {
                        Button(store.saved == nil ? "Check" : "Check again") { store.start(emby) }.buttonStyle(GlassButtonStyle(.primary))
                    }
                }
            }
            if let e = store.error { Text(e).cvFont(12).foregroundColor(Glass3DTokens.Status.warning) }
        }
        .focusEffectDisabled()
    }

    private var progress: String {
        if store.waiting { return "Waiting: someone is watching. \(store.done) of \(store.total) checked." }
        return store.total == 0 ? "Reading the list of titles\u{2026}" : "\(store.done) of \(store.total) checked, \(store.found.count) to look at"
    }

    private func summary(_ s: SubtitleCheckStore.Saved) -> String {
        (s.stopped ? "Stopped at \(s.checked) of \(s.total ?? s.checked) files" : "\(s.checked) files checked")
            + " on \(s.date.formatted(date: .abbreviated, time: .shortened))"
            + (s.unread > 0 ? ", \(s.unread) couldn't be read" : "") + ". \(s.rows.count) to look at"
            + (s.older > 0 ? ", including older results not checked again yet." : ".")
    }

    private var filters: some View {
        HStack(spacing: Glass3DTokens.Space.m) {
            CleanupMenu(symbol: "line.3.horizontal.decrease", value: label(only),
                        options: [(nil as SubtitleProblem?, label(nil))] + SubtitleProblem.allCases.map { (Optional($0), label($0)) },
                        selected: only, help: "Problem") { only = $0 }
            ServerSearchField(placeholder: "Search titles", text: $query)
            Spacer(minLength: 0)
        }
    }

    private func label(_ p: SubtitleProblem?) -> String {
        let n = p == nil ? store.rows.count : store.rows.filter { $0.problem == p }.count
        return (p?.title ?? "All problems") + " (\(n))"
    }

    private func row(_ r: SubtitleCheckRow) -> some View {
        HStack(spacing: Glass3DTokens.Space.m) {
            VStack(alignment: .leading, spacing: Glass3DTokens.Space.xs) {
                Text(r.title).cvFont(13, weight: .semibold).lineLimit(1).truncationMode(.tail).help(r.title)
                Text(r.fileName).cvFont(11).foregroundColor(Glass3DTokens.Grey.tertiary).lineLimit(1).truncationMode(.middle).help(r.fileName)
                Text(r.problem.title + ": " + r.problem.advice).cvFont(12).foregroundColor(Glass3DTokens.Grey.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: Glass3DTokens.Space.s)
            if opening == r.id { Spinner().controlSize(.small) }
            Button("Open\u{2026}") { open(r) }.buttonStyle(GlassButtonStyle(.secondary)).disabled(opening != nil)
                .help("Open this title's Subtitles window")
        }
        .itemAdminCard()
        .focusEffectDisabled()
    }

    private func open(_ r: SubtitleCheckRow) {
        opening = r.id; openError = nil
        Task { @MainActor in
            defer { opening = nil }
            guard let item: Item = try? await emby.get("/Users/\(emby.userId)/Items/\(r.itemId)") else {
                openError = "Couldn't open \u{201C}\(r.title)\u{201D}. It may have been deleted."; return
            }
            let e = emby
            let changed: () -> Void = { Task { @MainActor in await SubtitleCheckStore.shared.recheck(r.itemId, e) } }
            if BazarrConnection.shared.configured { BazarrWindow.open(item, emby: e, onChange: changed) }
            else { SubtitleFilesWindow.open(item, emby: e, onChange: changed) }
        }
    }
}
