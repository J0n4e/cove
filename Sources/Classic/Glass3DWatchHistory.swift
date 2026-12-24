import SwiftUI

// Detail page → Watch history: the "✓ Watched 3×" (shows: "34 of 52 episodes watched") pill in the info line
// under the title, and the glass panel it opens BELOW the pill (same panel look and width as Watch activity).
// One source at a time: "Trakt | Emby" at the top of the panel (only with Trakt connected, remembered); the
// pill's count follows it. Rules and loading: Shared/WatchHistory.swift.

/// The pill text and the source it stands for (pure; shared by the pill and the panel).
enum WatchHistoryShown {
    static func counts(_ d: WatchHistoryData, series: Bool) -> (trakt: Int, emby: Int) {
        if series {
            return (WatchHistory.seriesWatched(source: .trakt, traktPlays: d.traktPlays, serverWatched: 0),
                    d.episodes?.watched ?? 0)
        }
        return (d.traktPlays.count, d.count)
    }

    static func source(_ d: WatchHistoryData, series: Bool, stored: String) -> WatchHistorySource {
        let c = counts(d, series: series)
        return WatchHistory.shownSource(WatchHistory.defaultSource(traktConnected: d.traktConnected, stored: stored),
                                        traktConnected: d.traktConnected, traktCount: c.trakt, embyCount: c.emby)
    }

    static func text(_ d: WatchHistoryData, series: Bool, source: WatchHistorySource) -> String? {
        let c = counts(d, series: series)
        let n = source == .trakt ? c.trakt : c.emby
        if series { return d.episodes.flatMap { WatchHistory.seriesText(watched: n, total: $0.total) } }
        return WatchHistory.infoText(n, exact: source == .trakt || d.countExact)
    }
}

struct WatchHistoryPill: View {
    let item: Item
    @EnvironmentObject var emby: Emby
    @ObservedObject private var store = WatchHistoryStore.shared
    @ObservedObject private var trakt = Trakt.shared
    @ObservedObject private var popovers = DetailInfoPopovers.shared
    @AppStorage(WatchHistory.sourceKey) private var stored = ""
    @State private var open = false
    @State private var closedAt: Date?
    @State private var hover = false

    var body: some View {
        Group {
            if let d = store.data[store.key(emby, item.id)],
               let t = WatchHistoryShown.text(d, series: item.isSeries,
                                              source: WatchHistoryShown.source(d, series: item.isSeries, stored: stored)) {
                // A real Button with the whole capsule (padding included) as its hit area, same 26 pt height as
                // the 👁 Watch activity pill. One click always toggles (see WatchHistory.pillClickOpens).
                Button {
                    open = WatchHistory.pillClickOpens(isOpen: open, closedAt: closedAt)
                } label: {
                    Text(t).cvFont(11, weight: .semibold) { $0.monospacedDigit() }
                        .foregroundColor(.white)
                        .padding(.horizontal, Glass3DTokens.Space.m).frame(minWidth: 26, minHeight: 26)
                        .classicGlassPill(iconOnly: false)
                        .contentShape(Capsule())
                }
                .buttonStyle(.plainHand)
                .tip("Watch history")
                .accessibilityLabel("Watch history: \(t)")
                .onHover { h in hover = h; popovers.historyActive = h || open }
                // Always below the pill: arrow on the panel's top edge, anchored to the pill's bounds.
                .popover(isPresented: $open, attachmentAnchor: .rect(.bounds), arrowEdge: .top) {
                    WatchHistoryPanel(item: item).popoverTips().environmentObject(emby)
                }
                .onChange(of: open) { _, o in
                    if !o { closedAt = Date() }
                    popovers.historyActive = o || hover
                }
            } else {
                Color.clear.frame(width: 0, height: 0)
            }
        }
        .task(id: "\(item.id)|\(store.generation)|\(trakt.isConnected)") { await store.load(emby, item: item) }
    }
}

struct WatchHistoryPanel: View {
    let item: Item
    @EnvironmentObject var emby: Emby
    @ObservedObject private var store = WatchHistoryStore.shared
    @AppStorage(WatchHistory.sourceKey) private var stored = ""
    @State private var source: WatchHistorySource?
    @State private var allUsers = false
    @State private var busy = false

    /// Same width as the Watch activity panel, a bit more.
    static let width: CGFloat = 420
    static let listMaxHeight: CGFloat = 420

    private var data: WatchHistoryData? { store.data[store.key(emby, item.id)] }
    private var serverName: String { emby.isJellyfin ? "Jellyfin" : "Emby" }

