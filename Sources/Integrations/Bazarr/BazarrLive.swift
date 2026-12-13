import AppKit
import Combine
import Foundation
import SwiftUI

// Following Bazarr's changes live. Bazarr announces every change on its Socket.IO connection (/api/socket.io,
// app/event_handler.py: event "data" with {type, action, payload}). Behind Cloudflare only HTTP long-polling
// passes (the handshake offers no WebSocket upgrade), so Cove speaks Engine.IO v4 over polling:
//   GET  ?EIO=4&transport=polling            → 0{"sid":…,"pingInterval":…}
//   POST ?…&sid=…  "40"                      → join the default namespace
//   GET  ?…&sid=…  (long-poll, repeated)     → packets separated by \u{1e}: "40{…}", "2" (ping), "42[\"data\",{…}]"
//   POST "3" answers each ping.
// When polling fails twice in a row, Cove checks Bazarr's history every 30 s instead (only while a title page or
// the Bazarr window is open, and once when a title starts playing) and keeps retrying the live connection.
// Packet parsing is pure and tested in Tests/BazarrLiveTests.swift. The key and the address are never logged.

enum EngineIO {
    enum Packet: Equatable {
        case open(sid: String, pingInterval: Int, pingTimeout: Int, upgrades: [String])
        case close
        case ping
        case pong
        case message(String)       // a Socket.IO packet
        case noop
        case unknown(String)
    }

    /// One polling payload: packets separated by the record separator \u{1e}.
    nonisolated static func decodePayload(_ s: String) -> [Packet] {
        s.split(separator: "\u{1e}", omittingEmptySubsequences: true).map { decodePacket(String($0)) }
    }

    nonisolated static func decodePacket(_ p: String) -> Packet {
        guard let first = p.first else { return .unknown(p) }
        let rest = String(p.dropFirst())
        switch first {
        case "0":
            guard let o = (try? JSONSerialization.jsonObject(with: Data(rest.utf8))) as? [String: Any],
                  let sid = o["sid"] as? String else { return .unknown(p) }
            return .open(sid: sid, pingInterval: BazarrDecode.int(o["pingInterval"]) ?? 25000,
                         pingTimeout: BazarrDecode.int(o["pingTimeout"]) ?? 20000, upgrades: o["upgrades"] as? [String] ?? [])
        case "1": return .close
        case "2": return .ping
        case "3": return .pong
        case "4": return .message(rest)
        case "6": return .noop
        default: return .unknown(p)
        }
    }

    // MARK: Socket.IO inside an Engine.IO message

    enum SocketPacket: Equatable {
        case connect              // "0" / "0{…}"
        case disconnect           // "1"
        case event(name: String, data: Any?)
        case connectError(String) // "4{…}"
        case other(String)

        static func == (a: SocketPacket, b: SocketPacket) -> Bool {
            switch (a, b) {
            case (.connect, .connect), (.disconnect, .disconnect): return true
            case let (.event(n1, _), .event(n2, _)): return n1 == n2
            case let (.connectError(x), .connectError(y)), let (.other(x), .other(y)): return x == y
            default: return false
            }
        }
    }

    nonisolated static func decodeSocket(_ s: String) -> SocketPacket {
        guard let first = s.first else { return .other(s) }
        var rest = Substring(s.dropFirst())
        switch first {
        case "0": return .connect
        case "1": return .disconnect
        case "4": return .connectError(String(rest))
        case "2":
            // Optional "/namespace," and ack id before the JSON array
            if rest.hasPrefix("/"), let comma = rest.firstIndex(of: ",") { rest = rest[rest.index(after: comma)...] }
            while let c = rest.first, c.isNumber { rest = rest.dropFirst() }
            guard let arr = (try? JSONSerialization.jsonObject(with: Data(rest.utf8))) as? [Any],
                  let name = arr.first as? String else { return .other(s) }
            return .event(name: name, data: arr.count > 1 ? arr[1] : nil)
        default: return .other(s)
        }
    }

