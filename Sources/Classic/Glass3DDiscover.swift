import SwiftUI

// The Discover page (watch suggestions; data in Sources/Shared/Discover). Built only from Home's pieces: the page
// title + grey meta line, the glass segment pill for the time chips, Home's banner (ClassicHero) for Tonight's pick,
// Home's row headings and arrow rows of the usual poster cards, the shared toast for Undo, SkeletonShimmer while
// loading and EmptyState when there is nothing to suggest. Every card carries its one-line reason in grey under its
// title, and a small ✕ (Not interested) on hover in the poster's bottom-right corner: the ♡ / ★ badges sit top-left,
// ✓ top-right and the Jellyfin collection disc pill bottom-left, so that corner is the only free one.

/// Where the ✕ sits on a 150 × 225 poster: bottom-right, with the badges' own inset.
enum DiscoverCardLayout {
    static let posterWidth: CGFloat = 150
    static let posterHeight: CGFloat = 225
    static let hideX: CGFloat = posterWidth - PosterBadges.size - PosterBadges.inset
    static let hideY: CGFloat = posterHeight - PosterBadges.size - PosterBadges.inset
    /// Tonight's pick banner height (Home's banner, shorter: the rows follow right below).
    static let heroHeight: CGFloat = 460
    /// Tonight's pick grows with the window so the 16:9 backdrop isn't a thin strip (heads cut off, owner).
    static let heroMinHeight: CGFloat = 420
    static let heroMaxHeight: CGFloat = 620
    static let heroWidthRatio: CGFloat = 0.42
    static func heroHeight(forWidth w: CGFloat) -> CGFloat {
        min(max(w * heroWidthRatio, heroMinHeight), heroMaxHeight)
    }
    /// The Undo toast stays this long.
    static let undoSeconds: UInt64 = 8
    static let pickTitle = "Tonight's pick"
    static let subtitle = "Picked from what you watch on this server"
    static let refreshTitle = "New suggestions"
    static let refreshHelp = "Refresh and show different picks"
}

/// The title that was just hidden (for Undo).
struct DiscoverUndo: Equatable {
    let id: String
    let name: String
}

struct ClassicDiscoverView: View {
    @EnvironmentObject var emby: Emby
    @Environment(\.appBG) private var bg
    @ObservedObject private var model = DiscoverModel.shared
    @ObservedObject private var hiddenStore = NotInterestedStore.shared
    @ObservedObject private var section = DiscoverSectionStore.shared
    @AppStorage(DiscoverLength.key) private var lengthRaw = DiscoverLength.any.rawValue
    @State private var undo: DiscoverUndo?

