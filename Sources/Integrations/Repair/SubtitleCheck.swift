import Foundation

// "Subtitles" in Manage server: which Romanian subtitle files need attention. Only text files next to the videos are read;
// tracks inside a video would make the server read the whole film. Pure, tested in Tests/SubtitleCheckTests.swift.

enum SubtitleProblem: String, Codable, CaseIterable, Sendable {
    case broken, otherFilm, otherLanguage, noDiacritics, oldEncoding

    var title: String {
        switch self {
        case .broken: return "Wrong letters"
        case .otherFilm: return "Maybe another film"
        case .otherLanguage: return "Not Romanian"
        case .noDiacritics: return "No diacritics"
        case .oldEncoding: return "Old encoding"
        }
    }
    var advice: String {
        switch self {
        case .broken: return "Some letters are damaged. Try Repair\u{2026}"
        case .otherFilm: return "This subtitle doesn't fit the video or its other subtitle file. Check both in the player; delete the wrong one and search for a new one."
        case .otherLanguage: return "The file is marked as Romanian, but the text doesn't look Romanian."
        case .noDiacritics: return "\u{0103}, \u{00E2}, \u{00EE}, \u{0219} and \u{021B} are missing. Repair\u{2026} can add them."
        case .oldEncoding: return "The letters are fine, but some players show them wrong. Repair\u{2026} saves the file as UTF-8."
        }
    }
}

struct SubtitleCheckRow: Codable, Equatable, Identifiable, Sendable {
    var itemId: String
    var title: String
    var fileName: String
    var problem: SubtitleProblem
    var id: String { itemId + "|" + fileName }
}

/// One Romanian file to read, and another language's file of the same video to compare the times with.
struct SubtitleCheckFile: Equatable, Sendable {
    var itemId: String
    var sourceId: String
    var title: String
    var fileName: String
    var index: Int
    var runtime: Double
    var otherIndex: Int?
    /// As SubtitleCheckRow.id
    var id: String { itemId + "|" + fileName }
}

enum SubtitleCheck {
    /// The list after `read` files were read: their old rows go, the new ones come at the end.
    nonisolated static func merge(_ rows: [SubtitleCheckRow], read: Set<String>, new: [SubtitleCheckRow]) -> [SubtitleCheckRow] {
        rows.filter { !read.contains($0.id) } + new
    }

    nonisolated static let page = 300

    nonisolated static func listPath(userId: String, start: Int) -> String {
        "/Users/\(ItemAdminAPI.p(userId))/Items?Recursive=true&IncludeItemTypes=Movie,Episode&HasSubtitles=true"
            + "&Fields=MediaSources,MediaStreams&EnableImages=false&StartIndex=\(start)&Limit=\(page)"
    }

