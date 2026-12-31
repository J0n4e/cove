import IOKit.pwr_mgt
import SwiftUI
import AVKit

func classicParseDate(_ s: String?) -> Date? {
    guard let s, s.count >= 19, !s.hasPrefix("0001") else { return nil }   // year 1: the server has no date
    return ISO8601DateFormatter().date(from: String(s.prefix(19)) + "Z")
}

/// A series' seasons stacked like playing cards (as the Home banner's deck): the shown season in front, the ones
/// after it peeking out behind; glass ‹ › beside it. Changing season cross-fades the whole deck.
struct SeasonDeck: View {
    let numbers: [Int]
    let selected: Int
    let title: (Int) -> String
    let image: (Int) -> URL?
    let select: (Int) -> Void
    /// Front card badges, as on the season posters: ♡ and ✓ with the unwatched count (DeckCardBadges)
    let badge: (Int) -> Int?
    let seasonItem: (Int) -> Item?
    let episodes: (Int) -> [Item]
    /// Collections: the line under the deck (the front movie's year, so the order is clear), the movie the front
    /// card opens, and what the arrows step through
    var caption: ((Int) -> String?)? = nil
    var link: ((Int) -> Item?)? = nil
    /// Collections: whether each movie is watched (the check on every card, top right, as on posters)
    var watched: ((Int) -> Bool)? = nil
    var noun = "season"
    private let w: CGFloat = 280, h: CGFloat = 420
    @AppStorage("accent") private var accentName = "red"
    private let peek: CGFloat = 40

    /// The deck's own position; the page's season follows it (and the deck follows the page when the season
    /// changes elsewhere).
    @State private var pos = -1
    @State private var swipe = DeckSwipe()
    var shownPos: Int { pos >= 0 ? pos : (numbers.firstIndex(of: selected) ?? 0) }

    var body: some View {
        HStack(spacing: 12) {
            arrow("chevron.left", "Previous \(noun)", enabled: shownPos > 0) { go(shownPos - 1) }
            VStack(alignment: .leading, spacing: 10) {
                cards
                if let caption, numbers.indices.contains(shownPos), let c = caption(numbers[shownPos]) {
                    Text(c).cvFont(15, weight: .semibold).foregroundColor(.white).classicBlackOutline()
                        .frame(width: w).id(shownPos).transition(.opacity)   // centered under the front card
                }
            }
            arrow("chevron.right", "Next \(noun)", enabled: shownPos < numbers.count - 1) { go(shownPos + 1) }
        }
        .onHover { swipe.inside = $0 }
        .onAppear {
            pos = numbers.firstIndex(of: selected) ?? 0
            let box = swipe
            swipe.monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { e in
            guard box.inside, let step = box.step(e) else { return box.inside && box.horizontal ? nil : e }
                // Past the first or last card the page scrolls on instead
                guard numbers.indices.contains(shownPos + step) else { return e }
                go(shownPos + step)
                return nil
            }
        }
        .onDisappear { if let m = swipe.monitor { NSEvent.removeMonitor(m); swipe.monitor = nil } }
        .onChange(of: selected) { _, s in
            if let i = numbers.firstIndex(of: s), i != pos { pos = i }
        }
    }

    func arrow(_ icon: String, _ help: String, enabled: Bool, _ action: @escaping () -> Void) -> some View {
        Button(action: action) { Label(help, systemImage: icon).classicGlassPill(size: 40) }
            .buttonStyle(HoverButton()).helpLabel(help)
            .disabled(!enabled).opacity(enabled ? 1 : 0.35)
    }

    /// Shows season `p`: the whole deck cross-fades to its new stack.
    func go(_ p: Int) {
        guard p >= 0, p < numbers.count, p != shownPos else { return }
        withAnimation(.easeInOut(duration: 0.35)) { pos = p }
        select(numbers[p])
    }

    var cards: some View {
        let pos = shownPos
        let shown = min(numbers.count - pos, 4)
        return ZStack(alignment: .leading) { stack(pos, shown) }
            .frame(width: w + CGFloat(3) * peek, height: h, alignment: .leading)
    }

    /// One whole stack, keyed by its position: a new position replaces the stack as one piece with a plain
    /// cross-fade (the same both ways)
    func stack(_ pos: Int, _ shown: Int) -> some View {
        ZStack(alignment: .leading) {
            ForEach(Array((pos..<(pos + shown)).reversed()), id: \.self) { p in
                let k = p - pos
                deckButton(p, k: k) { card(numbers[p], k: k) }
                // v1.18.6: the poster badges (♡ / ✓ with the unwatched count) on the front card, no hover buttons
                .modifier(DeckCardBadges(front: k == 0, item: seasonItem(numbers[p]), episodes: episodes(numbers[p]),
                                         unwatched: badge(numbers[p]), watched: watched?(numbers[p])))
                    .buttonStyle(.plainHand)
                    .accessibilityLabel(title(numbers[p]))   // no tooltip: the card shows its name
                    .scaleEffect(1 - CGFloat(k) * 0.08, anchor: .trailing)
                    .offset(x: CGFloat(k) * peek)
            }
        }
        .id(pos)
        .transition(.opacity)
    }

    /// The front card of a collection opens its movie; every other card brings itself to the front.
    @ViewBuilder func deckButton<L: View>(_ p: Int, k: Int, @ViewBuilder label: () -> L) -> some View {
        if k == 0, let link, let it = link(numbers[p]) {
            NavigationLink(value: it) { label() }
        } else {
            Button { go(p) } label: { label() }
        }
    }

    func card(_ n: Int, k: Int) -> some View {
        CachedImage(url: image(n)) { img in
            img.resizable().aspectRatio(contentMode: .fill)
        } placeholder: { ZStack { Color(white: 0.15); Text(title(n)).cvFont(10, weight: .regular) } }
        .frame(width: w, height: h).clipped()   // no name on the card: season and movie covers show their own
        .cornerRadius(Glass3DTokens.Radius.row)
        .modifier(ClassicLightCard(radius: 10, accent: Theme.accent(accentName), size: CGSize(width: w, height: h),
                                   tracksHover: k == 0))   // the posters' light glass edge; glow on the front card
        .overlay(RoundedRectangle(cornerRadius: Glass3DTokens.Radius.row).fill(Color.black.opacity(Double(k) * 0.22)))
        .shadow(color: .black.opacity(0.5), radius: 10, y: 4)
    }
}

/// Which card the deck's see-through link layer opens: only the front card (k == 0) of a collection.
enum DeckFrontLink {
    static func target<T>(k: Int, item: T?) -> T? { k == 0 ? item : nil }
}

/// A two-finger trackpad swipe over a card deck: one card per swipe (left = next, right = previous), whatever
/// the swipe's length; the page keeps scrolling up and down as usual, and the mouse wheel always scrolls the page.
final class DeckSwipe {
    var monitor: Any?
    var inside = false
    /// This swipe goes sideways (its events are the deck's, not the page's)
    var horizontal = false
    private var dx: CGFloat = 0
    private var fired = false

