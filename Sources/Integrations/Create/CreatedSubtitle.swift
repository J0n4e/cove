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
        for var w in withoutRepeats(words.sorted { $0.start < $1.start }) {
            w.end = min(w.end, w.start + max(2, Double(w.text.count) * 0.25))   // a word drawn out over music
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

    nonisolated static let titles: Set<String> = ["mr", "mrs", "ms", "dr", "st", "prof", "sgt", "lt", "col", "gen", "capt"]

    /// "Mr." and "St." are followed by a name, they end nothing.
    nonisolated static func endsSentence(_ s: String) -> Bool {
        guard let last = s.last, ".?!\u{2026}".contains(last) else { return false }
        let word = s.split(separator: " ").last.map { $0.lowercased().filter(\.isLetter) } ?? ""
        return !(last == "." && titles.contains(word))
    }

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

    nonisolated static func tokens(_ s: String) -> [String] {
        s.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber && $0 != "'" }).map(String.init)
    }

    /// The words of the second listening that fall where nothing was heard the first time. A short piece starts just before
    /// the silence, so it often hears the last words of the line before again ("for you." + "you."): those go.
    nonisolated static func merged(_ first: [HeardWord], again: [HeardWord], minSure: Double = 0.3) -> [HeardWord] {
        let heard = first.sorted { $0.start < $1.start }
        var fresh: [HeardWord] = []
        for w in again.sorted(by: { $0.start < $1.start }) {
            if let s = w.sure, s < minSure { continue }
            let free = !(heard + fresh.suffix(20)).contains { $0.start < w.end - 0.05 && $0.end > w.start + 0.05 }
            if free { fresh.append(w) }
        }
        var out = heard, i = 0, h = 0
        while i < fresh.count {
            while h < heard.count, heard[h].start <= fresh[i].start { h += 1 }
            var j = i
            while j < fresh.count, h == heard.count || fresh[j].start < heard[h].start { j += 1 }
            out += withoutEcho(Array(fresh[i..<j]), after: heard[max(0, h - 6)..<h])
            i = j
        }
        return out.sorted { $0.start < $1.start }
    }

    nonisolated private static func withoutEcho(_ run: [HeardWord], after before: ArraySlice<HeardWord>) -> [HeardWord] {
        guard let a = run.first, let b = before.last, a.start - b.end < 1.5 else { return run }
        for n in stride(from: min(run.count, before.count), to: 0, by: -1) {
            let stops = n == run.count || run[n].start - run[n - 1].end > 0.25 || endsSentence(run[n - 1].text)
            if stops, run.prefix(n).flatMap({ tokens($0.text) }) == before.suffix(n).flatMap({ tokens($0.text) }) { return Array(run.dropFirst(n)) }
        }
        return run
    }

    // MARK: The finished lines

    /// Gemini's answer for a line that is sung
    nonisolated static let song = "\u{266A}"
    nonisolated static let fastest = 25.0
    nonisolated static let comfortable = 17.0

    struct Polished: Equatable, Sendable {
        var before: [RepairCue] = []
        var after: [RepairCue] = []
        var songs = 0
        var echoes = 0
    }

    private struct Pair { var a: Double; var b: Double; var from: [String]; var to: [String] }

    /// Heard lines and their translation, side by side: sung lines and repeated endings go, a line too short to read joins
    /// the next one, and every line stays as long as the next one lets it.
    nonisolated static func polished(_ before: [RepairCue], _ after: [RepairCue]) -> Polished {
        var r = Polished(), all: [Pair] = []
        for (x, y) in zip(before, after) {
            guard let (a, b) = span(x.timing) else { continue }
            let text = x.lines.joined(separator: " ")
            if text.contains(song), tokens(text).isEmpty { r.songs += 1; continue }
            if let p = all.last, a - p.b < 1.5, isEcho(text, of: p.from.joined(separator: " ")) { r.echoes += 1; continue }
            all.append(Pair(a: a, b: b, from: x.lines, to: y.lines))
        }
        var out: [Pair] = []
        for (i, p) in all.enumerated() {
            let next = i + 1 < all.count ? all[i + 1].a : .infinity
            if let l = out.last {
                let n = count(l.to) + 1 + count(p.to), alone = Double(count(l.to)) / max(0.1, p.a - l.a)
                let here = Double(count(p.to)) / max(0.1, next - p.a), both = Double(n) / max(0.1, min(next, p.b + 1) - l.a)
                let fast = max(alone, p.a - l.b < 0.5 ? here : 0)
                if fast > fastest, both < fast * 0.85, n <= maxLetters, count(l.from) + 1 + count(p.from) <= maxLetters, p.b - l.a <= maxSeconds + 1 {
                    out[out.count - 1] = Pair(a: l.a, b: p.b, from: joined(l.from, p.from), to: joined(l.to, p.to))
                    continue
                }
            }
            out.append(p)
        }
        for i in out.indices {
            let next = i + 1 < out.count ? out[i + 1].a - 0.04 : .infinity
            let want = max(minSeconds, Double(count(out[i].to)) / comfortable)
            out[i].b = max(out[i].a + 0.05, min(max(out[i].b, out[i].a + want), next))
            if out[i].b - out[i].a < want {   // a little earlier, when the line before is over
                let free = i > 0 ? out[i - 1].b + 0.04 : 0
                out[i].a = min(out[i].a, max(free, out[i].a - 0.4, out[i].b - want))
            }
        }
        for (i, p) in out.enumerated() {
            r.before.append(RepairCue(number: String(i + 1), timing: timing(p.a, p.b), lines: p.from))
            r.after.append(RepairCue(number: String(i + 1), timing: timing(p.a, p.b), lines: p.to))
        }
        return r
    }

    /// Time to read: a line stays half a second after the words and at least 1.5 s (longer for more letters), when the next one
    /// leaves room. It never goes earlier than before, and no line starts at another time.
    nonisolated static func unhurried(_ before: [RepairCue], _ after: [RepairCue]) -> (before: [RepairCue], after: [RepairCue]) {
        var x = before, y = after
        let times = after.map { span($0.timing) }
        for i in after.indices where i < before.count {
            guard let (a, b) = times[i] else { continue }
            let later = times[(i + 1)...].lazy.compactMap { $0?.0 }.first ?? .infinity
            let want = max(1.5, Double(count(after[i].lines)) / 14)
            let end = min(max(b + 0.5, a + want), later - 0.08, a + 7)
            guard end > b else { continue }
            x[i].timing = timing(a, end)
            y[i].timing = timing(a, end)
        }
        return (x, y)
    }

    nonisolated private static func count(_ rows: [String]) -> Int { rows.reduce(-1) { $0 + $1.count + 1 } }

    /// Two short lines keep a row each
    nonisolated private static func joined(_ x: [String], _ y: [String]) -> [String] {
        let a = x.joined(separator: " "), b = y.joined(separator: " ")
        return a.count <= rowLetters && b.count <= rowLetters ? [a, b] : rows(a + " " + b)
    }

    /// "you." after "I came here for you."
    nonisolated static func isEcho(_ s: String, of line: String) -> Bool {
        let a = tokens(s), b = tokens(line)
        return !a.isEmpty && a.count <= 4 && b.count > a.count && Array(b.suffix(a.count)) == a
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
