import Foundation

// Subtitle Repair level 3 without AI: Cove's built-in Romanian word list (Resources/ro_diacritics.bin).
// Built from the rospell Romanian hunspell dictionary (ro_RO 3.3.10, © Rospell Team, GPL 2.0 / LGPL 2.1 /
// MPL 1.1 tri-license; credited in Help → Subtitle Repair) by scripts/build-ro-wordlist.py: every word form
// expanded, then
//   part 1 — the diacritic forms that are the ONLY reading of their plain spelling, where the plain spelling is
//            not a word itself ("si" → "și", "dupa" → "după"),
//   part 2 — "#", then the plain spellings that have several readings ("fata": fata / fața / fată …).
// Each part is sorted and front-coded (first character = 48 + characters shared with the previous line), the
// whole file raw-DEFLATE compressed. Only the words a subtitle contains are kept in memory.

/// Real words whose plain spelling is right ("tati", "mami", interjections, common English words): never given
/// diacritics, neither by the word list nor by Gemini (Resources/ro_plain_words.txt; the build script also leaves
/// them out of ro_diacritics.bin).
enum RoPlainWords {
    nonisolated static let resourceName = "ro_plain_words"

    nonisolated static func parse(_ text: String) -> Set<String> {
        var out = Set<String>()
        for line in text.split(whereSeparator: \.isNewline) {
            let w = line.trimmingCharacters(in: .whitespaces).lowercased()
            if !w.isEmpty, !w.hasPrefix("#") { out.insert(w) }
        }
        return out
    }

    nonisolated static let all: Set<String> = {
        var url: URL?
        if let res = Bundle.main.url(forResource: "Cove_Cove", withExtension: "bundle") {
            url = Bundle(url: res)?.url(forResource: resourceName, withExtension: "txt")
        }
        if url == nil { url = Bundle.module.url(forResource: resourceName, withExtension: "txt") }
        guard let u = url, let t = try? String(contentsOf: u, encoding: .utf8) else { return ["tati", "mami"] }
        return parse(t)
    }()
}

struct RoWordList: Equatable, Sendable {
    /// plain lowercase spelling → its one diacritic form
    var certain: [String: String] = [:]
    /// plain lowercase spellings with several readings (left as they are)
    var unclear: Set<String> = []

    nonisolated static let resourceName = "ro_diacritics"

    /// The bundled list (Cove.app/Contents/Resources/Cove_Cove.bundle, or the SwiftPM bundle in tests).
    nonisolated static func bundledData() -> Data? {
        if let res = Bundle.main.url(forResource: "Cove_Cove", withExtension: "bundle"),
           let u = Bundle(url: res)?.url(forResource: resourceName, withExtension: "bin") {
            return try? Data(contentsOf: u)
        }
        guard let u = Bundle.module.url(forResource: resourceName, withExtension: "bin") else { return nil }
        return try? Data(contentsOf: u)
    }

    /// The entries for `wanted` (plain lowercase spellings) out of the compressed list.
    nonisolated static func load(_ compressed: Data, wanted: Set<String>) -> RoWordList? {
        guard let plain = try? (compressed as NSData).decompressed(using: .zlib) as Data else { return nil }
        return parse(String(decoding: plain, as: UTF8.self), wanted: wanted)
    }

    /// Reads the front-coded text (both parts).
    nonisolated static func parse(_ text: String, wanted: Set<String>) -> RoWordList {
        var list = RoWordList()
        var prev: [Unicode.Scalar] = []
        var second = false
        for line in text.split(separator: "\n", omittingEmptySubsequences: true) {
            if line == "#" { second = true; prev = []; continue }
            let scalars = Array(line.unicodeScalars)
            guard let first = scalars.first else { continue }
            let shared = Int(first.value) - 48
            guard shared >= 0, shared <= prev.count else { continue }
            var w = Array(prev.prefix(shared))
            w.append(contentsOf: scalars.dropFirst())
            prev = w
            var view = String.UnicodeScalarView()
            view.append(contentsOf: w)
            let word = String(view)
            if second {
                if wanted.contains(word) { list.unclear.insert(word) }
            } else {
                let key = Romanian.strip(word)
                if wanted.contains(key) { list.certain[key] = word }
            }
        }
        return list
    }

    /// The same format, written (tests build small lists with it; the bundled one comes from the script).
    nonisolated static func encode(certain: [String], unclear: [String]) -> String {
        func part(_ words: [String]) -> [String] {
            var out: [String] = []
            var prev: [Unicode.Scalar] = []
            for w in words.sorted() {
                let s = Array(w.unicodeScalars)
                var n = 0
                while n < prev.count, n < s.count, n < 35, prev[n] == s[n] { n += 1 }
                var view = String.UnicodeScalarView()
                view.append(Unicode.Scalar(UInt8(48 + n)))
                view.append(contentsOf: s[n...])
                out.append(String(view))
                prev = s
            }
            return out
        }
        return (part(certain) + ["#"] + part(unclear)).joined(separator: "\n") + "\n"
    }

    /// Every plain lowercase word of the cues that has no diacritic yet (and the parts of hyphenated ones).
    nonisolated static func wanted(_ cues: [RepairCue]) -> Set<String> {
        var out = Set<String>()
        for c in cues {
            for line in c.lines {
                for r in Romanian.words(line) {
                    let w = String(line[r])
                    if !Romanian.hasDiacritic(w) { out.insert(w.lowercased()) }
                }
            }
        }
        return out
    }

    struct Result: Equatable, Sendable {
        var cues: [RepairCue]
        var fixed = 0
        var unclear = 0
    }

    /// Adds the diacritics the list is sure about; counts the words it can't decide.
    /// Web addresses, e-mails and user names are skipped, and so are the allow-listed plain words.
    nonisolated static func restore(_ cues: [RepairCue], list: RoWordList, plain: Set<String> = RoPlainWords.all) -> Result {
        var r = Result(cues: cues)
        for i in r.cues.indices {
            for j in r.cues[i].lines.indices {
                let line = r.cues[i].lines[j]
                var out = ""
                var last = line.startIndex
                let protected = Romanian.protectedRanges(line)
                for range in Romanian.words(line) {
                    out += line[last..<range.lowerBound]
                    let w = String(line[range])
                    let key = w.lowercased()
                    if Romanian.isProtected(range, in: protected) || plain.contains(key) {
                        out += w
                    } else if !Romanian.hasDiacritic(w), let d = list.certain[key] {
                        out += Romanian.matchCase(d, like: w); r.fixed += 1
                    } else {
                        out += w
                        if !Romanian.hasDiacritic(w), list.unclear.contains(key) { r.unclear += 1 }
                    }
                    last = range.upperBound
                }
                out += line[last...]
                r.cues[i].lines[j] = out
            }
        }
        return r
    }
}