    nonisolated static func decode(_ data: Data) -> (files: [SubtitleCheckFile], items: Int, total: Int)? {
        guard let o = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any], let items = o["Items"] as? [[String: Any]] else { return nil }
        return (items.flatMap(files), items.count, (o["TotalRecordCount"] as? Int) ?? items.count)
    }

    nonisolated static func files(_ item: [String: Any]) -> [SubtitleCheckFile] {
        guard let id = item["Id"] as? String else { return [] }
        let sources = item["MediaSources"] as? [[String: Any]] ?? []
        let source = sources.first { ($0["Id"] as? String) == id } ?? sources.first
        let own = SubtitleFilesAPI.externalFiles(item).filter { ServerRepairAPI.isText(codec: $0.codec, path: $0.path) && !$0.forced }
        let other = own.first { f in
            guard let l = f.language?.lowercased(), !l.isEmpty, l != "und" else { return false }
            return !Romanian.isRomanian(code2: l, code3: l)
        }
        return own.filter { f in
            let l = (f.language ?? "").lowercased()
            return Romanian.isRomanian(code2: l, code3: l)
        }.map {
            SubtitleCheckFile(itemId: id, sourceId: (source?["Id"] as? String) ?? id, title: title(item), fileName: $0.fileName, index: $0.index,
                              runtime: Double((item["RunTimeTicks"] as? NSNumber)?.int64Value ?? 0) / 10_000_000, otherIndex: other?.index)
        }
    }

    nonisolated static func title(_ item: [String: Any]) -> String {
        let name = item["Name"] as? String ?? ""
        if let s = item["SeriesName"] as? String, !s.isEmpty {
            guard let a = item["ParentIndexNumber"] as? Int, let b = item["IndexNumber"] as? Int else { return s + " \u{00B7} " + name }
            return s + String(format: " S%02dE%02d", a, b) + " \u{00B7} " + name
        }
        return (item["ProductionYear"] as? Int).map { "\(name) (\($0))" } ?? name
    }

    // MARK: Judging one file

    /// Very common words that hardly occur in other languages, also without diacritics.
    nonisolated static let common: Set<String> = ["nu", "este", "sunt", "pentru", "care", "mai", "din", "cu", "ce", "dar", "am", "ai",
                                                  "asta", "fi", "foarte", "aici", "bine", "\u{0219}i", "\u{015F}i", "si", "s\u{0103}", "sa", "c\u{0103}", "ca"]

    /// Share of Romanian's commonest words; nil = too little text to say.
    nonisolated static func romanianShare(_ cues: [RepairCue]) -> Double? {
        var n = 0, hit = 0
        for line in cues.lazy.flatMap(\.lines) {
            for r in Romanian.words(line) { n += 1; if common.contains(line[r].lowercased()) { hit += 1 } }
        }
        return n < 300 ? nil : Double(hit) / Double(n)
    }

    /// The worst problem of a file; nil = fine, or too short to say.
    nonisolated static func problem(_ d: RepairEncoding.Decoded, runtime: Double, other: String?) -> SubtitleProblem? {
        guard let cues = RepairSRT.parse(d.text) else { return nil }
        let text = cues.flatMap(\.lines).joined(separator: "\n")
        if RepairDetect.replacementCount(text) > 0 || RepairDetect.brokenCount(text) >= 10 { return .broken }
        if let share = romanianShare(cues), share < 0.03 { return .otherLanguage }
        if doesNotFit(cues, runtime: runtime, other: other) { return .otherFilm }
        if RepairDetect.letterCount(text) >= 3000, RepairDetect.analyze(text).noDiacritics { return .noDiacritics }
        return d.legacyEncoding == nil ? nil : .oldEncoding
    }

    /// Goes on for minutes after the video's end, or has neither the timing nor the names of another subtitle of the video.
    /// Limits measured on a real library (2,941 files): both signs together, because translators split lines differently.
    nonisolated static func doesNotFit(_ cues: [RepairCue], runtime: Double, other: String?) -> Bool {
        let s = SubtitleTiming.starts(cues)
        // The tenth line from the end: a single advert line may sit anywhere
        if runtime > 300, s.count > 50, s[s.count - 10] > runtime + 60 { return true }
        guard let other, let o = RepairSRT.parse(other), s.count >= 280, o.count >= 200 else { return false }
        let r = SubtitleTiming.starts(o)
        if SubtitleTiming.share(s, r) >= 0.5 { return false }
        guard let names = sharedNames(cues, o), names < 0.3 else { return false }
        return agreement(s, r) < 0.15
    }

    /// How often neighbouring stretches of 70 lines ask for the same shift: near 1 for the same film (also another cut).
    nonisolated static func agreement(_ s: [Double], _ r: [Double]) -> Double {
        let size = 70, n = s.count / size
        guard n >= 2 else { return 1 }
        var best = 0.0
        for rate in [1, 25 / 23.976, 23.976 / 25] {
            let m = s.map { $0 * rate }
            let shifts: [Double?] = (0..<n).map { p in
                let part = Array(m[(p * size)..<((p + 1) * size)])
                let near = r.filter { $0 >= part[0] - 125 && $0 <= part[size - 1] + 125 }
                return near.count < 20 ? nil : SubtitleTiming.bestShift(part, near, limit: 120).shift
            }
            let same = zip(shifts, shifts.dropFirst()).filter { a, b in
                guard let a, let b else { return false }
                return abs(a - b) < 1.5
            }.count
            best = max(best, Double(same) / Double(n - 1))
        }
        return best
    }

    /// Share of the most used names that also occur in the other subtitle; nil = too few names to say.
    nonisolated static func sharedNames(_ a: [RepairCue], _ b: [RepairCue]) -> Double? {
        let top = names(a).sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }.prefix(12).map(\.key)
        guard top.count >= 4 else { return nil }
        var words = Set<String>()
        for l in b.lazy.flatMap(\.lines) { for r in Romanian.words(l) { words.insert(plain(l[r])) } }
        // "Dianei" in Romanian is "Diana" in English: a shorter form of the name counts too
        let hits = top.filter { n in words.contains(n) || (n.count > 5 && words.contains { $0.count >= 4 && n.hasPrefix($0) }) }
        return Double(hits.count) / Double(top.count)
    }

    nonisolated private static func plain(_ w: Substring) -> String { Romanian.strip(String(w)).lowercased() }

    /// Capitalised words inside a sentence, used at least twice.
    nonisolated private static func names(_ cues: [RepairCue]) -> [String: Int] {
        var count: [String: Int] = [:]
        for l in cues.lazy.flatMap(\.lines) {
            for r in Romanian.words(l).dropFirst() {
                let w = l[r]
                guard w.count >= 4, w.first?.isUppercase == true, !w.dropFirst().contains(where: \.isUppercase),
                      let before = l[..<r.lowerBound].last(where: { $0 != " " }), !".!?-\u{2013}\"\u{201E}:\u{2026}".contains(before) else { continue }
                count[plain(w), default: 0] += 1
            }
        }
        return count.filter { $0.value >= 2 }
    }
}