    /// The step this event completes (+1 next, -1 previous), or nil.
    func step(_ e: NSEvent) -> Int? {
        // The coasting after the fingers lift belongs to the swipe already counted
        if !e.momentumPhase.isEmpty { return nil }
        if e.phase == .began || e.phase == .mayBegin { dx = 0; fired = false; horizontal = false }
        // A mouse wheel (no phases at all; a trackpad marks every event with its swipe or coasting phase) stays
        // the page's
        if e.phase.isEmpty && e.momentumPhase.isEmpty { horizontal = false; return nil }
        if e.phase == .ended || e.phase == .cancelled { horizontal = false; return nil }
        if !horizontal {
            guard abs(e.scrollingDeltaX) > abs(e.scrollingDeltaY) else { return nil }
            horizontal = true
        }
        dx += e.scrollingDeltaX
        guard !fired, abs(dx) > 40 else { return nil }
        fired = true
        return dx < 0 ? 1 : -1   // fingers to the left bring the next card
    }
}


struct ClassicBackdrop: View {
    @EnvironmentObject var emby: Emby
    let id: String
    var body: some View {
        CachedImage(url: emby.image(id, "Backdrop", width: 1600)) { p in
            p.resizable().aspectRatio(contentMode: .fill)
        } placeholder: { Color(white: 0.1) }
    }
}

// MARK: - Detail / movie info

/// A Cast & Crew card (owner): a portrait photo with 12 pt corners and a faint 1 pt specular edge (brighter top-left),
/// the name centred in semibold white, the role in muted grey under it, and a gentle 1.03× grow on hover.
struct ClassicCastTile: View {
    /// The grey line under the name; never empty, so every card has the same height
    static func roleLine(_ p: Full.Person) -> String {
        let r = (p.Role ?? "").trimmingCharacters(in: .whitespaces)
        if !r.isEmpty { return r }
        let t = (p.`Type` ?? "").trimmingCharacters(in: .whitespaces)
        return t.isEmpty ? " " : t
    }
    @EnvironmentObject var emby: Emby
    let p: Full.Person
    @AppStorage("castSize") private var castSize = "normal"   // Settings → Home & Libraries → Movie and show pages
    @State private var hover = false
    /// Portrait (2:3) photo size per Settings cast size.
    static func photoSize(_ size: String) -> CGSize { size == "large" ? CGSize(width: 132, height: 198) : CGSize(width: 96, height: 144) }
    var body: some View {
        let big = castSize == "large"
        let photo = Self.photoSize(castSize)
        let shape = RoundedRectangle(cornerRadius: Glass3DTokens.Radius.castCard, style: .continuous)
        VStack(spacing: Glass3DTokens.Space.s) {
            // A fixed photo box: a card without a photo (placeholder) has exactly the size and place of a photo card
            Color.clear.frame(width: photo.width, height: photo.height).overlay {
                CachedImage(url: emby.image(p.Id, width: big ? 360 : 280)) { img in
                    img.resizable().aspectRatio(contentMode: .fill)
                } placeholder: {
                    Color(white: 0.18).overlay {
                        Image(systemName: "person.fill").resizable().scaledToFit()
                            .frame(width: photo.width * 0.36).foregroundColor(.secondary)
                    }
                }
                .frame(width: photo.width, height: photo.height)
            }
            .clipShape(shape)
            .overlay {
                shape.strokeBorder(LinearGradient(colors: [.white.opacity(Glass3DTokens.DetailRim.castTop),
                                                           .white.opacity(Glass3DTokens.DetailRim.castBottom)],
                                                  startPoint: .topLeading, endPoint: .bottomTrailing),
                                   lineWidth: Glass3DTokens.DetailRim.width)
                    .allowsHitTesting(false)
            }
            // Favorites show a small heart top left, as posters do
            .overlay(alignment: .topLeading) {
                if emby.isPersonFav(p.Id) {
                    FavHeart(size: 16).padding(Glass3DTokens.Space.s)
                }
            }
            // Favorite heart, bottom right on hover, as on posters
            .overlay(alignment: .bottomTrailing) {
                if hover {
                    let fav = emby.isPersonFav(p.Id)
                    ItemActionsButton.circle(fav ? "heart.fill" : "heart", on: fav,
                                             help: fav ? "Remove from Favorites" : "Add to Favorites") {
                        Task { await emby.setFav(p.Id, !fav, name: p.Name) }
                    }.padding(Glass3DTokens.Space.s)
                }
            }
            .scrollHover($hover)
            Text(p.Name).cvFont(big ? 13 : 12, weight: .semibold).foregroundColor(.white).lineLimit(1)
            Text(Self.roleLine(p)).cvFont(Glass3DTokens.Text.meta - 1).foregroundColor(Glass3DTokens.Grey.secondary).lineLimit(1)
        }
        .frame(width: CastTile.width(castSize)).multilineTextAlignment(.center)
        // A gentle grow under the pointer, with the posters' zoom motion (owner)
        .scaleEffect(hover ? Glass3DTokens.Motion.castHoverScale : 1)
        .animation(Glass3DTokens.Motion.castHover, value: hover)
        .zIndex(hover ? 1 : 0)
    }
}

struct ClassicDetailView: View {
    @Environment(\.noBack) private var noBack
    @EnvironmentObject var emby: Emby
    @Environment(\.appBG) var bg
    @Environment(\.dismiss) var dismiss
    let item: Item
    /// The page's data, loading and Play decisions, shared with the other theme
    @StateObject private var model: DetailModel

    init(item: Item) {
        self.item = item
        _model = StateObject(wrappedValue: DetailModel(item: item))
    }
    @AppStorage("accent") private var accentName = "red"   // episode cards' hover glow
    @AppStorage("moviePage") private var moviePage = "banner"   // Settings → Home & Libraries → Movie page
    @AppStorage("episodeSubLang") private var epSubLang = ""
    @AppStorage("subAlways") private var subAlwaysOn = false
    @AppStorage("subLang") private var prefSubLang = "english"
    /// First entry of the Subtitles menu: the preferred language when that setting is on, otherwise Off.
    var defaultSubLabel: String { subAlwaysOn ? prefSubLang.capitalized : "Off" }
    // Shared with Settings → Home & Libraries → Episode layout and the Glass theme: "row", "grid" or "list"
    @AppStorage("episodeLayoutTV") private var epLayout = "row"
    @AppStorage("seasonLayoutTV") private var seasonLayout = "row"   // Settings → Home & Libraries → Season layout
    @AppStorage("showEpisodeDescription") private var showEpDesc = true   // Settings → Home & Libraries → Series
    @AppStorage("similarLayout") private var similarLayout = "row"   // "row", "grid" or "list"; also in Settings → Home & Libraries

