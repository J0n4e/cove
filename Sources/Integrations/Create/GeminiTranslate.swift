import Foundation

// Gemini as a translator, for Create subtitles…. Only the lines go out, numbered, with the title, its plot and the
// names; the times stay in Cove. Names are never translated (owner). Request, key, retries: GeminiRepair.swift.

/// What the translator gets to know about the title.
struct TranslateContext: Equatable, Sendable {
    var title: String
    var plot: String
    var names: [String]
    /// "English", "Romanian"
    var from: String
    var to: String
    /// The lines were heard by speech recognition: invented words may be wrong
    var heard: Bool
    /// The film's or episode's own name: it can be somebody's name ("King of Flan")
    var ownTitle = ""
}

enum GeminiTranslate {
    /// Best first; the next one when a model stays busy, is used up (each has its own free limit) or is gone.
    nonisolated static let models = ["gemini-helium", "gemini-4-hydrogen", "gemini-3.8-flash", "gemini-3.6-flash", "gemini-3.5-flash-lite"]
    /// Large parts: the free limit counts requests per day
    nonisolated static let batchSize = 150
    /// Translating writes every line twice (see `aligned`), so its parts are smaller
    nonisolated static let translateSize = 100
    /// Lines per question in each round: what wasn't usable is asked again in small groups, where nothing can slip far
    nonisolated static func groupSize(round: Int, first: Int) -> Int { round == 1 ? first : round == 2 ? 25 : 10 }
    /// Lines around a part that are sent along, so the model knows the scene
    nonisolated static let before = 200
    nonisolated static let after = 100
    nonisolated static let translatedBefore = 15
    nonisolated static let namesMark = "NAMES:"
    /// Between the repeated original and its translation
    nonisolated static let pairMark = "|||"

    nonisolated private static func about(_ c: TranslateContext, names: [String]) -> String {
        var p = "Title: \(c.title)\n"
        if c.ownTitle.split(separator: " ").count > 1 {
            p += "When somebody is called \u{201C}\(c.ownTitle)\u{201D} in a line, that is a name: keep it exactly like that.\n"
        }
        if !c.plot.isEmpty { p += "Plot: \(c.plot.prefix(700).replacingOccurrences(of: "\n", with: " "))\n" }
        if !names.isEmpty { p += "Names: \(names.joined(separator: ", "))\n" }
        return p
    }

    nonisolated private static func numbered(_ batch: [(Int, String)]) -> String { batch.map { "\($0.0)\t\($0.1)" }.joined(separator: "\n") }

    /// Step 1, only for lines from the sound: what was really said, in the same language.
    nonisolated static func correctPrompt(_ c: TranslateContext, names: [String], earlier: [String], later: [String], batch: [(Int, String)]) -> String {
        var p = """
        These \(c.from) film lines were written down by speech recognition, which makes many mistakes. Write what was really said.
        Read all the lines first and work out the story. Then look at every line: if it makes no sense in its scene, find the words \
        that SOUND alike and do make sense ("bye" for "buy", "plan" for a product name that rhymes with it). A name, a product or a \
        slogan that comes back is the same each time: write it the same way each time. Write names with their right spelling and a capital \
        letter. A line that is right stays word for word. When you can't tell, keep what is there; never make up new content.
        A line that is sung (song lyrics, not somebody talking) gets only \(CreatedSubtitle.song) as its answer. \
        Stay in \(c.from). Keep the <br> marks. Answer every numbered line by itself: never join, split, skip or explain lines.

        """
        p += about(c, names: names)
        if !earlier.isEmpty { p += "The lines before (don't answer them):\n" + earlier.joined(separator: "\n") + "\n" }
        if !later.isEmpty { p += "The lines after (don't answer them):\n" + later.joined(separator: "\n") + "\n" }
        p += "Answer with exactly the same numbered lines, one per line, as NUMBER<TAB>CORRECTED LINE. "
            + "Then one last line: \(namesMark) every name of a person, animal, place or product in these lines, separated by commas. An ordinary word (a food, a kind of animal), a people or nationality (Greeks, Persian) and a title or rank (captain, king) are not names.\n\n"
        return p + numbered(batch)
    }

