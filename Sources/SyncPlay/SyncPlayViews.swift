import SwiftUI

// SyncPlay phase 2: the pieces both themes share: the "Watch together" pill on a detail page with its group
// list, the player's SyncPlay button wrapper and the "ldoctoru joined" toast. The player panels themselves are
// in Classic/ClassicSyncPlayPanel.swift.

extension SyncPlayGroup {
    /// The panel's state line.
    nonisolated static func stateText(_ state: String) -> String {
        switch state {
        case "Waiting": return "Waiting for others…"
        case "Paused": return "Paused"
        case "Playing": return "Playing"
        default: return "Nothing playing yet"
        }
    }

    /// The persistent pill at the top of the player while the group waits (nil = no pill). Jellyfin's
    /// GroupStateUpdate {State, Reason} doesn't say who is buffering, so other members get the generic text
    /// unless a name is known; the Mac that stalled itself says so.
    nonisolated static func waitingText(state: String?, selfStalled: Bool, waitingFor name: String? = nil) -> String? {
        guard state == "Waiting" else { return nil }
        if selfStalled { return "Buffering… the group is waiting for you" }
        if let n = name, !n.isEmpty { return "Waiting for \(n)…" }
        return "Waiting for others…"
    }

    nonisolated static func watchingText(_ n: Int) -> String { n == 1 ? "1 watching" : "\(n) watching" }

    nonisolated static func defaultName(user: String?) -> String {
        guard let u = user, !u.isEmpty else { return "Watch together" }
        return "\(u)'s group"
    }
}

extension View {
    /// The theme's font (Glass3D: the Classic font; Glass: the system font), following the text size.
    func spFont(_ classic: Bool, _ size: CGFloat, weight: Font.Weight = .regular) -> some View {
        coveFont { f in
            let s = TextScale.scaledSize(base: size, scale: f)
            return classic ? Font.cv(s, weight: weight) : Font.system(size: s, weight: weight)
        }
    }
}

/// A secondary pill in the theme's look: Glass3D's glass pill, else the Glass theme's material capsule.
struct SyncPlayPill: ViewModifier {
    let classic: Bool
    var height: CGFloat = 34
    @ViewBuilder func body(content: Content) -> some View {
        if classic {
            content.padding(.horizontal, Glass3DTokens.Space.l).frame(minHeight: height).classicGlassPill()
        } else {
            content.padding(.horizontal, Glass3DTokens.Space.l).frame(height: height).background(.ultraThinMaterial, in: Capsule())
        }
    }
}

/// "Watch together" next to the Play buttons of a film or episode (Jellyfin with SyncPlay only).
struct WatchTogetherButton: View {
    @EnvironmentObject var emby: Emby
    let item: Item?
    /// Resume position in seconds (the group starts there)
    let start: Double
    let classic: Bool
    /// A collection page (beta 16): its films; the group plays them as a queue from the Resume film
    var films: [Item]? = nil
    var body: some View {
        let g = films.flatMap { f in item.flatMap { CollectionPlay.groupStart(collection: $0, films: f, position: { emby.showsResume($0) ? emby.resumeAt($0) : 0 }) } }
        WatchTogetherInner(service: emby.syncPlay, item: item, start: g?.start ?? start, classic: classic, isJellyfin: emby.isJellyfin,
                           films: films ?? [], collection: g?.queue, playCollection: { [emby] q, s in emby.playCollection(q, start: s) })
    }
}

private struct WatchTogetherInner: View {
    @ObservedObject var service: SyncPlayService
    let item: Item?
    let start: Double
    let classic: Bool
    let isJellyfin: Bool
    var films: [Item] = []
    var collection: CollectionQueue? = nil
    var playCollection: (@MainActor (CollectionQueue, Double) -> Void)? = nil
    @State private var open = false

    var body: some View {
        if CollectionPlay.watchTogetherShown(isJellyfin: isJellyfin, syncPlay: service.syncPlayAvailable, item: item, films: films),
           let item, !item.isBox || collection != nil {
            Button { open.toggle() } label: { label }
                .buttonStyle(HoverButton())
                .helpLabel("Watch together")
                .popover(isPresented: $open, attachmentAnchor: .rect(.bounds), arrowEdge: .top) {
                    SyncPlayGroupPicker(group: service.group, service: service, item: item, start: start,
                                        classic: classic, collection: collection, playCollection: playCollection) { open = false }
                        .popoverTips()
                }
        }
    }