    /// Season layout → Cards: the show opens on a banner as big as Home's, the season deck in its bottom-right corner
    /// Decided by the setting alone (not by the seasons, which load a moment later), so the page never shows the
    /// old header first
    /// Movies and collections (Settings → Movie pages → Big banner) open the same way: a movie on the banner
    /// alone, a collection with its movies as the deck.
    var bigBanner: Bool { item.isSeries ? seasonLayout == "deck" : (!item.isEpisode && moviePage == "banner") }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 30) {
                if bigBanner { showBanner } else { header }
                if item.isSeries { episodesList }
                if item.isBox { boxGrid }
                castSection.task { _ = await emby.favoritePeople() }   // hearts on the cast photos
                aboutSection
                includedInSection
                similarSection
            }.padding(.bottom, 50)
        }
        .classicScrollBars()   // thin overlay bars, only while scrolling
        .ignoresSafeArea(edges: bigBanner ? .top : [])   // the banner runs up under the floating top bar
        .background(GeometryReader { g in
            Color.clear.onAppear { pageH = g.size.height }.onChange(of: g.size.height) { _, h in pageH = h }
        }.ignoresSafeArea(edges: .top))
        .background(alignment: .top) {
            if !bigBanner { ZStack {
                // Fill the page width without growing it: a filled image sized by its own width made the whole
                // page wider than the window (pushing the Top bar's Search and Settings off screen)
                Color.clear.frame(height: 520)
                    .overlay { ClassicBackdrop(id: item.backdropId ?? item.Id).kenBurns(seed: item.id) }
                    .clipped().opacity(0.35)
                LinearGradient(colors: [Color.clear, bg], startPoint: .top, endPoint: .bottom)
            }.frame(height: 520) }
        }
        .background(bg)
        .task { model.bind(emby); await model.load() }
        .modifier(SubtitlePrewarmOnDetail(emby: emby, model: model))   // Jellyfin: embedded subtitle ready before Play
        .modifier(RefreshAfterPlayback { await model.refreshEpisodes() })
        .onChange(of: model.srcIdx) { model.sourceChanged() }
        .onChange(of: model.season) { model.seasonChanged() }
        .navigationBarBackButtonHidden(true)
        .toolbar { ClassicTitleBarItems(back: noBack ? nil : { dismiss() }) }
        .classicHideToolbarTitle()
    }

    @State private var pageH: CGFloat = 800

    /// The show as a banner the size of the page (as Home's): backdrop edge to edge, title logo, facts, description
    /// and buttons on a dark fade at the left, the season deck bottom right.
    var showBanner: some View {
        ZStack(alignment: .bottomLeading) {
            Color.clear.frame(maxWidth: .infinity).frame(height: max(pageH, 420))
                .overlay { Backdrop(id: item.backdropId ?? item.Id, width: 2560).kenBurns(seed: item.id) }.clipped()
            LinearGradient(stops: [.init(color: .black.opacity(0.75), location: 0), .init(color: .clear, location: 0.6)],
                           startPoint: .leading, endPoint: .trailing)
            LinearGradient(stops: [.init(color: .clear, location: 0.45), .init(color: bg.opacity(0.7), location: 0.8),
                                   .init(color: bg, location: 1)], startPoint: .top, endPoint: .bottom)
            VStack(alignment: .leading, spacing: Glass3DTokens.Space.l) {
                TitleLogo(item: item, height: 110, font: 56)
                meta
                // A movie keeps its version, audio, subtitle and quality choices (a show picks per episode)
                if !item.isSeries && !model.simple {
                    // A set width, so Version, Audio, Subtitles and Quality fit on one line (left to size itself,
                    // the row was offered the narrow width of the text beside it and wrapped)
                    streamsRow.frame(width: 900, alignment: .leading)
                }
                buttons
                resumeProgress
                if !item.isSeries, let tag = model.full?.Taglines?.first { DetailTagline(text: tag) }
                Text(item.Overview ?? "").cvFont(15).lineLimit(3)
                    .foregroundColor(.white.opacity(0.85)).frame(maxWidth: 520, alignment: .leading)
                DetailCreditsLine(parts: creditParts).frame(maxWidth: 520, alignment: .leading)
            }
            .modifier(DetailInfoPanel())   // layered depth: the info on a glass panel over the backdrop
            .padding(.leading, 80).padding(.bottom, 56).padding(.trailing, item.isSeries || item.isBox ? 600 : 80)
            if item.isBox && !model.boxMovies.isEmpty {
                // A collection's movies as a deck, oldest first, the year under the front one
                let movies = model.boxMovies
                let start = deckStart(movies)
                SeasonDeck(numbers: Array(movies.indices), selected: start,
                           title: { movies[$0].Name },
                           image: { emby.image(movies[$0].posterId, width: 500) },
                           select: { _ in },
                           badge: { _ in nil },
                           seasonItem: { movies[$0] },
                           episodes: { _ in [] },
                           caption: { movies[$0].ProductionYear.map(String.init) },
                           link: { movies[$0] },
                           watched: { emby.isPlayed(movies[$0]) },
                           noun: "movie")
                    // A new front card (resume/watched data arrived after the first draw) rebuilds the deck on it,
                    // so it never stays on the first film (owner)
                    .id("deck-\(item.id)-\(start)")
                    .onAppear { DebugLog.write("collection deck: front \(start + 1) of \(movies.count) (\(movies.indices.contains(start) ? movies[start].Name : "-"))") }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                    .padding(.trailing, 44).padding(.bottom, Glass3DTokens.Space.xxl)
                    .transition(.opacity)
            }
            if model.seasonNumbers.count > 1 {
                SeasonDeck(numbers: model.seasonNumbers, selected: model.currentSeason,
                           title: { model.seasonTitle($0) },
                           image: { n in emby.image(model.seasonItem(n)?.Id ?? item.Id, width: 400) },
                           select: { model.season = $0 },
                       badge: { model.unwatched($0) },
                       seasonItem: { n in model.seasonItem(n) },
                       episodes: { n in model.episodes(inSeason: n) })
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                    .padding(.trailing, 44).padding(.bottom, 56)
                    .transition(.opacity)
            }
        }
        .frame(height: max(pageH, 420))
        .foregroundColor(.white)
    }

    // Header: poster + info + pickers + buttons
    var header: some View {
        let deck = item.isSeries && seasonLayout == "deck" && model.seasonNumbers.count > 1
        return headerBody
            .padding(.trailing, deck ? 520 : 0)   // the text stays clear of the deck
            .frame(maxWidth: .infinity, alignment: .leading)   // full page width, so the deck reaches the corner
            .overlay(alignment: .bottomTrailing) {
                // Series, Settings → Season layout → Cards: the seasons as a deck of cards, as on the Home banner;
                // the front season is the one whose episodes are listed below
                if item.isSeries, seasonLayout == "deck", model.seasonNumbers.count > 1 {
                    SeasonDeck(numbers: model.seasonNumbers, selected: model.currentSeason,
                               title: { model.seasonTitle($0) },
                               image: { n in emby.image(model.seasonItem(n)?.Id ?? item.Id, width: 400) },
                               select: { model.season = $0 },
                       badge: { model.unwatched($0) },
                       seasonItem: { n in model.seasonItem(n) },
                       episodes: { n in model.episodes(inSeason: n) })
                    .padding(.trailing, Glass3DTokens.Space.pageWide)   // in line with the episodes' right edge
                }
            }
    }

    var headerBody: some View {
        HStack(alignment: .top, spacing: Glass3DTokens.Space.xxl) {
            CachedImage(url: emby.image(item.id, width: 500)) { img in
                img.resizable().aspectRatio(contentMode: .fill)
            } placeholder: { ZStack { Color(white: 0.15); Text(item.Name).padding() } }
            .frame(width: item.isEpisode ? 320 : 220, height: item.isEpisode ? 180 : 330)
            .clipped().cornerRadius(Glass3DTokens.Radius.row)
            .modifier(ClassicLightCard(radius: Glass3DTokens.Radius.row,
                                       size: item.isEpisode ? CGSize(width: 320, height: 180) : CGSize(width: 220, height: 330)))   // the posters' light glass edge and sheen, as the cards
            .g3Shadow(Glass3DTokens.shadowLarge)   // level-2 depth under the poster
            VStack(alignment: .leading, spacing: Glass3DTokens.Space.l) {
                Text(item.Name).cvFont(46, weight: .black)
                meta
                if !model.simple { streamsRow }
                buttons
                resumeProgress
                if let tag = model.full?.Taglines?.first { DetailTagline(text: tag) }
                Text(item.Overview ?? "").frame(maxWidth: 760, alignment: .leading)
                DetailCreditsLine(parts: creditParts).frame(maxWidth: 760, alignment: .leading)
            }
            .modifier(DetailInfoPanel())   // layered depth: the info on a glass panel over the backdrop
        }.padding(.horizontal, Glass3DTokens.Space.pageWide).padding(.top, Glass3DTokens.Space.pageWide)
    }

    /// The plain facts line + the watch pills, then the ratings line with your ★ (beta 4; Glass3DDetailText.swift)
    var meta: some View {
        // Collections: chips, average rating and credits worked out across the films (CollectionTextBlock, beta 6)
        let films = item.isBox ? model.collectionFilms : []
        let avg = CollectionTextBlock.averageRating(films)
        return DetailFactsBlock(facts: films.isEmpty ? DetailTextBlock.facts(item: item, full: model.full, model: model)
                                                     : DetailFacts.collection(films),
                                community: films.isEmpty ? model.full?.CommunityRating : avg?.value,
                                critic: films.isEmpty ? model.full?.CriticRating : nil,
                                imdbId: films.isEmpty ? RatingSource.imdbId(model.full?.ProviderIds ?? item.ProviderIds) : nil,
                                endsAt: item.isSeries || model.simple ? nil : model.full?.RunTimeTicks.map(endsAtText),
                                added: classicParseDate(model.full?.DateCreated),
                                note: avg.map { CollectionTextBlock.averageNote(count: $0.count) },
                                showsRating: RatingButton.isShown(item: item, full: model.full)) {
            WatchActivityPill(item: item)   // admins only: who watched it (Glass3DWatchActivity.swift)
            WatchHistoryPill(item: item)   // "✓ Watched 3×" → Watch history panel (Glass3DWatchHistory.swift)
        } rating: {
            // Your ★, moved here from the end of the button row (beta 4); same component and Trakt logic
            if RatingButton.isShown(item: item, full: model.full) { RatingButton(item: item, full: model.full, classic: true) }
        }
    }

    /// The credits line under the overview; collections list the people of all their films.
    var creditParts: [DetailTextBlock.CreditPart] {
        if item.isBox && !model.collectionFilms.isEmpty { return CollectionTextBlock.credits(model.collectionFilms) }
        return DetailTextBlock.credits(isSeries: item.isSeries, full: model.full)
    }

    /// Wraps onto more lines when the window is narrow, so long version names can't widen the page.
    var streamsRow: some View {
        FlowLayout(hSpacing: 20, vSpacing: 10) {
            if model.sources.count > 1 {
                labeled("Version") {
                    GlassPicker(selection: $model.srcIdx, options: model.sources.indices.map {
                        ($0, model.sources[$0].Name ?? model.sources[$0].Path ?? "Version \($0 + 1)")
                    }, maxWidth: 320)   // long file names are cut with "…"
                }
            }
            if !model.streams("Audio").isEmpty {
                labeled("Audio") {
                    GlassPicker(selection: $model.audioIdx,
                                options: model.streams("Audio").map { ($0.Index, $0.DisplayTitle ?? "Track \($0.Index)") })
                }
            }
            labeled("Subtitles") {
                GlassPicker(selection: $model.subIdx,
                            options: [(-1, "Off")] + Self.subtitleChoices(model.streams("Subtitle")))
            }
            labeled("Quality") {
                GlassPicker(selection: $model.quality, options: [(0, "Original"), (8_000_000, "1080p · 8 Mbps"),
                                                           (4_000_000, "720p · 4 Mbps"), (1_500_000, "480p · 1.5 Mbps")])
            }
        }
        .cvFont(12, weight: .regular)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    func labeled<C: View>(_ title: String, @ViewBuilder _ content: () -> C) -> some View {
        HStack(spacing: 8) {
            Text(title).foregroundColor(.secondary)
            content()
        }
    }

    /// Under the buttons when there is a resume point (owner's example): a thin bar of how far you got and
    /// "1h 4m remaining" (for a show: the episode Play/Resume starts).
    /// The collection deck's front card: the film Resume continues, else the first unwatched (CollectionPlay.deckStart).
    func deckStart(_ movies: [Item]) -> Int {
        // Same rule as the Resume button and its progress line (resumeProgress)
        let r = CollectionPlay.resumeIndex(films: model.kids, position: { emby.showsResume($0) ? emby.resumeAt($0) : 0 },
                                           played: { _ in false }).map { model.kids[$0].id }
            ?? model.kids.first { emby.resumeAt($0) > 0 && emby.progressFraction($0) < 1 }?.id
        return CollectionPlay.deckStart(movies: movies, resumeId: r, played: { emby.isPlayed($0) })
    }

    @ViewBuilder var resumeProgress: some View {
        // Collections: the film the Resume button continues (same rule as that button)
        let target: Item? = item.isBox
            ? CollectionPlay.resumeIndex(films: model.kids, position: { emby.showsResume($0) ? emby.resumeAt($0) : 0 }, played: { _ in false }).map { model.kids[$0] }
            : model.playTarget
        if let t = target, emby.resumeAt(t) > 0 {
            let f = emby.progressFraction(t)
            let total = Double(t.RunTimeTicks ?? 0) / 10_000_000
            if f > 0 && f < 1 && total > 0 {
                HStack(spacing: Glass3DTokens.Space.m) {
                    HStack(spacing: Glass3DTokens.Space.m) {
                        ZStack(alignment: .leading) {
                            Capsule().fill(Color.white.opacity(0.25))
                            Capsule().fill(Theme.accent(accentName)).frame(width: Self.progressWidth * f)
                        }
                        .frame(width: Self.progressWidth, height: 4)
                        Text((item.isBox ? t.Name + " · " : "") + Self.remainingText(seconds: total - emby.resumeAt(t))).cvFont(13, weight: .medium)
                            .foregroundColor(Glass3DTokens.Grey.secondary)
                    }
                    .accessibilityElement(children: .combine)
                    ClearResumeButton { emby.clearResume(t) }
                }
            }
        }
    }
    static let progressWidth: CGFloat = 210
    /// "1h 4m remaining", "23m remaining", "<1m remaining"
    static func remainingText(seconds: Double) -> String {
        let m = Int(max(0, seconds) / 60), h = m / 60
        if m < 1 { return "<1m remaining" }
        return h > 0 ? "\(h)h \(m % 60)m remaining" : "\(m)m remaining"
    }

    var buttons: some View {
        let played = emby.isPlayed(item)
        let fav = emby.isFav(item)
        // All the same height (DetailInfoPanel.buttonHeight), one button family (HoverButton = GlassButtonStyle.lift)
        return HStack(spacing: Glass3DTokens.Space.m) {
            let r = model.resumePoint
            if item.isBox {   // Play collection (+ Resume <film>): collection mode, Glass3DCollectionPlay.swift
                CollectionPlayButtons(collection: item, films: model.kids)
            } else {
                Button { model.playNow(from: r > 0 ? 0 : nil) } label: {
                    // Primary: solid accent with the glossy top edge (owner), same 44-pt height as the rest
                    Label(model.playLabel, systemImage: "play.fill").classicGlassPill(size: DetailInfoPanel.buttonHeight, iconOnly: false)   // glass like the other buttons, no red fill (owner)
                }.buttonStyle(HoverButton()).accessibilityLabel(r > 0 ? model.playLabel + " from the beginning" : model.playLabel)
            }
            if r > 0 {
                Button { model.playNow() } label: {
                    // Short (owner): the time alone says a resume is there; the full text is the tooltip
                    Label(timeString(r), systemImage: "arrow.uturn.forward").classicGlassPill(size: DetailInfoPanel.buttonHeight, iconOnly: false)
                }.buttonStyle(HoverButton()).tip("Resume from \(timeString(r))").accessibilityLabel("Resume from \(timeString(r))")
            }
            if !item.isBox { WatchTogetherButton(item: model.playTarget, start: r, classic: true) }
            if model.playTarget != nil || item.isBox { DetailTvButtons(model: model) }
            // Collections (beta 16): after AirPlay; the group plays the collection queue from the Resume film
            if item.isBox { WatchTogetherButton(item: item, start: 0, classic: true, films: model.kids) }
            if let u = SafeLink.url(model.full?.RemoteTrailers?.first?.Url) {
                Button { Trailer.open(u, item: item, emby: emby) } label: {
                    Label("Trailer", systemImage: "film").classicGlassPill(size: DetailInfoPanel.buttonHeight).glass3DRoundOutline()
                }.buttonStyle(HoverButton()).helpLabel("Trailer")
            }
            Button { Task { await emby.setItemPlayed(item, !played, name: item.Name, rollback: false) } } label: {
                Label(played ? "Watched" : "Mark as Watched", systemImage: played ? "checkmark.circle.fill" : "checkmark.circle")
                    .symbolSwap()
                    .classicGlassPill(size: DetailInfoPanel.buttonHeight).glass3DRoundOutline()
            }.buttonStyle(HoverButton()).helpLabel(item.isBox ? CollectionWatched.tip(played: played, count: emby.boxFilms[item.id]?.count) : played ? "Mark as unwatched" : "Mark as watched")
            Button { Task { await emby.setFav(item.id, !fav, name: item.Name) } } label: {
                Label { Text(fav ? "Favorite" : "Add to Favorites") } icon: {
                    if fav { FavHeart(size: 17) } else { Image(systemName: "heart") }
                }
                .classicGlassPill(size: DetailInfoPanel.buttonHeight).glass3DRoundOutline()
            }.buttonStyle(HoverButton()).helpLabel(fav ? "Remove from Favorites" : "Add to Favorites")
            // Admins: the ⋯ tools right after ♡, with the other actions (owner), before the divider and ★
            ItemAdminButton(item: item, onChange: { Task { await model.reloadKeepingChoices() } }, firstFilms: model.kids)
            // Beta 4: actions only; your ★ rating is on the ratings line under the facts
        }
    }

    /// Language name from "English (SRT)" etc., so "eng" and "en" tracks group together.
    static func langName(_ st: MStream) -> String { subLangName(st) }   // same rule as "Always load…"




    func seasonPoster(_ n: Int) -> some View {
        let sItem: Item? = model.seasonItem(n)
        let title: String = model.seasonTitle(n)
        let selected: Bool = n == model.currentSeason
        return Button { model.season = n } label: {
            VStack(spacing: 8) {
                CachedImage(url: emby.image(sItem?.Id ?? item.Id, width: 400)) { img in
                    img.resizable().aspectRatio(contentMode: .fill)
                } placeholder: {
                    ZStack { Color(white: 0.15); Text(title) }
                }
                .frame(width: 170, height: 255).clipped().cornerRadius(Glass3DTokens.Radius.field)
                .modifier(ClassicLightCard(radius: 8, accent: Theme.accent(accentName), size: CGSize(width: 170, height: 255),
                                           tracksHover: true))   // the posters' light glass edge   // glass card, as the posters
                // Selected season: an accent ring (it used to come out white)
                .overlay { if selected { RoundedRectangle(cornerRadius: Glass3DTokens.Radius.field).strokeBorder(Theme.accent(accentName), lineWidth: 2.5) } }
                .classicHoverLift()
                // v1.19.0: ♡ / ✓ badge buttons as on posters (✓ marks the whole season; shows the unwatched count)
                .itemBadges(sItem, .season, children: model.episodes(inSeason: n), unwatched: model.unwatched(n) ?? 0)
                Text(title).cvFont(13, weight: .regular).foregroundColor(selected ? .primary : .secondary)
                    .modifier(CaptionFollowsLift(height: 255))
            }.modifier(CaptionLiftScope()).contentShape(Rectangle())
        }.buttonStyle(.plainHand)
    }

    var seasonRow: some View {
        VStack(alignment: .leading, spacing: 12) {
            Glass3DRowHeading(title: "Seasons").padding(.horizontal, Glass3DTokens.Space.pageWide)
            if seasonLayout == "grid" {
                // All seasons at once, wrapped onto as many lines as needed
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 170, maximum: 170), spacing: 18, alignment: .top)],
                          alignment: .leading, spacing: 18) {
                    ForEach(model.seasonNumbers, id: \.self) { n in seasonPoster(n) }
                }.padding(.horizontal, Glass3DTokens.Space.pageWide).padding(.vertical, Glass3DTokens.Space.s)
            } else {
                ArrowScrollRow(ids: model.seasonNumbers, itemWidth: 170) { n in seasonPoster(n) }
            }
        }
    }

    var episodesHeader: some View {
        let multi: Bool = model.seasonNumbers.count > 1
        let heading: String = multi ? model.seasonTitle(model.currentSeason) : "Episodes"
        return HStack(spacing: 16) {
            SectionHeader(title: heading, style: .page)
            // Many seasons: jump straight to one (owner: swiping 30 cards is too much)
            if multi { SeasonPickerMenu(seasons: model.seasonNumbers, title: { model.seasonTitle($0) },
                                        selected: model.currentSeason) { model.season = $0 } }
            if model.canFilterWatched {
                // A secondary glass pill (no bare accent text as a button)
                Button { model.showAllEps.toggle() } label: {
                    Text(model.showAllEps ? "Hide watched" : "Show all").cvFont(12, weight: .semibold).foregroundColor(.white)
                        .padding(.horizontal, Glass3DTokens.Space.m).padding(.vertical, Glass3DTokens.Space.xs)
                        .classicGlassPill()
                }.buttonStyle(HoverButton())
            }
            Spacer()
            episodeLayoutToggle
            if !model.epLangs.isEmpty {
                Text("Subtitles").foregroundColor(.secondary)
                GlassPicker(selection: $epSubLang,
                            options: [("", defaultSubLabel)] + (subAlwaysOn ? [("off", "Off")] : [])
                                + model.epLangs.map { ($0.code, $0.name) })
            }
        }.padding(.horizontal, Glass3DTokens.Space.pageWide).padding(.top, Glass3DTokens.Space.m)
    }

    /// The list row's "42m left" with its ✕
    func episodeLeft(_ ep: Item, _ left: String) -> some View {
        HStack(spacing: Glass3DTokens.Space.s) {
            Text(left).foregroundColor(.secondary)
            ClearResumeSlot(shown: true) { emby.clearResume(ep) }
        }
    }

    /// Netflix-style episode row: big number, clean 16:9 still with progress, title + length, summary.
    func episodeRow(_ ep: Item) -> some View {
        let played: Bool = emby.isPlayed(ep)
        let pct: Double = emby.progressFraction(ep) * 100
        let hasProgress: Bool = emby.showsResume(ep)   // same rule as the Resume button (owner)
        return NavigationLink(value: ep) {
            HStack(alignment: .center, spacing: 18) {
                Text("\(ep.IndexNumber ?? 0)").cvFont(26, weight: .semibold)
                    .foregroundColor(.secondary).frame(width: 40)
                CachedImage(url: emby.episodeImage(ep, width: 480)) { img in
                    img.resizable().aspectRatio(contentMode: .fill)
                } placeholder: { Color(white: 0.15) }
                .frame(width: 220, height: 124).clipped()
                .overlay { if hasProgress { epProgress(ep, pct) } }
                .cornerRadius(Glass3DTokens.Radius.thumb)
                .modifier(ClassicLightCard(radius: 6, accent: Theme.accent(accentName), size: CGSize(width: 220, height: 124),
                                           tracksHover: true))   // the posters' light glass edge
                .classicHoverLift(play: 36, playTip: ProgressStyle.centreTip(hasProgress: hasProgress)) {
                    model.playEpisode(ep, from: ProgressStyle.centreStart(hasProgress: hasProgress))
                }
                .itemBadges(ep, .episode, inset: 6)   // ♡ / ✓ top right, as on posters
                VStack(alignment: .leading, spacing: Glass3DTokens.Space.s) {
                    HStack(alignment: .firstTextBaseline) {
                        Text(ep.Name).cvFont(16, weight: .semibold).lineLimit(1)
                        Spacer()
                        if hasProgress, let left = episodeTimeLeft(ep) { episodeLeft(ep, left) }
                        if let t = ep.RunTimeTicks, t > 0 { Text(runtimeText(t)).foregroundColor(.secondary) }
                    }
                    if showEpDesc { Text(ep.Overview ?? "").lineLimit(3).cvFont(12, weight: .regular).foregroundColor(.secondary) }
                }
            }
            .padding(.vertical, Glass3DTokens.Space.l)
            .overlay(alignment: .bottom) { Rectangle().fill(Color.white.opacity(0.1)).frame(height: 1) }
            .contentShape(Rectangle())
        }.handCursor()
        .buttonStyle(.plainHand).padding(.horizontal, Glass3DTokens.Space.pageWide)
    }

    var episodesList: some View {
        let eps: [Item] = model.shownEpisodes
        return VStack(alignment: .leading, spacing: 12) {
            if model.seasonNumbers.count > 1 && seasonLayout != "deck" { seasonRow }   // the deck sits in the header instead
            episodesHeader
            // A new season's episodes cross-fade in as one block (cards sliding and resizing one by one looked glitchy)
            Group {
                if epLayout == "row" {
                    // One line that scrolls sideways
                    ArrowScrollRow(ids: eps.map { $0.id }, itemWidth: 300, spacing: 18, startAt: model.startEpisodeId) { id in
                        if let ep = eps.first(where: { $0.id == id }) { episodeTile(ep).frame(width: 300) }
                    }
                } else if epLayout == "grid" {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 260), spacing: 14)], spacing: 18) {
                        ForEach(eps) { ep in episodeTile(ep, grid: true) }
                    }.padding(.horizontal, Glass3DTokens.Space.pageWide - Glass3DTokens.Space.edgeRoom)   // the cards' 2 pt room keeps the old alignment
                } else {
                    VStack(alignment: .leading, spacing: 12) { ForEach(eps) { ep in episodeRow(ep) } }
                }
            }
            .id(model.currentSeason)
            .transition(.opacity)
        }
    }

    var episodeLayoutToggle: some View {
        HStack(spacing: 0) {
            ForEach([("row", "rectangle.split.3x1"), ("grid", "square.grid.2x2"), ("list", "list.bullet")], id: \.0) { m in
                Button { epLayout = m.0 } label: {
                    // Glossy icon, as the top bar's lettering
                    Text3D(image: Image(systemName: m.1), size: 15)
                        .opacity(epLayout == m.0 ? 1 : 0.6)
                        .frame(width: 36, height: 36)
                        .classicSelectedPill(epLayout == m.0)
                        .modifier(SectionHoverGlow(on: !(epLayout == m.0)))   // accent glow on hover, as the top bar
                        .clipShape(Capsule())
                        .contentShape(Rectangle())
                }.buttonStyle(.plainHand).helpLabel(m.0 == "row" ? "Row view" : m.0 == "grid" ? "Grid view" : "List view")
            }
        }.padding(Glass3DTokens.Space.xs).frame(height: 44).classicClearGlass()
    }


    /// "S3·E3" plus " · 42m left" when the episode is partly watched.
    func episodeInfo(_ ep: Item, hasProgress: Bool) -> String {
        var t = "S\(ep.ParentIndexNumber ?? 0)·E\(ep.IndexNumber ?? 0)"
        if hasProgress, let left = episodeTimeLeft(ep) { t += " · " + left }
        return t
    }

    /// "42m left"
    func episodeTimeLeft(_ ep: Item) -> String? {
        guard let total = ep.RunTimeTicks, total > 0 else { return nil }
        return runtimeText(max(0, total - emby.positionTicks(ep))) + " left"
    }

    /// The bottom glow line and the Resume ring (resumes from the saved position).
    func epProgress(_ ep: Item, _ pct: Double) -> some View {
        ThumbnailProgress(fraction: pct / 100, resumeAt: emby.resumeAt(ep), onResume: {
            model.playEpisode(ep, from: ProgressStyle.ringStart(resumeAt: emby.resumeAt(ep)))
        })
    }

    /// `grid`: the series page grid's Netflix-style card — a dark level-2 glass panel holding the rounded 16:9 still,
    /// a bold "N. Title" line and up to 3 lines of Overview. The text area has a fixed height (1 + 3 lines) so every
    /// card in a grid row is equally tall. The row layout (grid: false) is unchanged.
    func episodeTile(_ ep: Item, grid: Bool = false) -> some View {
        let played: Bool = emby.isPlayed(ep)
        let pct: Double = emby.progressFraction(ep) * 100
        let hasProgress: Bool = emby.showsResume(ep)   // same rule as the Resume button (owner)
        return NavigationLink(value: ep) {
            VStack(alignment: .leading, spacing: 8) {
                ZStack(alignment: .topTrailing) {
                    // A fixed 16:9 frame; the picture fills it and is cut to it, so a portrait poster can't make
                    // its card (and the whole grid row) taller
                    Color.clear.frame(minWidth: 0, maxWidth: .infinity).aspectRatio(16 / 9, contentMode: .fit)
                        .overlay {
                            CachedImage(url: emby.episodeImage(ep, width: 520)) { img in
                                img.resizable().aspectRatio(contentMode: .fill)
                            } placeholder: { Color(white: 0.15) }
                            .modifier(ZoomInsideOnHover(active: grid))   // grid: zooms inside its frame on hover (owner)
                        }
                        .clipped()
                    .watchedDim(played)
                    ThumbnailScrim()   // soft dark gradient behind the code and the title
                }
                // Episode name in the bottom-left corner of the thumbnail
                .overlay(alignment: .bottomLeading) { if !grid {
                    // No background: a black outline keeps it readable (as on Continue Watching)
                    Text(ep.Name).cvFont(14, weight: .semibold).foregroundColor(.white).lineLimit(2)
                        .classicBlackOutline()
                        .padding(.leading, Glass3DTokens.Space.m).padding(.trailing, Glass3DTokens.Space.m)
                        .padding(.bottom, Glass3DTokens.Space.m)
                        .modifier(ProgressRingClearance(active: hasProgress))   // clear of the ring
                        .frame(maxWidth: .infinity, alignment: .leading)
                } }
                // Episode number in the top-left corner
                .overlay(alignment: .topLeading) {
                    EpisodeInfoLine(text: episodeInfo(ep, hasProgress: hasProgress),
                                    onClear: hasProgress ? { emby.clearResume(ep) } : nil)
                        .padding(Glass3DTokens.Space.m)
                }
                // How far you got: glow line along the bottom, Resume ring bottom-right
                .overlay { if hasProgress { epProgress(ep, pct) } }
                .clipShape(RoundedRectangle(cornerRadius: grid ? Glass3DTokens.Radius.card : Glass3DTokens.Radius.thumb, style: .continuous))
                .modifier(ClassicLightCard(radius: grid ? Glass3DTokens.Radius.card : 6, accent: Theme.accent(accentName), tracksHover: !grid))   // the posters' light glass edge (grid: the card's edge lights instead)
                .classicHoverLift(play: 40, playTip: ProgressStyle.centreTip(hasProgress: hasProgress), lift: !grid) {
                    model.playEpisode(ep, from: ProgressStyle.centreStart(hasProgress: hasProgress))
                }
                // ♡ / ✓ badge buttons in the top-right corner, as on posters (the watched tick lives in ✓ now)
                .itemBadges(ep, .episode, inset: 6)
                if grid {
                    episodeGridText(ep)
                } else if showEpDesc {
                    Text(ep.Overview ?? "").cvFont(10, weight: .regular).foregroundColor(.secondary).lineLimit(2)
                        .modifier(CaptionFollowsLift(height: 169))   // 300 pt wide, 16:9
                }
            }
            .modifier(CaptionLiftScope())
            .modifier(EpisodeGridPanel(active: grid))
            .contentShape(Rectangle())
        }.handCursor()
        .buttonStyle(.plainHand)
    }


    /// Grid card text: bold "N. Title" (1 line) + Overview (lineLimit(3)) in a fixed-height area, so all cards match.
    func episodeGridText(_ ep: Item) -> some View {
        let num: String = ep.IndexNumber.map { "\($0). " } ?? ""
        // The grid card always shows the short description (owner: it is the point of this card)
        let overview: String = (ep.Overview ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return VStack(alignment: .leading, spacing: Glass3DTokens.Space.xs) {
            Text(num + ep.Name).cvFont(14, weight: .semibold).foregroundColor(Glass3DTokens.Grey.primary).lineLimit(1)
            ZStack(alignment: .topLeading) {
                // Invisible 3 lines reserve the description's height whether or not there is an Overview
                Text("A\nA\nA").cvFont(12, weight: .regular).lineLimit(3).hidden().accessibilityHidden(true)
                if !overview.isEmpty {
                    Text(overview).cvFont(12, weight: .regular).foregroundColor(Glass3DTokens.Grey.secondary)
                        .lineLimit(3).truncationMode(.tail).multilineTextAlignment(.leading)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    var boxGrid: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: Glass3DTokens.Space.l)], spacing: 18) {
            ForEach(model.kids) { ClassicPosterCard(item: $0) }
        }.padding(.horizontal, Glass3DTokens.Space.pageWide).livingCardGroup()
    }

    @AppStorage("castSize") private var castSize = "normal"
    @ViewBuilder var castSection: some View {
        // Beta 4: two rows — crew (Director(s), then Writers), then Cast (Glass3DCastCrewRows.swift)
        // Collections: everyone across the films, each once, with their film count (CollectionTextBlock, beta 6)
        let rows: DetailCrew.Rows = item.isBox && !model.collectionFilms.isEmpty
            ? DetailCrew.split(collection: CollectionTextBlock.castEntries(model.collectionFilms))
            : DetailCrew.split(model.full?.People ?? [])
        if !rows.isEmpty {
            VStack(alignment: .leading, spacing: Glass3DTokens.Space.m) {
                Glass3DRowHeading(title: "Cast & Crew").padding(.horizontal, Glass3DTokens.Space.pageWide)
                CastCrewRows(rows: rows)
            }
        }
    }

    /// "About": one clear-glass card about as wide as 4 cast cards, left-aligned like the cast row: a key-facts line,
    /// a plain two-column list (every audio/subtitle track), the link pills and a hidden-by-default file path.
    @ViewBuilder var aboutSection: some View {
        if let f = model.full {
            let added = classicParseDate(f.DateCreated)
            let tctx = traktContext(f)
            let links: [(String, URL)] = TraktLink.withTrakt((f.ExternalUrls ?? []).compactMap { l in
                guard let n = l.Name, let u = SafeLink.url(l.Url) else { return nil }
                return (n, u)
            }, ids: tctx.ids, kind: tctx.kind)   // Jellyfin sends no Trakt link: add one (owner)
            let s = model.src
            let streams = s?.MediaStreams ?? []
            let facts = AboutCard.keyFacts(video: streams.first { $0.`Type` == "Video" },
                                           audio: streams.filter { $0.`Type` == "Audio" },
                                           runTimeTicks: f.RunTimeTicks, size: s?.Size)
            let rows = AboutCard.rows(streams: streams, container: s?.Container, size: s?.Size, added: added,
                                      hasFile: s != nil, genres: f.Genres ?? [], studios: (f.Studios ?? []).map { $0.Name })
            if !facts.isEmpty || !rows.isEmpty || !links.isEmpty {
                VStack(alignment: .leading, spacing: Glass3DTokens.Space.m) {
                    Glass3DRowHeading(title: "About")
                    AboutCardContent(facts: facts, rows: rows, links: links, path: s?.Path,
                                     trakt: tctx, seriesIds: { [emby, item] in
                                         guard let sid = item.SeriesId else { return nil }
                                         return await emby.full(sid)?.ProviderIds })
                        // Frosted glass over the film's own blurred backdrop (owner), on the level-2 card
                        .frostedAboutCard(backdropId: item.backdropId ?? item.Id)
                        .frame(maxWidth: AboutCard.cardWidth(castCardWidth: CastTile.width(castSize)), alignment: .leading)
                }
                .padding(.horizontal, Glass3DTokens.Space.pageWide).frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    /// The page's item for the Trakt pill (TraktLink): its ids, kind, title/year and episode numbers.
    func traktContext(_ f: Full) -> TraktLink.Context {
        var ids = TraktLink.ids(f.ProviderIds)
        if ids.isEmpty { ids = TraktLink.ids(item.ProviderIds) }
        return TraktLink.Context(kind: TraktLink.kind(type: item.`Type` ?? f.`Type`, parsed: nil), ids: ids,
                                 title: item.isEpisode ? (item.SeriesName ?? item.Name) : item.Name,
                                 year: item.ProductionYear, season: item.ParentIndexNumber, episode: item.IndexNumber,
                                 seriesId: item.SeriesId)
    }

    /// "Included In": the collections this title belongs to; a click opens the collection's page.
    @ViewBuilder var includedInSection: some View {
        if !model.includedIn.isEmpty {
            VStack(alignment: .leading, spacing: Glass3DTokens.Space.m) {
                SectionHeader(title: "Included In", style: .page).padding(.horizontal, Glass3DTokens.Space.pageWide)
                ArrowScrollRow(ids: Array(model.includedIn.indices), itemWidth: 150, spacing: Glass3DTokens.Space.l) { ClassicPosterCard(item: model.includedIn[$0]) }.livingCardGroup()
            }
        }
    }

    @ViewBuilder var similarSection: some View {
        if !model.similar.isEmpty {
            VStack(alignment: .leading, spacing: Glass3DTokens.Space.m) {
                HStack {
                    SectionHeader(title: "More Like This", style: .page)
                    Spacer()
                    similarLayoutToggle
                }.padding(.horizontal, Glass3DTokens.Space.pageWide)
                // Extra space below, and the header kept in front: a hovered poster grows a little (hover lift)
                // and could otherwise cover the view buttons and swallow their clicks
                .padding(.bottom, Glass3DTokens.Space.l).zIndex(1)
                if similarLayout == "grid" {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: Glass3DTokens.Space.moreLikeThis)], alignment: .leading, spacing: Glass3DTokens.Space.moreLikeThis) {
                        ForEach(model.similar) { ClassicPosterCard(item: $0) }
                    }.padding(.horizontal, Glass3DTokens.Space.pageWide).livingCardGroup()
                } else if similarLayout == "list" {
                    LazyVStack(spacing: Glass3DTokens.Space.moreLikeThis) { ForEach(model.similar) { Glass3DListRow(item: $0) } }.padding(.horizontal, Glass3DTokens.Space.pageWide)
                } else {
                    ArrowScrollRow(ids: Array(model.similar.indices), itemWidth: 150, spacing: Glass3DTokens.Space.moreLikeThis) { ClassicPosterCard(item: model.similar[$0]) }.livingCardGroup()
                }
            }
        }
    }

    var similarLayoutToggle: some View {
        HStack(spacing: 0) {
            ForEach([("row", "rectangle.split.3x1"), ("grid", "square.grid.2x2"), ("list", "list.bullet")], id: \.0) { m in
                Button { similarLayout = m.0 } label: {
                    // Glossy icon, as the top bar's lettering
                    Text3D(image: Image(systemName: m.1), size: 15)
                        .opacity(similarLayout == m.0 ? 1 : 0.6)
                        .frame(width: 36, height: 36)
                        .classicSelectedPill(similarLayout == m.0)
                        .modifier(SectionHoverGlow(on: !(similarLayout == m.0)))   // accent glow on hover, as the top bar
                        .clipShape(Capsule())
                        .contentShape(Rectangle())
                }.buttonStyle(.plainHand).helpLabel(m.0 == "row" ? "Row view" : m.0 == "grid" ? "Grid view" : "List view")
            }
        }.padding(Glass3DTokens.Space.xs).frame(height: 44).classicClearGlass()
    }
}