    /// Step 2. `earlier`: the lines just before with their translation.
    nonisolated static func prompt(_ c: TranslateContext, names: [String], earlier: [String], batch: [(Int, String)]) -> String {
        var p = """
        You translate film subtitles from \(c.from) to \(c.to). Write natural, spoken \(c.to), as short as the original. \
        Translate what is meant, not word for word: an idiom becomes the idiom people use in \(c.to). \
        Work out from the scene who talks to whom, and use the right gender.
        Rules: NEVER translate names. Names of people, characters, animals, places, brands, products, films and shows stay \
        exactly as they are in \(c.from), even when a \(c.to) form exists or the name is also an ordinary word. \
        Peoples and nationalities ("the Greeks", "a Persian ship") and titles or ranks ("Captain", "my queen") are no names: translate them. \
        Translate every line completely, leave nothing in \(c.from) but names. Keep numbers, <i> tags and the <br> marks. \
        Translate every numbered line by itself: never join, split, skip or explain lines.

        """
        if c.to == "Romanian" { p += "Use correct diacritics (\u{0103}, \u{00E2}, \u{00EE}, \u{0219}, \u{021B}, with a comma below).\n" }
        p += about(c, names: names)
        if !earlier.isEmpty { p += "The lines just before and their translation, so you go on in the same way (don't answer them):\n" + earlier.joined(separator: "\n") + "\n" }
        p += "Answer with exactly the same numbered lines, one per line, as NUMBER<TAB>\(c.from) LINE \(pairMark) TRANSLATION: first repeat the "
            + "\(c.from) line word for word, then translate that line and only that line, even when a sentence goes on in the next one. "
            + "Write nothing else.\n\n"
        return p + numbered(batch)
    }

    /// Lines whose translation lost a name, asked once more. The names stand above the lines: written behind a line, they came back in it.
    nonisolated static func namesPrompt(_ c: TranslateContext, lines: [(Int, String, String, [String])]) -> String {
        var all: [String] = []
        for n in lines.flatMap({ $0.3 }) where !all.contains(n) { all.append(n) }
        return "Something is wrong in these \(c.to) subtitle lines: a name from the \(c.from) line is missing or was translated, a title or a people "
            + "(captain, king, Persian) was left in \(c.from), or a word is misspelled. Write the \(c.to) line again without that mistake. Names of people, "
            + "cities and countries stand exactly as in \(c.from) (an ending after a hyphen is fine). If a line is right as it is, repeat it unchanged.\n"
            + "Title: \(c.title)\nNames: \(all.joined(separator: ", "))\nEach line: NUMBER<TAB>\(c.from) => \(c.to). "
            + "Answer with the same numbers, one per line, as NUMBER<TAB>\(c.to) LINE, without the \(c.from), and nothing else.\n\n"
            + lines.map { "\($0.0)\t\($0.1) => \($0.2)" }.joined(separator: "\n")
    }

    /// The names Gemini listed after the corrected lines; only ones that are really in the text.
    nonisolated static func listedNames(_ answer: String, in text: [String]) -> [String] {
        guard let l = answer.components(separatedBy: "\n").last(where: { $0.trimmingCharacters(in: .whitespaces).hasPrefix(namesMark) }) else { return [] }
        let all = text.joined(separator: "\n")
        return l.trimmingCharacters(in: .whitespaces).dropFirst(namesMark.count).components(separatedBy: ",")
            .map { $0.trimmingCharacters(in: CharacterSet.whitespaces.union(CharacterSet(charactersIn: "."))) }
            .filter { $0.count > 2 && $0.first?.isUppercase == true && !isOrdinary($0) && holds(all, $0) }
    }

    nonisolated static let ordinary: Set<String> = [
        "captain", "king", "queen", "prince", "princess", "lord", "lady", "sir", "councilman", "general", "colonel", "major", "sergeant",
        "lieutenant", "doctor", "professor", "president", "detective", "officer", "father", "mother", "god", "gods", "oracle",
        "spartan", "greek", "thespian", "german", "french", "dutch", "arab", "turk", "swede", "dane", "pole", "czech", "viking", "goth", "celt",
        "director", "writer", "screenplay", "producer", "narrator", "self", "messenger", "partisan", "loyalist", "sentry", "child", "potter", "baker",
        "sculptor", "emissary", "immortal", "dancer", "guard", "soldier", "nurse", "cop", "policeman", "waiter", "waitress", "driver", "reporter",
        "bartender", "priest", "judge", "lawyer", "man", "woman", "girl", "kid", "voice", "elder", "villager"]
    /// Names that end like a people
    nonisolated static let given: Set<String> = [
        "vivian", "julian", "adrian", "damian", "christian", "cristian", "lillian", "fabian", "sebastian", "bastian", "florian", "dorian", "gillian",
        "marian", "octavian", "killian", "cillian", "lucian", "valerian", "hamish", "parrish", "cassian", "maximilian"]

