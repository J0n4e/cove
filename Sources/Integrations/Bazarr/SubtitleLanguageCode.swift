import Foundation

// "Add .ro": a subtitle file without a language code in its name ("Film.srt" instead of "Film.ro.srt"). The media
// server then doesn't know its language and the player calls it "Track 2". Bazarr knows it from the text, so Cove saves
// the same text again through Bazarr (which names it "Film.ro.srt"), checks it, and only then deletes the old file.
// Pure, tested in Tests/SubtitleLanguageCodeTests.swift.

enum SubtitleLanguageCode {
    /// The file's name says its language ("Film.ro.srt", "Film.rum.forced.srt", "Film.Romanian.srt").
    nonisolated static func named(_ s: BazarrSubtitle, mediaPath: String) -> Bool {
        let stem = BazarrPaths.stem(mediaPath)
        guard s.fileName.lowercased().hasPrefix(stem.lowercased() + ".") else { return true }   // not named after the video: no guess
        let parts = s.fileName.dropFirst(stem.count + 1).split(separator: ".").dropLast()
        return parts.contains { BazarrMatcher.sameLanguage(String($0), s) || $0.lowercased() == s.name.lowercased() }
    }

    /// Another file of the same language and marks that does have the code.
    nonisolated static func namedSibling(_ s: BazarrSubtitle, in subs: [BazarrSubtitle], mediaPath: String) -> BazarrSubtitle? {
        subs.first {
            $0.path != s.path && $0.isExternal && $0.code2.lowercased() == s.code2.lowercased() && $0.forced == s.forced && $0.hi == s.hi
                && named($0, mediaPath: mediaPath)
        }
    }

    /// Whether the row offers "Add .ro". Not when the named file is there already: the upload would replace it.
    nonisolated static func canAdd(_ s: BazarrSubtitle, in subs: [BazarrSubtitle], mediaPath: String) -> Bool {
        !s.code2.isEmpty && (s.path ?? "").lowercased().hasSuffix(".srt") && BazarrMatcher.canDelete(s, mediaPath: mediaPath)
            && !named(s, mediaPath: mediaPath) && namedSibling(s, in: subs, mediaPath: mediaPath) == nil
    }

    enum Check: Equatable {
        case same
        /// Complete, but Bazarr's own default fixes changed something
        case changed
        case damaged
    }

    /// The saved file against the old one: nothing may be missing before the old one goes.
    nonisolated static func check(old: String, new: String) -> Check {
        guard let a = RepairSRT.parse(old), let b = RepairSRT.parse(new), !a.isEmpty else { return .damaged }
        if a.map(\.timing) == b.map(\.timing), a.map(\.lines) == b.map(\.lines) { return .same }
        func letters(_ c: [RepairCue]) -> Int { c.reduce(0) { $0 + $1.lines.reduce(0) { $0 + $1.filter(\.isLetter).count } } }
        let complete = !new.contains("\u{FFFD}") && Double(b.count) >= Double(a.count) * 0.98
            && Double(letters(b)) >= Double(letters(a)) * 0.98
        return complete ? .changed : .damaged
    }
}
