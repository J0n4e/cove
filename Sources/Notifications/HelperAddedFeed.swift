import Foundation
import Combine
import AppKit

// Cove Helper's New Items (Emby + plugin 0.3.0-beta.6 with the "newItems" capability): the plugin announces new
// movies and episodes on Emby's own socket (CoveHelperItemsAdded) and answers a catch-up (GET /CoveHelper/Added).
// Both feed NewMediaService's existing pipeline (same cards, toasts, banners and dedupe). Without the plugin, on
// Jellyfin, with the feature off, on errors or while the socket is down, the normal polling runs exactly as before.

/// One new item as the plugin sends it (C# NewItemDto). Every field is optional (Emby omits nulls).
struct HelperAddedEntry: Decodable, Equatable, Hashable {
    var Id: String?
    /// The ids of the same film/episode's other copies this user can see
    var OtherIds: [String]?
    var Name: String?
    var `Type`: String?
    var Year: Int?
    var SeriesName: String?
    var SeriesId: String?
    var SeasonNumber: Int?
    var EpisodeNumber: Int?
    /// When Emby added the file (UTC)
    var DateCreated: String?
    var LibraryNames: [String]?

    /// Every id this item is known by (its own first).
    var allIds: [String] { ([Id].compactMap { $0 } + (OtherIds ?? [])).filter { !$0.isEmpty } }

    /// The pipeline's item (nil without an id). No UserData: the plugin only sends what the user hasn't seen.
    var item: NewMediaItem? {
        guard let id = Id, !id.isEmpty else { return nil }
        return NewMediaItem(Id: id, Name: Name ?? "", type: `Type`, SeriesId: SeriesId, SeriesName: SeriesName,
                            ParentIndexNumber: SeasonNumber, IndexNumber: EpisodeNumber,
                            ProductionYear: Year, DateCreated: DateCreated)
    }
}

/// CoveHelperItemsAdded's Data ({"Items":[…]}) and the catch-up answer ({"Items":[…],"Now":"…"}).
struct HelperAddedBatch: Decodable, Equatable, Hashable {
    var Items: [HelperAddedEntry]?
    /// Catch-up only: the server's time, the next catch-up's `since`
    var Now: String?
    var entries: [HelperAddedEntry] { Items ?? [] }

    /// The next `since`: the catch-up's Now; for a socket message the newest DateCreated (never later than now), else now.
    func nextSince(now: Date = Date()) -> String {
        if let n = Now, !n.isEmpty { return n }
        let newest = entries.compactMap { $0.DateCreated.flatMap(NewMediaDetector.parseDate) }.max()
        return HelperFeedSince.iso(min(newest ?? now, now))
    }

    static func decode(_ d: Data) -> HelperAddedBatch? { try? JSONDecoder().decode(HelperAddedBatch.self, from: d) }
}

/// Helper feed or polling. Pure, so the fallback rules are tested.
enum HelperFeedMode: Equatable {
    case helper, polling

    /// Whether to open Emby's socket for the feed: Emby, the plugin lists "newItems" and the live connection is on.
    static func wantsSocket(isJellyfin: Bool, info: CoveHelperInfo?, liveSetting: Bool) -> Bool {
        !isJellyfin && liveSetting && info?.newItemsOn == true
    }

    /// .helper only while the socket is up and nothing failed; anything else = today's polling.
    static func decide(isJellyfin: Bool, info: CoveHelperInfo?, liveSetting: Bool, socketConnected: Bool, failed: Bool) -> HelperFeedMode {
        wantsSocket(isJellyfin: isJellyfin, info: info, liveSetting: liveSetting) && socketConnected && !failed ? .helper : .polling
    }
}

/// The last feed time seen (the catch-up's "Now"), per server and user, for the next catch-up's `since`.
struct HelperFeedSince {
    static let key = "helperAddedSince"
    let defaults: UserDefaults

