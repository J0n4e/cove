import SwiftUI

// Now Playing's Watch together pieces: the page's content with the open groups on top, the slim card of a group that
// can't be matched to a playing session, and the one-click Watch together button.

/// The Now Playing page's content: groups without a session card first, then the sessions (or the empty state).
struct NowPlayingSessions: View {
    @ObservedObject var group: SyncPlayGroup
    let sessions: [ActiveSession]
    let fetchedAt: Date
    let loaded: Bool

    private static let columns = [GridItem(.adaptive(minimum: 520, maximum: 600), spacing: Glass3DTokens.Space.xl)]

    private var entries: [NowPlayingEntry] {
        NowPlayingGroups.entries(sessions, groups: group.groups, own: group.info.map { (groupId: $0.id, itemId: group.playingItemId) })
    }

    var body: some View {
        content
            .onAppear { OpenGroups.shared.pageShown = true }
            .onDisappear { OpenGroups.shared.pageShown = false }
    }

    @ViewBuilder private var content: some View {
        if !loaded { SkeletonShimmer().padding(.vertical, Glass3DTokens.Space.xxl).skeletonCrossfade() }
        else {
            let cards = entries
            let open = GroupVisibility.unmatched(group.groups, entries: cards)
            VStack(alignment: .leading, spacing: Glass3DTokens.Space.xl) {
                if !open.isEmpty {
                    LazyVGrid(columns: Self.columns, alignment: .leading, spacing: Glass3DTokens.Space.xl) {
                        ForEach(open) { OpenGroupCard(info: $0, group: group) }
                    }
                }
                if sessions.isEmpty {
                    ClassicEmptyState(symbol: "play.slash", title: "Nothing playing right now",
                                      message: "Playback on any device signed in to this server shows here.")
                } else {
                    LazyVGrid(columns: Self.columns, alignment: .leading, spacing: Glass3DTokens.Space.xl) {
                        ForEach(cards) { Glass3DNowPlayingCard(entry: $0, fetchedAt: fetchedAt, group: group) }
                    }
                }
            }
        }
    }
}

/// A group nobody can be seen playing in: its name, who is in it, its state and the button.
struct OpenGroupCard: View {
    let info: SyncPlayGroupInfo
    @ObservedObject var group: SyncPlayGroup

    var body: some View {
        // In this group: its live members and state, not the last list's
        let own = group.info?.id == info.GroupId ? group.info : nil
        let state = SyncPlayGroup.stateText(own?.state ?? info.State ?? "")
        HStack(spacing: Glass3DTokens.Space.l) {
            Image(systemName: "person.2.fill").cvFont(Glass3DTokens.Text.section, weight: .semibold)
                .foregroundColor(Glass3DTokens.Grey.primary)
            VStack(alignment: .leading, spacing: Glass3DTokens.Space.xs) {
                Text(GroupVisibility.title(info.GroupName)).cvFont(Glass3DTokens.Text.cardTitle, weight: .bold).lineLimit(1)
                Text(GroupVisibility.membersText(own?.participants ?? info.Participants ?? []))
                    .cvFont(Glass3DTokens.Text.meta, weight: .medium).foregroundColor(Glass3DTokens.Grey.primary).lineLimit(2)
                Text(state).cvFont(Glass3DTokens.Text.meta).foregroundColor(Glass3DTokens.Grey.secondary).lineLimit(1)
            }
            Spacer(minLength: Glass3DTokens.Space.m)
            WatchTogetherJoin(groupId: info.GroupId, group: group)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassCard()
    }
}

/// One click joins the group; what it plays then opens as after Join in the Watch together list. In the group
/// already: says so. Clicks here never reach the card behind (it opens the title's page).
struct WatchTogetherJoin: View {
    @EnvironmentObject var emby: Emby
    let groupId: String
    @ObservedObject var group: SyncPlayGroup
    /// This button was clicked (another group's button is only disabled meanwhile)
    @State private var clicked = false

    var body: some View {
        let state = GroupVisibility.joinState(groupId, group.state)
        Group {
            if state == .member {
                HStack(spacing: Glass3DTokens.Space.s) {
                    OpenGroupDot()
                    Text("You're in this group").cvFont(Glass3DTokens.Text.meta, weight: .semibold).lineLimit(1)
                }
                .foregroundColor(Glass3DTokens.Grey.primary)
            } else {
                button(joining: state == .joining || clicked)
            }
        }
        .fixedSize()
        .contentShape(Rectangle())
        .onTapGesture {}   // a click on the disabled button or the text stays here
    }

    private func button(joining: Bool) -> some View {
        Button { join() } label: {
            HStack(spacing: Glass3DTokens.Space.s) {
                // The spinner takes the icon's place: the button keeps its size
                Image(systemName: "person.2.fill")
                    .overlay(alignment: .topTrailing) { OpenGroupDot(size: Glass3DTokens.Toolbar.dotSize) }
                    .opacity(clicked ? 0 : 1)
                    .overlay { if clicked { ProgressView().controlSize(.small) } }
                Text("Watch together")
            }
        }
        .buttonStyle(GlassButtonStyle(.secondary))
        .disabled(joining)
        .opacity(joining ? 0.6 : 1)
        .tip(joining ? "Joining…" : "Join the group and watch what it plays")
        .accessibilityLabel(joining ? "Joining the group" : "Watch together")
    }

    private func join() {
        guard !clicked else { return }
        clicked = true
        Task {
            let failure = await group.joinNow(groupId)
            clicked = false
            if let failure { emby.toast = Emby.Toast(text: failure, icon: "exclamationmark.triangle.fill") }
        }
    }
}