    var body: some View {
        let d = data
        let src = source ?? d.map { WatchHistoryShown.source($0, series: item.isSeries, stored: stored) } ?? .emby
        VStack(alignment: .leading, spacing: Glass3DTokens.Space.m) {
            HStack {
                Text("Watch history").cvFont(15, weight: .bold).foregroundColor(.white)
                Spacer()
                if src == .emby, let d, WatchHistory.showsAllUsersToggle(isAdmin: d.isAdmin, mode: d.mode) {
                    Toggle("All users", isOn: $allUsers).toggleStyle(.switch).controlSize(.mini)
                        .cvFont(12).foregroundColor(Glass3DTokens.Grey.secondary)
                }
            }
            if let d, WatchHistory.showsSourceSwitch(traktConnected: d.traktConnected) {
                Glass3DSegmentTabs(titles: ["Trakt", serverName], selection: Binding(
                    get: { src == .trakt ? 0 : 1 },
                    set: { i in
                        let s: WatchHistorySource = i == 0 ? .trakt : .emby
                        source = s; stored = s.rawValue
                    }))
            }
            if let d { summary(d, src) }
            Rectangle().fill(Color.white.opacity(0.10)).frame(height: 0.5)
            list(d, src)
            if src == .emby, let d, WatchHistory.showsMarkUnwatched(d.user, episodes: d.episodes) {
                Rectangle().fill(Color.white.opacity(0.10)).frame(height: 0.5)
                HStack {
                    Text("The history stays.").cvFont(12).foregroundColor(Glass3DTokens.Grey.tertiary)
                    Spacer()
                    Button(item.isSeries ? "Mark whole show as unwatched" : "Mark as unwatched") { Task { await markUnwatched() } }
                        .buttonStyle(GlassButtonStyle(.secondary))
                }
            }
        }
        .padding(Glass3DTokens.Space.l).frame(minWidth: Self.width, alignment: .leading)
        .preferredColorScheme(.dark)
        .onAppear { if source == nil, let d { source = WatchHistoryShown.source(d, series: item.isSeries, stored: stored) } }
        .task(id: "\(allUsers)|\(src.rawValue)") {
            guard src == .emby else { return }
            if allUsers ? d?.allUsersRows == nil : d?.detailsLoaded != true {
                await store.loadDetails(emby, item: item, allUsers: allUsers)
            }
        }
    }

    @ViewBuilder private func list(_ d: WatchHistoryData?, _ src: WatchHistorySource) -> some View {
        let rows: [WatchHistoryRow] = src == .trakt ? WatchHistory.traktRows(d?.traktPlays ?? [])
            : ((allUsers ? d?.allUsersRows : d?.rows) ?? [])
        if busy || (src == .emby && (allUsers ? d?.allUsersRows == nil : d?.detailsLoaded != true)) {
            ProgressView().controlSize(.small).frame(maxWidth: .infinity, minHeight: 44)
        } else if rows.isEmpty {
            Text(src == .trakt ? "No viewings on Trakt." : "No viewings recorded.")
                .cvFont(13).foregroundColor(Glass3DTokens.Grey.tertiary)
        } else {
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(rows) { r in row(r, src) }
                }
            }
            .frame(maxHeight: Self.listMaxHeight)
            .fixedSize(horizontal: false, vertical: rows.count < 8)
            .scrollIndicators(.automatic)
        }
    }

    @ViewBuilder private func summary(_ d: WatchHistoryData, _ src: WatchHistorySource) -> some View {
        VStack(alignment: .leading, spacing: Glass3DTokens.Space.xs) {
            if let t = WatchHistoryShown.text(d, series: item.isSeries, source: src) { Text(t) }
            if src == .emby && d.mode == .lastPlayedOnly && d.detailsLoaded {
                Text("Only the last viewing is known to the server.")
            }
        }
        .cvFont(12).foregroundColor(Glass3DTokens.Grey.secondary)
    }

    private func row(_ r: WatchHistoryRow, _ src: WatchHistorySource) -> some View {
        HStack(spacing: Glass3DTokens.Space.m) {
            VStack(alignment: .leading, spacing: Glass3DTokens.Space.xs) {
                Text((r.lastPlayedOnly ? "Last watched " : "") + r.date.formatted(date: .abbreviated, time: .shortened))
                    .cvFont(13, weight: .semibold).foregroundColor(.white).lineLimit(1)
                let second = [r.label, r.userName.isEmpty ? nil : r.userName].compactMap { $0 }.joined(separator: " · ")
                if !second.isEmpty {
                    Text(second).cvFont(12).foregroundColor(Glass3DTokens.Grey.secondary).lineLimit(1)
                }
            }
            Spacer(minLength: 8)
            if WatchHistory.canDelete(r, source: src), let hid = r.traktHistoryId {
                Button { Task { await remove(hid) } } label: {
                    Image(systemName: "trash").cvFont(12)
                }
                .buttonStyle(HoverButton(backing: true))
                .tip("Remove this play from your Trakt history")
            }
        }
        .padding(.vertical, Glass3DTokens.Space.s)
        .frame(minHeight: 44)
    }

    private func remove(_ hid: Int64) async {
        guard await GlassMessage.confirm("Remove this play from your Trakt history?",
                                         "Only this one viewing is removed on Trakt. The server's watched mark stays.",
                                         confirm: "Remove") else { return }
        busy = true
        await store.removeTraktPlay(hid, emby: emby, item: item, allUsers: allUsers)
        busy = false
    }

    private func markUnwatched() async {
        let whole = item.`Type` == "Series"
        guard await GlassMessage.confirm(whole ? "Mark the whole show as unwatched?" : "Mark as unwatched?",
                                         (whole ? "Clears the watched mark and progress of every episode on the server. " : "Clears the watched mark and progress on the server. ")
                                            + "The history stays, and plays on Trakt aren't removed.",
                                         confirm: "Mark as unwatched") else { return }
        busy = true
        await store.markUnwatched(emby: emby, item: item, allUsers: allUsers)
        busy = false
    }
}
