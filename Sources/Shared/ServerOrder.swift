import Foundation

/// The order of the saved servers, set by dragging in the profile menu (Glass3DProfileMenu). The list itself
/// (`Emby.servers`) carries it, so every place that lists the servers follows. Pure, tested in Tests/ServerOrderTests.swift.
enum ServerOrder {
    /// Handles only make sense with something to reorder.
    nonisolated static func showsHandles(count: Int) -> Bool { count > 1 }

    /// The entry at `from` moved to position `to`, the others closing up; out of range = unchanged.
    nonisolated static func moved<T>(_ list: [T], from: Int, to: Int) -> [T] {
        guard from != to, list.indices.contains(from), list.indices.contains(to) else { return list }
        var out = list
        out.insert(out.remove(at: from), at: to)
        return out
    }

    /// `list` in the order of `ids`. The entries themselves are never replaced (their sign-in may have changed during
    /// the drag); one that isn't in `ids` (added meanwhile) goes to the end.
    nonisolated static func arranged<T: Identifiable>(_ list: [T], by ids: [String]) -> [T] where T.ID == String {
        let known = ids.compactMap { id in list.first { $0.id == id } }
        return known + list.filter { !ids.contains($0.id) }
    }
}