    /// Peoples and titles that Gemini lists as names all the same: they are translated.
    nonisolated static func isOrdinary(_ name: String) -> Bool {
        let w = name.lowercased()
        guard !w.contains(" "), !given.contains(w) else { return false }
        if ordinary.contains(w) || w.hasSuffix("s") && ordinary.contains(String(w.dropLast())) { return true }
        return ["ian", "ians", "ish", "ese"].contains { w.hasSuffix($0) && w.count > $0.count + 2 }
    }

    /// `name` as whole words, capital letters as written.
    nonisolated static func holds(_ line: String, _ name: String) -> Bool {
        line.range(of: "(?<![\\p{L}\\p{N}])" + NSRegularExpression.escapedPattern(for: name) + "(?![\\p{L}\\p{N}])", options: .regularExpression) != nil
    }

    /// Names in the original that the translation doesn't have. Endings are fine ("Nowhere-ul").
    nonisolated static func lostNames(_ original: String, _ translated: String, names: [String]) -> [String] {
        let o = original.replacingOccurrences(of: GeminiAPI.lineBreak, with: " "), t = translated.replacingOccurrences(of: GeminiAPI.lineBreak, with: " ")
        return names.filter { holds(o, $0) && t.range(of: $0, options: .caseInsensitive) == nil && !declined(t, $0) }
    }

    /// "Spartei" for Sparta: a case ending, not another name
    nonisolated private static func declined(_ t: String, _ name: String) -> Bool {
        name.count > 3 && name.hasSuffix("a") && ["ei", "\u{0103}", "o"].contains { holds(t, String(name.dropLast()) + $0) }
    }

    /// English words that have no business in a translation, unless they are part of a name in that line
    nonisolated static let leftovers: Set<String> = ["captain", "king", "queen", "councilman", "father", "mother", "persian", "persians", "greek", "greeks"]

    /// What a second look should put right: lost names, titles left in English, misspelled words.
    nonisolated static func problems(_ original: String, _ t: String, names: [String], misspelled: [String] = []) -> Int {
        let held = Set(names.filter { holds(original, $0) }.flatMap(words)), o = Set(words(original))
        let english = Set(words(t)).filter { leftovers.contains($0) && o.contains($0) && !held.contains($0) }.count
        return lostNames(original, t, names: names).count + english + misspelled.filter { !o.contains($0.lowercased()) }.count
    }

    /// Countries and big cities, as they are called in English (from macOS itself)
    nonisolated static let places: Set<String> = {
        let en = Locale(identifier: "en_US")
        var out: Set<String> = ["America", "England", "Scotland", "Wales", "Britain", "Turkey", "Persia", "Sparta", "Troy", "Hollywood", "Washington", "Boston"]
        for r in Locale.Region.isoRegions where r.identifier.allSatisfy(\.isLetter) {   // the numbers are "world", "Asia"
            if let n = en.localizedString(forRegionCode: r.identifier), n.count > 3 { out.insert(n) }
        }
        for z in TimeZone.knownTimeZoneIdentifiers where ["Europe/", "America/", "Asia/", "Africa/", "Australia/"].contains(where: { z.hasPrefix($0) }) {
            if let n = z.components(separatedBy: "/").last?.replacingOccurrences(of: "_", with: " "), n.count > 3, n != "Center" { out.insert(n) }
        }
        return out
    }()
    nonisolated static let notPlaces: Set<String> = [
        "heaven", "hell", "earth", "english", "latin", "christmas", "easter", "january", "february", "march", "april", "june", "july", "august", "september",
        "october", "november", "december", "monday", "tuesday", "wednesday", "thursday", "friday", "saturday", "sunday", "europe", "asia", "africa"]

