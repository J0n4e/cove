import Foundation

// Beta 6 part B: Manage server → Libraries → Options…. Pure rules for the library options editor, tested in
// Tests/ServerLibrariesB6Tests.swift; the window lives in Sources/Classic/Glass3DLibraryOptions.swift.
// Owner rule: the FULL LibraryOptions JSON is round-tripped and only the keys the user edited change (never
// rebuilt from a partial model), so options Cove doesn't know about survive a save.
// Both servers: read GET /Library/VirtualFolders (Emby also answers /Library/VirtualFolders/Query with {Items}),
// possible fetchers GET /Libraries/AvailableOptions?libraryContentType=…, save POST /Library/VirtualFolders/LibraryOptions
// with {Id, LibraryOptions} (Jellyfin: Id = the library's ItemId; Emby: the virtual folder's Id, per the Emby REST docs).

/// One downloader in an ordered list (higher wins; disabled ones keep their place in the order).
struct FetcherRow: Equatable, Identifiable {
    var name: String
    var enabled: Bool
    var id: String { name }
}

/// The metadata + image downloaders of one content type (Movie, Series, Season, Episode, …).
struct TypeFetchers: Equatable, Identifiable {
    let type: String
    var metadata: [FetcherRow]
    var images: [FetcherRow]
    var id: String { type }
}

/// What the server can offer for one type: (name, enabled by default) per list.
struct AvailableTypeOptions: Equatable {
    let type: String
    let metadata: [AvailableFetcher]
    let images: [AvailableFetcher]
}
struct AvailableFetcher: Equatable { let name: String; let defaultEnabled: Bool }

enum LibraryOptionsEdit {
    static let note = "Higher sources win; lower ones only fill what's missing."

    /// Common switches shown when the server's options carry the key as a Bool (both servers have these).
    static let toggles: [(key: String, title: String)] = [
        ("EnableRealtimeMonitor", "Real-time monitoring"),
        ("SaveLocalMetadata", "Save artwork into media folders"),
        ("EnableChapterImageExtraction", "Extract chapter images"),
        ("ExtractChapterImagesDuringLibraryScan", "Extract chapter images during the library scan"),
        ("EnableEmbeddedTitles", "Prefer embedded titles over file names"),
        ("EnablePhotos", "Show photos"),
    ]
    /// The two dropdown pills (shown when the key is present).
    static let languageKey = "PreferredMetadataLanguage"
    static let countryKey = "MetadataCountryCode"
    static let stringKeys = [languageKey, countryKey]

    static func title(forKey k: String) -> String {
        if k == languageKey { return "Metadata language" }
        if k == countryKey { return "Country" }
        return toggles.first { $0.key == k }?.title ?? k
    }

    static func typeTitle(_ t: String) -> String {
        switch t {
        case "Movie": return "Movies"
        case "Series": return "Shows"
        case "Season": return "Seasons"
        case "Episode": return "Episodes"
        case "MusicArtist": return "Artists"
        case "MusicAlbum": return "Albums"
        case "Audio": return "Songs"
        case "MusicVideo": return "Music videos"
        case "BoxSet": return "Collections"
        default: return t
        }
    }

    // MARK: Requests

    static func listPath(_ kind: ServerAdminKind) -> String {
        kind == .emby ? "/Library/VirtualFolders/Query" : "/Library/VirtualFolders"
    }

    static func availablePath(_ collectionType: String?) -> String {
        var p = "/Libraries/AvailableOptions?isNewLibrary=false"
        if let t = collectionType, !t.isEmpty { p += "&libraryContentType=\(AdminQuery.q(t))" }
        return p
    }

    static func save(id: String, options: [String: Any]) -> AdminRequest {
        .json("POST", "/Library/VirtualFolders/LibraryOptions", ["Id": id, "LibraryOptions": options])
    }

    // MARK: Decoding

    /// The library's raw LibraryOptions and the id the save needs. Accepts an array (Jellyfin, older Emby) or
    /// {Items:[…]} (Emby's Query). Matched by ItemId / Id, else by name.
    static func options(from data: Data, itemId: String, name: String, kind: ServerAdminKind) -> (id: String, options: [String: Any])? {
        let any = try? JSONSerialization.jsonObject(with: data)
        let list = (any as? [[String: Any]]) ?? ((any as? [String: Any])?["Items"] as? [[String: Any]]) ?? []
        func str(_ v: Any?) -> String? {
            if let s = v as? String, !s.isEmpty { return s }
            if let n = v as? NSNumber { return n.stringValue }
            return nil
        }
        let hit = list.first { str($0["ItemId"]) == itemId || str($0["Id"]) == itemId }
            ?? list.first { ($0["Name"] as? String) == name }
        guard let o = hit, let opts = o["LibraryOptions"] as? [String: Any] else { return nil }
        let id = kind == .emby ? (str(o["Id"]) ?? str(o["ItemId"]) ?? itemId) : (str(o["ItemId"]) ?? str(o["Id"]) ?? itemId)
        return (id, opts)
    }

