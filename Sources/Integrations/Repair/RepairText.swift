import Foundation

// Subtitle Repair, the text side (pure, tested in Tests/SubtitleRepairTests.swift): SRT cues kept exactly as
// written (number + timing line are never changed), Romanian letter helpers, and the row badges
// ("⚠ No diacritics" / "⚠ Broken characters").

/// One SRT cue: its number line and timing line, kept as they are, and its text lines.
struct RepairCue: Equatable, Sendable {
    var number: String
    var timing: String
    var lines: [String]
}

enum RepairSRT {
    /// The cues of an SRT text; nil when it doesn't look like SRT (no timing line at all).
    nonisolated static func parse(_ text: String) -> [RepairCue]? {
        var body = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        if body.hasPrefix("\u{FEFF}") { body.removeFirst() }
        var cues: [RepairCue] = []
        var block: [String] = []
        func flush() {
            defer { block = [] }
            guard let ti = block.firstIndex(where: { $0.contains("-->") }) else { return }
            let number = ti > 0 ? block[ti - 1].trimmingCharacters(in: .whitespaces) : ""
            cues.append(RepairCue(number: number, timing: block[ti], lines: Array(block[(ti + 1)...])))
        }
        for line in body.components(separatedBy: "\n") {
            if line.trimmingCharacters(in: .whitespaces).isEmpty { flush() } else { block.append(line) }
        }
        flush()
        return cues.isEmpty ? nil : cues
    }

    nonisolated static func serialize(_ cues: [RepairCue]) -> String {
        cues.map { c in ((c.number.isEmpty ? [] : [c.number]) + [c.timing] + c.lines).joined(separator: "\n") }
            .joined(separator: "\n\n") + "\n"
    }
}

enum Romanian {
    nonisolated static let diacritics: Set<Character> = ["ă", "â", "î", "ș", "ț", "ş", "ţ", "Ă", "Â", "Î", "Ș", "Ț", "Ş", "Ţ"]
    nonisolated static let plainOf: [Character: Character] = [
        "ă": "a", "â": "a", "î": "i", "ș": "s", "ț": "t", "ş": "s", "ţ": "t",
        "Ă": "A", "Â": "A", "Î": "I", "Ș": "S", "Ț": "T", "Ş": "S", "Ţ": "T",
    ]

    /// "Ștefan făcea" → "Stefan facea" (ăâ→a, î→i, ș/ş→s, ț/ţ→t; case kept).
    nonisolated static func strip(_ s: String) -> String {
        String(s.precomposedStringWithCanonicalMapping.map { plainOf[$0] ?? $0 })
    }
    nonisolated static func hasDiacritic(_ s: String) -> Bool { s.contains { diacritics.contains($0) } }

    /// Bazarr's Romanian: ro / rum / ron.
    nonisolated static func isRomanian(code2: String, code3: String) -> Bool {
        code2.lowercased() == "ro" || ["rum", "ron"].contains(code3.lowercased())
    }

    /// The words of a line (letter runs) with their ranges, in order.
    nonisolated static func words(_ line: String) -> [Range<String.Index>] {
        var out: [Range<String.Index>] = []
        var start: String.Index?
        var i = line.startIndex
        while i < line.endIndex {
            if line[i].isLetter {
                if start == nil { start = i }
            } else if let s = start {
                out.append(s..<i); start = nil
            }
            i = line.index(after: i)
        }
        if let s = start { out.append(s..<line.endIndex) }
        return out
    }

    /// Web addresses' top-level domains (a dotted token ending in one of these is an address, never changed).
    nonisolated static let webTLDs: Set<String> = [
        "ro", "md", "com", "net", "org", "eu", "info", "tv", "io", "biz", "co", "uk", "de", "fr", "it", "es", "us",
        "me", "app", "dev", "xyz", "online", "site", "club", "ws", "to", "cc", "nl", "be", "ch", "at", "hu", "bg",
        "ru", "pl", "gov", "edu", "mobi", "name", "pro", "live", "tk", "ml", "ga", "cf", "gq", "su", "ua", "gr",
    ]

    /// The whitespace-separated tokens of a line that are web addresses, e-mails or user names ("www.x.ro",
    /// "x@y.com", "Agentuoo7"): Repair never changes a letter inside them.
    nonisolated static func protectedRanges(_ line: String) -> [Range<String.Index>] {
        var out: [Range<String.Index>] = []
        var i = line.startIndex
        while i < line.endIndex {
            if line[i].isWhitespace { i = line.index(after: i); continue }
            var j = i
            while j < line.endIndex, !line[j].isWhitespace { j = line.index(after: j) }
            if isProtectedToken(String(line[i..<j])) { out.append(i..<j) }
            i = j
        }
        return out
    }

    nonisolated static func isProtected(_ r: Range<String.Index>, in spans: [Range<String.Index>]) -> Bool {
        spans.contains { $0.overlaps(r) }
    }

