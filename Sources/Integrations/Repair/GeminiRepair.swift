import Foundation

// Subtitle Repair level 3 with AI: Google Gemini restores the missing Romanian diacritics.
// Only the cue TEXT is sent (numbered 1…n, never the timings); the key travels in the x-goog-api-key header
// (never in the address, never logged). Every answer is checked: the same cues come back, and a word is only
// taken when it equals the original once diacritics are stripped; anything else keeps the original.
// Request building, parsing and checking are pure (tested in Tests/SubtitleRepairTests.swift).

/// The optional Gemini key (Settings → Subtitles → Repair), sealed on this Mac, never in a settings file.
enum GeminiKey {
    nonisolated static let name = "geminiApiKey"
    static var value: String? { SealedPrefs.get(name) }
    static var isSet: Bool { value != nil }
    static func set(_ k: String?) {
        let t = k?.trimmingCharacters(in: .whitespacesAndNewlines)
        SealedPrefs.set(t?.isEmpty == true ? nil : t, for: name)
    }
}

/// "Use AI (Gemini)" in the repair options: off = the built-in word list, with the key kept. The last choice stays.
enum GeminiChoice {
    nonisolated static let name = "repairUseGemini"
    nonisolated static func isOn(_ d: UserDefaults = .standard) -> Bool { d.object(forKey: name) as? Bool ?? true }
    /// A repair started now asks Gemini
    static var active: Bool { GeminiKey.isSet && isOn() }
}

enum GeminiAPI {
    nonisolated static let base = "https://generativelanguage.googleapis.com/v1beta"
    /// Used until the models list says otherwise (a retired model answers 404 → the newest flash is picked).
    /// (gemini-2.5-flash was shut down on 1 December 2026; Google names this one as its replacement.)
    nonisolated static let defaultModel = "gemini-3.5-flash-lite"
    nonisolated static let batchSize = 80
    /// Per batch; one retry on a timeout / no connection / 5xx.
    nonisolated static let batchTimeout: TimeInterval = 150
    /// Marks a line break inside a cue.
    nonisolated static let lineBreak = "<br>"

    nonisolated static func modelsRequest(key: String) -> URLRequest {
        var r = URLRequest(url: URL(string: base + "/models?pageSize=200")!, timeoutInterval: 20)
        r.httpMethod = "GET"
        r.setValue(key, forHTTPHeaderField: "x-goog-api-key")
        return r
    }

    nonisolated static func generateRequest(model: String, key: String, prompt: String) -> URLRequest {
        var r = URLRequest(url: URL(string: base + "/models/" + model + ":generateContent")!, timeoutInterval: batchTimeout)
        r.httpMethod = "POST"
        r.setValue(key, forHTTPHeaderField: "x-goog-api-key")
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        var config: [String: Any] = ["temperature": 0]
        if let t = thinkingConfig(model: model) { config["thinkingConfig"] = t }
        let body: [String: Any] = [
            "contents": [["role": "user", "parts": [["text": prompt]]]],
            "generationConfig": config,
        ]
        r.httpBody = try? JSONSerialization.data(withJSONObject: body)
        return r
    }

    /// Thinking off: 2.5 flash models think by default, which made a 150-line batch take minutes (timeouts).
    /// 2.5 flash takes a budget of 0 (2.5 pro rejects it). 3.x has levels instead: "minimal" on the flash-lite models and
    /// on 3.5 / 3.6 flash, which reject or ignore a budget; newer ones start at "low".
    nonisolated static func thinkingConfig(model: String) -> [String: Any]? {
        if model.hasPrefix("gemini-2.5-flash") { return ["thinkingBudget": 0] }
        let minimal = model.hasPrefix("gemini-3") && model.contains("flash-lite") || ["gemini-3.5-flash", "gemini-3.6-flash"].contains(model)
        if minimal { return ["thinkingLevel": "minimal"] }
        if ["gemini-helium", "gemini-4-hydrogen"].contains(model) { return ["thinkingLevel": "medium"] }   // Create subtitles: working out misheard lines
        if model.hasPrefix("gemini-3") || model.hasPrefix("gemini-4") { return ["thinkingLevel": "low"] }
        return nil
    }

