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

    /// Heard and translated: Gemini sends the corrected line and its translation
    var pairs: Bool { heard && from != to }
}

enum GeminiTranslate {
    nonisolated static let batchSize = 60
    /// A part is done in seconds; a longer silence means the model is overloaded
    nonisolated static let timeout: TimeInterval = 60
    /// Lines before the batch, sent along so the translator knows who is talking about what
    nonisolated static let before = 8

    nonisolated static func prompt(_ c: TranslateContext, earlier: [String], batch: [(Int, String)]) -> String {
        let job = c.from == c.to ? """
        You correct \(c.from) film subtitles. Change only what was misheard; keep everything else word for word.
        Keep names, numbers and the <br> marks. Answer every numbered line by itself: never join, split, skip or explain lines.

        """ : """
        You translate film subtitles from \(c.from) to \(c.to). Write natural, spoken \(c.to), as short as the original.
        Rules: NEVER translate names. Names of people, characters, animals, places, brands, products, films and shows stay \
        exactly as they are in \(c.from), even when a \(c.to) form exists. Keep numbers, <i> tags and the <br> marks. \
        Translate every numbered line by itself: never join, split, skip or explain lines.

        """
        var p = job
        if c.to == "Romanian" { p += "Use correct diacritics (\u{0103}, \u{00E2}, \u{00EE}, \u{0219}, \u{021B}, with a comma below).\n" }
        if c.heard {
            p += "The lines were written down by speech recognition. A word that makes no sense is probably misheard: use the title, "
                + "the plot, the names and the lines around it to work out what was said, and write that. A slogan or a name that comes back "
                + "is said the same way each time. When you can't tell, keep what is there.\n"
        }
        p += "Title: \(c.title)\n"
        if c.ownTitle.split(separator: " ").count > 1 {
            p += "When somebody is called \u{201C}\(c.ownTitle)\u{201D} in a line, that is a name: keep it exactly like that.\n"
        }
        if !c.plot.isEmpty { p += "Plot: \(c.plot.prefix(700).replacingOccurrences(of: "\n", with: " "))\n" }
        if !c.names.isEmpty { p += "Names: \(c.names.joined(separator: ", "))\n" }
        if !earlier.isEmpty { p += "The lines just before, only so you know the scene (don't answer them):\n" + earlier.joined(separator: "\n") + "\n" }
        let form = c.pairs ? "CORRECTED \(c.from) LINE \(pairMark) \(c.to) TRANSLATION" : c.from == c.to ? "CORRECTED LINE" : "TRANSLATION"
        p += "Answer with exactly the same numbered lines, one per line, as NUMBER<TAB>\(form), and nothing else.\n\n"
        return p + batch.map { "\($0.0)\t\($0.1)" }.joined(separator: "\n")
    }

    nonisolated static let pairMark = "|||"

    /// "Want more flan. ||| Vreți mai mult flan." → both; nil when one of them is missing.
    nonisolated static func pair(_ s: String) -> (original: String, translated: String)? {
        let p = s.components(separatedBy: pairMark).map { $0.trimmingCharacters(in: .whitespaces) }
        return p.count == 2 && !p[0].isEmpty && !p[1].isEmpty ? (p[0], p[1]) : nil
    }

    /// A correction much longer than the line isn't one: then the heard line stays.
    nonisolated static func correction(_ new: String, of old: String) -> String { new.count <= old.count * 2 + 20 ? new : old }

    /// The answers that can be used, and the numbers that are missing.
    nonisolated static func accepted(_ batch: [(Int, String)], answer: [Int: String], pairs: Bool = false) -> (ok: [Int: String], missing: [Int]) {
        var ok: [Int: String] = [:], missing: [Int] = []
        for (n, _) in batch {
            if let t = answer[n]?.trimmingCharacters(in: .whitespaces), !t.isEmpty, !t.contains("\u{FFFD}"), !pairs || pair(t) != nil { ok[n] = t } else { missing.append(n) }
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

extension GeminiClient {
    /// All lines in order. `done`: what an earlier try already has (by number); `keep` gets every finished part.
    static func translate(_ lines: [String], context: TranslateContext, key: String, done: [Int: String],
                          keep: @MainActor ([Int: String]) -> Void,
                          progress: @MainActor (String) -> Void) async -> (lines: [Int: String], error: String?) {
        var out = done
        var model = GeminiAPI.defaultModel
        let ranges = GeminiAPI.batches(count: lines.count, size: GeminiTranslate.batchSize)
        DebugLog.write("gemini: translate \(lines.count) lines in \(ranges.count) batches, \(done.count) already done")
        for (bi, range) in ranges.enumerated() {
            var open = range.map { ($0 + 1, lines[$0]) }.filter { out[$0.0] == nil }
            let earlier = Array(lines[max(0, range.lowerBound - GeminiTranslate.before)..<range.lowerBound])
            var round = 0
            while !open.isEmpty, round < 2 {   // the second round asks only for lines the first answer left out
                round += 1
                let prompt = GeminiTranslate.prompt(context, earlier: earlier, batch: open)
                var attempt = 0
                var c = 0, d = Data(), retryAfter: String?
                while true {
                    if Task.isCancelled { return (out, "Cancelled.") }
                    await progress("Gemini: batch \(bi + 1) of \(ranges.count)\u{2026}")
                    (c, d, retryAfter) = await sendFull(GeminiAPI.generateRequest(model: model, key: key, prompt: prompt, timeout: GeminiTranslate.timeout))
                    if c == 404 {   // model retired: the newest flash model, once
                        let (mc, md) = await send(GeminiAPI.modelsRequest(key: key))
                        if (200..<300).contains(mc), let m = GeminiAPI.pickModel(md), m != model { model = m; continue }
                    }
                    guard let wait = GeminiAPI.retryDelay(status: c, attempt: attempt, retryAfter: retryAfter) else {
                        // Still busy or silent: the other model, for this part and the rest
                        guard GeminiAPI.shouldRetry(status: c), c != 0, model != GeminiAPI.backupModel else { break }
                        DebugLog.write("gemini: \(model) answered \(c), trying \(GeminiAPI.backupModel)")
                        model = GeminiAPI.backupModel; attempt = 0
                        continue
                    }
                    attempt += 1
                    await progress("Gemini is busy: batch \(bi + 1) of \(ranges.count) again in \(Int(wait)) s\u{2026}")
                    try? await Task.sleep(for: .seconds(wait))
                }
                DebugLog.write("gemini: translate batch \(bi + 1)/\(ranges.count) HTTP \(c)")
                guard (200..<300).contains(c) else {
                    return (out, GeminiTranslate.message(status: c, body: d, done: bi, of: ranges.count))
                }
                let r = GeminiTranslate.accepted(open, answer: GeminiAPI.parseLines(GeminiAPI.responseText(d) ?? ""), pairs: context.pairs)
                out.merge(r.ok) { $1 }
                await keep(out)
                let missing = Set(r.missing)
                open = open.filter { missing.contains($0.0) }
            }
            if !open.isEmpty { DebugLog.write("gemini: translate batch \(bi + 1): \(open.count) lines without an answer") }
        }
        return (out, nil)
    }
}
