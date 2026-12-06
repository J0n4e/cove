import Foundation

/// The About card's Trakt pill. The media server's Trakt link (`https://trakt.tv/search/tmdb/603?id_type=movie`)
/// stopped working when Trakt moved to app.trakt.tv: those search pages answer "Nothingness" (404). On click Cove
/// asks Trakt's API for the title's slug and opens its real page (app.trakt.tv/movies/<slug>,
/// /shows/<slug>, /shows/<slug>/seasons/<S>/episodes/<E>). Without a Client ID, or when Trakt doesn't answer
/// within 4 seconds, it opens Trakt's search for the title instead. The old /search/<provider>/ link is never opened.
enum TraktLink {
    static let web = "https://app.trakt.tv"

    /// What the server's Trakt link points at.
    struct Parsed: Equatable {
        let provider: String   // "imdb", "tmdb", "tvdb"
        let id: String
        let type: String?      // "movie", "show", "episode" (id_type), nil when missing
    }

    /// Everything known about the page's item, to find it on Trakt.
    struct Context: Equatable {
        var kind: String                 // "movie", "show" or "episode"
        var ids: [String: String]        // the item's own ids ("imdb", "tmdb", "tvdb")
        var title: String
        var year: Int?
        var season: Int?
        var episode: Int?
        var seriesId: String?            // episode: the show's server id, to look up the show's ids
    }

    /// The About card's links plus a Trakt pill when the server sent none (Jellyfin has no Trakt link; Emby's
    /// comes from its Trakt plugin). Built from the item's own ids; a click resolves the real page (`resolve`).
    static func withTrakt(_ links: [(String, URL)], ids: [String: String], kind: String) -> [(String, URL)] {
        if links.contains(where: { isTrakt(name: $0.0, url: $0.1) }) { return links }
        guard let best = preferredId(ids) else { return links }
        let type = kind == "movie" ? "movie" : kind == "episode" ? "episode" : "show"
        guard let u = URL(string: "https://trakt.tv/search/\(best.provider)/\(best.id)?id_type=\(type)") else { return links }
        return links + [("Trakt", u)]
    }

    /// True for a link to Trakt (by name or host).
    static func isTrakt(name: String, url: URL) -> Bool {
        if name.lowercased() == "trakt" { return true }
        let h = url.host?.lowercased() ?? ""
        return h == "trakt.tv" || h.hasSuffix(".trakt.tv")
    }

    /// `https://trakt.tv/search/tmdb/603?id_type=movie` → (tmdb, 603, movie). nil for anything else.
    static func parse(_ url: URL) -> Parsed? {
        let h = url.host?.lowercased() ?? ""
        guard h == "trakt.tv" || h.hasSuffix(".trakt.tv") else { return nil }
        let parts = url.path.split(separator: "/").map(String.init)
        guard parts.count >= 3, parts[0].lowercased() == "search" else { return nil }
        let provider = parts[1].lowercased()
        guard ["imdb", "tmdb", "tvdb"].contains(provider), !parts[2].isEmpty else { return nil }
        let type = URLComponents(url: url, resolvingAgainstBaseURL: false)?
            .queryItems?.first { $0.name == "id_type" }?.value?.lowercased()
        return Parsed(provider: provider, id: parts[2], type: (type?.isEmpty ?? true) ? nil : type)
    }

    /// Lower-case provider ids from the server's ProviderIds ("Imdb" → "imdb"), empty values dropped.
    static func ids(_ providerIds: [String: String]?) -> [String: String] {
        var r: [String: String] = [:]
        for (k, v) in providerIds ?? [:] {
            let k = k.lowercased(), v = v.trimmingCharacters(in: .whitespaces)
            if ["imdb", "tmdb", "tvdb"].contains(k), !v.isEmpty { r[k] = v }
        }
        return r
    }

    /// The id to search Trakt by: IMDb first, then TMDB, then TVDB.
    static func preferredId(_ ids: [String: String]) -> (provider: String, id: String)? {
        for p in ["imdb", "tmdb", "tvdb"] { if let v = ids[p], !v.isEmpty { return (p, v) } }
        return nil
    }

