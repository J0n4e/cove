import Foundation

// "Create subtitles…" in the Subtitles window: a new subtitle out of an existing one in another language, or out of
// the sound (SoundListener.swift), translated by Gemini (GeminiTranslate.swift). Here the pure parts: heard words →
// lines → cues, the stretches to listen to again, and the line that says it was made with AI.
// Tested in Tests/CreateSubtitlesTests.swift.

/// One recognised word (or short run of words) with its time in the film.
struct HeardWord: Equatable, Sendable {
    var start: Double
    var end: Double
    var text: String
    /// 0…1 when the recogniser says how sure it is
    var sure: Double?
}

/// One subtitle line with its time, before it becomes an SRT cue.
struct TimedLine: Equatable, Sendable {
    var start: Double
    var end: Double
    var text: String
}

enum CreatedSubtitle {
    /// A silence longer than this starts a new line
    nonisolated static let pause = 0.8
    nonisolated static let maxLetters = 84
    nonisolated static let maxSeconds = 6.0
    nonisolated static let minSeconds = 1.0
    nonisolated static let rowLetters = 42

    // MARK: Words → lines

    nonisolated static func lines(_ words: [HeardWord]) -> [TimedLine] {
        var out: [TimedLine] = []
        var cur: [HeardWord] = []
        func flush() {
            for p in split(cur) {
                let t = p.map(\.text).joined(separator: " ")
                if let a = p.first, let b = p.last, !isNoise(t) { out.append(TimedLine(start: a.start, end: b.end, text: t)) }
            }
            cur = []
        }
        for w in withoutRepeats(words.sorted { $0.start < $1.start }) {
            if let l = cur.last, w.start - l.end > pause || endsSentence(l.text) { flush() }
            cur.append(w)
        }
        flush()
        return readable(out)
    }

    nonisolated private static func letters(_ w: ArraySlice<HeardWord>) -> Int { w.reduce(-1) { $0 + $1.text.count + 1 } }

    /// A sentence too long for one line, in parts of about the same length, so no last word stands alone.
    nonisolated static func split(_ words: [HeardWord]) -> [ArraySlice<HeardWord>] {
        guard let a = words.first, let b = words.last else { return [] }
        let all = letters(words[...])
        var n = max(1, Int((Double(all) / Double(maxLetters)).rounded(.up)), Int(((b.end - a.start) / maxSeconds).rounded(.up)))
        while true {
            n = min(n, words.count)
            var parts: [ArraySlice<HeardWord>] = [], from = 0, sum = 0
            for i in words.indices {
                sum += words[i].text.count + 1
                if parts.count < n - 1, sum * n >= (all + 1) * (parts.count + 1) { parts.append(words[from...i]); from = i + 1 }
            }
            if from < words.count { parts.append(words[from...]) }
            let fits = parts.allSatisfy { letters($0) <= maxLetters && ($0.last?.end ?? 0) - ($0.first?.start ?? 0) <= maxSeconds }
            if fits || n == words.count { return parts }
            n += 1
        }
    }

    /// Sounds that aren't words; repeated letters count once ("Hmmm", "Ooh").
    nonisolated static let sounds: Set<String> = ["a", "ah", "ahh", "aha", "o", "oh", "uh", "um", "er", "h", "hm", "m", "hu", "huh", "eh", "ha", "hah", "heh", "ugh", "ow"]