    @ViewBuilder var label: some View {
        if classic {
            // Icon only, like the Trailer / Watched / Favourite pills next to it; the name is the tooltip (owner)
            Label("Watch together", systemImage: "person.2.fill").classicGlassPill(size: DetailInfoPanel.buttonHeight)
                .glass3DRoundOutline()
        } else {
            Label("Watch together", systemImage: "person.2.fill").coveFont(size: 17, weight: .semibold)
                .padding(.horizontal, Glass3DTokens.Space.xxl).frame(height: 46)
                .background(.ultraThinMaterial, in: Capsule())
        }
    }
}

/// The popover: the server's groups (Join) and New group with this item.
struct SyncPlayGroupPicker: View {
    @ObservedObject var group: SyncPlayGroup
    @ObservedObject var service: SyncPlayService
    let item: Item?
    let start: Double
    let classic: Bool
    /// Collection page: New group / Play for the group use the collection queue, never a single item
    var collection: CollectionQueue? = nil
    /// Plays the collection for the group (Emby.playCollection, which sends the queue when in a group)
    var playCollection: (@MainActor (CollectionQueue, Double) -> Void)? = nil
    /// In the player: the position the group starts at, read when the button is clicked
    var position: (@MainActor () -> Double)? = nil
    let done: () -> Void

    /// The collection from its first film
    nonisolated static func fromFirst(_ q: CollectionQueue) -> CollectionQueue { var r = q; r.index = 0; return r }

    private func create(from seconds: Double, _ coll: CollectionQueue?) {
        let name = SyncPlayGroup.defaultName(user: service.userName)
        let ticks = Int64((seconds.isFinite ? max(0, seconds) : 0) * SyncPlayGroup.ticksPerSecond)
        if let q = coll {
            CollectionPlay.groupQueue = q   // the group's playback stays in collection mode here
            Task { await group.create(name: name, itemId: nil, startTicks: ticks, queue: q.ids, index: q.index) }
        } else {
            Task { await group.create(name: name, itemId: item?.Id, startTicks: ticks) }
        }
        done()
    }

    private func newGroupButton(_ title: String, _ icon: String, _ help: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: icon).spFont(classic, 13, weight: .semibold).modifier(SyncPlayPill(classic: classic))
        }.buttonStyle(HoverButton()).helpLabel(help)
    }

    var canCreate: Bool { service.syncPlayAccess == "CreateAndJoinGroups" }

    var body: some View {
        VStack(alignment: .leading, spacing: Glass3DTokens.Space.m) {
            Text("Watch together").spFont(classic, 16, weight: .bold)
            if let i = group.info {
                groupRow(i.name, SyncPlayGroup.watchingText(i.participants.count), current: true) {
                    Button { Task { await group.leave() }; done() } label: {
                        Text("Leave").spFont(classic, 13, weight: .semibold).modifier(SyncPlayPill(classic: classic, height: 28))
                    }.buttonStyle(HoverButton())
                }
                if let q = collection, playCollection != nil {
                    // Already in a group: the collection for everyone, from the Resume film (as Play collection does)
                    Button { playCollection?(q, start); done() } label: {
                        Label("Play collection for the group", systemImage: "play.fill").spFont(classic, 13, weight: .semibold)
                            .modifier(SyncPlayPill(classic: classic))
                    }.buttonStyle(HoverButton()).helpLabel("Play this collection for everyone in the group")
                }
            } else if group.state == .joining {
                HStack(spacing: Glass3DTokens.Space.s) { ProgressView().controlSize(.small); Text("Joining…").spFont(classic, 13).foregroundColor(.secondary) }
            } else {
                if group.groups.isEmpty {
                    Text(group.loadingList ? "Looking for groups…" : "No groups on the server yet")
                        .spFont(classic, 13).foregroundColor(.secondary)
                }
                ForEach(group.groups) { g in
                    groupRow(g.GroupName, SyncPlayGroup.watchingText(g.Participants?.count ?? 0), current: false) {
                        Button { Task { await group.join(g.GroupId) }; done() } label: {
                            Text("Join").spFont(classic, 13, weight: .semibold).modifier(SyncPlayPill(classic: classic, height: 28))
                        }.buttonStyle(HoverButton())
                    }
                }
                if canCreate {
                    Divider().padding(.vertical, 2)
                    if let position {
                        newGroupButton("New group from here", "plus", "Start a group with this video where you are now") {
                            create(from: position(), collection)
                        }
                    } else if start > 1 {
                        Text("New group").spFont(classic, 13).foregroundColor(.secondary)
                        newGroupButton("Resume at \(CollectionPlay.clock(start))", "play.fill", "Start a group where you stopped") {
                            create(from: start, collection)
                        }
                        newGroupButton("From the beginning", "arrow.counterclockwise", "Start a group from the beginning") {
                            create(from: 0, collection.map(Self.fromFirst))
                        }
                    } else {
                        newGroupButton("New group", "plus", collection == nil ? "Start a group with this video" : "Start a group with this collection") {
                            create(from: start, collection)
                        }
                    }
                }
            }
        }
        .padding(Glass3DTokens.Space.l)
        .frame(width: 300, alignment: .leading)
        .environment(\.colorScheme, .dark)
        .task { await group.refreshList() }
    }

    func groupRow<B: View>(_ name: String, _ sub: String, current: Bool, @ViewBuilder _ button: () -> B) -> some View {
        HStack(spacing: Glass3DTokens.Space.m) {
            Image(systemName: "person.2.fill").spFont(classic, 13).frame(width: 20)
            VStack(alignment: .leading, spacing: 2) {
                Text(name).spFont(classic, 13, weight: .medium).lineLimit(1)
                Text(current ? "You're in this group · " + sub : sub).spFont(classic, 11).foregroundColor(.secondary)
            }
            Spacer(minLength: 8)
            button()
        }
    }
}