    /// GET /Libraries/AvailableOptions → TypeOptions[{Type, MetadataFetchers:[{Name, DefaultEnabled}], ImageFetchers}].
    static func decodeAvailable(_ data: Data) -> [AvailableTypeOptions] {
        guard let o = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let types = o["TypeOptions"] as? [[String: Any]] else { return [] }
        func list(_ v: Any?) -> [AvailableFetcher] {
            ((v as? [[String: Any]]) ?? []).compactMap { f in
                guard let n = f["Name"] as? String, !n.isEmpty else { return nil }
                return AvailableFetcher(name: n, defaultEnabled: (f["DefaultEnabled"] as? Bool) ?? false)
            }
        }
        return types.compactMap { t in
            guard let type = t["Type"] as? String else { return nil }
            let a = AvailableTypeOptions(type: type, metadata: list(t["MetadataFetchers"]), images: list(t["ImageFetchers"]))
            return a.metadata.isEmpty && a.images.isEmpty ? nil : a
        }
    }

    /// /Localization/Cultures (TwoLetterISOLanguageName) or /Localization/Countries (TwoLetterISORegionName) →
    /// (code, display name) sorted by name; the current value is kept even when the list lacks it.
    static func decodeChoices(_ data: Data?, codeKey: String, current: String?) -> [(String, String)] {
        var out: [(String, String)] = []
        if let data, let a = (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]] {
            var seen = Set<String>()
            for c in a {
                guard let code = c[codeKey] as? String, !code.isEmpty, seen.insert(code.lowercased()).inserted else { continue }
                out.append((code, (c["DisplayName"] as? String) ?? (c["Name"] as? String) ?? code))
            }
        }
        out.sort { $0.1.localizedCaseInsensitiveCompare($1.1) == .orderedAscending }
        if let cur = current, !cur.isEmpty, !out.contains(where: { $0.0.lowercased() == cur.lowercased() }) {
            out.insert((cur, cur), at: 0)
        }
        return out
    }

    // MARK: Lists

    static func typeEntry(_ options: [String: Any], _ type: String) -> [String: Any]? {
        (options["TypeOptions"] as? [[String: Any]])?.first { ($0["Type"] as? String) == type }
    }

    /// One ordered list: the saved order first (names the server still offers), then enabled names missing from it,
    /// then the rest of what's available. Enabled = the saved list, or the defaults when the type has no entry yet.
    static func rows(order: [String]?, enabled: [String]?, available: [AvailableFetcher]) -> [FetcherRow] {
        let offered = Set(available.map(\.name))
        var names: [String] = []
        func add(_ n: String) { if !names.contains(n) && (offered.isEmpty || offered.contains(n)) { names.append(n) } }
        (order ?? []).forEach(add)
        (enabled ?? []).forEach(add)
        available.map(\.name).forEach(add)
        let on = enabled.map(Set.init) ?? Set(available.filter(\.defaultEnabled).map(\.name))
        return names.map { FetcherRow(name: $0, enabled: on.contains($0)) }
    }

    /// The editable lists for each type the server offers for this library.
    static func lists(options: [String: Any], available: [AvailableTypeOptions]) -> [TypeFetchers] {
        available.map { a in
            let e = typeEntry(options, a.type)
            return TypeFetchers(type: a.type,
                                metadata: rows(order: e?["MetadataFetcherOrder"] as? [String], enabled: e?["MetadataFetchers"] as? [String],
                                               available: a.metadata),
                                images: rows(order: e?["ImageFetcherOrder"] as? [String], enabled: e?["ImageFetchers"] as? [String],
                                             available: a.images))
        }
    }

    /// The row at `from` moved to position `to`, the others closing up; out of range = unchanged.
    static func moved(_ rows: [FetcherRow], from: Int, to: Int) -> [FetcherRow] {
        guard from != to, rows.indices.contains(from), rows.indices.contains(to) else { return rows }
        var r = rows
        r.insert(r.remove(at: from), at: to)
        return r
    }

    /// Where a row dragged by `translation` points lands: one place per `step`, kept inside its list.
    static func dragTarget(from: Int, translation: CGFloat, step: CGFloat, count: Int) -> Int {
        guard step > 0, count > 0 else { return from }
        return min(max(from + Int((translation / step).rounded()), 0), count - 1)
    }

    static func toggled(_ rows: [FetcherRow], name: String) -> [FetcherRow] {
        rows.map { $0.name == name ? FetcherRow(name: $0.name, enabled: !$0.enabled) : $0 }
    }

    /// Which toggles / pills to show: only keys present in the server's options.
    static func shownToggles(_ options: [String: Any]) -> [(key: String, title: String)] {
        toggles.filter { options[$0.key] is Bool }
    }
    static func shownStrings(_ options: [String: Any]) -> [String] {
        stringKeys.filter { options.keys.contains($0) }
    }
    static func bools(_ options: [String: Any]) -> [String: Bool] {
        var out: [String: Bool] = [:]
        for t in shownToggles(options) { out[t.key] = options[t.key] as? Bool }
        return out
    }
    static func strings(_ options: [String: Any]) -> [String: String] {
        var out: [String: String] = [:]
        for k in shownStrings(options) { out[k] = (options[k] as? String) ?? "" }
        return out
    }

    // MARK: Diff + save body

    /// The FULL original options with only the edited keys changed. A list is written only when it differs from
    /// the baseline (then both the enabled list and the full order); other keys of a TypeOptions entry (ImageOptions…)
    /// and unknown top-level keys stay as they were.
    static func apply(original: [String: Any], baseline: [TypeFetchers], edited: [TypeFetchers],
                      bools: [String: Bool], strings: [String: String]) -> [String: Any] {
        var out = original
        for (k, v) in bools where (original[k] as? Bool) != v { out[k] = v }
        for (k, v) in strings where ((original[k] as? String) ?? "") != v { out[k] = v }
        var types = (original["TypeOptions"] as? [[String: Any]]) ?? []
        var touched = false
        for t in edited {
            guard let b = baseline.first(where: { $0.type == t.type }) else { continue }
            let mChanged = b.metadata != t.metadata, iChanged = b.images != t.images
            guard mChanged || iChanged else { continue }
            let at = types.firstIndex { ($0["Type"] as? String) == t.type }
            var e = at.map { types[$0] } ?? ["Type": t.type]
            if mChanged {
                e["MetadataFetchers"] = t.metadata.filter(\.enabled).map(\.name)
                e["MetadataFetcherOrder"] = t.metadata.map(\.name)
            }
            if iChanged {
                e["ImageFetchers"] = t.images.filter(\.enabled).map(\.name)
                e["ImageFetcherOrder"] = t.images.map(\.name)
            }
            if let at { types[at] = e } else { types.append(e) }
            touched = true
        }
        if touched { out["TypeOptions"] = types }
        return out
    }

    /// The metadata order of a type changed (offers the ratings refresh for Movie).
    static func metadataChanged(_ type: String, baseline: [TypeFetchers], edited: [TypeFetchers]) -> Bool {
        guard let b = baseline.first(where: { $0.type == type }), let e = edited.first(where: { $0.type == type }) else { return false }
        return b.metadata != e.metadata
    }

    /// One line per change, shown before saving. Empty = nothing to save.
    static func summary(original: [String: Any], baseline: [TypeFetchers], edited: [TypeFetchers],
                        bools: [String: Bool], strings: [String: String]) -> [String] {
        var lines: [String] = []
        func listLine(_ what: String, _ rows: [FetcherRow]) -> String {
            let on = rows.filter(\.enabled).map(\.name)
            return "\(what): " + (on.isEmpty ? "none" : on.joined(separator: " → "))
        }
        for t in edited {
            guard let b = baseline.first(where: { $0.type == t.type }) else { continue }
            if b.metadata != t.metadata { lines.append(listLine("\(typeTitle(t.type)) metadata", t.metadata)) }
            if b.images != t.images { lines.append(listLine("\(typeTitle(t.type)) images", t.images)) }
        }
        for t in toggles {
            guard let v = bools[t.key], (original[t.key] as? Bool) != v else { continue }
            lines.append("\(t.title): \(v ? "on" : "off")")
        }
        for k in stringKeys {
            guard let v = strings[k], ((original[k] as? String) ?? "") != v else { continue }
            let old = (original[k] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "none"
            lines.append("\(title(forKey: k)): \(old) → \(v.isEmpty ? "none" : v)")
        }
        return lines
    }
}