    /// Bazarr's "data" event → a change Cove follows (films, episodes, shows with an id). Others (badges,
    /// progress, movie-wanted…) are ignored.
    nonisolated static func bazarrEvent(_ p: SocketPacket) -> BazarrEvent? {
        guard case let .event(name, data) = p, name == "data", let d = data as? [String: Any],
              let type = d["type"] as? String, let kind = BazarrEvent.Kind(rawValue: type),
              let id = BazarrDecode.int(d["payload"]) else { return nil }
        return BazarrEvent(kind: kind, action: d["action"] as? String ?? "update", id: id)
    }

    /// All Bazarr events in one polling answer.
    nonisolated static func events(in payload: String) -> [BazarrEvent] {
        decodePayload(payload).compactMap { p -> BazarrEvent? in
            guard case let .message(m) = p else { return nil }
            return bazarrEvent(decodeSocket(m))
        }
    }

    /// The polling path (Bazarr's Socket.IO lives under /api/socket.io).
    nonisolated static func pollPath(sid: String?, t: String) -> String {
        "/api/socket.io/?EIO=4&transport=polling&t=\(t)" + (sid.map { "&sid=" + BazarrAPI.q($0) } ?? "")
    }

    /// New history rows since the last look (first look only remembers).
    nonisolated static func newHistory(seen: Set<String>?, now: [BazarrHistoryEntry]) -> [BazarrEvent] {
        guard let seen else { return [] }
        var out: [BazarrEvent] = []
        for h in now where !seen.contains(h.key) {
            let e = BazarrEvent(kind: h.kind, action: "update", id: h.id)
            if !out.contains(e) { out.append(e) }
        }
        return out
    }

    /// At least this long between two polls, even when Bazarr answers at once (or with nothing).
    nonisolated static let minPollGap: TimeInterval = 1
    /// Wait before the next poll when the last one took `elapsed` seconds.
    nonisolated static func nextPollDelay(elapsed: TimeInterval) -> TimeInterval { max(0, minPollGap - max(0, elapsed)) }

    /// Changes are gathered this long after the last one, so a burst for one title reloads it once…
    nonisolated static let settle: TimeInterval = 2
    /// …but never held back longer than this after the first one.
    nonisolated static let maxHold: TimeInterval = 10
    /// How long to wait before handling the gathered changes (first change at `firstAt`, now `now`).
    nonisolated static func flushDelay(firstAt: Date, now: Date) -> TimeInterval {
        max(0, min(settle, maxHold - now.timeIntervalSince(firstAt)))
    }
    /// One entry per title (kind + id), in the order they first arrived.
    nonisolated static func coalesce(_ events: [BazarrEvent]) -> [BazarrEvent] {
        var seen = Set<String>(), out: [BazarrEvent] = []
        for e in events where seen.insert(e.kind.rawValue + ":\(e.id)").inserted { out.append(e) }
        return out
    }

    /// Wait before the next live attempt: 5 s, 10 s, 20 s … up to 5 min.
    nonisolated static func backoff(_ failures: Int) -> Int { min(300, 5 * (1 << min(max(failures - 1, 0), 6))) }
}

/// Title pages (movie / episode) open right now, so a change Bazarr announces reloads them.
@MainActor
final class BazarrPages {
    static let shared = BazarrPages()
    struct Entry { let item: Item; let onChange: () -> Void }
    private(set) var open: [UUID: Entry] = [:]
    var windowsOpen = 0

    func add(_ item: Item, onChange: @escaping () -> Void) -> UUID {
        let id = UUID(); open[id] = Entry(item: item, onChange: onChange); return id
    }
    func remove(_ id: UUID?) { if let id { open[id] = nil } }
    var anyOpen: Bool { !open.isEmpty || windowsOpen > 0 }
}

/// Registers a movie / episode page while it is on screen (admins with Bazarr connected), and links it to Bazarr
/// in the background so live changes find it.
struct BazarrPageWatch: ViewModifier {
    let item: Item
    let onChange: () -> Void
    @EnvironmentObject var emby: Emby
    @State private var token: UUID?

