import Foundation

/// "Play collection" (a BoxSet's films one after another). Collection mode exists ONLY when it was started with
/// the collection page's Play collection / Resume <film> buttons: the PlayRequest then carries this queue. A film
/// played the usual way has no queue and behaves exactly as before (no Up next film card, no Collection panel).
struct CollectionQueue: Equatable {
    let id: String
    let name: String
    /// Every film of the collection, in the server's order (none skipped, watched ones included)
    let items: [Item]
    var index: Int

    var current: Item? { items.indices.contains(index) ? items[index] : nil }
    var ids: [String] { items.map(\.Id) }

    /// The same queue, now at `film` (nil if the film isn't in it).
    func at(_ film: Item) -> CollectionQueue? {
        guard let i = items.firstIndex(where: { $0.Id == film.Id }) else { return nil }
        var q = self; q.index = i; return q
    }
}

enum CollectionPlay {
    /// Play collection: every film in the server's order, starting at film 1.
    static func queue(collection: Item, films: [Item], start: Int = 0) -> CollectionQueue? {
        guard !films.isEmpty else { return nil }
        return CollectionQueue(id: collection.Id, name: collection.Name, items: films,
                               index: min(max(0, start), films.count - 1))
    }

    /// The film in progress (a saved position, not watched), for the "Resume <film>" button: the first one in order.
    static func resumeIndex(films: [Item], position: (Item) -> Double, played: (Item) -> Bool) -> Int? {
        films.firstIndex { position($0) > 0 && !played($0) }
    }

    /// Where Play collection starts (owner): the first unwatched film after the last watched one, so a rewatch
    /// goes on with the next film. Nothing watched, or everything watched → film 1.
    static func continueIndex(films: [Item], played: (Item) -> Bool) -> Int {
        guard let last = films.lastIndex(where: played) else { return 0 }
        return films[(last + 1)...].firstIndex { !played($0) } ?? 0
    }

    /// Play collection's tooltip: where it starts.
    static func playTip(films: [Item], start: Int) -> String {
        start > 0 && films.indices.contains(start) ? "Continues with \(films[start].Name)" : "Plays every film from the first"
    }

    /// Which film the collection's card deck opens on (owner): the one in progress (the film Resume continues),
    /// else the first unwatched, else the first.
    static func deckStart(movies: [Item], resumeId: String?, played: (Item) -> Bool) -> Int {
        if let id = resumeId, let i = movies.firstIndex(where: { $0.id == id }) { return i }
        return continueIndex(films: movies, played: played)   // the film Play collection starts with
    }

    /// "Resume The Two Towers (1:12:30)"
    static func resumeLabel(_ film: Item, position: Double) -> String {
        "Resume \(film.Name) (\(clock(position)))"
    }