    /// Cue indices in batches of `size`, in order.
    nonisolated static func batches(count: Int, size: Int = batchSize) -> [Range<Int>] {
        guard count > 0, size > 0 else { return [] }
        return stride(from: 0, to: count, by: size).map { $0..<min($0 + size, count) }
    }

    /// Worth another try: timed out (-1), no connection (0), busy / rate-limited (429) or a server error (5xx).
    nonisolated static func shouldRetry(status: Int) -> Bool {
        status == -1 || status == 0 || status == 429 || (500..<600).contains(status)
    }

    /// Waits before the 1st, 2nd and 3rd retry of a busy (429 / 5xx) batch; then the word list takes it.
    nonisolated static let backoff: [TimeInterval] = [2, 6, 15]
    /// A Retry-After longer than this is cut down (a batch never waits minutes).
    nonisolated static let maxRetryAfter: TimeInterval = 60

    /// How long to wait before retry number `attempt + 1`, or nil when no retry is left. A timeout or a lost
    /// connection is tried once more (another 150 s wait would be too long); 429 / 5xx up to three times with
    /// 2 s, 6 s, 15 s — or the server's Retry-After (seconds or an HTTP date) when it sends one.
    nonisolated static func retryDelay(status: Int, attempt: Int, retryAfter: String?, now: Date = Date()) -> TimeInterval? {
        guard shouldRetry(status: status), attempt >= 0 else { return nil }
        if status == -1 || status == 0 { return attempt == 0 ? backoff[0] : nil }
        guard attempt < backoff.count else { return nil }
        if let ra = retryAfter.flatMap({ parseRetryAfter($0, now: now) }) { return min(max(ra, 1), maxRetryAfter) }
        return backoff[attempt]
    }