    static func entry(server: String, userId: String) -> String { server.lowercased() + "|" + userId }

    func get(server: String, userId: String) -> String? {
        (defaults.dictionary(forKey: Self.key) as? [String: String])?[Self.entry(server: server, userId: userId)]
    }

    func set(_ utc: String, server: String, userId: String) {
        var all = (defaults.dictionary(forKey: Self.key) as? [String: String]) ?? [:]
        all[Self.entry(server: server, userId: userId)] = utc
        defaults.set(all, forKey: Self.key)
    }

    static func iso(_ d: Date) -> String {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f.string(from: d)
    }
}

extension NewMediaDetector {
    /// The feed's entries that are news: not seen before under any of their ids (the poll may have found a copy
    /// already), and each film/episode once even when two copies arrive (OtherIds = the same item).
    static func helperFresh(_ entries: [HelperAddedEntry], seen: Set<String>) -> [HelperAddedEntry] {
        var known = seen
        var out: [HelperAddedEntry] = []
        for e in entries {
            let ids = e.allIds
            guard let id = e.Id, !id.isEmpty, !ids.contains(where: known.contains) else { continue }
            known.formUnion(ids)
            out.append(e)
        }
        return out
    }

    /// Marks ids as seen in a library's state (a copy's id, so the poll never announces it again).
    static func rememberIds(_ ids: [String], in state: NewMediaLibraryState) -> NewMediaLibraryState {
        var s = state
        let known = Set(s.seen)
        for id in ids where !known.contains(id) && !s.seen.contains(id) { s.seen.append(id) }
        if s.seen.count > maxSeen { s.seen.removeFirst(s.seen.count - maxSeen) }
        return s
    }
}

// MARK: - The feed (Emby's socket + catch-up)

/// Opens Emby's socket only when the plugin offers New Items, and tells NewMediaService which mode is on.
@MainActor
final class HelperFeedService {
    static let shared = HelperFeedService()

    private weak var emby: Emby?
    private var socket: ServerSocket?
    private var current: String?          // "server|user|token" of the open socket
    private var connected = false
    private var failed = false
    private var bag = Set<AnyCancellable>()
    private var wakeObserver: NSObjectProtocol?
    private let since = HelperFeedSince(defaults: .standard)

