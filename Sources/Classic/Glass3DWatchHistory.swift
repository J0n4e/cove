import SwiftUI

// Detail page → Watch history: the "✓ Watched 3×" (shows: "34 of 52 episodes watched") label in the info line
// under the title, and the glass panel it opens (same popover panel look as Watch activity). Rules and loading:
// Shared/WatchHistory.swift.

struct WatchHistoryPill: View {
    let item: Item
    @EnvironmentObject var emby: Emby
    @ObservedObject private var store = WatchHistoryStore.shared
    @ObservedObject private var trakt = Trakt.shared
    @State private var open = false

    private var text: String? {
        guard let d = store.data[store.key(emby, item.id)] else { return nil }
        if item.isSeries { return d.episodes.flatMap { WatchHistory.seriesText(watched: $0.watched, total: $0.total) } }
        return WatchHistory.infoText(d.count)
    }

    var body: some View {
        Group {
            if let t = text {
                Button { open.toggle() } label: {
                    Text(t).cvFont(11, weight: .semibold) { $0.monospacedDigit() }
                        .foregroundColor(.white)
                        .padding(.horizontal, Glass3DTokens.Space.m).frame(height: 26)
                        .classicGlassPill(iconOnly: false)
                        .contentShape(Capsule())
                }
                .buttonStyle(.plainHand)
                .tip("Watch history")
                .accessibilityLabel("Watch history: \(t)")
                .popover(isPresented: $open, arrowEdge: .bottom) {
                    WatchHistoryPanel(item: item).environmentObject(emby)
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
    @State private var allUsers = false
    @State private var busy = false

    private var data: WatchHistoryData? { store.data[store.key(emby, item.id)] }

    var body: some View {
        let d = data
        let rows = (allUsers ? d?.allUsersRows : d?.rows) ?? []
        VStack(alignment: .leading, spacing: Glass3DTokens.Space.m) {
            HStack {
                Text("Watch history").cvFont(14, weight: .bold).foregroundColor(.white)
                Spacer()
                if let d, WatchHistory.showsAllUsersToggle(isAdmin: d.isAdmin, mode: d.mode) {
                    Toggle("All users", isOn: $allUsers).toggleStyle(.switch).controlSize(.mini)
                        .cvFont(11).foregroundColor(Glass3DTokens.Grey.secondary)
                }
            }
            if let d { summary(d) }
            Rectangle().fill(Color.white.opacity(0.10)).frame(height: 0.5)
            if d?.detailsLoaded != true || busy {
                ProgressView().controlSize(.small).frame(maxWidth: .infinity)
            } else if rows.isEmpty {
                Text("No viewings recorded.").cvFont(11).foregroundColor(Glass3DTokens.Grey.tertiary)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: Glass3DTokens.Space.s) {
                        ForEach(rows) { r in row(r) }
                    }
                }
                .frame(maxHeight: 360)
                .scrollIndicators(.never)
            }
            if let d, WatchHistory.showsMarkUnwatched(d.user, episodes: d.episodes) {
                Rectangle().fill(Color.white.opacity(0.10)).frame(height: 0.5)
                HStack {
                    Text("The history stays.").cvFont(10).foregroundColor(Glass3DTokens.Grey.tertiary)
                    Spacer()
                    Button("Mark as unwatched") { Task { await markUnwatched() } }
                        .buttonStyle(GlassButtonStyle(.secondary))
                }
            }
        }
        .padding(Glass3DTokens.Space.l).frame(width: 400, alignment: .leading)
        .preferredColorScheme(.dark)
        .task(id: allUsers) {
            if allUsers ? d?.allUsersRows == nil : true {
                await store.loadDetails(emby, item: item, allUsers: allUsers)
            }
        }
    }

    @ViewBuilder private func summary(_ d: WatchHistoryData) -> some View {
        VStack(alignment: .leading, spacing: Glass3DTokens.Space.xs) {
            if let e = d.episodes, let t = WatchHistory.seriesText(watched: e.watched, total: e.total) { Text(t) }
            else if let t = WatchHistory.infoText(d.count) { Text(t) }
            if d.mode == .lastPlayedOnly && d.detailsLoaded && !d.traktConnected {
                Text("Only the last viewing is known to the server.")
            }
        }
        .cvFont(11).foregroundColor(Glass3DTokens.Grey.secondary)
    }

    private func row(_ r: WatchHistoryRow) -> some View {
        HStack(spacing: Glass3DTokens.Space.m) {
            VStack(alignment: .leading, spacing: Glass3DTokens.Space.xs) {
                Text((r.lastPlayedOnly ? "Last watched " : "") + r.date.formatted(date: .abbreviated, time: .shortened))
                    .cvFont(12, weight: .semibold).foregroundColor(.white).lineLimit(1)
                let second = [r.label, r.userName.isEmpty ? nil : r.userName].compactMap { $0 }.joined(separator: " · ")
                if !second.isEmpty {
                    Text(second).cvFont(10).foregroundColor(Glass3DTokens.Grey.secondary).lineLimit(1)
                }
            }
            Spacer(minLength: 8)
            HStack(spacing: Glass3DTokens.Space.xs) {
                if r.trakt { sourceMark("Trakt") }
                if r.emby { sourceMark(emby.isJellyfin ? "Jellyfin" : "Emby") }
            }
            if let hid = r.traktHistoryId {
                Button { Task { await remove(hid) } } label: {
                    Image(systemName: "trash").cvFont(11)
                }
                .buttonStyle(HoverButton(backing: true))
                .tip("Remove this play from your Trakt history")
            }
        }
    }

    private func sourceMark(_ s: String) -> some View {
        Text(s).cvFont(9, weight: .bold).foregroundColor(Glass3DTokens.Grey.secondary)
            .padding(.horizontal, Glass3DTokens.Space.xs)
            .overlay(Capsule().stroke(Color.white.opacity(0.25), lineWidth: 0.5))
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
