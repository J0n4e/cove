import Foundation

// A show's or season's ⋯ → Subtitles…: every episode with the subtitles the server already knows (files next to the
// video and tracks inside it). Read-only; an episode opens its own Subtitles window. Pure, tested in
// Tests/ShowSubtitlesTests.swift. The window: Glass3DShowSubtitles.swift.

struct EpisodeSubtitles: Equatable, Identifiable, Sendable {
    var id: String
    var season: Int?
    var number: Int?
    var name: String
    /// Language names, each once, in the server's order
    var files: [String]
    var inside: [String]
    /// Languages of the sound
    var audio: [String] = []

    func has(_ language: String) -> Bool {
        (files + inside).contains { $0.caseInsensitiveCompare(language) == .orderedSame }
    }

    func speaks(_ language: String) -> Bool {
        audio.contains { $0.caseInsensitiveCompare(language) == .orderedSame }
    }

    /// "S1·E3 · Manhunt"
    var title: String {
        guard let number else { return name }
        return (season.map { "S\($0)·" } ?? "") + "E\(number) · " + name
    }
}

enum ShowSubtitles {
    nonisolated static let page = 300
    nonisolated static let unknown = "Unknown language"

    /// `parent`: a show or a season.
    nonisolated static func listPath(userId: String, parent: String, start: Int) -> String {
        "/Users/\(ItemAdminAPI.p(userId))/Items?ParentId=\(ItemAdminAPI.p(parent))&Recursive=true&IncludeItemTypes=Episode&IsMissing=false"
            + "&Fields=MediaSources,MediaStreams&EnableImages=false&SortBy=ParentIndexNumber,IndexNumber,SortName"
            + "&StartIndex=\(start)&Limit=\(page)"
    }

    nonisolated static func decode(_ data: Data) -> (episodes: [EpisodeSubtitles], items: Int, total: Int)? {
        guard let o = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any], let items = o["Items"] as? [[String: Any]] else { return nil }
        return (items.compactMap(episode), items.count, (o["TotalRecordCount"] as? Int) ?? items.count)
    }

    nonisolated static func episode(_ item: [String: Any]) -> EpisodeSubtitles? {
        guard let id = item["Id"] as? String else { return nil }
        func names(_ codes: [String?]) -> [String] {
            var out: [String] = []
            for c in codes {
                let n = SubtitleFilesAPI.languageName(c) ?? unknown
                if !out.contains(n) { out.append(n) }
            }
            return out
        }
        let sound = SubtitleFilesAPI.ownStreams(item).filter { ($0["Type"] as? String) == "Audio" }
        return EpisodeSubtitles(id: id, season: item["ParentIndexNumber"] as? Int, number: item["IndexNumber"] as? Int,
                                name: item["Name"] as? String ?? "", files: names(SubtitleFilesAPI.externalFiles(item).map(\.language)),
                                inside: names(SubtitleFilesAPI.embedded(item).map(\.track.language)),
                                audio: names(sound.map { $0["Language"] as? String }))
    }

    /// `language` first, then the server's order; more than `most` are counted: "Romanian, English, Czech +6".
    nonisolated static func names(_ all: [String], first language: String, most: Int = 3) -> String {
        let mine = all.filter { $0.caseInsensitiveCompare(language) == .orderedSame }
        let sorted = mine + all.filter { !mine.contains($0) }
        let rest = sorted.count - most
        return sorted.prefix(most).joined(separator: ", ") + (rest > 0 ? " +\(rest)" : "")
    }

    /// "Files: Romanian, English · Inside the video: English, Czech +7"
    nonisolated static func line(_ e: EpisodeSubtitles, first language: String, most: Int = 3) -> String {
        var parts: [String] = []
        if !e.files.isEmpty { parts.append("Files: " + names(e.files, first: language, most: most)) }
        if !e.inside.isEmpty { parts.append("Inside the video: " + names(e.inside, first: language, most: most)) }
        return parts.isEmpty ? "No subtitles" : parts.joined(separator: " · ")
    }

    /// Spoken in `language`: more than half of the episodes have such sound. The rest then counts too, because files are
    /// often labelled wrongly or not at all.
    nonisolated static func spoken(_ all: [EpisodeSubtitles], in language: String) -> Bool {
        all.filter { $0.speaks(language) }.count * 2 > all.count
    }

    enum Mark: Equatable { case none, audio, missing }

    /// What the row says about `language`; `spoken`: the whole list is spoken in it.
    nonisolated static func mark(_ e: EpisodeSubtitles, _ language: String, spoken: Bool) -> Mark {
        if e.has(language) { return .none }
        return spoken || e.speaks(language) ? .audio : .missing
    }

    /// The mouse hint: everything a row can't show in full, else empty (no hint).
    nonisolated static func hint(_ e: EpisodeSubtitles, first language: String) -> String {
        let short = line(e, first: language), full = line(e, first: language, most: 99)
        var parts: [String] = []
        if e.title.count > 60 { parts.append(e.title) }
        if full != short || full.count > 65 { parts.append(full) }
        return parts.joined(separator: "\n")
    }

    struct Season: Equatable, Identifiable {
        let number: Int?
        let episodes: [EpisodeSubtitles]
        var id: Int { number ?? -1 }
        var title: String { number.map { $0 == 0 ? "Specials" : "Season \($0)" } ?? "Other episodes" }
    }

    /// Seasons in order, specials and unnumbered ones last.
    nonisolated static func seasons(_ all: [EpisodeSubtitles]) -> [Season] {
        func rank(_ n: Int?) -> Int { n.map { $0 == 0 ? Int.max - 1 : $0 } ?? Int.max }
        return Dictionary(grouping: all, by: \.season).map { Season(number: $0.key, episodes: $0.value) }
            .sorted { rank($0.number) < rank($1.number) }
    }
}
