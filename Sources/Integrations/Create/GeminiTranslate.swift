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
    nonisolated static let models = ["gemini-helium", "gemini-3.6-flash", "gemini-3.5-flash-lite"]
    /// Large parts: the free limit counts requests per day
    nonisolated static let batchSize = 150
    /// Lines around a part that are sent along, so the model knows the scene
    nonisolated static let before = 200
    nonisolated static let after = 100
    nonisolated static let translatedBefore = 15
    nonisolated static let namesMark = "NAMES:"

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
            + "Then one last line: \(namesMark) every name of a person, animal, place or product in these lines, separated by commas. An ordinary word (a food, a kind of animal) is not a name.\n\n"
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
        Keep numbers, <i> tags and the <br> marks. \
        Translate every numbered line by itself: never join, split, skip or explain lines.

        """
        if c.to == "Romanian" { p += "Use correct diacritics (\u{0103}, \u{00E2}, \u{00EE}, \u{0219}, \u{021B}, with a comma below).\n" }
        p += about(c, names: names)
        if !earlier.isEmpty { p += "The lines just before and their translation, so you go on in the same way (don't answer them):\n" + earlier.joined(separator: "\n") + "\n" }
        p += "Answer with exactly the same numbered lines, one per line, as NUMBER<TAB>TRANSLATION, and nothing else.\n\n"
        return p + numbered(batch)
    }

    /// Lines whose translation lost a name, asked once more.
    nonisolated static func namesPrompt(_ c: TranslateContext, lines: [(Int, String, String, [String])]) -> String {
        "In these \(c.to) subtitle lines a name from the \(c.from) line is missing or was translated. Write the \(c.to) line again with "
            + "the name exactly as in \(c.from) (an ending after a hyphen is fine). If the word is no name in that line, repeat the \(c.to) line unchanged.\n"
            + "Title: \(c.title)\nEach line: NUMBER<TAB>\(c.from) => \(c.to) [names]. Answer with the same numbers, one per line, as NUMBER<TAB>\(c.to) LINE, and nothing else.\n\n"
            + lines.map { "\($0.0)\t\($0.1) => \($0.2) [\($0.3.joined(separator: ", "))]" }.joined(separator: "\n")
    }

    /// The names Gemini listed after the corrected lines; only ones that are really in the text.
    nonisolated static func listedNames(_ answer: String, in text: [String]) -> [String] {
        guard let l = answer.components(separatedBy: "\n").last(where: { $0.trimmingCharacters(in: .whitespaces).hasPrefix(namesMark) }) else { return [] }
        let all = text.joined(separator: "\n")
        return l.trimmingCharacters(in: .whitespaces).dropFirst(namesMark.count).components(separatedBy: ",")
            .map { $0.trimmingCharacters(in: CharacterSet.whitespaces.union(CharacterSet(charactersIn: "."))) }
            .filter { $0.count > 2 && $0.first?.isUppercase == true && holds(all, $0) }
    }

    /// `name` as whole words, capital letters as written.
    nonisolated static func holds(_ line: String, _ name: String) -> Bool {
        line.range(of: "(?<![\\p{L}\\p{N}])" + NSRegularExpression.escapedPattern(for: name) + "(?![\\p{L}\\p{N}])", options: .regularExpression) != nil
    }

    /// Names in the original that the translation doesn't have. Endings are fine ("Nowhere-ul").
    nonisolated static func lostNames(_ original: String, _ translated: String, names: [String]) -> [String] {
        let o = original.replacingOccurrences(of: GeminiAPI.lineBreak, with: " "), t = translated.replacingOccurrences(of: GeminiAPI.lineBreak, with: " ")
        return names.filter { holds(o, $0) && t.range(of: $0, options: .caseInsensitive) == nil }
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

    /// The characters and the show, for the translator and the recogniser.
    nonisolated static func names(series: String?, roles: [String], limit: Int = 30) -> [String] {
        var out: [String] = [], seen = Set<String>()
        for r in [series ?? ""] + roles.flatMap({ $0.components(separatedBy: "/") }) {
            let n = r.replacingOccurrences(of: #"\s*\([^)]*\)"#, with: "", options: .regularExpression).trimmingCharacters(in: .whitespaces)
            if n.count > 1, seen.insert(n.lowercased()).inserted { out.append(n) }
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
    /// A smaller model did some of it
    private(set) var usedBackup = false
    private let progress: @MainActor (String) -> Void

    init(context: TranslateContext, key: String, names: [String], progress: @escaping @MainActor (String) -> Void) {
        self.context = context; self.key = key; self.progress = progress
        self.names = context.names
        learn(names)
    }

    private func learn(_ more: [String]) {
        for n in more where !names.contains(where: { $0.lowercased() == n.lowercased() }) && names.count < 80 { names.append(n) }
    }

    /// One question; `step` is "Gemini translates: part 2 of 9".
    private func ask(_ prompt: String, step: String) async -> (Int, Data) {
        var attempt = 0
        while true {
            if Task.isCancelled { return (0, Data()) }
            progress(step + "\u{2026}")
            let model = models[0], t0 = Date()
            let (c, d, retryAfter) = await GeminiClient.sendFull(GeminiAPI.generateRequest(model: model, key: key, prompt: prompt))
            DebugLog.write("gemini: \(step), \(model) HTTP \(c) in \(Int(Date().timeIntervalSince(t0))) s")
            if (200..<300).contains(c) {
                if model != GeminiTranslate.models[0] { usedBackup = true }
                return (c, d)
            }
            if let wait = GeminiAPI.retryDelay(status: c, attempt: attempt, retryAfter: retryAfter) {
                attempt += 1
                progress("Gemini is busy, again in \(Int(wait)) s (\(step.replacingOccurrences(of: "Gemini ", with: "")))\u{2026}")
                try? await Task.sleep(for: .seconds(wait))
                continue
            }
            guard models.count > 1, GeminiTranslate.nextModel(status: c, body: d) else { return (c, d) }
            models.removeFirst()
            attempt = 0
        }
    }

    /// Every part in order; the second round asks only for lines the first answer left out.
    private func parts(_ lines: [String], label: String, done: [Int: String], prompt: ([Int: String], Range<Int>, [(Int, String)]) -> String,
                       finish: (String, [(Int, String)], inout [Int: String]) async -> Void) async -> (lines: [Int: String], error: String?) {
        var out = done
        let ranges = GeminiAPI.batches(count: lines.count, size: GeminiTranslate.batchSize)
        for (bi, range) in ranges.enumerated() {
            var open = range.map { ($0 + 1, lines[$0]) }.filter { out[$0.0] == nil }
            var round = 0
            while !open.isEmpty, round < 2 {
                round += 1
                let (c, d) = await ask(prompt(out, range, open), step: "\(label): part \(bi + 1) of \(ranges.count)")
                if Task.isCancelled { return (out, "Cancelled.") }
                guard (200..<300).contains(c) else { return (out, GeminiTranslate.message(status: c, body: d, done: bi, of: ranges.count)) }
                let text = GeminiAPI.responseText(d) ?? ""
                let r = GeminiTranslate.accepted(open, answer: GeminiAPI.parseLines(text))
                out.merge(r.ok) { $1 }
                await finish(text, open, &out)
                let missing = Set(r.missing)
                open = open.filter { missing.contains($0.0) }
            }
            if !open.isEmpty { DebugLog.write("gemini: \(label), part \(bi + 1): \(open.count) lines without an answer") }
        }
        return (out, nil)
    }

    /// Step 1: the heard lines, corrected. `keep` gets the lines and the names after every part.
    func correct(_ lines: [String], done: [Int: String], keep: @MainActor ([Int: String], [String]) -> Void) async -> (lines: [Int: String], error: String?) {
        await parts(lines, label: "Gemini corrects the \(context.from)", done: done, prompt: { out, range, open in
            func line(_ i: Int) -> String { out[i + 1] ?? lines[i] }
            return GeminiTranslate.correctPrompt(context, names: names,
                                                 earlier: (max(0, range.lowerBound - GeminiTranslate.before)..<range.lowerBound).map(line),
                                                 later: (range.upperBound..<min(lines.count, range.upperBound + GeminiTranslate.after)).map(line), batch: open)
        }, finish: { text, _, out in
            learn(GeminiTranslate.listedNames(text, in: Array(out.values)))
            keep(out, names)
        })
    }

    /// Step 2: the translation. A line that lost a name is asked once more.
    func translate(_ lines: [String], done: [Int: String], keep: @MainActor ([Int: String]) -> Void) async -> (lines: [Int: String], error: String?) {
        await parts(lines, label: "Gemini translates", done: done, prompt: { out, range, open in
            let earlier = (max(0, range.lowerBound - GeminiTranslate.translatedBefore)..<range.lowerBound).compactMap { i in out[i + 1].map { "\(lines[i]) => \($0)" } }
            return GeminiTranslate.prompt(context, names: names, earlier: earlier, batch: open)
        }, finish: { _, open, out in
            let lost = open.compactMap { n, s -> (Int, String, String, [String])? in
                guard let t = out[n] else { return nil }
                let l = GeminiTranslate.lostNames(s, t, names: names)
                return l.isEmpty ? nil : (n, s, t, l)
            }
            if !lost.isEmpty {
                let (c, d) = await ask(GeminiTranslate.namesPrompt(context, lines: lost), step: "Gemini checks the names")
                if (200..<300).contains(c) {
                    let r = GeminiTranslate.accepted(lost.map { ($0.0, $0.1) }, answer: GeminiAPI.parseLines(GeminiAPI.responseText(d) ?? ""))
                    out.merge(r.ok) { $1 }
                }
                DebugLog.write("gemini: \(lost.count) lines asked again for a name, HTTP \(c)")
            }
            keep(out)
        })
    }
}