    /// "Retry-After: 7" or "Retry-After: Wed, 21 Oct 2026 07:28:00 GMT" → seconds from `now` (nil if unreadable).
    nonisolated static func parseRetryAfter(_ v: String, now: Date = Date()) -> TimeInterval? {
        let t = v.trimmingCharacters(in: .whitespaces)
        if let n = Double(t), n >= 0 { return n }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "GMT")
        f.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        guard let d = f.date(from: t) else { return nil }
        return max(0, d.timeIntervalSince(now))
    }

    /// The text of one cue on one line (line breaks as <br>).
    nonisolated static func cueText(_ c: RepairCue) -> String { c.lines.joined(separator: lineBreak) }

    /// The instruction + "n<TAB>text" lines. `batch` holds (number, cue); timings are never part of it.
    nonisolated static func prompt(_ batch: [(Int, RepairCue)]) -> String {
        let head = """
        You restore Romanian diacritics (ă, â, î, ș, ț) in subtitle lines.
        Rules: only restore missing diacritics on letters. Never change, add, remove, reorder or translate words, \
        punctuation, spacing, numbers or the <br> marks, and never swap one word for another. Use ș and ț with \
        a comma below. If a line needs no change, return it unchanged. Never change web addresses, e-mails or \
        user names (www.subtitrari-noi.ro, nume@mail.com, Agentuoo7): copy them exactly. Keep colloquial words \
        such as \"tati\" and \"mami\" as they are.
        Romanian "ca" vs "că": keep "ca" in "ca ... să" (purpose: "ca să plecăm", "ca nimic din asta să nu fie \
        problema noastră") and in comparisons ("ca un", "ca o", "ca și", "ca și cum", "mai mult ca"). Write \
        "că" only for "that" after a verb ("știu că", "este că o să poți"). When unsure, leave the word as it is.
        Answer with exactly the same numbered lines, one per line, as NUMBER<TAB>TEXT, and nothing else.

        """
        return head + batch.map { "\($0.0)\t" + cueText($0.1) }.joined(separator: "\n")
    }

    /// The answer's text (all parts of the first candidate).
    nonisolated static func responseText(_ d: Data) -> String? {
        guard let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
              let c = (o["candidates"] as? [[String: Any]])?.first,
              let parts = (c["content"] as? [String: Any])?["parts"] as? [[String: Any]] else { return nil }
        let t = parts.compactMap { $0["text"] as? String }.joined()
        return t.isEmpty ? nil : t
    }

    /// "12<TAB>text" (also "12: text", "12. text", "12) text") → [12: "text"].
    nonisolated static func parseLines(_ text: String) -> [Int: String] {
        var out: [Int: String] = [:]
        for raw in text.components(separatedBy: "\n") {
            let line = raw.trimmingCharacters(in: .whitespaces)
            let digits = line.prefix { $0.isASCII && $0.isNumber }
            guard !digits.isEmpty, let n = Int(digits) else { continue }
            var rest = line.dropFirst(digits.count)
            guard let sep = rest.first, ["\t", ":", ".", ")", "|"].contains(sep) else { continue }
            rest = rest.dropFirst()
            out[n] = rest.trimmingCharacters(in: .whitespaces)
        }
        return out
    }

    /// The original line with each word replaced by the AI's word when it is the same word with other
    /// diacritics; a line whose words don't line up stays as it was. Words inside web addresses, e-mails and user
    /// names, and allow-listed plain words ("tati"), always stay as they were (a change there counts as unsure).
    /// Returns the line, how many words changed and how many changes were put back.
    nonisolated static func merge(original: String, ai: String, plain: Set<String> = RoPlainWords.all) -> (String, Int, Int) {
        let ow = Romanian.words(original), aw = Romanian.words(ai)
        guard ow.count == aw.count else { return (original, 0, 0) }
        let protected = Romanian.protectedRanges(original)
        var out = "", last = original.startIndex, changed = 0, reverted = 0
        for (o, a) in zip(ow, aw) {
            out += original[last..<o.lowerBound]
            let ow1 = String(original[o]), aw1 = String(ai[a]).precomposedStringWithCanonicalMapping
            if aw1 != ow1, Romanian.strip(aw1) == Romanian.strip(ow1) {
                if Romanian.isProtected(o, in: protected) || plain.contains(ow1.lowercased()) {
                    out += ow1; reverted += 1
                } else {
                    out += aw1; changed += 1
                }
            } else {
                out += ow1
            }
            last = o.upperBound
        }
        out += original[last...]
        return (out, changed, reverted)
    }

    struct BatchResult: Equatable, Sendable {
        var cues: [RepairCue]
        var fixed = 0
        var keptLines = 0
        /// "ca" words Gemini turned into "că" that the ca … să / comparison check put back (left as they were).
        var unsure = 0
        var rejected = false
    }

    /// Checks one answer: the same numbers must come back (else the whole batch is kept); per cue the same
    /// number of <br> lines (else the cue is kept); per word only diacritic changes (else the word is kept).
    /// Numbers and timings are copied from the originals, never from the answer.
    nonisolated static func validate(_ batch: [(Int, RepairCue)], answer: [Int: String]) -> BatchResult {
        var r = BatchResult(cues: batch.map { $0.1 })
        guard Set(answer.keys) == Set(batch.map { $0.0 }), answer.count == batch.count else {
            r.rejected = true
            return r
        }
        for (i, (n, cue)) in batch.enumerated() {
            guard let a = answer[n] else { continue }
            let parts = a.components(separatedBy: lineBreak)
            guard parts.count == cue.lines.count else { r.keptLines += 1; continue }
            var changedHere = 0
            for (j, line) in cue.lines.enumerated() {
                let (merged, changed, kept) = merge(original: line, ai: parts[j])
                r.cues[i].lines[j] = merged
                changedHere += changed
                r.unsure += kept
            }
            let (guarded, reverted) = RomanianCa.guardCa(original: cue.lines, merged: r.cues[i].lines)
            r.cues[i].lines = guarded
            r.fixed += changedHere - reverted
            r.unsure += reverted
        }
        return r
    }

    /// The newest general "flash" model that can generate text, from GET /models.
    nonisolated static func pickModel(_ d: Data) -> String? {
        guard let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
              let models = o["models"] as? [[String: Any]] else { return nil }
        let skip = ["lite", "image", "tts", "audio", "live", "thinking", "8b", "embedding", "vision"]
        func version(_ n: String) -> Double {
            Double(n.replacingOccurrences(of: "gemini-", with: "").prefix { $0.isNumber || $0 == "." }) ?? 0
        }
        let names: [String] = models.compactMap { m in
            guard let name = (m["name"] as? String)?.replacingOccurrences(of: "models/", with: ""),
                  name.hasPrefix("gemini-"), name.contains("flash"),
                  ((m["supportedGenerationMethods"] as? [String]) ?? []).contains("generateContent"),
                  !skip.contains(where: { name.contains($0) }) else { return nil }
            return name
        }
        let stable = names.filter { !$0.contains("preview") && !$0.contains("exp") }
        let pool = stable.isEmpty ? names : stable
        return pool.max { a, b in
            version(a) != version(b) ? version(a) < version(b) : (a.count != b.count ? a.count > b.count : a > b)
        }
    }

    /// A plain sentence for a failed call.
    nonisolated static func message(status: Int, body: Data) -> String {
        let text = String(decoding: body.prefix(2000), as: UTF8.self)
        switch status {
        case 0: return "Couldn't reach Gemini."
        case -1: return "Gemini took too long to answer."
        case 400 where text.contains("API_KEY_INVALID") || text.lowercased().contains("api key not valid"),
             401, 403: return "Gemini refused the key. Check it in Settings \u{2192} Subtitles \u{2192} Repair."
        case 429: return "Gemini's free limit is used up for now. Try again later, or repair with the built-in word list."
        default: return "Gemini answered with error \(status)."
        }
    }
}

