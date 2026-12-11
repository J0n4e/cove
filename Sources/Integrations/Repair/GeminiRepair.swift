import Foundation

// Subtitle Repair level 3 with AI: Google Gemini restores the missing Romanian diacritics.
// Only the cue TEXT is sent (numbered 1…n, never the timings); the key travels in the x-goog-api-key header
// (never in the address, never logged). Every answer is checked: the same cues come back, and a word is only
// taken when it equals the original once diacritics are stripped; anything else keeps the original.
// Request building, parsing and checking are pure (tested in Tests/SubtitleRepairTests.swift).

/// The optional Gemini key (Settings → Connect → Bazarr), sealed on this Mac, never in a settings file.
enum GeminiKey {
    nonisolated static let name = "geminiApiKey"
    static var value: String? { SealedPrefs.get(name) }
    static var isSet: Bool { value != nil }
    static func set(_ k: String?) {
        let t = k?.trimmingCharacters(in: .whitespacesAndNewlines)
        SealedPrefs.set(t?.isEmpty == true ? nil : t, for: name)
    }
}

enum GeminiAPI {
    nonisolated static let base = "https://generativelanguage.googleapis.com/v1beta"
    /// Used until the models list says otherwise (a retired model answers 404 → the newest flash is picked).
    nonisolated static let defaultModel = "gemini-2.5-flash"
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
    /// Only 2.5 flash accepts a budget of 0 (2.5 pro rejects it); 3.x uses thinkingLevel "low" (its minimum).
    nonisolated static func thinkingConfig(model: String) -> [String: Any]? {
        if model.hasPrefix("gemini-2.5-flash") { return ["thinkingBudget": 0] }
        if model.hasPrefix("gemini-3") { return ["thinkingLevel": "low"] }
        return nil
    }

    /// Cue indices in batches of `size`, in order.
    nonisolated static func batches(count: Int, size: Int = batchSize) -> [Range<Int>] {
        guard count > 0, size > 0 else { return [] }
        return stride(from: 0, to: count, by: size).map { $0..<min($0 + size, count) }
    }

    /// Worth one more try: timed out (-1), no connection (0) or a server error.
    nonisolated static func shouldRetry(status: Int) -> Bool { status == -1 || status == 0 || (500..<600).contains(status) }

    /// The text of one cue on one line (line breaks as <br>).
    nonisolated static func cueText(_ c: RepairCue) -> String { c.lines.joined(separator: lineBreak) }

    /// The instruction + "n<TAB>text" lines. `batch` holds (number, cue); timings are never part of it.
    nonisolated static func prompt(_ batch: [(Int, RepairCue)]) -> String {
        let head = """
        You restore Romanian diacritics (ă, â, î, ș, ț) in subtitle lines.
        Rules: only add or fix diacritics on letters. Never change, add, remove, reorder or translate words, \
        punctuation, spacing, numbers or the <br> marks. Use ș and ț with a comma below. If a line needs no \
        change, return it unchanged.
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
    /// diacritics; a line whose words don't line up stays as it was. Returns the line and how many words changed.
    nonisolated static func merge(original: String, ai: String) -> (String, Int) {
        let ow = Romanian.words(original), aw = Romanian.words(ai)
        guard ow.count == aw.count else { return (original, 0) }
        var out = "", last = original.startIndex, changed = 0
        for (o, a) in zip(ow, aw) {
            out += original[last..<o.lowerBound]
            let ow1 = String(original[o]), aw1 = String(ai[a]).precomposedStringWithCanonicalMapping
            if aw1 != ow1, Romanian.strip(aw1) == Romanian.strip(ow1) {
                out += aw1; changed += 1
            } else {
                out += ow1
            }
            last = o.upperBound
        }
        out += original[last...]
        return (out, changed)
    }

    struct BatchResult: Equatable, Sendable {
        var cues: [RepairCue]
        var fixed = 0
        var keptLines = 0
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
            for (j, line) in cue.lines.enumerated() {
                let (merged, changed) = merge(original: line, ai: parts[j])
                r.cues[i].lines[j] = merged
                r.fixed += changed
            }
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
             401, 403: return "Gemini refused the key. Check it in Settings \u{2192} Connect \u{2192} Bazarr."
        case 429: return "Gemini's free limit is used up for now. Try again later, or repair with the built-in word list."
        default: return "Gemini answered with error \(status)."
        }
    }
}

/// The calls (key from GeminiKey; nothing about the key or the text is logged).
enum GeminiClient {
    static func send(_ r: URLRequest) async -> (Int, Data) {
        do {
            let (d, resp) = try await Net.session.data(for: r)
            return ((resp as? HTTPURLResponse)?.statusCode ?? 0, d)
        } catch {
            let e = error as NSError
            DebugLog.write("gemini: request failed \(e.domain) \(e.code)")
            return (e.domain == NSURLErrorDomain && e.code == NSURLErrorTimedOut ? -1 : 0, Data())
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
            var (c, d) = await send(GeminiAPI.generateRequest(model: model, key: key, prompt: GeminiAPI.prompt(batch)))
            if c == 404 {   // model retired: ask which flash model is current, once
                let (mc, md) = await send(GeminiAPI.modelsRequest(key: key))
                if (200..<300).contains(mc), let m = GeminiAPI.pickModel(md), m != model {
                    DebugLog.write("gemini: switching model to \(m)")
                    model = m
                    (c, d) = await send(GeminiAPI.generateRequest(model: model, key: key, prompt: GeminiAPI.prompt(batch)))
                }
            }
            if GeminiAPI.shouldRetry(status: c), !Task.isCancelled {
                DebugLog.write("gemini: batch \(bi + 1) HTTP \(c), retrying once")
                (c, d) = await send(GeminiAPI.generateRequest(model: model, key: key, prompt: GeminiAPI.prompt(batch)))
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
        }
        DebugLog.write("gemini: done in \(String(format: "%.1f", Date().timeIntervalSince(started))) s, \(out.failed.count) of \(ranges.count) batches failed")
        if !ranges.isEmpty, out.failed.count == ranges.count {
            out.cues = cues; out.fixed = 0; out.keptLines = 0
            out.error = out.lastError ?? "no answer"
        }
        return out
    }
}
