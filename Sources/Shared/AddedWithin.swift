import Foundation

// "Added in the last N days" filter (library pages and Activity → Cleanup). Pure, tested in Tests/SavedViewsTests.swift.
//
// Server side where the server can do it:
// - Emby: /Users/{u}/Items takes `MinDateCreated` (BaseItemsRequest), so the server filters and pages as usual.
// - Jellyfin: its /Items API has no MinDateCreated (only MinDateLastSaved / MinPremiereDate), so Cove asks for the
//   library newest-first (SortBy=DateCreated, Fields=DateCreated), keeps the items added since the cutoff, stops at the
//   first older page and sorts the (small) result itself. See Emby.libraryItems.
// Series use their own DateCreated (when the show was added to the library), not the date of their newest episode:
// both servers filter that field, so Emby and Jellyfin give the same answer.

enum AddedWithin {
    /// 0 = any time. The menu's fixed choices; anything else (1–365) comes from Custom….
    static let presets = [0, 7, 14, 30, 90]
    static let customRange = 1...365
    /// Jellyfin fallback: page size and the most items read before giving up (a library that added thousands).
    static let clientPage = 200
    static let clientCap = 4000

    static func clamp(_ days: Int) -> Int { days <= 0 ? 0 : min(customRange.upperBound, days) }

    /// The menu line: "Any time", "Last 7 days", "Last day".
    static func title(_ days: Int) -> String {
        let d = clamp(days)
        return d == 0 ? "Any time" : d == 1 ? "Last day" : "Last \(d) days"
    }

    /// The chip under the controls: "Added: last 30 days".
    static func chipText(_ days: Int) -> String {
        let d = clamp(days)
        return d == 1 ? "Added: last day" : "Added: last \(d) days"
    }

    /// The oldest DateCreated still admitted, nil for "any time".
    static func cutoff(days: Int, now: Date = Date()) -> Date? {
        let d = clamp(days)
        return d == 0 ? nil : now.addingTimeInterval(-Double(d) * 86_400)
    }

    static func iso(_ date: Date) -> String {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        f.timeZone = TimeZone(identifier: "UTC")
        return f.string(from: date)
    }

    /// Query parameters for the server: Emby filters itself; Jellyfin needs the client fallback (no parameter).
    static func serverParams(days: Int, jellyfin: Bool, now: Date = Date()) -> [String: String] {
        guard !jellyfin, let c = cutoff(days: days, now: now) else { return [:] }
        return ["MinDateCreated": iso(c)]
    }

    static func needsClientFilter(days: Int, jellyfin: Bool) -> Bool { jellyfin && clamp(days) > 0 }

    static func date(_ s: String?) -> Date? { s.flatMap(WatchActivity.isoDate) }

    /// Items added since the cutoff; items without a DateCreated are left out (unknown = not recent).
    static func keep(_ items: [Item], days: Int, now: Date = Date()) -> [Item] {
        guard let c = cutoff(days: days, now: now) else { return items }
        return items.filter { (date($0.DateCreated) ?? .distantPast) >= c }
    }

    /// Same rule for Cleanup's rows.
    static func admits(_ added: Date?, days: Int, now: Date = Date()) -> Bool {
        guard let c = cutoff(days: days, now: now) else { return true }
        return (added ?? .distantPast) >= c
    }

    /// The library sort applied locally (Jellyfin fallback), matching the server's: name / release / top / latest
    /// (default). `desc` nil = the sort's usual direction (Name ascending, the others descending). Unknown values last.
    static func sortLocal(_ items: [Item], sort: String, desc: Bool?) -> [Item] {
        let down = desc ?? !(sort == "name" || sort == "az")
        func cmp<T: Comparable>(_ a: T?, _ b: T?) -> Bool? {
            switch (a, b) {
            case let (x?, y?): return x == y ? nil : (down ? x > y : x < y)
            case (nil, nil): return nil
            case (nil, _): return false
            case (_, nil): return true
            }
        }
        return items.enumerated().sorted { l, r in
            let a = l.element, b = r.element
            let res: Bool?
            switch sort {
            case "name", "az":
                res = a.Name.localizedCaseInsensitiveCompare(b.Name) == .orderedSame ? nil
                    : (a.Name.localizedCaseInsensitiveCompare(b.Name) == .orderedAscending) != down
            case "release": res = cmp(date(a.PremiereDate), date(b.PremiereDate))
            case "top": res = cmp(a.CommunityRating, b.CommunityRating)
            default: res = cmp(date(a.DateCreated), date(b.DateCreated))
            }
            return res ?? (l.offset < r.offset)
        }.map(\.element)
    }

    /// One Jellyfin page read newest-first: what it adds and whether reading should go on.
    static func clientStep(page: [Item], days: Int, now: Date = Date()) -> (kept: [Item], more: Bool) {
        let k = keep(page, days: days, now: now)
        return (k, k.count == page.count && page.count >= clientPage)
    }
}
