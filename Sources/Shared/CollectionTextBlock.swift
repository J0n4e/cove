import Foundation

// Collection (BoxSet) detail page info block (owner, v1.20.5 beta 6): the same chips / rating line / credits line /
// Cast & Crew grouping as movie pages (DetailTextBlock), but worked out across the collection's films.
// Pure logic, unit tested (CollectionTextBlockTests); the films come from DetailSource.collectionFilms.

/// One film of a collection with the fields the info block needs (one request with Fields=People,Genres,…).
struct CollectionFilm: Decodable, Identifiable {
    let Id: String
    let Name: String
    var ProductionYear: Int? = nil
    var OfficialRating: String? = nil
    var RunTimeTicks: Int64? = nil
    var CommunityRating: Double? = nil
    var Genres: [String]? = nil
    var People: [Full.Person]? = nil
    var id: String { Id }
}

enum CollectionTextBlock {
    static let maxDirectors = 4
    static let maxWriters = 3
    static let maxGenres = 3
    static let maxCast = 20

    // MARK: Chips

    /// "2001–2011", "PG-13", "8 FILMS", "19H 39M", "FANTASY" — missing ones left out.
    static func chips(_ films: [CollectionFilm]) -> [String] {
        guard !films.isEmpty else { return [] }
        var out: [String] = []
        if let y = yearRange(films) { out.append(y) }
        if let r = mostCommon(films.compactMap { clean($0.OfficialRating) }) { out.append(r) }
        out.append("\(films.count) " + (films.count == 1 ? "Film" : "Films"))
        if let t = DetailTextBlock.runtime(totalTicks(films)) { out.append(t) }
        if let g = genres(films).first { out.append(g) }
        return out.map { $0.uppercased() }
    }

    /// Lowest–highest production year ("2001–2011"; one year alone when all are the same).
    static func yearRange(_ films: [CollectionFilm]) -> String? {
        let years = films.compactMap(\.ProductionYear).filter { $0 > 0 }
        guard let lo = years.min(), let hi = years.max() else { return nil }
        return lo == hi ? String(lo) : "\(lo)–\(hi)"
    }

    static func totalTicks(_ films: [CollectionFilm]) -> Int64? {
        let sum = films.compactMap(\.RunTimeTicks).filter { $0 > 0 }.reduce(Int64(0), +)
        return sum > 0 ? sum : nil
    }

    // MARK: Rating line

    /// The average community rating of the rated films and how many films it covers (nil when none is rated).
    static func averageRating(_ films: [CollectionFilm]) -> (value: Double, count: Int)? {
        let r = films.compactMap(\.CommunityRating).filter { $0 > 0 }
        guard !r.isEmpty else { return nil }
        let avg = r.reduce(0, +) / Double(r.count)
        return ((avg * 10).rounded() / 10, r.count)
    }

    /// "Average of 8 films" (the grey text after the rating).
    static func averageNote(count: Int) -> String {
        "Average of \(count) " + (count == 1 ? "film" : "films")
    }

    // MARK: Credits line

    /// "Directed by A, B, C, D · Written by E, F · Fantasy · Adventure": people with the most films first.
    static func credits(_ films: [CollectionFilm]) -> [DetailTextBlock.CreditPart] {
        let people = aggregate(films.map { $0.People ?? [] })
        let d = people.filter { $0.group == .directors }.prefix(maxDirectors).map(\.name)
        let w = people.filter { $0.group == .writers }.prefix(maxWriters).map(\.name)
        var out: [DetailTextBlock.CreditPart] = []
        if !d.isEmpty { out.append(.people(lead: "Directed by ", names: d.joined(separator: ", "))) }
        if !w.isEmpty { out.append(.people(lead: "Written by ", names: w.joined(separator: ", "))) }
        let g = genres(films).prefix(maxGenres)
        if !g.isEmpty { out.append(.plain(g.joined(separator: " · "))) }
        return out
    }

    /// Genres by how many films have them, ties in first-seen order.
    static func genres(_ films: [CollectionFilm]) -> [String] {
        ranked(films.map { unique(($0.Genres ?? []).compactMap(clean)) })
    }

    // MARK: Cast & Crew across the films