/// The calls (key from GeminiKey; nothing about the key or the text is logged).
enum GeminiClient {
    static func send(_ r: URLRequest) async -> (Int, Data) {
        let (c, d, _) = await sendFull(r)
        return (c, d)
    }

    /// Status, body and the Retry-After header (if any).
    static func sendFull(_ r: URLRequest) async -> (Int, Data, String?) {
        do {
            let (d, resp) = try await Net.session.data(for: r)
            let h = resp as? HTTPURLResponse
            return (h?.statusCode ?? 0, d, h?.value(forHTTPHeaderField: "Retry-After"))
        } catch {
            let e = error as NSError
            DebugLog.write("gemini: request failed \(e.domain) \(e.code)")
            return (e.domain == NSURLErrorDomain && e.code == NSURLErrorTimedOut ? -1 : 0, Data(), nil)
        }
    }

    /// Settings' Test button: nil = the key works.
    static func test(key: String) async -> String? {
        let (c, d) = await send(GeminiAPI.modelsRequest(key: key))
        DebugLog.write("gemini: test HTTP \(c)")
        if (200..<300).contains(c) { return GeminiAPI.pickModel(d) == nil ? "The key works, but no Gemini flash model is offered to it." : nil }
        return GeminiAPI.message(status: c, body: d)
    }

    struct Outcome: Equatable, Sendable {
        var cues: [RepairCue]
        var fixed = 0
        var keptLines = 0
        /// Words left as they were because the ca/că check wasn't sure (see RomanianCa).
        var unsure = 0
        /// Set when NO batch worked (nothing changed then).
        var error: String?
        /// Cue ranges Gemini couldn't do; the word list takes them.
        var failed: [Range<Int>] = []
        var lastError: String?
        var batchCount = 0
    }