    /// The places in the lines: known ones, and "at Marathon", "called Plataea". A word that is also written small isn't one.
    nonisolated static func places(in lines: [String]) -> [String] {
        let all = lines.joined(separator: "\n").replacingOccurrences(of: GeminiAPI.lineBreak, with: " ")
        var out = places.filter { all.contains($0) && holds(all, $0) }
        if let re = try? NSRegularExpression(pattern: "\\b(?:in|at|from|near|called) ([A-Z][a-z]{3,})\\b") {
            for m in re.matches(in: all, range: NSRange(all.startIndex..., in: all)) {
                guard let r = Range(m.range(at: 1), in: all) else { continue }
                let w = String(all[r])
                if !isOrdinary(w), !notPlaces.contains(w.lowercased()), !holds(all, w.lowercased()) { out.insert(w) }
            }
        }
        return out.sorted()
    }

    /// Romanian with the right letters: \u{0219} \u{021B} instead of the old \u{015F} \u{0163}
    nonisolated static func letters(_ t: String, to: String) -> String {
        guard to == "Romanian" else { return t }
        return [("\u{015F}", "\u{0219}"), ("\u{0163}", "\u{021B}"), ("\u{015E}", "\u{0218}"), ("\u{0162}", "\u{021A}")]
            .reduce(t) { $0.replacingOccurrences(of: $1.0, with: $1.1) }
    }

    /// Worth asking another model: busy, silent, used up, gone or not taking this request. A refused key isn't, nor no connection.
    nonisolated static func nextModel(status: Int, body: Data) -> Bool {
        if status == 400 { return !GeminiAPI.message(status: status, body: body).contains("refused the key") }
        return status != 0 && (status == 404 || GeminiAPI.shouldRetry(status: status))
    }

    /// A correction much longer than the line isn't one: then the heard line stays.
    nonisolated static func correction(_ new: String, of old: String) -> String { new.count <= old.count * 2 + 20 ? new : old }

    /// The answers that can be used, and the numbers that are missing.
    nonisolated static func accepted(_ batch: [(Int, String)], answer: [Int: String]) -> (ok: [Int: String], missing: [Int]) {
        var ok: [Int: String] = [:], missing: [Int] = []
        for (n, _) in batch {
            if let t = answer[n]?.trimmingCharacters(in: .whitespaces), !t.isEmpty, !t.contains("\u{FFFD}") { ok[n] = t } else { missing.append(n) }
        }
        return (ok, missing)
    }

    // MARK: Checking a translation

    /// The words of a line, without tags
    nonisolated static func words(_ s: String) -> [String] {
        CreatedSubtitle.tokens(s.replacingOccurrences(of: "<[^>]*>", with: " ", options: .regularExpression).replacingOccurrences(of: "\u{2019}", with: "'"))
    }

    /// The same line, give or take a word Gemini wrote differently
    nonisolated static func sameLine(_ a: String, _ b: String) -> Bool {
        let x = words(a), y = words(b)
        if x == y { return true }
        var rest = y, hits = 0
        for w in x { if let i = rest.firstIndex(of: w) { rest.remove(at: i); hits += 1 } }
        return hits > 0 && Double(hits) >= 0.75 * Double(max(x.count, y.count))
    }