/// The player's SyncPlay button: while in a group, or (`always`) when one can be started from here.
struct SyncPlayPlayerButton<B: View>: View {
    @ObservedObject var group: SyncPlayGroup
    let always: Bool
    let button: () -> B
    init(group: SyncPlayGroup, always: Bool = false, @ViewBuilder button: @escaping () -> B) {
        self.group = group
        self.always = always
        self.button = button
    }
    var body: some View {
        if always || group.isActive { button() }
    }
}

/// While the group waits long: start without whoever isn't ready.
struct SyncPlayStartAnyway: View {
    let group: SyncPlayGroup
    let classic: Bool
    var body: some View {
        Button { group.startAnyway() } label: {
            Text("Start anyway").spFont(classic, 13, weight: .semibold).modifier(SyncPlayPill(classic: classic, height: 28))
        }.buttonStyle(HoverButton()).helpLabel("Start now for everyone who is ready")
    }
}

/// "ldoctoru joined" at the top of the player for a few seconds.
struct SyncPlayToast: View {
    @ObservedObject var group: SyncPlayGroup
    var classic = true
    var body: some View {
        VStack(spacing: Glass3DTokens.Space.s) {
            if let w = Self.waiting(group) {
                HStack(spacing: Glass3DTokens.Space.s) {
                    ProgressView().controlSize(.small)
                    Text(w).spFont(classic, 14, weight: .semibold)
                    if group.canStartAnyway { SyncPlayStartAnyway(group: group, classic: classic) }
                }
                .toastStyle(height: Glass3DTokens.Toast.compactHeight)
                .transition(.toast(from: .top))
            }
            if let t = group.toast {
                Label(t, systemImage: "person.2.fill").spFont(classic, 14, weight: .semibold)
                    .toastStyle(height: Glass3DTokens.Toast.compactHeight)
                    .transition(.toast(from: .top))
            }
            Spacer()
        }
        .padding(.top, 70)
        .frame(maxWidth: .infinity)
        .allowsHitTesting(group.canStartAnyway)   // only for its button
        .animation(Glass3DTokens.Toast.animation, value: group.toast)
        .animation(Glass3DTokens.Toast.animation, value: group.canStartAnyway)
        .animation(Glass3DTokens.Toast.animation, value: Self.waiting(group))
    }

    static func waiting(_ g: SyncPlayGroup) -> String? {
        SyncPlayGroup.waitingText(state: g.info?.state, selfStalled: g.selfStalled && !g.ignoreWait)
    }
}

/// Phase 3: the panels' "Don't wait for others" switch (off by default, for this session only, as in jellyfin-web).
struct SyncPlayIgnoreWaitRow: View {
    @ObservedObject var group: SyncPlayGroup
    let classic: Bool
    @AppStorage("accent") private var accentName = "red"

    var body: some View {
        HStack(spacing: Glass3DTokens.Space.m) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Don't wait for others").spFont(classic, 13, weight: .medium)
                Text("Keep the group playing while this Mac buffers").spFont(classic, 11).foregroundColor(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 8)
            Toggle("", isOn: Binding(get: { group.ignoreWait },
                                     set: { on in Task { await group.setIgnoreWait(on) } }))
                .labelsHidden().toggleStyle(.switch).controlSize(.small)
                .tint(Theme.accent(accentName))
        }
        .padding(.horizontal, Glass3DTokens.Space.xl).padding(.vertical, Glass3DTokens.Space.s)
        .helpLabel("When this Mac's stream stalls, the others keep playing and it catches up afterwards")
    }
}
