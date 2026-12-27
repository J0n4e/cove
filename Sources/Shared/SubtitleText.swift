import Foundation

// A subtitle file's bytes as text. The server sends an external .srt unchanged, so an old Windows-1250 file arrives as
// Windows-1250. Read as Latin-1 it showed "uºã" for "uşă" in the player, on AirPlay and on Chromecast.

enum SubtitleText {
    /// Languages whose old files are Windows-1250 (ISO 639-1). Romanian has its own, finer check.
    nonisolated static let centralEuropean: Set<String> = ["pl", "cs", "sk", "hu", "hr", "sl", "bs"]

    /// `language`: ISO 639-1, nil when the server doesn't know it (then the text itself decides about Romanian).
    nonisolated static func decode(_ data: Data, language: String?) -> String? {
        if let t = String(data: data, encoding: .utf8) { return t }
        let utf16 = data.starts(with: [0xFF, 0xFE]) || data.starts(with: [0xFE, 0xFF])
        if utf16, let t = String(data: data, encoding: .utf16) { return t }
        if language == "ro" { return romanian(data) }
        if let language, centralEuropean.contains(language), let t = String(data: data, encoding: .windowsCP1250) { return t }
        if language == nil {
            let t = romanian(data)
            if looksRomanian(t) { return t }
        }
        return String(data: data, encoding: .windowsCP1252) ?? String(data: data, encoding: .isoLatin1)
    }

    /// Old files write ş ţ (cedilla); shown as today's ș ț.
    nonisolated private static func romanian(_ data: Data) -> String {
        RepairEncoding.commaBelow(RepairEncoding.decode(data).text, tildeForBreve: false)
    }

    /// Common Romanian words that no other language writes this way.
    nonisolated static func looksRomanian(_ text: String) -> Bool {
        let words: Set<Substring> = ["să", "că", "şi", "și", "dacă", "fără", "după", "aşa", "așa", "eşti", "ești"]
        var n = 0
        for w in text.lowercased().split(whereSeparator: { !$0.isLetter }) where words.contains(w) {
            n += 1
            if n >= 5 { return true }
        }
        return false
    }

    /// The language in a track's fingerprint ("ext~subrip~rum~…").
    nonisolated static func language(fingerprint: String?) -> String? {
        guard let p = fingerprint?.split(separator: "~", omittingEmptySubsequences: false), p.count > 2 else { return nil }
        return PlayerModel.normLang(String(p[2]))
    }
}