    func body(content: Content) -> some View {
        content
            .onAppear {
                guard BazarrLive.isEligible(item) else { return }
                token = BazarrPages.shared.add(item, onChange: onChange)
                let (it, e) = (item, emby)
                Task { @MainActor in _ = await BazarrStore.shared.quickLinkOrMatch(it, emby: e) }
            }
            .onDisappear { BazarrPages.shared.remove(token); token = nil }
    }
}

extension BazarrStore {
    /// Links a page's title in the background (the lists are read once per session anyway).
    func quickLinkOrMatch(_ item: Item, emby: Emby) async -> BazarrAPI.Target? {
        if let t = link(item.id, emby: emby) { return t }
        return await match(item, emby: emby).target
    }
}

/// The live connection (one per app), with its fallback.
@MainActor
final class BazarrLive: ObservableObject {
    static let shared = BazarrLive()

    enum State: Equatable { case off, connecting, live, polling }
    @Published private(set) var state: State = .off

    weak var emby: Emby?
    private var task: Task<Void, Never>?
    private var fallbackTask: Task<Void, Never>?
    private var subs: Set<AnyCancellable> = []
    private var seenHistory: Set<String>?
    private var lastPlaying: Set<String> = []
    /// Changes waiting to be handled (gathered for EngineIO.settle s, see enqueue).
    private var pending: [BazarrEvent] = []
    private var pendingSince: Date?
    private var flushTask: Task<Void, Never>?
    private var flushing = false

    /// "Live" / "Checking every 30 s" / "Off" (Settings card).
    var statusLine: String {
        switch state {
        case .off: return "Off"
        case .connecting: return "Connecting\u{2026}"
        case .live: return "Live"
        case .polling: return "Checking every 30 s"
        }
    }

    static var enabled: Bool { UserDefaults.standard.object(forKey: BazarrConnection.liveKey) as? Bool ?? true }

    /// Movies and episodes, admins, Bazarr connected.
    static func isEligible(_ item: Item) -> Bool {
        (item.`Type` == "Movie" || item.`Type` == "Episode") && ProfileModel.shared.admin == true && BazarrConnection.shared.configured
    }