    /// All cues in batches of ~80, one after the other (progress: "Gemini: batch 3 of 19"). A batch that fails
    /// twice is left for the word list; the others keep Gemini's result. Logs model, batch count and timings only.
    static func restore(_ cues: [RepairCue], key: String, progress: @escaping @MainActor (String) -> Void = { _ in }) async -> Outcome {
        var out = Outcome(cues: cues)
        var model = GeminiAPI.defaultModel
        let ranges = GeminiAPI.batches(count: cues.count)
        out.batchCount = ranges.count
        let started = Date()
        DebugLog.write("gemini: model \(model), \(cues.count) cues in \(ranges.count) batches")
        for (bi, range) in ranges.enumerated() {
            if Task.isCancelled { out.error = "Cancelled."; return out }
            await progress("Gemini: batch \(bi + 1) of \(ranges.count)\u{2026}")
            let batch = range.map { ($0 + 1, cues[$0]) }
            let t0 = Date()
            var (c, d, retryAfter) = await sendFull(GeminiAPI.generateRequest(model: model, key: key, prompt: GeminiAPI.prompt(batch)))
            if c == 404 {   // model retired: ask which flash model is current, once
                let (mc, md) = await send(GeminiAPI.modelsRequest(key: key))
                if (200..<300).contains(mc), let m = GeminiAPI.pickModel(md), m != model {
                    DebugLog.write("gemini: switching model to \(m)")
                    model = m
                    (c, d, retryAfter) = await sendFull(GeminiAPI.generateRequest(model: model, key: key, prompt: GeminiAPI.prompt(batch)))
                }
            }
            // Busy (503 / 429 / 5xx): wait 2 s, 6 s, 15 s (or the server's Retry-After) before giving the batch up
            var attempt = 0
            while !Task.isCancelled,
                  let wait = GeminiAPI.retryDelay(status: c, attempt: attempt, retryAfter: retryAfter) {
                DebugLog.write("gemini: batch \(bi + 1) HTTP \(c), waiting \(Int(wait)) s before retry \(attempt + 1)"
                               + (retryAfter != nil ? " (Retry-After)" : ""))
                await progress("Gemini is busy: batch \(bi + 1) of \(ranges.count) again in \(Int(wait)) s\u{2026}")
                try? await Task.sleep(for: .seconds(wait))
                if Task.isCancelled { break }
                attempt += 1
                (c, d, retryAfter) = await sendFull(GeminiAPI.generateRequest(model: model, key: key, prompt: GeminiAPI.prompt(batch)))
            }
            let secs = String(format: "%.1f", Date().timeIntervalSince(t0))
            DebugLog.write("gemini: batch \(bi + 1)/\(ranges.count) HTTP \(c) in \(secs) s")
            guard (200..<300).contains(c), let text = GeminiAPI.responseText(d) else {
                out.failed.append(range)
                out.lastError = (200..<300).contains(c) ? "Gemini sent an empty answer." : GeminiAPI.message(status: c, body: d)
                DebugLog.write("gemini: batch \(bi + 1) failed, word list takes cues \(range.lowerBound + 1)-\(range.upperBound)")
                // a refused key or a used-up limit won't get better for the next batches
                if [400, 401, 403, 429].contains(c) {
                    for r in ranges[(bi + 1)...] { out.failed.append(r) }
                    break
                }
                continue
            }
            let r = GeminiAPI.validate(batch, answer: GeminiAPI.parseLines(text))
            if r.rejected { DebugLog.write("gemini: batch \(bi + 1) answer did not match, kept as it was") }
            for (k, cue) in r.cues.enumerated() { out.cues[range.lowerBound + k] = cue }
            out.fixed += r.fixed
            out.keptLines += r.rejected ? batch.count : r.keptLines
            out.unsure += r.unsure
        }
        DebugLog.write("gemini: done in \(String(format: "%.1f", Date().timeIntervalSince(started))) s, \(out.failed.count) of \(ranges.count) batches failed")
        if !ranges.isEmpty, out.failed.count == ranges.count {
            out.cues = cues; out.fixed = 0; out.keptLines = 0; out.unsure = 0
            out.error = out.lastError ?? "no answer"
        }
        return out
    }
}