    func attach(to emby: Emby) {
        guard NSClassFromString("XCTestCase") == nil, self.emby == nil else { return }
        self.emby = emby
        Publishers.CombineLatest4(emby.$server, emby.$token, emby.$userId, emby.$coveHelper)
            .debounce(for: .seconds(1), scheduler: RunLoop.main)
            .sink { [weak self] _, _, _, _ in MainActor.assumeIsolated { self?.reconcile() } }
            .store(in: &bag)
        NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification)
            .map { _ in SyncPlayService.liveSocketDefault() }
            .removeDuplicates()
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in MainActor.assumeIsolated { self?.reconcile() } }
            .store(in: &bag)
        // Wake: the socket is probably dead; reconnecting runs the catch-up again
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.socket?.reconnectNow() }
        }
        // The plugin is probed by the Manage server card; probe here too so the feed starts without it
        Task { await emby.probeCoveHelper() }
    }

    private func publish() {
        guard let emby else { return }
        let mode = HelperFeedMode.decide(isJellyfin: emby.isJellyfin, info: emby.coveHelper,
                                         liveSetting: SyncPlayService.liveSocketDefault(), socketConnected: connected, failed: failed)
        NewMediaService.shared.setHelperFeed(mode == .helper)
    }

    /// Starts, keeps or stops the socket for the current session.
    func reconcile() {
        guard let emby else { return }
        let signedIn = !emby.server.isEmpty && !emby.token.isEmpty && !emby.userId.isEmpty
        let known = UserDefaults.standard.bool(forKey: "jellyfin-" + emby.server.lowercased())
        let want = signedIn && !known && HelperFeedMode.wantsSocket(isJellyfin: emby.isJellyfin, info: emby.coveHelper,
                                                                    liveSetting: SyncPlayService.liveSocketDefault())
        let key = "\(emby.server.lowercased())|\(emby.userId)|\(emby.token)"
        if !want {
            if socket != nil { DebugLog.write("helper feed: socket closed (feature not available)") }
            stop()
        } else if key != current {
            stop()
            start(emby, key: key)
        }
        publish()
    }

    private func stop() {
        socket?.stop(); socket = nil
        current = nil
        connected = false
        failed = false
    }

    private func start(_ emby: Emby, key: String) {
        let server = emby.server, user = emby.userId, token = emby.token
        guard var r = ServerSocket.request(server: server, deviceId: emby.deviceId,
                                           authorization: emby.authHeader + ", Token=\"\(token)\"", path: "/embywebsocket") else {
            DebugLog.write("helper feed: not connecting, the socket address isn't the server's")
            return
        }
        r.setValue(token, forHTTPHeaderField: "X-Emby-Token")
        current = key
        // Emby's web client authenticates the socket with api_key + deviceId in the query: used once if the
        // header-only upgrade is refused (401/403). The URL is never logged (only the host).
        let s = ServerSocket(request: r, fallbackRequest: ServerSocket.queryAuthRequest(r, token: token))
        s.log = { DebugLog.write("helper feed: " + $0) }
        s.onConnect = { [weak self] in
            guard let self else { return }
            self.connected = true
            Task { await self.catchUp(server: server, userId: user, token: token) }
        }
        s.onDisconnect = { [weak self] in
            self?.connected = false
            self?.publish()
        }
        s.onMessage = { [weak self] m in
            guard let self, case .helperItemsAdded(let b) = m else { return }
            self.received(b, server: server, userId: user, catchUp: false)
        }
        socket = s
        s.start()
    }

    private func received(_ b: HelperAddedBatch, server: String, userId: String, catchUp: Bool) {
        since.set(b.nextSince(), server: server, userId: userId)
        failed = false
        publish()
        let entries = b.entries
        Task { await NewMediaService.shared.helperItems(entries, server: server, userId: userId, catchUp: catchUp) }
    }

    /// On (re)connect: what was added while Cove wasn't listening. First time: just remember now.
    private func catchUp(server: String, userId: String, token: String) async {
        guard let emby, emby.server == server, emby.userId == userId else { return }
        guard let last = since.get(server: server, userId: userId) else {
            since.set(HelperFeedSince.iso(Date()), server: server, userId: userId)
            DebugLog.write("notify: helper catch-up 0")
            publish()
            return
        }
        guard var c = URLComponents(string: server + "/CoveHelper/Added") else { return }
        c.queryItems = [URLQueryItem(name: "since", value: last), URLQueryItem(name: "limit", value: "100")]
        guard let u = c.url else { return }
        var r = URLRequest(url: u, timeoutInterval: 15)
        emby.authorize(&r, token: token)
        var batch: HelperAddedBatch?
        var code = 0
        if let (d, resp) = try? await Net.session.data(for: r) {
            code = (resp as? HTTPURLResponse)?.statusCode ?? 0
            if code == 200 { batch = HelperAddedBatch.decode(d) }
        }
        guard emby.server == server, emby.userId == userId else { return }
        guard let batch else {
            DebugLog.write("helper feed: catch-up failed (HTTP \(code)), polling instead")
            failed = true
            publish()
            return
        }
        // A catch-up after days away would be a burst of old news: the poll re-baselines such libraries too
        if let d = NewMediaDetector.parseDate(last), Date().timeIntervalSince(d) > NewMediaDetector.staleAfter {
            since.set(batch.nextSince(), server: server, userId: userId)
            DebugLog.write("notify: helper catch-up 0 (too long ago)")
            failed = false
            publish()
            return
        }
        received(batch, server: server, userId: userId, catchUp: true)
    }
}