    struct Aggregated: Equatable {
        let id: String
        let name: String
        let group: DetailTextBlock.CastGroup
        /// Films this person is in (in this group)
        let films: Int
        /// The character (cast) most often played, first seen on a tie
        let role: String?
        /// Best billing position over the films (lower = earlier)
        let billing: Int
    }

    /// Every person once per group (a director who also wrote shows only under Director; an actor who also directed
    /// shows under Director), counted over the films, ordered by number of films, then billing.
    static func aggregate(_ perFilm: [[Full.Person]]) -> [Aggregated] {
        struct Acc { var name: String; var films = Set<Int>(); var roles: [String] = []; var billing = Int.max; var order: Int }
        var acc: [DetailTextBlock.CastGroup: [String: Acc]] = [:]
        var order = 0
        for (f, people) in perFilm.enumerated() {
            for (i, p) in people.enumerated() {
                let g = group(p.`Type`)
                var a = acc[g]?[p.Id] ?? Acc(name: p.Name, order: order)
                if acc[g]?[p.Id] == nil { order += 1 }
                a.films.insert(f)
                if let r = clean(p.Role), g == .cast { a.roles.append(r) }
                a.billing = min(a.billing, i)
                acc[g, default: [:]][p.Id] = a
            }
        }
        var seen = Set<String>()
        var out: [Aggregated] = []
        for g in DetailTextBlock.CastGroup.allCases {
            let list = (acc[g] ?? [:]).sorted { l, r in
                if l.value.films.count != r.value.films.count { return l.value.films.count > r.value.films.count }
                if l.value.billing != r.value.billing { return l.value.billing < r.value.billing }
                return l.value.order < r.value.order
            }
            for (id, a) in list where seen.insert(id).inserted {
                out.append(Aggregated(id: id, name: a.name, group: g, films: a.films.count,
                                      role: mostCommon(a.roles), billing: a.billing))
            }
        }
        return out
    }

    /// "Director · 4 films", "Writer · 1 film", cast: "Harry Potter · 8" (or "8 films" without a character).
    static func roleText(_ a: Aggregated) -> String {
        let films = "\(a.films) " + (a.films == 1 ? "film" : "films")
        switch a.group {
        case .directors: return "Director · " + films
        case .writers: return "Writer · " + films
        case .cast: return a.role.map { "\($0) · \(a.films)" } ?? films
        }
    }

    /// The Cast & Crew row: directors | WRITERS | CAST (at most `maxCast` cast), the role line carrying the counts.
    static func castEntries(_ films: [CollectionFilm]) -> [DetailTextBlock.CastEntry<Full.Person>] {
        var castLeft = maxCast
        var out: [DetailTextBlock.CastEntry<Full.Person>] = []
        var lastGroup: DetailTextBlock.CastGroup?
        for a in aggregate(films.map { $0.People ?? [] }) {
            if a.group == .cast { guard castLeft > 0 else { continue }; castLeft -= 1 }
            let type: String = a.group == .directors ? "Director" : a.group == .writers ? "Writer" : "Actor"
            let p = Full.Person(Id: a.id, Name: a.name, Role: roleText(a), Type: type)
            out.append(.init(person: p, group: a.group, startsGroup: lastGroup != nil && lastGroup != a.group && a.group.label != nil))
            lastGroup = a.group
        }
        return out
    }

    // MARK: Helpers

    static func group(_ type: String?) -> DetailTextBlock.CastGroup {
        switch type?.lowercased() {
        case "director": return .directors
        case "writer", "creator": return .writers
        default: return .cast
        }
    }

    /// The most frequent value, first seen on a tie.
    static func mostCommon(_ list: [String]) -> String? { ranked(list.map { [$0] }).first }

    /// Values by how many lists contain them, ties in first-seen order.
    private static func ranked(_ lists: [[String]]) -> [String] {
        var count: [String: Int] = [:], first: [String: Int] = [:]
        var n = 0
        for l in lists { for v in l { count[v, default: 0] += 1; if first[v] == nil { first[v] = n; n += 1 } } }
        return count.keys.sorted { count[$0]! != count[$1]! ? count[$0]! > count[$1]! : first[$0]! < first[$1]! }
    }

    private static func unique(_ list: [String]) -> [String] {
        var seen = Set<String>()
        return list.filter { seen.insert($0).inserted }
    }

    private static func clean(_ s: String?) -> String? {
        guard let t = s?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty else { return nil }
        return t
    }
}