    nonisolated static func isProtectedToken(_ raw: String) -> Bool {
        let t = raw.trimmingCharacters(in: CharacterSet(charactersIn: "\"'„”“«»()[]{}<>.,;:!?…"))
        guard !t.isEmpty else { return false }
        let low = t.lowercased()
        if low.contains("://") || low.contains("www.") || t.contains("@") { return true }
        let labels = low.split(separator: ".", omittingEmptySubsequences: false)
        if labels.count >= 2, let tld = labels.last, webTLDs.contains(String(tld)),
           labels.allSatisfy({ !$0.isEmpty && $0.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") } }) {
            return true
        }
        // a user name / handle: plain ASCII letters and digits (joined by - _ .) with at least one digit
        let ascii = t.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" || $0 == ".") }
        return ascii && t.contains(where: { $0.isNumber }) && t.contains(where: { $0.isLetter })
    }

    /// `word` written like `model`: ALL CAPS, Capitalised or as it is.
    nonisolated static func matchCase(_ word: String, like model: String) -> String {
        if model.count > 1, model == model.uppercased(), model != model.lowercased() { return word.uppercased() }
        if let f = model.first, f.isUppercase { return word.prefix(1).uppercased() + word.dropFirst() }
        return word
    }
}

/// What the Subtitles window shows next to a Romanian subtitle file.
struct RepairDetection: Equatable, Sendable {
    var noDiacritics = false
    var broken = false
    /// The file isn't UTF-8 (e.g. Windows-1250); Repair saves it as UTF-8.
    var legacyEncoding: String?
    var badge: String? {
        if broken { return "\u{26A0} Broken characters" }
        if noDiacritics { return "\u{26A0} No diacritics" }
        return nil
    }
}

enum RepairDetect {
    /// "No diacritics": fewer than 0.3 % of the letters are ă â î ș ț (ş ţ), over at least 300 letters.
    nonisolated static let minLetters = 300
    nonisolated static let maxRatio = 0.003
    /// "Broken characters": at least this many signs of a wrongly read file.
    nonisolated static let minBroken = 3

    /// Characters a correctly read Romanian subtitle never has: UTF-8 read as Windows-1252 (Ã, Ä, Å, È …) and
    /// Windows-1250 / ISO-8859-2 read as Latin-1 (º þ ª Þ), and the replacement character.
    nonisolated static let brokenSigns: Set<Character> = ["Ã", "Ä", "Å", "È", "º", "þ", "ª", "Þ", "\u{FFFD}"]

    nonisolated static func brokenCount(_ text: String) -> Int {
        var n = 0
        var tildeA = 0, breve = false
        for c in text {
            if brokenSigns.contains(c) { n += 1 }
            if c == "ã" || c == "Ã" { tildeA += 1 }
            if c == "ă" || c == "Ă" { breve = true }
        }
        // ã for ă (an old 8-bit file read as Latin-1) only counts when the file has no real ă
        return breve ? n : max(n, tildeA)
    }

    nonisolated static func analyze(_ text: String) -> RepairDetection {
        var letters = 0, marked = 0
        for c in text where c.isLetter {
            letters += 1
            if Romanian.diacritics.contains(c) { marked += 1 }
        }
        // a single U+FFFD means letters were already lost somewhere: always "Broken characters"
        let broken = brokenCount(text) >= minBroken || replacementCount(text) > 0
        let none = !broken && letters >= minLetters && Double(marked) / Double(letters) < maxRatio
        return RepairDetection(noDiacritics: none, broken: broken)
    }

    /// The file as read: a non-UTF-8 file counts as "Broken characters" (players that expect UTF-8 show ?).
    nonisolated static func analyze(_ d: RepairEncoding.Decoded) -> RepairDetection {
        var r = analyze(d.text)
        if let e = d.legacyEncoding { r.broken = true; r.noDiacritics = false; r.legacyEncoding = e }
        return r
    }

    nonisolated static func replacementCount(_ text: String) -> Int {
        text.unicodeScalars.reduce(0) { $0 + ($1 == "\u{FFFD}" ? 1 : 0) }
    }
    nonisolated static func letterCount(_ text: String) -> Int { text.reduce(0) { $0 + ($1.isLetter ? 1 : 0) } }
}

/// Never write damaged text.
enum RepairGuard {
    nonisolated static let unreadable = "The server can't read this file's characters \u{2014} Cove won't save it."
    nonisolated static let lostLetters = "The repaired text has fewer letters than the original \u{2014} Cove won't save it."

    /// What Repair does with the text it read: go on, or stop because letters are already lost (U+FFFD).
    enum Step: Equatable { case proceed, stop(String) }
    nonisolated static func afterRead(_ text: String) -> Step {
        RepairDetect.replacementCount(text) > 0 ? .stop(unreadable) : .proceed
    }

    /// nil = may be saved; else the reason it may not.
    nonisolated static func saveProblem(original: String, new: String) -> String? {
        if RepairDetect.replacementCount(new) > 0 { return unreadable }
        if RepairDetect.letterCount(new) < RepairDetect.letterCount(original) { return lostLetters }
        return nil
    }
}