    var length: DiscoverLength { DiscoverLength(raw: lengthRaw) }
    var hidden: Set<String> { hiddenStore.ids(server: emby.server, user: emby.userId) }
    var session: String { HomeModel.sessionKey(server: emby.server, userId: emby.userId) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Glass3DTokens.Space.xxl) {
                DiscoverHeader(title: section.title(server: emby.server), length: $lengthRaw, busy: model.loading,
                               refresh: { Task { await model.refresh(emby) } })
                    .padding(.horizontal, Glass3DTokens.Space.page)
                    // Above Tonight's pick: the banner's aspect-fill picture overflows its frame upward and
                    // `.clipped()` only clips drawing, so the later-drawn banner took the chips' clicks (beta 32)
                    .zIndex(1)
                if let item = model.pick, let card = model.pickCard {
                    DiscoverPickSection(item: item, card: card, canShuffle: model.page.picks.count > 1,
                                        shuffle: { model.shuffle() }, hide: { hide(card, item) })
                }
                ForEach(model.page.rows) { row in DiscoverRowView(row: row, items: model.items, hide: hide) }
                status
            }
            .padding(.top, Glass3DTokens.Space.xl).padding(.bottom, Glass3DTokens.Space.pageWide)
        }
        .classicScrollBars()   // thin overlay bars, only while scrolling
        .background(bg)
        .overlay(alignment: .bottom) { undoToast }
        .modifier(DiscoverLifecycle(model: model, session: session, hidden: hidden, length: length, undo: $undo))
        .onAppear { lengthRaw = DiscoverLength.migrated(lengthRaw) }   // the retired "Under 1h30" → New for you
    }

    /// Loading, error or nothing to suggest.
    @ViewBuilder var status: some View {
        if model.loading && model.page.isEmpty {
            SkeletonShimmer(layout: .posters, rows: 6).skeletonCrossfade()
                .padding(.horizontal, Glass3DTokens.Space.page)
        } else if model.page.isEmpty, model.session != nil {
            if let m = emby.lastFailure {
                ErrorStateView(message: m, retry: { Task { await model.reload(emby, quiet: false) } },
                               switchServer: { emby.switchServer() })
            } else if length == .rewatch {
                EmptyState(symbol: DiscoverSection.icon, title: "Nothing to rewatch yet",
                           message: "Favourites and titles you watched more than once show up here a few months after you finished them.",
                           actionTitle: DiscoverLength.any.title,
                           action: { lengthRaw = DiscoverLength.any.rawValue })
            } else if length == .any {
                EmptyState(symbol: DiscoverSection.icon, title: "Nothing to suggest yet",
                           message: "Watch a few titles or add some favourites, and suggestions show up here.")
            } else {
                EmptyState(symbol: DiscoverSection.icon, title: "Nothing to suggest yet",
                           message: "Nothing here fits \u{201C}\(length.title)\u{201D}.",
                           actionTitle: DiscoverLength.any.title,
                           action: { lengthRaw = DiscoverLength.any.rawValue })
            }
        }
    }

    @ViewBuilder var undoToast: some View {
        if let u = undo {
            HStack(spacing: Glass3DTokens.Space.m) {
                Image(systemName: "eye.slash")
                Text("Hidden \u{201C}\(u.name)\u{201D}").cvFont(13, weight: .semibold).lineLimit(1)
                Button("Undo") {
                    hiddenStore.unhide(u.id, server: emby.server, user: emby.userId)
                    undo = nil
                }.buttonStyle(GlassButtonStyle(.secondary))
            }
            .toastStyle()
            .padding(.bottom, SearchDock.boxHeight + Glass3DTokens.Space.xxl)   // above the bottom search pill
            .transition(.toast())
        }
    }

    func hide(_ card: DiscoverCard, _ item: Item) {
        hiddenStore.hide(card.hideId, server: emby.server, user: emby.userId)
        undo = DiscoverUndo(id: card.hideId, name: item.isEpisode ? (item.SeriesName ?? item.Name) : item.Name)
    }
}

/// Loading per server|user, rebuilding after ✕ / a time chip, staleness after a ♡ change, and the Undo timer.
private struct DiscoverLifecycle: ViewModifier {
    @EnvironmentObject var emby: Emby
    let model: DiscoverModel
    let session: String
    let hidden: Set<String>
    let length: DiscoverLength
    @Binding var undo: DiscoverUndo?

    func body(content: Content) -> some View {
        content
            .task(id: session) { await model.show(emby, hidden: hidden, length: length) }
            .onChange(of: hidden) { _, h in Task { await model.update(hidden: h, length: length) } }
            .onChange(of: length) { _, l in Task { await model.update(hidden: hidden, length: l) } }
            .onChange(of: emby.favRevision) { model.markStale() }
            .onAppear { model.appeared() }
            .onDisappear { model.disappeared() }
            .animation(Glass3DTokens.Toast.animation, value: undo)
            .task(id: undo) {
                guard undo != nil else { return }
                try? await Task.sleep(nanoseconds: DiscoverCardLayout.undoSeconds * 1_000_000_000)
                if !Task.isCancelled { undo = nil }
            }
    }
}

/// The page title (the section's name from Settings → Home & Libraries), a grey line under it, and the chips
/// (New for you · Rewatch · Episodes). Drawn above Tonight's pick (zIndex) so the chips always take clicks.
struct DiscoverHeader: View {
    let title: String
    @Binding var length: String
    var busy = false
    var refresh: () -> Void = {}

    var body: some View {
        let all = DiscoverLength.allCases
        let sel = Binding<Int>(get: { all.firstIndex(of: DiscoverLength(raw: length)) ?? 0 },
                               set: { length = all[$0].rawValue })
        VStack(alignment: .leading, spacing: Glass3DTokens.Space.m) {
            VStack(alignment: .leading, spacing: Glass3DTokens.Space.xs) {
                ClassicPageTitle(text: title, icon: DiscoverSection.icon)
                Text(DiscoverCardLayout.subtitle)
                    .cvFont(Glass3DTokens.Text.meta, weight: .medium).foregroundColor(Glass3DTokens.Grey.secondary)
            }
            HStack(spacing: Glass3DTokens.Space.m) {
                Glass3DSegmentTabs(titles: all.map(\.title), selection: sel).fixedSize()
                Button(action: refresh) { Label(DiscoverCardLayout.refreshTitle, systemImage: "arrow.clockwise") }
                    .buttonStyle(GlassButtonStyle(.secondary)).disabled(busy)
                    .helpLabel(DiscoverCardLayout.refreshHelp)
            }
        }
    }
}

