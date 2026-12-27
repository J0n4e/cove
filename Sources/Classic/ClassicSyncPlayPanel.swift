import SwiftUI

/// SyncPlay panel of the Glass3D (and Classic-layout) player, in the Episodes panel's style: the group, who's watching, the group's
/// state and Leave group. Opened by the person.2 button, which only shows while in a group.
struct ClassicSyncPlayPanel: View {
    @ObservedObject var group: SyncPlayGroup
    let classic: Bool
    @ObservedObject var service: SyncPlayService
    /// What plays here: a group started from the player goes on with it, from where it is
    let item: Item
    let collection: CollectionQueue?
    let position: @MainActor () -> Double
    let close: () -> Void
    @AppStorage("accent") private var accentName = "red"

    var body: some View {
        if group.isActive { members } else {
            ViewThatFits(in: .vertical) {   // many groups on the server: it scrolls
                picker
                ScrollView { picker }.classicScrollBars()
            }
                .frame(width: 300)
                .modifier(PanelSurface(classic: classic))
                .onTapGesture {}   // keep taps inside the panel
        }
    }

    private var picker: some View {
        SyncPlayGroupPicker(group: group, service: service, item: item, start: 0, classic: classic, collection: collection,
                            position: position, done: close)
    }

    private func names(_ participants: [String]) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(participants.enumerated()), id: \.offset) { _, name in
                HStack(spacing: Glass3DTokens.Space.m) {
                    Image(systemName: "person.fill").spFont(classic, 14).frame(width: 20)
                    Text(name).spFont(classic, 14, weight: .medium).lineLimit(1)
                    Spacer()
                }
                .padding(.horizontal, Glass3DTokens.Space.xl).padding(.vertical, Glass3DTokens.Space.s)
            }
        }
    }

    private var members: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Watch together").spFont(classic, 18, weight: .bold)
                Spacer()
            }.padding(.horizontal, Glass3DTokens.Space.xl).padding(.top, Glass3DTokens.Space.l).padding(.bottom, 2)
            if let i = group.info {
                Text(i.name).spFont(classic, 13, weight: .medium).foregroundColor(.secondary).lineLimit(1)
                    .padding(.horizontal, Glass3DTokens.Space.xl)
                HStack(spacing: Glass3DTokens.Space.s) {
                    if i.state == "Waiting" { ProgressView().controlSize(.small) }
                    Text(SyncPlayGroup.stateText(i.state)).spFont(classic, 13)
                        .foregroundColor(i.state == "Waiting" ? Theme.accent(accentName) : .white.opacity(0.8))
                }.padding(.horizontal, Glass3DTokens.Space.xl).padding(.top, Glass3DTokens.Space.m).padding(.bottom, Glass3DTokens.Space.s)
                if i.state == "Waiting", group.canStartAnyway || group.resumes != false {
                    HStack(spacing: Glass3DTokens.Space.s) {
                        if group.canStartAnyway { SyncPlayStartAnyway(group: group, classic: classic) }
                        if group.resumes != false {
                            Button { group.keepPaused() } label: {
                                Text("Keep paused").spFont(classic, 13, weight: .semibold).modifier(SyncPlayPill(classic: classic, height: 28))
                            }.buttonStyle(HoverButton()).helpLabel("The group stays paused when everyone is ready")
                        }
                    }.padding(.horizontal, Glass3DTokens.Space.xl).padding(.bottom, Glass3DTokens.Space.s)
                }
                SyncPlayIgnoreWaitRow(group: group, classic: classic)
                Divider().padding(.horizontal, Glass3DTokens.Space.xl).padding(.vertical, Glass3DTokens.Space.s)
                Text(SyncPlayGroup.watchingText(i.participants.count).uppercased()).spFont(classic, 10, weight: .semibold)
                    .foregroundColor(.secondary).kerning(0.6).padding(.horizontal, Glass3DTokens.Space.xl).padding(.bottom, Glass3DTokens.Space.xs)
                ViewThatFits(in: .vertical) {   // as tall as the list, at most 260 or the room in the window
                    names(i.participants)
                    ScrollView { names(i.participants) }.classicScrollBars()   // thin overlay bars, only while scrolling
                }
                .frame(maxHeight: 260)
            } else {
                HStack(spacing: Glass3DTokens.Space.s) {
                    ProgressView().controlSize(.small)
                    Text("Joining…").spFont(classic, 13).foregroundColor(.secondary)
                }.padding(.horizontal, Glass3DTokens.Space.xl).padding(.vertical, Glass3DTokens.Space.m)
            }
            HStack {
                Spacer()
                Button { close(); Task { await group.leave() } } label: {
                    Label("Leave group", systemImage: "rectangle.portrait.and.arrow.right").spFont(classic, 13, weight: .semibold)
                        .foregroundColor(.white)
                        .modifier(SyncPlayPill(classic: classic))
                }.buttonStyle(HoverButton()).helpLabel("Leave the group (the video keeps playing here)")
            }.padding(.horizontal, Glass3DTokens.Space.xl).padding(.top, Glass3DTokens.Space.m).padding(.bottom, Glass3DTokens.Space.l)
        }
        .frame(width: 320)
        .modifier(PanelSurface(classic: classic))
        .environment(\.colorScheme, .dark)
        .onTapGesture {}   // keep taps inside the panel
    }
}
