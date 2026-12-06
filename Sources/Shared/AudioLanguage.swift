import Foundation

/// "Audio language" from Settings → Subtitles → Language (`audioLang`, "" = the file's default track).
/// Pure: picks the audio track to start with; nil = keep the file's default.
enum AudioLanguage {
    static let key = "audioLang"

    /// Codes (ISO 639-1, 639-2/B, 639-2/T, 639-3) and native names for each language in SeriesSettings.languages.
    static let table: [String: [String]] = [
        "english": ["en", "eng"],
        "romanian": ["ro", "ron", "rum", "mol", "română", "romana"],
        "spanish": ["es", "spa", "español", "espanol", "castellano", "castilian", "latino"],
        "french": ["fr", "fra", "fre", "français", "francais"],
        "german": ["de", "deu", "ger", "deutsch"],
        "italian": ["it", "ita", "italiano"],
        "portuguese": ["pt", "por", "português", "portugues"],
        "dutch": ["nl", "nld", "dut", "nederlands", "flemish"],
        "hungarian": ["hu", "hun", "magyar"],
        "polish": ["pl", "pol", "polski"],
        "russian": ["ru", "rus", "русский"],
        "turkish": ["tr", "tur", "türkçe", "turkce"],
        "greek": ["el", "ell", "gre", "ελληνικά"],
        "swedish": ["sv", "swe", "svenska"],
        "norwegian": ["no", "nor", "nob", "nno", "nb", "nn", "norsk"],
        "danish": ["da", "dan", "dansk"],
        "finnish": ["fi", "fin", "suomi"],
        "czech": ["cs", "ces", "cze", "čeština", "cestina"],
        "arabic": ["ar", "ara", "العربية"],
        "hebrew": ["he", "heb", "iw", "עברית"],
        "japanese": ["ja", "jpn", "日本語"],
        "korean": ["ko", "kor", "한국어"],
        "chinese": ["zh", "zho", "chi", "cmn", "yue", "mandarin", "cantonese", "中文"],
    ]

    /// The English language name ("spanish") for a code or name ("spa", "es", "Spanish", "Español"); nil if unknown.
    static func canonical(_ raw: String) -> String? {
        let s = raw.trimmingCharacters(in: .whitespaces).lowercased()
        if s.isEmpty { return nil }
        if table[s] != nil { return s }
        if let hit = table.first(where: { $0.value.contains(s) }) { return hit.key }
        return nil
    }

    /// The language of an audio stream: from its code first, else from the words of its DisplayTitle / Title.
    static func language(of st: MStream) -> String? {
        if let c = st.Language, let l = canonical(c) { return l }
        for t in [st.DisplayTitle, st.Title].compactMap({ $0 }) {
            let words = t.lowercased().components(separatedBy: CharacterSet.letters.inverted).filter { $0.count > 3 }   // names only: "it", "no", "de" are common words
            if let l = words.lazy.compactMap({ canonical($0) }).first(where: { _ in true }) { return l }
        }
        return nil
    }

    /// Channel count: "Channels" when decoded, else from the layout ("5.1" → 6, "stereo" → 2).
    static func channels(_ st: MStream) -> Int {
        if let c = st.Channels { return c }
        let l = (st.ChannelLayout ?? st.DisplayTitle ?? "").lowercased()
        if let r = l.range(of: #"(\d+)\.(\d)"#, options: .regularExpression) {
            let p = l[r].split(separator: ".").compactMap { Int($0) }
            if p.count == 2 { return p[0] + p[1] }
        }
        if l.contains("stereo") { return 2 }
        if l.contains("mono") { return 1 }
        return 0
    }

    /// The audio track (Index) in the preferred language: the file's default one among matches, then the one with
    /// most channels. nil when no preference or no match (the file's default plays, as before).
    nonisolated static func pick(streams: [MStream], preferred: String?) -> Int? {
        guard let p = preferred, let want = canonical(p) else { return nil }
        let matches = streams.filter { $0.`Type` == "Audio" && language(of: $0) == want }
        if let d = matches.first(where: { $0.IsDefault == true }) { return d.Index }
        return matches.max { channels($0) < channels($1) }?.Index
    }

    /// The preference from Settings ("" = file's default).
    static var preferred: String { UserDefaults.standard.string(forKey: key) ?? "" }
}