    /// Without what Gemini leaves behind: a second line number, "[Name]" tags, a lone "<".
    nonisolated static func cleaned(_ t: String, original: String) -> String {
        var s = t.replacingOccurrences(of: #"^\d+\t+"#, with: "", options: .regularExpression)
        if !original.contains("[") { s = s.replacingOccurrences(of: #"\s*\[[^\]]*\]"#, with: "", options: .regularExpression) }
        s = s.replacingOccurrences(of: #"<(?!/?[A-Za-z]+>)"#, with: "", options: .regularExpression)
        return s.trimmingCharacters(in: .whitespaces)
    }

    /// Still in the original language: four words in a row as in the original (all of them in a shorter line), names and numbers aside.
    nonisolated static func untranslated(_ original: String, _ t: String, names: [String]) -> Bool {
        let skip = Set(names.flatMap(words))
        func plain(_ s: String) -> [String] { words(s).filter { !skip.contains($0) && Int($0) == nil } }
        let o = plain(original), x = plain(t), n = min(4, o.count)
        guard n >= 2, x.count >= n else { return false }
        let runs = Set((0...(o.count - n)).map { o[$0..<($0 + n)].joined(separator: " ") })
        return (0...(x.count - n)).contains { runs.contains(x[$0..<($0 + n)].joined(separator: " ")) }
    }

    /// Translations that are certain to belong to their line. Gemini repeats the original with each one: on a long list it joined
    /// two lines and went on counting, and everything after sat one line too early until the numbers met again.
    nonisolated static func aligned(_ batch: [(Int, String)], answer: [Int: String], names: [String]) -> (ok: [Int: String], missing: [Int]) {
        var ok: [Int: String] = [:]
        for (n, s) in batch { if case .good(let t) = verdict(s, answer: answer[n], names: names) { ok[n] = t } }
        // One translation on two different lines: joined
        for (a, b) in zip(batch, batch.dropFirst()) where b.0 == a.0 + 1 {
            guard let x = ok[a.0], let y = ok[b.0], words(x).count > 2, words(x) == words(y), words(a.1) != words(b.1) else { continue }
            ok[a.0] = nil
            ok[b.0] = nil
        }
        return (ok, batch.map(\.0).filter { ok[$0] == nil })
    }

    enum Verdict: Equatable, Sendable { case good(String), noAnswer, notRepeated, otherLine, notTranslated }

    nonisolated static func verdict(_ s: String, answer: String?, names: [String]) -> Verdict {
        if words(s).isEmpty { return .good(s) }   // "♪", "…"
        guard let a = answer, !a.isEmpty, !a.contains("\u{FFFD}") else { return .noAnswer }
        guard let m = [pairMark, "\t", " | ", " => "].compactMap({ a.range(of: $0) }).first else { return .notRepeated }
        guard sameLine(String(a[..<m.lowerBound]), s) else { return .otherLine }
        let t = cleaned(String(a[m.upperBound...]).trimmingCharacters(in: .whitespaces), original: s)
        return t.isEmpty || t.contains(pairMark) || untranslated(s, t, names: names) ? .notTranslated : .good(t)
    }

    /// For the debug log, counts only: "3 no answer, 90 original not repeated, 5 other line, 2 not translated"
    nonisolated static func reasons(_ batch: [(Int, String)], answer: [Int: String], names: [String]) -> String {
        let v = batch.map { verdict($0.1, answer: answer[$0.0], names: names) }
        func n(_ x: Verdict) -> Int { v.filter { $0 == x }.count }
        return "\(n(.noAnswer)) no answer, \(n(.notRepeated)) original not repeated, \(n(.otherLine)) other line, \(n(.notTranslated)) not translated"
    }

    /// Google counts a day from midnight to midnight in California.
    nonisolated static func nextReset(after now: Date = Date()) -> Date {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "America/Los_Angeles") ?? .current
        return c.nextDate(after: now, matching: DateComponents(hour: 0, minute: 0, second: 0), matchingPolicy: .nextTime) ?? now.addingTimeInterval(86_400)
    }

    nonisolated static func limitMessage(now: Date = Date()) -> String {
        let f = DateFormatter()
        f.dateStyle = .none
        f.timeStyle = .short
        return "Today's free limit of Gemini's better models is used up. It starts again at \(f.string(from: nextReset(after: now))). "
            + "Click Create then: Cove goes on from here, as long as it stays open. The smaller model works now, but it makes more mistakes."
    }

    /// More than a few lines still in the original language: not a subtitle to save.
    nonisolated static func unfinished(left: Int, of total: Int) -> Bool { left > max(5, total / 50) }

    /// A line written again: only when it has fewer problems now and is still just the translation.
    nonisolated static func renamed(_ new: String, was old: String, original: String, names: [String], misspelled: (String) -> [String] = { _ in [] }) -> String? {
        let t = cleaned(new, original: original)
        guard !t.isEmpty, !t.contains("=>"), !t.contains(pairMark), t.count <= old.count * 3 / 2 + 15, !untranslated(original, t, names: names),
              problems(original, t, names: names, misspelled: misspelled(t)) < problems(original, old, names: names, misspelled: misspelled(old)) else { return nil }
        return t
    }

    /// Corrected lines that are really a neighbour's: asked again.
    nonisolated static func inPlace(_ batch: [(Int, String)], answer: [Int: String]) -> (ok: [Int: String], missing: [Int]) {
        var (ok, _) = accepted(batch, answer: answer)
        for (i, (n, s)) in batch.enumerated() {
            guard let t = ok[n], words(t).count > 2, !sameLine(t, s) else { continue }
            let near = [i - 1, i + 1].filter { batch.indices.contains($0) }.map { batch[$0].1 }
            if near.contains(where: { words($0) == words(t) }) { ok[n] = nil }
        }
        return (ok, batch.map(\.0).filter { ok[$0] == nil })
    }

    /// Seconds to wait before asking the same model again. The best one gets two minutes, unless it was busy just before.
    nonisolated static func waits(best: Bool, tired: Bool) -> [Double] { best ? (tired ? [10] : [5, 15, 30, 60]) : [2, 6, 15] }

    /// Won't work again today: gone, not taking the request, or its daily limit is used up.
    nonisolated static func finished(status: Int, body: Data) -> Bool {
        status == 404 || status == 400 || status == 429 && String(decoding: body, as: UTF8.self).contains("PerDay")
    }

    nonisolated static let crowns: Set<String> = ["king", "queen", "prince", "princess", "lord", "lady", "sir", "general", "colonel", "sergeant", "detective",
                                                  "officer", "councilman", "young", "old", "little", "mr", "mrs", "ms"]

    /// The name in a role from the server: "King Leonidas" is Leonidas, "Anna's Father" is Anna; "Captain", "Persian General" and "Ephor #1" are nobody's
    /// name. "King of Flan" and "Captain America" stay whole.
    nonisolated static func nameIn(role: String) -> String? {
        if role.contains("#") { return nil }
        var w = role.components(separatedBy: " ").filter { !$0.isEmpty }
        if let i = w.firstIndex(where: { ["at", "with", "in"].contains($0) }) { w = Array(w[..<i]) }
        if let i = w.firstIndex(where: { $0.hasSuffix("'s") || $0.hasSuffix("s'") }) {
            w = Array(w[...i])
            w[i] = w[i].hasSuffix("'s") ? String(w[i].dropLast(2)) : String(w[i].dropLast())
        }
        while w.count > 1, crowns.contains(w[0].lowercased().filter(\.isLetter)), w[1].first?.isUppercase == true { w.removeFirst() }
        let last = w.last?.components(separatedBy: "-").last ?? ""
        guard !w.isEmpty, !isOrdinary(last) else { return nil }
        return w.joined(separator: " ")
    }

    /// The characters and the show, for the translator and the recogniser.
    nonisolated static func names(series: String?, roles: [String], limit: Int = 30) -> [String] {
        var out: [String] = [], seen = Set<String>()
        func add(_ n: String) { if n.count > 1, seen.insert(n.lowercased()).inserted { out.append(n) } }
        add(series ?? "")
        for r in roles.flatMap({ $0.components(separatedBy: "/") }) {
            let n = r.replacingOccurrences(of: #"\s*\([^)]*\)"#, with: "", options: .regularExpression).replacingOccurrences(of: "\u{2019}", with: "'")
            if let n = nameIn(role: n.trimmingCharacters(in: .whitespaces)) { add(n) }
        }
        return Array(out.prefix(limit))
    }

    nonisolated static func message(status: Int, body: Data, done: Int, of total: Int) -> String {
        let why = status == 429 ? "Gemini's free limit is used up for now." : GeminiAPI.message(status: status, body: body)
        guard done > 0 else { return why }
        return why + " \(done) of \(total) parts are done. Click Create again later: Cove goes on from there, as long as it stays open."
    }
}

/// One title's talk with Gemini: the model in use and the names learned on the way.
@MainActor
final class GeminiTranslator {
    let context: TranslateContext
    let key: String
    private(set) var names: [String]
    private var models = GeminiTranslate.models
    /// The best model was busy the last time: one short wait, until it answers again
    private var tired = false
    private var refused: (Int, Data) = (0, Data())
    /// He chose the smallest model for everything
    private let allowSmallest: Bool
    private var dailyLimit = false
    /// Stopped: only the smallest model has anything left today
    private(set) var limited = false
    /// A smaller model did some of it
    private(set) var usedBackup = false
    private let progress: @MainActor (String) -> Void
    /// Misspelled words of a translated line (the Mac's own spelling dictionary)
    var misspelled: (String) -> [String] = { _ in [] }

    init(context: TranslateContext, key: String, names: [String], allowSmallest: Bool = false, progress: @escaping @MainActor (String) -> Void) {
        self.context = context; self.key = key; self.progress = progress; self.allowSmallest = allowSmallest
        self.names = context.names
        learn(names)
    }

    private func learn(_ more: [String]) {
        for n in more where !names.contains(where: { $0.lowercased() == n.lowercased() }) && names.count < 80 { names.append(n) }
    }

    /// One question; `step` is "Gemini translates: part 2 of 9".
    private func ask(_ prompt: String, step: String) async -> (Int, Data) {
        for model in models {   // the best one first, every time
            if dailyLimit, !allowSmallest, models.count == 1, model == GeminiTranslate.models.last {
                if !limited { DebugLog.write("gemini: daily limit of the better models is used up, stopped") }
                limited = true
                return (429, Data())
            }
            let best = model == GeminiTranslate.models[0], waits = GeminiTranslate.waits(best: best, tired: tired)
            var attempt = 0
            while true {
                if Task.isCancelled { return (0, Data()) }
                progress(step + "\u{2026}")
                let t0 = Date()
                let (c, d, retryAfter) = await GeminiClient.sendFull(GeminiAPI.generateRequest(model: model, key: key, prompt: prompt))
                DebugLog.write("gemini: \(step), \(model) HTTP \(c) in \(Int(Date().timeIntervalSince(t0))) s")
                if (200..<300).contains(c) {
                    if best { tired = false } else { usedBackup = true }
                    return (c, d)
                }
                refused = (c, d)
                let over = GeminiTranslate.finished(status: c, body: d)
                let tries = c > 0 ? waits.count : 1   // silence already took minutes
                if !over, attempt < tries, let asked = GeminiAPI.retryDelay(status: c, attempt: 0, retryAfter: retryAfter) {
                    let wait = max(waits[attempt], retryAfter == nil ? 0 : asked)
                    attempt += 1
                    progress("Gemini is busy, again in \(Int(wait)) s (\(step.replacingOccurrences(of: "Gemini ", with: "")))\u{2026}")
                    try? await Task.sleep(for: .seconds(wait))
                    continue
                }
                guard GeminiTranslate.nextModel(status: c, body: d) else { return (c, d) }
                if over, c == 429 { dailyLimit = true }
                if over { models.removeAll { $0 == model } } else if best { tired = true }
                break
            }
        }
        return refused
    }

    /// Every part in order; the next rounds ask only for lines without a usable answer.
    private func parts(_ lines: [String], label: String, size: Int, done: [Int: String],
                       check: ([(Int, String)], [Int: String]) -> (ok: [Int: String], missing: [Int]),
                       prompt: ([Int: String], Range<Int>, [(Int, String)]) -> String,
                       finish: (String, [(Int, String)], inout [Int: String]) async -> Void) async -> (lines: [Int: String], error: String?) {
        var out = done, useless = 0
        let ranges = GeminiAPI.batches(count: lines.count, size: size)
        for (bi, range) in ranges.enumerated() {
            var open = range.map { ($0 + 1, lines[$0]) }.filter { out[$0.0] == nil }
            let asked = open.count
            var round = 0
            while !open.isEmpty, round < 3 {
                round += 1
                var missing = Set<Int>()
                for g in GeminiAPI.batches(count: open.count, size: GeminiTranslate.groupSize(round: round, first: size)) {
                    let group = Array(open[g])
                    let (c, d) = await ask(prompt(out, range, group), step: "\(label): part \(bi + 1) of \(ranges.count)")
                    if Task.isCancelled { return (out, "Cancelled.") }
                    guard (200..<300).contains(c) else {
                        return (out, limited ? GeminiTranslate.limitMessage() : GeminiTranslate.message(status: c, body: d, done: bi, of: ranges.count))
                    }
                    let text = GeminiAPI.responseText(d) ?? "", answer = GeminiAPI.parseLines(text)
                    let r = check(group, answer)
                    if !r.missing.isEmpty {
                        DebugLog.write("gemini: \(label), part \(bi + 1), round \(round): \(r.missing.count) of \(group.count) lines not usable"
                                       + (size == GeminiTranslate.translateSize ? " (\(GeminiTranslate.reasons(group, answer: answer, names: names)))" : ""))
                    }
                    out.merge(r.ok) { $1 }
                    await finish(text, group, &out)
                    missing.formUnion(r.missing)
                }
                if round == 2, missing.count == open.count { break }   // small groups didn't help either: don't burn the daily limit
                open = open.filter { missing.contains($0.0) }
            }
            if !open.isEmpty { DebugLog.write("gemini: \(label), part \(bi + 1): \(open.count) lines without an answer") }
            if asked > 0 { useless = open.count == asked ? useless + 1 : 0 }
            if useless == 2 { DebugLog.write("gemini: \(label): two parts without one usable line, stopped"); break }
        }
        return (out, nil)
    }

    /// Step 1: the heard lines, corrected. `keep` gets the lines and the names after every part.
    func correct(_ lines: [String], done: [Int: String], keep: @MainActor ([Int: String], [String]) -> Void) async -> (lines: [Int: String], error: String?) {
        await parts(lines, label: "Gemini corrects the \(context.from)", size: GeminiTranslate.batchSize, done: done,
                    check: { GeminiTranslate.inPlace($0, answer: $1) }, prompt: { out, range, open in
            func line(_ i: Int) -> String { out[i + 1] ?? lines[i] }
            return GeminiTranslate.correctPrompt(context, names: names,
                                                 earlier: (max(0, range.lowerBound - GeminiTranslate.before)..<range.lowerBound).map(line),
                                                 later: (range.upperBound..<min(lines.count, range.upperBound + GeminiTranslate.after)).map(line), batch: open)
        }, finish: { text, _, out in
            learn(GeminiTranslate.listedNames(text, in: Array(out.values)))
            keep(out, names)
        })
    }

    /// Step 2: the translation. A line that lost a name, kept an English title or has a misspelled word is asked once more.
    func translate(_ lines: [String], done: [Int: String], keep: @MainActor ([Int: String]) -> Void) async -> (lines: [Int: String], error: String?) {
        learn(GeminiTranslate.places(in: lines))
        return await parts(lines, label: "Gemini translates", size: GeminiTranslate.translateSize, done: done,
                    check: { GeminiTranslate.aligned($0, answer: $1, names: names) }, prompt: { out, range, open in
            // Lines asked again also get their neighbours
            let near = range.filter { i in open.count < range.count && open.contains { abs($0.0 - 1 - i) <= 3 } }
            let earlier = (Array(max(0, range.lowerBound - GeminiTranslate.translatedBefore)..<range.lowerBound) + near).compactMap { i in out[i + 1].map { "\(lines[i]) => \($0)" } }
            return GeminiTranslate.prompt(context, names: names, earlier: earlier, batch: open)
        }, finish: { _, open, out in
            for (n, _) in open { if let t = out[n] { out[n] = GeminiTranslate.letters(t, to: context.to) } }
            let lost = open.compactMap { n, s -> (Int, String, String, [String])? in
                guard let t = out[n], GeminiTranslate.problems(s, t, names: names, misspelled: misspelled(t)) > 0 else { return nil }
                return (n, s, t, GeminiTranslate.lostNames(s, t, names: names))
            }
            if !lost.isEmpty {
                let (c, d) = await ask(GeminiTranslate.namesPrompt(context, lines: lost), step: "Gemini checks names and spelling")
                if (200..<300).contains(c) {
                    let again = GeminiAPI.parseLines(GeminiAPI.responseText(d) ?? "")
                    var better = 0
                    for (n, s, t, _) in lost {
                        guard let a = again[n].map({ GeminiTranslate.letters($0, to: context.to) }),
                              let new = GeminiTranslate.renamed(a, was: t, original: s, names: names, misspelled: misspelled) else { continue }
                        out[n] = new
                        better += 1
                    }
                    DebugLog.write("gemini: \(better) of \(lost.count) lines better after a second look")
                }
                DebugLog.write("gemini: \(lost.count) lines looked at again, HTTP \(c)")
            }
            keep(out)
        })
    }
}
