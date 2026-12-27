import Foundation

// Subtitle Repair levels 1 and 2 (pure, tested): broken characters from a file read with the wrong encoding,
// then ş ţ (cedilla) → ș ț (comma below). Only lines that show a sign of damage are touched.

enum RepairEncoding {
    nonisolated static let latin10: String.Encoding = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(
        CFStringEncoding(CFStringEncodings.isoLatin10.rawValue)))

    /// How the text may have been read wrongly …
    nonisolated static let readAs: [String.Encoding] = [.windowsCP1252, .isoLatin1, .windowsCP1250, .isoLatin2]
    /// … and what the bytes really were.
    nonisolated static let realOnes: [String.Encoding] = [.utf8, .windowsCP1250, .isoLatin2, latin10]

    /// Higher = more like correct Romanian: real diacritics count, broken signs and odd characters cost.
    nonisolated static func score(_ s: String) -> Int {
        var v = 0
        for c in s {
            if Romanian.diacritics.contains(c) { v += 2; if c == "ş" || c == "ţ" || c == "Ş" || c == "Ţ" { v -= 1 } }
            else if RepairDetect.brokenSigns.contains(c) || c == "ã" || c == "Ã" { v -= 5 }
            else if let u = c.unicodeScalars.first?.value, u < 0x20 || (u > 0x24F && !(0x2000...0x206F).contains(u)) { v -= 3 }
            else if let u = c.unicodeScalars.first?.value, (0x80...0xBF).contains(u) { v -= 2 }   // Latin-1 signs ¢ ¨ ° …
        }
        return v
    }

    /// The best re-reading of one damaged line (or the line itself).
    nonisolated static func repairLine(_ line: String) -> String {
        guard line.contains(where: { RepairDetect.brokenSigns.contains($0) || $0 == "ã" || $0 == "Ã" }) else { return line }
        var best = line, bestScore = score(line)
        for a in readAs {
            guard let bytes = line.data(using: a, allowLossyConversion: false) else { continue }
            for b in realOnes where b != a {
                guard let s = String(data: bytes, encoding: b), !s.contains("\u{FFFD}") else { continue }
                let sc = score(s)
                if sc > bestScore { best = s; bestScore = sc }
            }
        }
        return best
    }

    /// ş ţ Ş Ţ → ș ț Ș Ț; and ã Ã → ă Ă when the file never uses ă (an old way of writing ă).
    nonisolated static func commaBelow(_ s: String, tildeForBreve: Bool) -> String {
        var out = ""
        out.reserveCapacity(s.count)
        for c in s {
            switch c {
            case "ş": out.append("ș")
            case "ţ": out.append("ț")
            case "Ş": out.append("Ș")
            case "Ţ": out.append("Ț")
            case "ã" where tildeForBreve: out.append("ă")
            case "Ã" where tildeForBreve: out.append("Ă")
            default: out.append(c)
            }
        }
        return out
    }

    // MARK: Reading the file's bytes

    /// A subtitle file's text and, when it wasn't UTF-8, the 8-bit encoding it was really written in.
    struct Decoded: Equatable, Sendable {
        var text: String
        /// nil = UTF-8 (or UTF-16 with a BOM); else e.g. "Windows-1250". Saving through Bazarr writes UTF-8.
        var legacyEncoding: String?
    }

    nonisolated static let legacyCandidates: [(String, String.Encoding)] = [
        ("Windows-1250", .windowsCP1250), ("ISO-8859-2", .isoLatin2), ("ISO-8859-16", latin10), ("Windows-1252", .windowsCP1252),
    ]

    /// The file's bytes as text WITHOUT losing letters: strict UTF-8 first; otherwise the 8-bit encoding whose
    /// reading looks most like Romanian (Jellyfin sends an external .srt's bytes unchanged, so a Windows-1250
    /// file arrives as Windows-1250 — decoding it as lossy UTF-8 turned every ă ș ț into U+FFFD).
    nonisolated static func decode(_ data: Data) -> Decoded {
        if data.starts(with: [0xFF, 0xFE]) || data.starts(with: [0xFE, 0xFF]), let t = String(data: data, encoding: .utf16) {
            return Decoded(text: t, legacyEncoding: nil)
        }
        if let t = String(data: data, encoding: .utf8) { return Decoded(text: t, legacyEncoding: nil) }
        var best: Decoded?, bestScore = Int.min
        for (name, enc) in legacyCandidates {
            guard let t = String(data: data, encoding: enc), !t.contains("\u{FFFD}") else { continue }
            // Control characters: the file uses the Windows quotes and dashes („ ” – …), which the ISO sets don't have
            let controls = t.unicodeScalars.reduce(0) { $0 + ((0x80...0x9F).contains($1.value) ? 1 : 0) }
            let sc = score(t) - controls * 1000
            if sc > bestScore { best = Decoded(text: t, legacyEncoding: name); bestScore = sc }
        }
        return best ?? Decoded(text: String(decoding: data, as: UTF8.self), legacyEncoding: nil)
    }

    struct Result: Equatable, Sendable {
        var cues: [RepairCue]
        var brokenLines = 0
        var cedillas = 0
    }

    /// Levels 1 + 2 over every text line; numbers and timings untouched.
    nonisolated static func repair(_ cues: [RepairCue]) -> Result {
        var r = Result(cues: cues)
        for i in r.cues.indices {
            for j in r.cues[i].lines.indices {
                let fixed = repairLine(r.cues[i].lines[j])
                if fixed != r.cues[i].lines[j] { r.brokenLines += 1; r.cues[i].lines[j] = fixed }
            }
        }
        let all = r.cues.flatMap(\.lines).joined(separator: "\n")
        let tilde = !all.contains("ă") && !all.contains("Ă") && (all.contains("ã") || all.contains("Ã"))
        for i in r.cues.indices {
            for j in r.cues[i].lines.indices {
                let line = r.cues[i].lines[j]
                let fixed = commaBelow(line, tildeForBreve: tilde)
                if fixed != line {
                    r.cedillas += zip(line, fixed).filter { $0 != $1 }.count
                    r.cues[i].lines[j] = fixed
                }
            }
        }
        return r
    }
}