    /// Nothing but a sound ("Huh?", "Oh, oh!") or no letters at all: not worth a line.
    nonisolated static func isNoise(_ s: String) -> Bool {
        let words = s.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber })
        return words.allSatisfy { w in
            var k = ""
            for ch in w where k.last != ch { k.append(ch) }
            return sounds.contains(k)
        }
    }

    nonisolated static func endsSentence(_ s: String) -> Bool { s.last.map { ".?!\u{2026}".contains($0) } ?? false }

    /// "oh oh oh oh oh" → at most three in a row.
    nonisolated static func withoutRepeats(_ words: [HeardWord], limit: Int = 3) -> [HeardWord] {
        var out: [HeardWord] = [], last = "", n = 0
        for w in words {
            let k = w.text.lowercased().filter { $0.isLetter || $0.isNumber }
            n = k == last ? n + 1 : 1
            last = k
            if n <= limit { out.append(w) }
        }
        return out
    }

    /// Short lines stay on screen long enough to read, without running into the next one.
    nonisolated static func readable(_ lines: [TimedLine]) -> [TimedLine] {
        var out = lines
        for i in out.indices {
            let want = max(minSeconds, Double(out[i].text.count) / 20)
            let next = i + 1 < out.count ? out[i + 1].start - 0.05 : .infinity
            out[i].end = max(out[i].start + 0.3, min(max(out[i].end, out[i].start + want), next))
        }
        return out
    }

    // MARK: Listening again where nothing was heard

    struct Window: Equatable, Sendable { var start: Double; var end: Double }

    /// Stretches without a word, cut into overlapping pieces: a short piece often gives lines one long pass missed.
    nonisolated static func quietWindows(_ words: [HeardWord], duration: Double, longerThan gap: Double = 5,
                                         piece: Double = 28, overlap: Double = 2, limit: Int = 240) -> [Window] {
        var out: [Window] = [], at = 0.0
        let sorted = words.sorted { $0.start < $1.start }
        for w in sorted + [HeardWord(start: duration, end: duration, text: "")] {
            let end = w.start
            if end - at >= gap {
                var s = max(0, at - 0.5)
                let stop = min(duration, end + 0.5)
                while s < stop - 1 {
                    out.append(Window(start: s, end: min(stop, s + piece)))
                    if s + piece >= stop { break }
                    s += piece - overlap
                }
            }
            at = max(at, w.end)
        }
        return Array(out.prefix(limit))
    }

    /// The words of the second listening that fall where nothing was heard the first time.
    nonisolated static func merged(_ first: [HeardWord], again: [HeardWord], minSure: Double = 0.3) -> [HeardWord] {
        var out = first.sorted { $0.start < $1.start }
        for w in again.sorted(by: { $0.start < $1.start }) {
            if let s = w.sure, s < minSure { continue }
            let free = !out.contains { $0.start < w.end - 0.05 && $0.end > w.start + 0.05 }
            if free { out.append(w) }
        }
        return out.sorted { $0.start < $1.start }
    }

    // MARK: Cues

    nonisolated static func timestamp(_ t: Double) -> String {
        let ms = max(0, Int((t * 1000).rounded()))
        return String(format: "%02d:%02d:%02d,%03d", ms / 3_600_000, ms / 60_000 % 60, ms / 1000 % 60, ms % 1000)
    }

    nonisolated static func timing(_ a: Double, _ b: Double) -> String { timestamp(a) + " --> " + timestamp(b) }

    nonisolated static func seconds(_ stamp: String) -> Double? {
        let p = stamp.trimmingCharacters(in: .whitespaces).prefix { $0 != " " }.replacingOccurrences(of: ",", with: ".").split(separator: ":")
        guard p.count == 3, let h = Double(p[0]), let m = Double(p[1]), let s = Double(p[2]) else { return nil }
        return h * 3600 + m * 60 + s
    }

    nonisolated static func span(_ timing: String) -> (Double, Double)? {
        let p = timing.components(separatedBy: "-->")
        guard p.count == 2, let a = seconds(p[0]), let b = seconds(p[1]) else { return nil }
        return (a, b)
    }

    nonisolated static func cues(_ lines: [TimedLine]) -> [RepairCue] {
        lines.enumerated().map { RepairCue(number: String($0.offset + 1), timing: timing($0.element.start, $0.element.end), lines: rows($0.element.text)) }
    }

    /// One row up to 42 letters, else two of about the same length; a dialogue ("- Hi. - Hello.") keeps its rows.
    nonisolated static func rows(_ text: String) -> [String] {
        let parts = text.components(separatedBy: GeminiAPI.lineBreak).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        if parts.count > 1, parts.contains(where: { $0.hasPrefix("-") || $0.hasPrefix("\u{2013}") }) { return parts }
        let t = parts.joined(separator: " ")
        guard t.count > rowLetters else { return t.isEmpty ? [] : [t] }
        let chars = Array(t), middle = chars.count / 2
        guard let cut = chars.indices.filter({ chars[$0] == " " }).min(by: { abs($0 - middle) < abs($1 - middle) }) else { return [t] }
        return [String(chars[..<cut]), String(chars[(cut + 1)...])]
    }

    // MARK: The line that says so

    nonisolated static func label(_ language: String) -> String { language == "ro" ? "[Subtitrare f\u{0103}cut\u{0103} cu AI]" : "[Subtitle made with AI]" }

    /// The line from `labelled`, when Cove reads such a file again.
    nonisolated static func isLabel(_ c: RepairCue) -> Bool { [label("ro"), label("en")].contains(c.lines.joined(separator: " ")) }

    /// Three seconds in the first free moment, so a made subtitle is never taken for a translator's work.
    nonisolated static func labelled(_ cues: [RepairCue], language: String) -> [RepairCue] {
        let need = 3.2
        var at = 0.0, place = cues.count
        for (i, c) in cues.enumerated() {
            guard let (a, b) = span(c.timing) else { continue }
            if a - at >= need { place = i; break }
            at = max(at, b)
        }
        var out = cues
        out.insert(RepairCue(number: "", timing: timing(at + 0.1, at + 3.1), lines: [label(language)]), at: place)
        for i in out.indices { out[i].number = String(i + 1) }
        return out
    }
}