/// The ca / că check after Gemini (pure, tested in Tests/RepairReviewTests.swift). Gemini sometimes writes "că"
/// where Romanian needs "ca": "Ca să facem ca nimic din asta să nu fie problema marinei". A "că" Gemini made out
/// of an original "ca" goes back to "ca" (and counts as left unsure) when, within the same cue:
///  1. the next word is un / o / și / si (a comparison: "ca un copil", "ca o pasăre", "ca și cum") — except
///     "ca o să" ("Prima este că o să poți": "o să" is the future, so "că" is right);
///  2. the next word is să ("ca să");
///  3. the word before isn't a "that" verb (este, e, era, zice, spune, cred, știu …) and one of the next
///     2–6 words is "să" that is not the future "o să" ("ca nimic din asta să nu fie" → ca);
///  4. the words before are "mai mult" / "mai puțin" ("mai mult ca").
/// Everything else keeps Gemini's "că".
enum RomanianCa {
    nonisolated static let comparisonNext: Set<String> = ["un", "o", "\u{0219}i", "\u{015F}i", "si"]
    nonisolated static let sa: Set<String> = ["să", "sa"]
    /// Verbs after which "că" means "that" ("știu că …"): a later "să" there belongs to another clause.
    nonisolated static let thatVerbs: Set<String> = [
        "este", "e", "era", "fost", "zice", "zis", "spune", "spus", "spun", "cred", "crezi", "credea", "știu", "stiu",
        "știi", "stii", "știa", "stia", "știm", "stim", "sper", "vezi", "văd", "vad", "sigur", "pare", "ştiu", "ştii",
        "auzit", "aflat", "înseamnă", "inseamna", "recunosc", "uite", "promit", "jur",
    ]

    /// Whether the "ca" at `k` of `words` (lower-cased, the ORIGINAL words) must stay "ca".
    nonisolated static func mustStayCa(_ words: [String], at k: Int) -> Bool {
        guard k + 1 < words.count else { return false }
        let next = words[k + 1]
        if next == "o", k + 2 < words.count, sa.contains(words[k + 2]) { return false }   // că o să
        if comparisonNext.contains(next) { return true }
        if sa.contains(next) { return true }
        if k >= 2, words[k - 2] == "mai", ["mult", "puțin", "putin", "puţin"].contains(words[k - 1]) { return true }
        if k >= 1, thatVerbs.contains(words[k - 1]) { return false }
        let end = min(words.count - 1, k + 6)
        if k + 2 <= end {
            for j in (k + 2)...end where sa.contains(words[j]) && words[j - 1] != "o" { return true }
        }
        return false
    }

    /// The cue's merged lines with each wrong "că" put back to the original "ca"; returns how many.
    nonisolated static func guardCa(original: [String], merged: [String]) -> ([String], Int) {
        guard original.count == merged.count else { return (merged, 0) }
        var flat: [String] = []           // original words of the whole cue, lower-cased
        var pos: [(Int, Int)] = []     // (line, word index in line)
        for (li, line) in original.enumerated() {
            for (wi, r) in Romanian.words(line).enumerated() {
                flat.append(String(line[r]).precomposedStringWithCanonicalMapping.lowercased())
                pos.append((li, wi))
            }
        }
        var revert: [Int: Set<Int>] = [:]   // line → word indexes
        for (k, w) in flat.enumerated() where w == "ca" {
            let (li, wi) = pos[k]
            let mw = Romanian.words(merged[li])
            guard mw.count == Romanian.words(original[li]).count, wi < mw.count,
                  String(merged[li][mw[wi]]).precomposedStringWithCanonicalMapping.lowercased() == "că",
                  mustStayCa(flat, at: k) else { continue }
            revert[li, default: []].insert(wi)
        }
        guard !revert.isEmpty else { return (merged, 0) }
        var out = merged, n = 0
        for (li, idx) in revert {
            let ow = Romanian.words(original[li]), mw = Romanian.words(merged[li])
            var line = merged[li]
            for wi in idx.sorted(by: >) {   // from the end: earlier ranges stay valid
                let orig = String(original[li][ow[wi]])
                let r = mw[wi]
                let lo = line.index(line.startIndex, offsetBy: merged[li].distance(from: merged[li].startIndex, to: r.lowerBound))
                let hi = line.index(lo, offsetBy: merged[li].distance(from: r.lowerBound, to: r.upperBound))
                line.replaceSubrange(lo..<hi, with: orig)
                n += 1
            }
            out[li] = line
        }
        return (out, n)
    }
}
