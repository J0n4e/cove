import Foundation

// Beta 5: the weekly ratings refresh updates ONLY the ratings. A refresh with ReplaceAllMetadata=false keeps an
// existing CommunityRating on Jellyfin, so nothing changed. Now, per film: save the full item, refresh with
// ReplaceAllMetadata=true, wait for DateLastRefreshed to move, then post the SAVED item back with only
// CommunityRating/CriticRating taken from the refreshed one (descriptions, genres, people… stay as they were).
// Pure rules here, tested in Tests/RatingsRefreshB5Tests.swift; the calls live in RatingsRefreshService.

extension RatingsRefreshPlan {
    static let ratingKeys = ["CommunityRating", "CriticRating"]
    /// Fields that must equal the saved copy after the write-back (a mismatch is logged).
    static let keptKeys = ["Name", "Overview", "Genres", "Taglines", "OfficialRating"]
    static let pollSeconds = 2
    static let pollSteps = 60   // ~2 minutes

    /// The full item: Jellyfin `/Items/{id}?userId=`, Emby the metadata editor's `/Users/{u}/Items/{id}` read.
    static func itemPath(itemId: String, userId: String, jellyfin: Bool) -> String {
        jellyfin ? "/Items/\(ItemAdminAPI.p(itemId))?userId=\(ItemAdminAPI.p(userId))"
                 : MetadataEditorAPI.load(userId: userId, itemId: itemId).path
    }

    /// A rating the item locks (LockedFields) or a fully locked item (LockData): left alone.
    static func isLocked(_ item: [String: Any]) -> Bool {
        if (item["LockData"] as? Bool) == true { return true }
        let locked = Set((item["LockedFields"] as? [String] ?? []).map { $0.lowercased() })
        return ratingKeys.contains { locked.contains($0.lowercased()) }
    }

    static func rating(_ v: Any?) -> Double? {
        if v is NSNull { return nil }
        return MetadataEditorAPI.dbl(v)
    }

    /// The item to post back: the saved copy with only the two ratings from the refreshed item; a rating the
    /// refresh didn't return (nil) keeps the old value.
    static func writeBack(saved: [String: Any], refreshed: [String: Any]) -> [String: Any] {
        var out = saved
        for k in ratingKeys { if let r = rating(refreshed[k]) { out[k] = r } }
        return out
    }

    /// The write-back changes at least one rating.
    static func ratingsChanged(saved: [String: Any], written: [String: Any]) -> Bool {
        ratingKeys.contains { rating(saved[$0]) != rating(written[$0]) }
    }

    /// The server finished the refresh (DateLastRefreshed moved).
    static func refreshDone(before: Any?, now: Any?) -> Bool {
        MetadataEditorAPI.str(now) != MetadataEditorAPI.str(before)
    }

    /// Kept fields that differ between the saved copy and the item read after the write-back (missing = null = []).
    static func mismatches(saved: [String: Any], check: [String: Any]) -> [String] {
        func norm(_ v: Any?) -> NSObject {
            if v == nil || v is NSNull { return NSNull() }
            if let a = v as? [Any], a.isEmpty { return NSNull() }
            if let s = v as? String, s.isEmpty { return NSNull() }
            return v as? NSObject ?? NSNull()
        }
        return keptKeys.filter { !norm(saved[$0]).isEqual(norm(check[$0])) }
    }
}