extension ClassicDetailView {
    /// The Subtitles picker's lines, saying where each comes from ("Romanian · SRT (file)").
    static func subtitleChoices(_ subs: [MStream]) -> [(Int, String)] {
        Array(zip(subs.map(\.Index), Glass3DTrackLabel.sourcedSubtitles(subs)))
    }
}

/// Detail pages, layered depth (UI polish round 2): backdrop → fades → the info on a level-3 glass panel → the
/// buttons. The panel only adds a surface around the text; it never changes the buttons' sizes.
struct DetailInfoPanel: ViewModifier {
    /// The height every button in the row shares (Play, Resume, ♡, ✓, ★, ⋯)
    static let buttonHeight: CGFloat = 44
    func body(content: Content) -> some View {
        content   // no glass panel behind the info: the owner wants the text straight on the backdrop (as before round 2)
    }
}




/// '▤ Season 30 ⌄': every season of the show in a menu (✓ on the shown one), the glass pill of the other dropdowns.
struct SeasonPickerMenu: View {
    let seasons: [Int]
    let title: (Int) -> String
    let selected: Int
    let select: (Int) -> Void
    var body: some View {
        Menu {
            ForEach(seasons, id: \.self) { n in
                Toggle(title(n), isOn: Binding(get: { selected == n }, set: { if $0 { select(n) } }))
            }
        } label: {
            HStack(spacing: Glass3DTokens.Space.s) {
                Image(systemName: "rectangle.stack").cvFont(12, weight: .semibold)
                Text(title(selected)).cvFont(13, weight: .semibold)
                Image(systemName: "chevron.down").cvFont(10, weight: .bold).opacity(0.8)
            }
            .padding(.horizontal, Glass3DTokens.Space.m).frame(height: 32)
            .modifier(ClassicClearGlass(shape: Capsule()))
            .contentShape(Capsule())
        }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
        .helpLabel("Choose a season")
    }
}

