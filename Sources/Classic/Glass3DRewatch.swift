import Foundation

/// The ⋯ menu's Watch section (Rewatch series… / Rewatch collection…, Mark whole series / all films unwatched or watched).
/// Texts and requests: Sources/Shared/Rewatch.swift. Rewatch and the unwatched marks never call Trakt.
@MainActor
enum RewatchActions {
    static func run(_ e: Rewatch.Entry, item: Item, emby: Emby) {
        Task {
            if item.isBox { await collection(e, item: item, emby: emby) } else { await series(e, item: item, emby: emby) }
        }
    }

    private static func series(_ e: Rewatch.Entry, item: Item, emby: Emby) async {
        if e == .markWatched {   // same as the page's ✓ on the show
            await emby.setPlayed(item.id, true, name: item.Name)
            return
        }
        let eps = await emby.episodes(item.id)
        guard !eps.isEmpty else { emby.toast = BadgeRollback.failureToast; return }
        let c = e == .rewatch ? Rewatch.seriesConfirm(name: item.Name, episodes: eps)
                              : Rewatch.markUnwatchedConfirm(name: item.Name, episodes: eps)
        guard await GlassMessage.confirm(c.title, c.text, confirm: c.button) else { return }
        let ok = await emby.markSeriesUnwatched(item.id, episodes: eps)
        guard ok else { return }
        guard e == .rewatch else {
            emby.toast = Emby.Toast(text: "Marked \u{201C}\(item.Name)\u{201D} as unwatched", icon: "circle")
            return
        }
        guard let first = Rewatch.firstEpisode(eps) else { return }
        DebugLog.write("rewatch: series starts at \(Rewatch.code(first))")
        emby.playing = PlayRequest(item: first, start: 0)
    }

    private static func collection(_ e: Rewatch.Entry, item: Item, emby: Emby) async {
        if e == .markWatched || e == .markUnwatched {   // same as the page's ✓ on the collection
            await emby.setCollectionPlayed(item.id, e == .markWatched, name: item.Name)
            return
        }
        let films = CollectionWatched.films(await emby.children(item.id))
        guard !films.isEmpty else { emby.toast = BadgeRollback.failureToast; return }
        if e == .playFromStart {   // collection mode from film 1, watched state untouched
            guard let q = CollectionPlay.queue(collection: item, films: films, start: 0) else { return }
            DebugLog.write("collection: play from the beginning (\(films.count) films)")
            emby.playCollection(q, start: 0)
            return
        }
        let c = Rewatch.collectionConfirm(name: item.Name, films: films.count)
        guard await GlassMessage.confirm(c.title, c.text, confirm: c.button) else { return }
        // name: nil = no Trakt call (a rewatch doesn't touch Trakt)
        guard await emby.setCollectionPlayed(item.id, false, name: nil) else { return }
        guard let q = CollectionPlay.queue(collection: item, films: films, start: 0) else { return }
        DebugLog.write("rewatch: collection starts at film 1 of \(films.count)")
        emby.playCollection(q, start: 0)
    }
}
