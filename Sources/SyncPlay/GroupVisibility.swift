import SwiftUI

/// Watch together groups others can join, made visible: which playing sessions belong to which group, which groups
/// have no card of their own, when Activity shows its green dot and when the group list is read again.
/// Pure decisions only (tested in Tests/GroupVisibleTests.swift).
enum GroupVisibility {
    typealias Own = (groupId: String, itemId: String?)

    static let dotText = "Someone is watching together"

    // MARK: Sessions ↔ groups

    /// The sessions of each group that can be matched, by group id. /SyncPlay/List names no playing item, only the
    /// participants' user names, so a group's candidates are the playing sessions of those users. In this order:
    /// 1. This Mac's own group: the item it is on (known from its PlayQueue updates).
    /// 2. The single item two or more candidates play.
    /// 3. The only item the candidates play at all (one session is enough: someone waiting for others).
    /// Anything else stays unmatched.
    ///
    /// Caveat: a user name isn't a session. Someone in a group on one device who plays something else on another
    /// device could be taken for the group playing that. So rule 3 is kept strict: never for an Idle group (the
    /// server's word for "this group plays nothing"), never when two groups could claim the same session, and only
    /// after every group with a better match has taken its sessions.
    static func matches(_ sessions: [ActiveSession], groups: [SyncPlayGroupInfo], own: Own?) -> [String: [ActiveSession]] {
        var out: [String: [ActiveSession]] = [:]
        var taken: Set<String> = []
        func candidates(_ g: SyncPlayGroupInfo) -> [ActiveSession] {
            let names = Set((g.Participants ?? []).map { $0.lowercased() })
            return sessions.filter {
                !taken.contains($0.Id) && $0.NowPlayingItem != nil && names.contains(($0.UserName ?? "").lowercased())
            }
        }
        func take(_ g: SyncPlayGroupInfo, _ members: [ActiveSession]) {
            guard !members.isEmpty else { return }
            out[g.GroupId] = members
            taken.formUnion(members.map(\.Id))
        }

        var rest = groups
        if let own, let item = own.itemId, let i = rest.firstIndex(where: { $0.GroupId == own.groupId }) {
            let g = rest.remove(at: i)
            take(g, candidates(g).filter { $0.NowPlayingItem?.Id == item })
        }
        for g in rest {
            let shared = Dictionary(grouping: candidates(g), by: { $0.NowPlayingItem?.Id ?? "" }).filter { $0.value.count >= 2 }
            if shared.count == 1, let members = shared.first?.value { take(g, members) }
        }
        var single: [(group: SyncPlayGroupInfo, members: [ActiveSession])] = []
        var claims: [String: Int] = [:]
        for g in rest where out[g.GroupId] == nil && g.State != "Idle" {
            let c = candidates(g)
            for s in c { claims[s.Id, default: 0] += 1 }
            if Set(c.compactMap { $0.NowPlayingItem?.Id }).count == 1 { single.append((g, c)) }
        }
        for x in single where x.members.allSatisfy({ claims[$0.Id] == 1 }) { take(x.group, x.members) }
        return out
    }

    /// The groups without a card among `entries`: they get a slim card of their own.
    static func unmatched(_ groups: [SyncPlayGroupInfo], entries: [NowPlayingEntry]) -> [SyncPlayGroupInfo] {
        var shown: Set<String> = []
        for case .group(let id, _, _) in entries { shown.insert(id) }
        return groups.filter { !shown.contains($0.GroupId) }
    }

    // MARK: The green dot

    /// A group exists that this Mac isn't in.
    static func showsDot(_ groups: [SyncPlayGroupInfo], ownId: String?) -> Bool {
        groups.contains { $0.GroupId != ownId }
    }

    /// Where the dot sits on Activity's icon (or its name, when only names show). It never shares a place with the
    /// red streams count or the red unread dot.
    enum Corner: Equatable {
        case topTrailing, bottomTrailing, topLeading
        var alignment: Alignment {
            switch self { case .topTrailing: return .topTrailing; case .bottomTrailing: return .bottomTrailing; case .topLeading: return .topLeading }
        }
        /// The edge the dot's centre sits on
        var edge: VerticalAlignment { self == .bottomTrailing ? .bottom : .top }
    }
    /// Clean style: top right, or bottom right while the streams count has the icon's top right corner.
    static func cornerWithCount(streams: Int) -> Corner { ToolbarBadges.showCount(streams: streams) ? .bottomTrailing : .topTrailing }

    /// Activity's tooltip: its name (when only icons show) and the dot's meaning.
    static func tip(base: String, dot: Bool) -> String {
        guard dot else { return base }
        return base.isEmpty ? dotText : base + " · " + dotText
    }

    // MARK: Reading the list

    static let backgroundInterval: TimeInterval = 30
    static let pageInterval: TimeInterval = 10
    /// The server needs a moment to drop a group this Mac just left (and that ended with it)
    static let leaveSettle: TimeInterval = 2
    /// Failed reads in a row after which the known groups are dropped
    static let maxFailures = 2

    /// 10 s while Now Playing is shown and for the one retry after a failed read, else 30 s.
    static func interval(page: Bool, failures: Int) -> TimeInterval {
        page || (failures > 0 && failures < maxFailures) ? pageInterval : backgroundInterval
    }

    /// Seconds until the list is due: `interval` after the last read, or shortly after leaving a group.
    static func wait(now: Date, lastRead: Date?, left: Date?, interval: TimeInterval) -> TimeInterval {
        if let left, now >= left, (lastRead ?? .distantPast) < left.addingTimeInterval(leaveSettle) {
            return max(0, leaveSettle - now.timeIntervalSince(left))
        }
        guard let lastRead else { return 0 }
        return min(interval, max(0, interval - now.timeIntervalSince(lastRead)))
    }

    // MARK: Card text

    static func title(_ name: String) -> String { "Watch together · \(name)" }

    /// "In the group: jonae, ldoctoru"
    static func membersText(_ names: [String]) -> String {
        names.isEmpty ? "Nobody in the group" : "In the group: " + names.joined(separator: ", ")
    }

    enum JoinState: Equatable { case join, joining, member }
    static func joinState(_ groupId: String, _ state: SyncPlayGroup.State) -> JoinState {
        switch state {
        case .inGroup(let i) where i.id == groupId: return .member
        case .joining: return .joining
        default: return .join
        }
    }
}
