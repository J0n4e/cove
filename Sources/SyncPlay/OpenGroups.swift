import AppKit
import SwiftUI

// The green dot on Activity: a Watch together (SyncPlay) group exists that this Mac isn't in. The server sends group
// updates only to a group's members, so the list has to be read: one poll of /SyncPlay/List here at the root, into
// SyncPlayGroup.groups, which the dot, Now Playing and the Watch together list on a title's page all use.

/// What the poll and the dot share: whether the dot shows and whether Now Playing is on screen (reads more often).
@MainActor
final class OpenGroups: ObservableObject {
    static let shared = OpenGroups()
    @Published private(set) var dot = false
    @Published var pageShown = false
    func show(_ on: Bool) { if dot != on { dot = on } }
}

/// Root-level feed (Jellyfin with SyncPlay access only). Paused while a video plays or Cove can't be seen.
struct OpenGroupsFeed: ViewModifier {
    @EnvironmentObject var emby: Emby
    func body(content: Content) -> some View {
        content.background {
            OpenGroupsPoller(service: emby.syncPlay, group: emby.syncPlay.group, isJellyfin: emby.isJellyfin,
                             session: emby.server + "|" + emby.userId)
        }
    }
}

/// Its own (empty) view, so group changes don't redraw the root.
private struct OpenGroupsPoller: View {
    @ObservedObject var service: SyncPlayService
    @ObservedObject var group: SyncPlayGroup
    let isJellyfin: Bool
    let session: String
    @ObservedObject private var open = OpenGroups.shared
    @ObservedObject private var playback = PlaybackFlag.shared
    @State private var visible = true

    init(service: SyncPlayService, group: SyncPlayGroup, isJellyfin: Bool, session: String) {
        self.service = service
        self.group = group
        self.isJellyfin = isJellyfin
        self.session = session
    }

    /// Any change starts the loop again; `SyncPlayGroup.listWait` keeps it from reading more often than due.
    private struct Key: Equatable {
        let session: String
        let on: Bool
        let page: Bool
        let visible: Bool
        let inGroup: Bool
    }
    private var available: Bool { isJellyfin && service.syncPlayAvailable }
    private var key: Key {
        Key(session: session, on: available && !playback.active, page: open.pageShown, visible: visible, inGroup: group.isActive)
    }
    private var dot: Bool { available && GroupVisibility.showsDot(group.groups, ownId: group.info?.id) }

    var body: some View {
        Color.clear.frame(width: 0, height: 0)
            .task(id: key) { await run(key) }
            .onChange(of: dot, initial: true) { _, d in open.show(d) }
            .onChange(of: session) { group.clearList() }   // another server or user: nothing of the old one stays
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didChangeOcclusionStateNotification)) { _ in look() }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didHideNotification)) { _ in look() }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didUnhideNotification)) { _ in look() }
    }

    private func look() {
        let v = AppVisibility.isVisible
        if v != visible { visible = v }
    }

    private func run(_ k: Key) async {
        guard k.on else { return }
        while !Task.isCancelled {
            var wait = group.listWait(page: k.page)
            if wait <= 0 {
                if AppVisibility.isVisible { await group.pollList(); continue }
                wait = GroupVisibility.backgroundInterval
            }
            do { try await Task.sleep(for: .seconds(wait)) } catch { return }
        }
    }
}

// MARK: - The dot

struct OpenGroupDot: View {
    var size: CGFloat = Glass3DTokens.Toolbar.groupDot
    var body: some View {
        Circle().fill(Glass3DTokens.Status.success).frame(width: size, height: size).allowsHitTesting(false)
    }
}

/// The green dot on Activity's icon, as an overlay (nothing moves when it appears).
struct WatchTogetherDot: ViewModifier {
    var enabled = true
    var corner: GroupVisibility.Corner = .topTrailing
    @ObservedObject private var open = OpenGroups.shared
    func body(content: Content) -> some View {
        content.overlay(alignment: corner.alignment) {
            if enabled && open.dot {
                OpenGroupDot()
                    .alignmentGuide(corner.edge) { $0[VerticalAlignment.center] }
                    .accessibilityElement()
                    .accessibilityLabel(GroupVisibility.dotText)
            }
        }
    }
}

/// A section's tooltip; Activity's also says what the green dot means.
struct ActivityTip: ViewModifier {
    let base: String
    let activity: Bool
    @ObservedObject private var open = OpenGroups.shared
    func body(content: Content) -> some View {
        content.tip(GroupVisibility.tip(base: base, dot: activity && open.dot))
    }
}

// MARK: - Joining with one click

extension SyncPlayGroup {
    nonisolated static let joinFailedText = "Couldn't join the group"
    nonisolated static let joinPoll: TimeInterval = 0.25
    /// The server confirms a join over the socket; without that for this long it counts as failed
    nonisolated static let joinTimeout: TimeInterval = 10

    /// Joins through `join(_:)` and waits for the outcome: nil = in the group, else the text for the toast.
    func joinNow(_ groupId: String) async -> String? {
        if info?.id == groupId { return nil }
        if isInGroup { await leave() }
        guard state == .notInGroup else { return nil }   // another join is running
        await join(groupId)
        for _ in 0..<Int(Self.joinTimeout / Self.joinPoll) {
            if isInGroup { return nil }
            if state == .notInGroup {
                if let t = toast, t == Self.goneText || t == Self.deniedText { return t }
                return Self.joinFailedText
            }
            try? await sleep(Self.joinPoll)
        }
        if isInGroup { return nil }
        log("SyncPlay: the server didn't confirm the join")
        await leave()
        return Self.joinFailedText
    }
}