    /// Trakt API path that finds a movie or show by an external id.
    static func apiPath(provider: String, id: String, type: String) -> String {
        let e = id.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed.subtracting(CharacterSet(charactersIn: "/"))) ?? id
        return "/search/\(provider)/\(e)?type=\(type)"
    }

    /// The slug from a /search/{provider}/{id} answer (first result of that type).
    static func slug(from data: Data, type: String) -> String? {
        guard let arr = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { return nil }
        for r in arr {
            if let m = r[type] as? [String: Any], let ids = m["ids"] as? [String: Any],
               let s = ids["slug"] as? String, !s.isEmpty { return s }
        }
        return nil
    }

    /// The Trakt page for a slug: a movie, a show, or an episode of a show (when season and episode are known).
    static func pageURL(kind: String, slug: String, season: Int? = nil, episode: Int? = nil) -> URL? {
        let s = slug.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed.subtracting(CharacterSet(charactersIn: "/"))) ?? slug
        switch kind {
        case "movie": return URL(string: "\(web)/movies/\(s)")
        case "episode":
            if let se = season, let ep = episode { return URL(string: "\(web)/shows/\(s)/seasons/\(se)/episodes/\(ep)") }
            return URL(string: "\(web)/shows/\(s)")
        default: return URL(string: "\(web)/shows/\(s)")
        }
    }

    /// Trakt's search page, by IMDb id when there is one, else by title and year.
    static func searchURL(imdb: String?, title: String, year: Int?) -> URL {
        let q: String
        if let i = imdb, !i.isEmpty { q = i }
        else { q = [title, year.map(String.init)].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " ") }
        // Strict encoding: only unreserved characters stay ("&", "+", "=" would change the query's meaning)
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~")
        let e = q.addingPercentEncoding(withAllowedCharacters: allowed) ?? ""
        return URL(string: "\(web)/search?query=\(e)")!
    }

    /// The kind of the page's item from the server's Type ("Movie", "Series", "Episode").
    static func kind(type: String?, parsed: Parsed?) -> String {
        switch type {
        case "Movie": return "movie"
        case "Series", "Season": return "show"
        case "Episode": return "episode"
        default:
            switch parsed?.type { case "show": return "show"; case "episode": return "episode"; default: return "movie" }
        }
    }

    // MARK: - Resolving (network)

    /// Slugs found this session, by "type:provider:id".
    @MainActor private static var cache: [String: String] = [:]

    /// The page to open for a click on the Trakt pill. Never the server's own /search/<provider>/ link.
    @MainActor
    static func resolve(_ link: URL, context c: Context, seriesIds: @escaping () async -> [String: String]?) async -> URL {
        let parsed = parse(link)
        var own = c.ids
        if own.isEmpty, let p = parsed { own[p.provider] = p.id }
        let fallback = searchURL(imdb: own["imdb"], title: c.title, year: c.year)
        let clientId = Trakt.shared.clientId
        guard !clientId.isEmpty else {
            DebugLog.write("trakt link: search (no Client ID)")
            return fallback
        }
        // An episode opens under its show: look the show up by the show's ids
        let type = c.kind == "movie" ? "movie" : "show"
        var lookup = own
        if c.kind == "episode" {
            lookup = ids(await seriesIds())
            if lookup.isEmpty {
                DebugLog.write("trakt link: search (no show ids)")
                return fallback
            }
        }
        guard let best = preferredId(lookup) else {
            DebugLog.write("trakt link: search (no ids)")
            return fallback
        }
        let provider = best.provider, id = best.id
        let key = "\(type):\(provider):\(id)"
        if let s = cache[key], let u = pageURL(kind: c.kind, slug: s, season: c.season, episode: c.episode) {
            DebugLog.write("trakt link: cached slug (\(provider))")
            return u
        }
        var r = URLRequest(url: Trakt.url(apiPath(provider: provider, id: id, type: type)), timeoutInterval: 4)
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        r.setValue("2", forHTTPHeaderField: "trakt-api-version")
        r.setValue(clientId, forHTTPHeaderField: "trakt-api-key")
        r.setValue("Cove", forHTTPHeaderField: "User-Agent")
        do {
            let (data, resp) = try await URLSession.shared.data(for: r)
            let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
            if (200..<300).contains(status), let s = slug(from: data, type: type),
               let u = pageURL(kind: c.kind, slug: s, season: c.season, episode: c.episode) {
                cache[key] = s
                DebugLog.write("trakt link: api slug (\(provider))")
                return u
            }
            DebugLog.write("trakt link: search (api status \(status), no slug)")
        } catch {
            DebugLog.write("trakt link: search (api error \((error as NSError).code))")
        }
        return fallback
    }
}