    nonisolated static func clock(_ t: Double) -> String {
        let s = max(0, Int(t)), h = s / 3600, m = (s % 3600) / 60, sec = s % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, sec) : String(format: "%d:%02d", m, sec)
    }

    /// Fallback lead bounds: 8 % of the film, at least 5 min and at most 12 min before the end.
    nonisolated static let fallbackLead: Double = 300
    nonisolated static let fallbackLeadMax: Double = 720
    nonisolated static let fallbackLeadShare: Double = 0.08

    /// Seconds before the end the Up next card appears without any credits hint: clamp(8 % of the film, 5–12 min).
    nonisolated static func fallbackLead(duration: Double) -> Double {
        min(max(duration * fallbackLeadShare, fallbackLead), fallbackLeadMax)
    }

    /// Chapter names that mean "the credits start here" (lower-cased, accents folded; matched as substrings).
    nonisolated static let creditsNames = ["credits", "end credits", "closing credits", "generique", "abspann", "generic"]

    nonisolated static func isCreditsName(_ name: String?) -> Bool {
        guard let n = name?.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil).lowercased(),
              !n.isEmpty else { return false }
        return creditsNames.contains { n.contains($0) }
    }

    /// Where the credits start and why (for the debug log).
    enum CreditsSource: Equatable {
        case marker, namedChapter(String), lastChapter, fallback(Double)
    }

    struct Credits: Equatable { let start: Double; let source: CreditsSource }

    /// Where the credits start, in priority order (owner, beta 13):
    /// 1) the server's credits marker (Jellyfin Outro segment / Emby CreditsStart chapter marker), inside the film;
    /// 2) the FIRST chapter named like credits ("End Credits", "Générique"…) in the last 25 % (not a later "Post-credits");
    /// 3) the LAST chapter when it starts in the final 15 % and isn't the only chapter;
    /// 4) clamp(8 % of the film, 5 min, 12 min) before the end. Never earlier than half the film.
    nonisolated static func credits(marker: Double?, chapters: [Chapter] = [], duration: Double) -> Credits {
        guard duration > 0 else { return Credits(start: .infinity, source: .fallback(0)) }
        let half = duration / 2
        if let m = marker, m > 0, m < duration { return Credits(start: m, source: .marker) }
        let real = chapters.filter { !$0.isMarker }.sorted { $0.start < $1.start }
        if let c = real.first(where: { isCreditsName($0.Name) && $0.start >= duration * 0.75 && $0.start < duration }) {
            return Credits(start: c.start, source: .namedChapter(c.Name ?? ""))
        }
        if real.count > 1, let last = real.last, last.start >= duration * 0.85, last.start < duration {
            return Credits(start: last.start, source: .lastChapter)
        }
        let lead = fallbackLead(duration: duration)
        return Credits(start: max(duration - lead, half), source: .fallback(lead))
    }

    nonisolated static func creditsStart(marker: Double?, chapters: [Chapter] = [], duration: Double) -> Double {
        credits(marker: marker, chapters: chapters, duration: duration).start
    }

    /// The debug-log line for a collection film's Up next start.
    nonisolated static func upNextLogLine(marker: Double?, chapters: [Chapter] = [], duration: Double) -> String {
        let c = credits(marker: marker, chapters: chapters, duration: duration)
        switch c.source {
        case .marker: return "up next (collection): credits marker at \(Int(c.start))s"
        case .namedChapter(let n): return "up next (collection): chapter \"\(n)\" at \(Int(c.start))s"
        case .lastChapter: return "up next (collection): last chapter at \(Int(c.start))s"
        case .fallback: return "up next (collection): fallback \(Int(duration - c.start)) s before end"
        }
    }

    /// The Up next card in collection mode: from the credits to the very end, when there's a next film.
    nonisolated static func showUpNext(hasNext: Bool, cancelled: Bool, time: Double, duration: Double, marker: Double?,
                                       chapters: [Chapter] = []) -> Bool {
        guard hasNext, !cancelled, duration > 120 else { return false }
        return time >= creditsStart(marker: marker, chapters: chapters, duration: duration) && time < duration - 0.5
    }

    /// "Up next · film 2 of 3"
    nonisolated static func cardHeading(nextIndex: Int, count: Int) -> String { "Up next · film \(nextIndex + 1) of \(count)" }

    /// "The Two Towers (2002)"
    nonisolated static func filmTitle(_ it: Item) -> String {
        it.ProductionYear.map { "\(it.Name) (\($0))" } ?? it.Name
    }

    /// The collection a SyncPlay group plays: the queue started here, when the group's playlist is exactly it.
    @MainActor static var groupQueue: CollectionQueue?

    /// Watch together on a collection page (beta 16): Jellyfin with SyncPlay, a BoxSet with at least one
    /// playable film loaded. Films and episodes keep their own rule (item.playable).
    nonisolated static func watchTogetherShown(isJellyfin: Bool, syncPlay: Bool, item: Item?, films: [Item]) -> Bool {
        guard isJellyfin, syncPlay, let item else { return false }
        if item.isBox { return films.contains { $0.playable } }
        return item.playable
    }

    /// The queue a group started from the collection page plays: the films at the Resume film and its position
    /// (exactly what the Resume button plays), else film 1 from the start. Seconds; nil = no films.
    static func groupStart(collection: Item, films: [Item], position: (Item) -> Double) -> (queue: CollectionQueue, start: Double)? {
        let playable = films.filter { $0.playable }
        let i = resumeIndex(films: playable, position: position, played: { _ in false })
        guard let q = queue(collection: collection, films: playable, start: i ?? 0) else { return nil }
        return (q, i.map { position(playable[$0]) } ?? 0)
    }

    nonisolated static func groupCollection(_ q: CollectionQueue?, playlist: [String], itemId: String) -> CollectionQueue? {
        guard let q, q.ids == playlist, let i = q.items.firstIndex(where: { $0.Id == itemId }) else { return nil }
        var r = q; r.index = i; return r
    }
}