/// Tonight's pick: Home's banner for one title, then its reason, Shuffle and Not interested.
struct DiscoverPickSection: View {
    let item: Item
    let card: DiscoverCard
    let canShuffle: Bool
    let shuffle: () -> Void
    let hide: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: Glass3DTokens.Space.m) {
            Glass3DRowHeading(title: DiscoverCardLayout.pickTitle).padding(.horizontal, Glass3DTokens.Space.page)
            ClassicHero(items: [item], pageH: DiscoverCardLayout.heroHeight,
                        heightForWidth: DiscoverCardLayout.heroHeight(forWidth:), cropAnchor: .top, backdropFit: .fitRight)
                .clipped().contentShape(Rectangle())   // clicks only inside the banner's own frame (see DiscoverHeader)
                .id(item.id).transition(.opacity)
            HStack(spacing: Glass3DTokens.Space.m) {
                Image(systemName: DiscoverSection.icon).foregroundColor(Glass3DTokens.Grey.secondary)
                Text(card.reason).cvFont(13, weight: .medium).foregroundColor(Glass3DTokens.Grey.secondary).lineLimit(1)
                Spacer(minLength: Glass3DTokens.Space.m)
                if canShuffle {
                    Button(action: shuffle) { Label("Shuffle", systemImage: "shuffle") }
                        .buttonStyle(GlassButtonStyle(.secondary)).helpLabel("Show the next best pick")
                }
                Button(action: hide) { Label("Not interested", systemImage: "xmark") }
                    .buttonStyle(GlassButtonStyle(.secondary)).helpLabel("Don't suggest this again")
            }
            .padding(.horizontal, Glass3DTokens.Space.page)
        }
        .animation(Glass3DTokens.Motion.standard, value: item.id)
    }
}

/// One suggestion row: Home's heading and arrow row of poster cards.
struct DiscoverRowView: View {
    let row: DiscoverRow
    let items: [String: Item]
    let hide: (DiscoverCard, Item) -> Void

    var body: some View {
        let cards = row.cards.filter { items[$0.id] != nil }
        let byId = Dictionary(cards.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        if !cards.isEmpty {
            VStack(alignment: .leading, spacing: Glass3DTokens.Space.m) {
                Glass3DRowHeading(title: row.title).padding(.horizontal, Glass3DTokens.Space.page)
                ArrowScrollRow(ids: cards.map(\.id), itemWidth: DiscoverCardLayout.posterWidth, spacing: Glass3DTokens.Space.l,
                               inset: Glass3DTokens.Space.page) { id in
                    if let it = items[id], let c = byId[id] {
                        DiscoverPosterCard(item: it, reason: c.reason, hide: { hide(c, it) })
                    }
                }.livingCardGroup()
            }
        }
    }
}

/// The usual poster card, its reason in grey under the title, and ✕ Not interested on hover.
struct DiscoverPosterCard: View {
    let item: Item
    let reason: String
    let hide: () -> Void
    @AppStorage("posterLabelAlign") private var labelAlign = "center"
    @State private var hover = false

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            ClassicPosterCard(item: item)
                .overlay(alignment: .topLeading) {
                    if hover {
                        DiscoverHideButton(action: hide)
                            .offset(x: DiscoverCardLayout.hideX, y: DiscoverCardLayout.hideY)
                            .transition(.opacity)
                    }
                }
            Text(reason).cvFont(10, weight: .regular).foregroundColor(Glass3DTokens.Grey.secondary).lineLimit(1)
                .frame(width: DiscoverCardLayout.posterWidth, alignment: labelAlign == "center" ? .center : .leading)
                .help(reason)
                .modifier(CaptionFollowsLift(height: 225))
        }
        .modifier(CaptionLiftScope())
        .scrollHover($hover)
        .animation(Glass3DTokens.Motion.fast, value: hover)
    }
}

/// ✕ on a Discover card: a small round glass button in the poster badges' style.
struct DiscoverHideButton: View {
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Image(systemName: "xmark").cvFont(PosterBadges.size * 0.42, weight: .bold).foregroundColor(.white)
                .frame(width: PosterBadges.size, height: PosterBadges.size)
                .background(PosterBadgeGlass(shape: Circle()))
                .contentShape(Circle())
        }
        .buttonStyle(.plainHand)
        .focusEffectDisabled()
        .helpLabel("Not interested")
    }
}