    /// Called once at launch: follows the admin flag (sign-in / sign-out) and the Bazarr settings.
    func install(_ emby: Emby) {
        self.emby = emby
        guard subs.isEmpty else { evaluate(); return }
        ProfileModel.shared.$admin.removeDuplicates().sink { [weak self] _ in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.evaluate() } }
        }.store(in: &subs)
        NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification).sink { [weak self] _ in
            MainActor.assumeIsolated { self?.stop("app quits") }
        }.store(in: &subs)
        evaluate()
    }

    /// Start or stop according to the admin flag, the connection and the toggle.
    func evaluate() {
        let should = ProfileModel.shared.admin == true && BazarrConnection.shared.configured && Self.enabled && emby?.loggedIn == true
        if should, task == nil { start() }
        if !should, task != nil || fallbackTask != nil {
            stop(ProfileModel.shared.admin != true ? "not an admin / signed out" : (Self.enabled ? "not connected" : "turned off"))
        }
        if !should { BazarrStore.shared.reset() }
    }

    func stop(_ why: String) {
        task?.cancel(); task = nil
        fallbackTask?.cancel(); fallbackTask = nil
        flushTask?.cancel(); flushTask = nil
        pending = []; pendingSince = nil
        seenHistory = nil
        if state != .off { DebugLog.write("bazarr live: stopped (\(why))") }
        state = .off
    }

    private func start() {
        state = .connecting
        task = Task { [weak self] in await self?.loop() }
    }

    // MARK: Engine.IO over polling

    private func loop() async {
        var failures = 0
        while !Task.isCancelled {
            DebugLog.write("bazarr live: connecting (polling)")
            state = failures >= 2 ? .polling : .connecting
            let ok = await session()
            if Task.isCancelled { break }
            failures = ok ? 1 : failures + 1
            if failures >= 2 { startFallback() }
            let wait = EngineIO.backoff(failures)
            DebugLog.write("bazarr live: connection ended, retry in \(wait) s (failures \(failures))")
            try? await Task.sleep(for: .seconds(wait))
        }
    }

    /// One Engine.IO session. true = it was live for a while (then dropped), false = it never got going.
    private func session() async -> Bool {
        let stamp = { String(Int(Date().timeIntervalSince1970 * 1000), radix: 36) }
        let (c, d) = await raw("GET", EngineIO.pollPath(sid: nil, t: stamp()), timeout: 20)
        guard (200..<300).contains(c), let text = String(data: d, encoding: .utf8),
              case let .open(sid, interval, timeout, upgrades)? = EngineIO.decodePayload(text).first else {
            DebugLog.write("bazarr live: handshake failed (HTTP \(c))")
            return false
        }
        DebugLog.write("bazarr live: handshake OK (upgrades: \(upgrades.isEmpty ? "none" : upgrades.joined(separator: ",")))")
        let (pc, _) = await raw("POST", EngineIO.pollPath(sid: sid, t: stamp()), body: "40", timeout: 20)
        guard (200..<300).contains(pc) else { DebugLog.write("bazarr live: namespace join failed (HTTP \(pc))"); return false }
        var joined = false
        let pollTimeout = TimeInterval(interval + timeout) / 1000 + 10
        while !Task.isCancelled {
            let pollStart = Date()
            let (gc, gd) = await raw("GET", EngineIO.pollPath(sid: sid, t: stamp()), timeout: pollTimeout)
            guard (200..<300).contains(gc), let payload = String(data: gd, encoding: .utf8) else {
                DebugLog.write("bazarr live: poll ended (HTTP \(gc))")
                return joined
            }
            for p in EngineIO.decodePayload(payload) {
                switch p {
                case .ping:
                    _ = await raw("POST", EngineIO.pollPath(sid: sid, t: stamp()), body: "3", timeout: 20)
                case .close:
                    DebugLog.write("bazarr live: server closed the session"); return joined
                case .message(let m):
                    let sp = EngineIO.decodeSocket(m)
                    if sp == .connect, !joined {
                        joined = true; state = .live; stopFallback()
                        DebugLog.write("bazarr live: connected")
                    } else if case .connectError = sp {
                        DebugLog.write("bazarr live: namespace refused"); return false
                    } else if let e = EngineIO.bazarrEvent(sp) {
                        enqueue(e)            // handled a moment later, outside the poll loop
                    }
                default: break
                }
            }
            // A server that answers at once (or empty) must not be polled in a tight loop
            let gap = EngineIO.nextPollDelay(elapsed: Date().timeIntervalSince(pollStart))
            if gap > 0 { try? await Task.sleep(for: .milliseconds(Int(gap * 1000))) }
        }
        return joined
    }

    private func raw(_ method: String, _ path: String, body: String? = nil, timeout: TimeInterval) async -> (Int, Data) {
        let address = BazarrConnection.shared.address
        guard BazarrAPI.addressProblem(address) == nil,
              let base = BazarrAPI.normalizedAddress(address), let u = URL(string: base + path) else { return (0, Data()) }
        var r = URLRequest(url: u, timeoutInterval: timeout)
        r.httpMethod = method
        if let k = SealedPrefs.get(BazarrConnection.keyName) { r.setValue(k, forHTTPHeaderField: "X-API-KEY") }
        if let body { r.httpBody = Data(body.utf8); r.setValue("text/plain;charset=UTF-8", forHTTPHeaderField: "Content-Type") }
        do {
            let (d, resp) = try await Net.session.data(for: r)
            return ((resp as? HTTPURLResponse)?.statusCode ?? 0, d)
        } catch {
            let e = error as NSError
            if !Task.isCancelled { DebugLog.write("bazarr live: \(method) failed \(e.domain) \(e.code)") }
            return (0, Data())
        }
    }

    // MARK: Fallback: history every 30 s

    private func startFallback() {
        guard fallbackTask == nil else { return }
        state = .polling
        DebugLog.write("bazarr live: live connection unavailable, checking history every 30 s while a title is open")
        fallbackTask = Task { [weak self] in
            while !Task.isCancelled {
                await self?.fallbackTick()
                try? await Task.sleep(for: .seconds(30))
            }
        }
    }

    private func stopFallback() {
        guard fallbackTask != nil else { return }
        fallbackTask?.cancel(); fallbackTask = nil
        DebugLog.write("bazarr live: back to live, history checks stopped")
    }

    private func fallbackTick() async {
        let playing = Set(PlayerModel.live.allObjects.compactMap { $0.currentRequest?.item.id })
        let newPlay = !playing.subtracting(lastPlaying).isEmpty
        lastPlaying = playing
        guard BazarrPages.shared.anyOpen || newPlay || seenHistory == nil else { return }
        var rows: [BazarrHistoryEntry] = []
        for k in [BazarrEvent.Kind.movie, .episode] {
            let (c, d) = await BazarrConnection.shared.send(BazarrAPI.history(k))
            guard (200..<300).contains(c) else { return }
            rows += BazarrDecode.history(d, kind: k)
        }
        let events = EngineIO.newHistory(seen: seenHistory, now: rows)
        seenHistory = (seenHistory ?? []).union(rows.map(\.key))
        for e in events { enqueue(e) }
    }

    // MARK: Gathering changes

    /// Adds a change; the gathered changes are handled EngineIO.settle s after the last one (at most
    /// EngineIO.maxHold s after the first), each title once. Never blocks the caller (the poll loop).
    func enqueue(_ e: BazarrEvent) {
        pending.append(e)
        if pendingSince == nil { pendingSince = Date() }
        scheduleFlush()
    }

    private func scheduleFlush() {
        guard !flushing, let since = pendingSince else { return }
        flushTask?.cancel()
        let delay = EngineIO.flushDelay(firstAt: since, now: Date())
        flushTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(Int(delay * 1000)))
            if Task.isCancelled { return }
            await self?.flush()
        }
    }

    private func flush() async {
        let batch = EngineIO.coalesce(pending)
        pending = []; pendingSince = nil; flushTask = nil
        guard !batch.isEmpty else { return }
        flushing = true
        await handle(batch)
        flushing = false
        if !pending.isEmpty { scheduleFlush() }     // changes that arrived meanwhile
    }

    // MARK: A change in Bazarr

    /// A batch of changes (one per title): Cove's copy is refreshed per change, then every page / playing title
    /// concerned by ANY of them reloads once.
    func handle(_ events: [BazarrEvent]) async {
        guard let emby, !events.isEmpty else { return }
        let store = BazarrStore.shared
        for e in events {
            DebugLog.write("bazarr live: \(e.kind.rawValue) \(e.action) \(e.id)")
            switch e.kind {
            case .movie: _ = await store.refreshMovie(e.id)
            case .series: store.forgetSeries(e.id)
            case .episode: break
            }
        }
        // Pages on screen and titles playing whose Bazarr title is one of these: full reload + note
        var reloaded = Set<String>()
        for entry in BazarrPages.shared.open.values {
            guard !reloaded.contains(entry.item.id), let t = await store.quickLinkOrMatch(entry.item, emby: emby),
                  events.contains(where: { BazarrMatcher.concerns($0, t) }) else { continue }
            reloaded.insert(entry.item.id)
            await BazarrReload.run(entry.item, emby: emby, toast: BazarrReload.liveMessage(name: entry.item.Name), onChange: entry.onChange)
        }
        for p in PlayerModel.live.allObjects {
            guard let item = p.currentRequest?.item, !reloaded.contains(item.id),
                  let t = await store.quickLink(item, emby: emby), events.contains(where: { BazarrMatcher.concerns($0, t) }) else { continue }
            reloaded.insert(item.id)
            await BazarrReload.run(item, emby: emby, toast: BazarrReload.liveMessage(name: item.Name), onChange: {})
        }
        // Anything else linked to them: only forget Cove's saved cues (fetched fresh next time)
        let rest = Set(events.flatMap { store.items(for: $0, emby: emby).map(\.id) }).subtracting(reloaded)
        if !rest.isEmpty { emby.forgetSubtitles(rest) }
        if let e = events.last {
            NotificationCenter.default.post(name: BazarrLive.changed, object: nil, userInfo: ["kind": e.kind.rawValue, "id": e.id])
        }
    }

    /// Posted after each change (the Bazarr window reloads its list).
    static let changed = Notification.Name("BazarrChanged")
}