/// Jellyfin 10.10+: the item's media segments (Intro, Outro…).
struct MediaSegmentList: Decodable {
    struct Segment: Decodable { let `Type`: String?; let StartTicks: Int64? }
    let Items: [Segment]?

    /// The start of the "Outro" (credits) segment, in seconds.
    var outroStart: Double? {
        (Items ?? []).first { ($0.`Type` ?? "").lowercased() == "outro" }
            .flatMap { $0.StartTicks }.map { Double($0) / 10_000_000 }
    }
}

extension Emby {
    /// Jellyfin's credits marker (MediaSegments "Outro"); nil on Emby (its markers come with the chapters) or
    /// when the server has none.
    func creditsSegment(_ itemId: String) async -> Double? {
        guard isJellyfin else { return nil }
        let r: MediaSegmentList? = try? await get("/MediaSegments/\(itemId)", ["includeSegmentTypes": "Outro"])
        return r?.outroStart
    }

    /// Play collection / Resume <film>: plays the queue at its index (a group gets the whole queue).
    func playCollection(_ q: CollectionQueue, start: Double) {
        guard let film = q.current else { return }
        if syncPlay.group.isInGroup {
            CollectionPlay.groupQueue = q
            syncPlay.group.playQueue(q.ids, index: q.index, startTicks: Int64(start * 10_000_000))
            return
        }
        let qual = UserDefaults.standard.integer(forKey: "defaultQuality")
        playing = PlayRequest(item: film, maxBitrate: qual > 0 ? qual : nil, start: start > 0 ? start : nil, collection: q)
    }
}

@MainActor
extension PlayerUIModel {
    /// Takes the request's collection queue (collection mode), before the list loads.
    func adopt(_ req: PlayRequest) { collection = req.collection }

    var inCollection: Bool { collection != nil }

    /// Loads the credits marker of a film played in collection mode (Jellyfin; Emby's comes with the chapters).
    func loadCredits(_ emby: Emby, _ item: Item) async {
        guard collection != nil else { return }
        creditsMarker = await emby.creditsSegment(item.Id)
    }

    /// The Up next card's first line.
    func upNextHeading(_ next: Item) -> String {
        guard let c = collection, let i = c.items.firstIndex(where: { $0.Id == next.Id }) else { return "Up next" }
        return CollectionPlay.cardHeading(nextIndex: i, count: c.items.count)
    }

    /// The Up next card's title: "S1:E2 · Name", or a film's "Name (year)".
    func upNextTitle(_ next: Item) -> String {
        collection != nil ? CollectionPlay.filmTitle(next)
            : "S\(next.ParentIndexNumber ?? 0):E\(next.IndexNumber ?? 0) · \(next.Name)"
    }

    /// The card's picture: a wide still for an episode, the film's backdrop in a collection.
    func upNextImage(_ emby: Emby, _ next: Item) -> URL? {
        collection != nil ? emby.image(next.backdropId ?? next.Id, (next.backdropId != nil ? "Backdrop" : "Primary"), width: 400)
            : emby.image(next.Id, "Primary", width: 400, plain: true)
    }

    var listTitle: String { collection != nil ? "Collection" : "Episodes" }
    var listHelp: String { collection != nil ? "Collection (E)" : "Episodes (E)" }

    /// The next film / episode request keeps the collection queue (still in collection mode).
    func queue(for next: Item) -> CollectionQueue? { collection?.at(next) }
}