/// Reloads the episodes' watch state when a playback ends, so rings and Resume match Continue Watching (owner).
struct RefreshAfterPlayback: ViewModifier {
    let action: () async -> Void
    @ObservedObject private var playback = PlaybackFlag.shared
    func body(content: Content) -> some View {
        content.onChange(of: playback.active) { _, on in
            if !on { Task { await action() } }
        }
    }
}

/// Dark level-2 glass back panel (glassCard look) around a series-page grid episode card; a no-op elsewhere.
struct EpisodeGridPanel: ViewModifier {
    let active: Bool
    @State private var hover = false
    @AppStorage("accent") private var accentName = "red"
    func body(content: Content) -> some View {
        if active {
            // Same card as before, only with the bigger rounded corners of the owner's example; on hover the card
            // itself lights up (accent edge) and keeps its size — the picture zooms inside its frame (owner)
            // The lit edge: 2 pt, drawn 1 pt inside the card and above the glass (its own layer), with a little room
            // around the card, so no edge of it can be clipped (it was cut on the left on macOS 27; owner)
            content.glassCard(padding: Glass3DTokens.Space.s, radius: Glass3DTokens.Radius.hero, level: 2)
                .overlay {
                    RoundedRectangle(cornerRadius: Glass3DTokens.Radius.hero - 1, style: .continuous)
                        .inset(by: 1)
                        .stroke(Theme.accent(accentName).opacity(hover ? 0.85 : 0), lineWidth: 2)
                        .compositingGroup()
                        .allowsHitTesting(false)
                }
                .padding(Glass3DTokens.Space.edgeRoom)
                .onHover { hover = $0 }
                .animation(Glass3DTokens.Motion.fast, value: hover)
        } else {
            content
        }
    }
}
