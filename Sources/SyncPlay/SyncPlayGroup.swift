import Combine
import Foundation

// SyncPlay phase 2: groups. Create / join / leave a Jellyfin SyncPlay group and play, pause and seek together.
// Protocol, checked against the server source (jellyfin/jellyfin master):
// - Jellyfin.Api/Controllers/SyncPlayController.cs: GET /SyncPlay/List, POST /SyncPlay/New {GroupName},
//   /Join {GroupId}, /Leave, /SetNewQueue {PlayingQueue, PlayingItemPosition, StartPositionTicks}, /Pause,
//   /Unpause, /Seek {PositionTicks}, /Stop, /Buffering and /Ready {When, PositionTicks, IsPlaying, PlaylistItemId},
//   /Ping {Ping (ms)}.
// - MediaBrowser.Model/SyncPlay: GroupUpdate<T> {GroupId, Type, Data}; GroupInfoDto {GroupId, GroupName, State,
//   Participants, LastUpdatedAt}; GroupStateUpdate {State, Reason}; PlayQueueUpdate {Reason, LastUpdate, Playlist
//   [{ItemId, PlaylistItemId}], PlayingItemIndex, StartPositionTicks, IsPlaying, ShuffleMode, RepeatMode};
//   SendCommand {GroupId, PlaylistItemId, When, PositionTicks, Command, EmittedAt}.
// Client flow as in jellyfin-web (src/plugins/syncPlay/core): a command runs at its `When` on our clock (late:
// at once, an Unpause then jumps ahead by the time missed); a PlayQueue update loads the item and reports
// Buffering then Ready; while in a group the user's own play / pause / seek are sent as requests and only
// happen when the server's command comes back (it is sent to every member, us included).

/// GroupInfoDto
struct SyncPlayGroupInfo: Decodable, Equatable, Identifiable {
    let GroupId: String
    let GroupName: String
    let State: String?
    let Participants: [String]?
    var id: String { GroupId }
}

/// PlayQueueUpdate
struct SyncPlayQueueUpdate: Decodable, Equatable {
    struct Entry: Decodable, Equatable { let ItemId: String; let PlaylistItemId: String }
    let Reason: String
    let LastUpdate: String?
    let Playlist: [Entry]
    let PlayingItemIndex: Int
    let StartPositionTicks: Int64
    let IsPlaying: Bool

    var playing: Entry? { Playlist.indices.contains(PlayingItemIndex) ? Playlist[PlayingItemIndex] : nil }
}

@MainActor
final class SyncPlayGroup: ObservableObject {
    struct Info: Equatable {
        var id: String
        var name: String
        var participants: [String]
        /// GroupStateType: Idle, Waiting, Paused, Playing
        var state: String
    }

    enum State: Equatable {
        case notInGroup
        case joining
        case inGroup(Info)
    }

    /// What the user did in the player, sent to the group instead of applied.
    enum LocalAction: Equatable {
        case play, pause
        case seek(ticks: Int64)
    }

    nonisolated static let ticksPerSecond: Double = 10_000_000
    nonisolated static let pingInterval: TimeInterval = 10

    @Published private(set) var state: State = .notInGroup
    /// "ldoctoru joined" for a few seconds
    @Published private(set) var toast: String?
    @Published private(set) var groups: [SyncPlayGroupInfo] = []
    @Published private(set) var loadingList = false
    // The group list's reads (pollList / refreshList): the newest one wins, failures in a row, when it was last read
    private var listGen = 0
    private(set) var listFailures = 0
    private(set) var lastListAt: Date?
    /// When this Mac last dropped out of a group (the list is read again shortly after)
    private(set) var lastLeftAt: Date?
    /// The group `leave()` was called for: its GroupLeft can arrive while the next one is being joined
    private var leftId: String?
    /// Phase 3: "Don't wait for others" (POST /SyncPlay/SetIgnoreWait). Per session, like jellyfin-web's
    /// followingGroupPlayback (Manager.js), which isn't saved either.
    @Published private(set) var ignoreWait = false
    /// This Mac stalled mid-playback and told the group to wait (cleared once it reports Ready again)
    @Published private(set) var selfStalled = false
    /// The playlist entry the group is on (sent back with Ready / Buffering).
    private(set) var playlistItemId: String?
    private(set) var playingItemId: String?
    // Phase 4 (series together) ↓
    /// The group's whole play queue (from the last PlayQueue update)
    @Published private(set) var playlist: [SyncPlayQueueUpdate.Entry] = []
    /// The playlist entry NextItem was last sent for: sent once per entry (end of the item and Up next's Play now)
    private(set) var nextSentFor: String?
    /// The ids to queue when a group starts on an item: the item, then (an episode) the series' following ones
    var queueFor: @MainActor (_ itemId: String) async -> [String] = { [$0] }
    // ↑ phase 4

    var info: Info? { if case .inGroup(let i) = state { return i }; return nil }
    var isInGroup: Bool { info != nil }
    var isActive: Bool { state != .notInGroup }

    // Injected so tests run without a server or a player
    /// POST (body non-nil or `post`) / GET a SyncPlay path; nil = no answer (or not allowed / not Jellyfin).
    var send: @MainActor (_ path: String, _ body: Data?, _ post: Bool) async -> Data? = { _, _, _ in nil }
    var available: @MainActor () -> Bool = { false }
    var socketNeeded: @MainActor (Bool) -> Void = { _ in }
    /// Waits until the socket is up (the server only sends group updates over it).
    var waitConnected: @MainActor () async -> Void = {}
    var clock: @MainActor () -> TimeSync = { TimeSync() }
    var now: @MainActor () -> Date = { Date() }
    var playback: @MainActor () -> SyncPlayPlayback? = { nil }
    /// Opens the player on an item, paused, at a position in seconds.
    var opener: @MainActor (_ itemId: String, _ start: Double) async -> Void = { _, _ in }
    var log: @MainActor (String) -> Void = { DebugLog.write($0) }
    var sleep: (TimeInterval) async throws -> Void = { try await Task.sleep(nanoseconds: UInt64(max(0, $0) * 1_000_000_000)) }

    private var scheduled: Task<Void, Never>?
    /// When `restartIfStopped` last started the player
    private var lastRestart: Date?
    private var pingTask: Task<Void, Never>?
    private var loadTask: Task<Void, Never>?
    private var toastTask: Task<Void, Never>?
    private var bag: Set<AnyCancellable> = []
    // Phase 3: drift correction and mid-playback buffering (SyncCorrection.swift)
    private(set) var driver = SyncDriver()
    private var driverTask: Task<Void, Never>?
    /// A load / seek's Buffering → Ready report is running (no corrections, no stall reports meanwhile)
    private(set) var busy = false
    /// ...and it is still waiting for the player (Ready isn't on its way yet)
    private(set) var loading = false
    /// The newest report: an older one that ends late doesn't clear the flags
    private var loadRun = 0
    /// The position its Ready answers (a pause meanwhile moves it)
    private var loadTarget: Int64?
    /// What the group waits for (nil: it plays, or the position isn't known). SyncPlayTiming.swift
    private(set) var wait: Wait?
    /// The waiting group plays by itself once everyone is ready (nil: not known). See playStep
    @Published private(set) var resumes: Bool?
    /// Since when the group waits
    private(set) var waitingSince: Date?
    /// A Seek was sent: the group is about to wait, whatever its last state says
    private var seekSent: Date?
    /// The group has waited long enough to offer a start without the others
    @Published private(set) var canStartAnyway = false
    /// When this Mac brought the group to its own position (catchUp)
    private var pulls: [Date] = []
    /// ...and that Seek hasn't come back yet
    private var pulling: Date?
    private var lastStayLog: Date?
    /// When this Mac told the group it is ready for where the group waits (nil: not, or the group went on)
    private var readyAt: Date?
    /// Its look-ahead is kept small meanwhile (holdsLookAhead)
    private(set) var holdsAhead = false
    nonisolated static let driverInterval: TimeInterval = 0.25
    /// Tests run the driver by hand
    var runsDriver = true
    private var rejoining = false
    private var lastRejoin: Date?

    init() {}

    /// Follows the socket's SyncPlay messages.
    func listen(to messages: PassthroughSubject<SocketMessage, Never>) {
        messages.sink { [weak self] m in
            MainActor.assumeIsolated { self?.handle(m) }
        }.store(in: &bag)
    }

    // MARK: Requests

    nonisolated static func body(_ o: [String: Any]) -> Data {
        (try? JSONSerialization.data(withJSONObject: o, options: [.sortedKeys])) ?? Data()
    }

    nonisolated static func iso(_ d: Date) -> String {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f.string(from: d)
    }

    @discardableResult
    private func post(_ path: String, _ o: [String: Any]? = nil, quiet: Bool = false) async -> Data? {
        if !quiet { log("SyncPlay: sending \(path)") }
        return await send(path, o.map { Self.body($0) }, true)
    }

    /// The Watch together list on a title's page opened: read the groups now.
    func refreshList() async {
        guard available() else { groups = []; return }
        loadingList = true
        defer { loadingList = false }
        lastListAt = now()
        listGen += 1
        let gen = listGen
        let d = await send("/SyncPlay/List", nil, false)
        guard gen == listGen else { return }
        guard let d, let g = Self.decodeList(d) else {
            if !Task.isCancelled { groups = [] }   // cancelled: the list was closed, not a failed read
            return
        }
        listFailures = 0
        groups = g
    }

    /// The shared background read (OpenGroupsFeed). A failed read keeps the known groups for one retry only.
    func pollList() async {
        let before = lastListAt
        lastListAt = now()
        guard available() else { if !groups.isEmpty { groups = [] }; return }
        listGen += 1
        let gen = listGen
        let d = await send("/SyncPlay/List", nil, false)
        guard gen == listGen else { return }   // a newer read or a server switch meanwhile
        if let d, let g = Self.decodeList(d) {
            listFailures = 0
            if g != groups { groups = g }
        } else if Task.isCancelled {
            lastListAt = before
        } else {
            listFailures += 1
            if listFailures >= GroupVisibility.maxFailures, !groups.isEmpty { groups = [] }
        }
    }

    /// Seconds until the next background read is due.
    func listWait(page: Bool) -> TimeInterval {
        GroupVisibility.wait(now: now(), lastRead: lastListAt, left: lastLeftAt,
                             interval: GroupVisibility.interval(page: page, failures: listFailures))
    }

    /// Sign-out, server or user switch: no groups, and an answer still on its way is ignored.
    func clearList() {
        listGen += 1
        listFailures = 0
        lastListAt = nil; lastLeftAt = nil
        if !groups.isEmpty { groups = [] }
    }

    nonisolated static func decodeList(_ d: Data) -> [SyncPlayGroupInfo]? {
        try? JSONDecoder().decode([SyncPlayGroupInfo].self, from: d)
    }

    /// New group, then (when `itemId` is given) its queue: the PlayQueue update that follows opens the player.
    /// `queue`: a collection's films (beta 16) started at `index` instead of the item's own queue.
    func create(name: String, itemId: String?, startTicks: Int64, queue: [String]? = nil, index: Int = 0) async {
        guard available(), !isActive else { return }
        state = .joining
        socketNeeded(true)
        await waitConnected()
        guard let d = await post("/SyncPlay/New", ["GroupName": name]),
              let g = try? JSONDecoder().decode(SyncPlayGroupInfo.self, from: d) else {
            log("SyncPlay: creating the group failed")
            dropOut()
            return
        }
        joined(g)
        if let queue, !queue.isEmpty {
            await post("/SyncPlay/SetNewQueue", ["PlayingQueue": queue, "PlayingItemPosition": min(max(0, index), queue.count - 1),
                                                 "StartPositionTicks": max(0, startTicks)])
        } else if let itemId {
            let ids = await queueFor(itemId)   // phase 4: [itemId] + the following episodes
            await post("/SyncPlay/SetNewQueue", ["PlayingQueue": ids.first == itemId ? ids : [itemId], "PlayingItemPosition": 0,
                                                 "StartPositionTicks": max(0, startTicks)])
        }
    }

    func join(_ groupId: String) async {
        guard available(), !isActive else { return }
        state = .joining
        socketNeeded(true)
        await waitConnected()
        // 204 No Content: the empty answer is a success; GroupJoined comes over the socket
        if await post("/SyncPlay/Join", ["GroupId": groupId]) == nil {
            log("SyncPlay: joining failed")
            dropOut()
        }
    }

    func leave() async {
        guard isActive else { return }
        log("SyncPlay: leaving \(info?.name ?? "group")")
        leftId = info?.id
        dropOut()
        await post("/SyncPlay/Leave")
    }

    /// Back to no group (also after sign-out / server switch, where Leave is sent by the service).
    func reset() {
        scheduled?.cancel(); scheduled = nil
        pingTask?.cancel(); pingTask = nil
        driverTask?.cancel(); driverTask = nil
        if driver.stopped() { playback()?.syncPlaySetRate(1.0) }
        endLookAhead()
        if isActive { playback()?.syncPlaySetGroupMode(false) }   // timing
        busy = false; ignoreWait = false; rejoining = false
        loadRun += 1; loading = false; loadTarget = nil; wait = nil
        resumes = nil; waitingSince = nil; seekSent = nil; canStartAnyway = false; pulls = []; pulling = nil
        loadTask?.cancel(); loadTask = nil
        playlistItemId = nil; playingItemId = nil
        playlist = []; nextSentFor = nil   // phase 4
        state = .notInGroup
    }

    private func dropOut() {
        selfStalled = false
        lastLeftAt = now()
        reset()
        socketNeeded(false)
    }

    /// The player's play / pause / seek while in a group: sent as a request, not applied. False = not in a
    /// group, the player does it itself.
    func intercept(_ a: LocalAction) -> Bool {
        guard isInGroup else { return false }
        switch a {
        case .seek: wait = nil; seekSent = now()   // the old position isn't asked for again
        case .pause: if isWaiting { resumes = false; log("SyncPlay: paused while the group waits, it stays paused when everyone is ready") }
        case .play:
            guard playAllowed() else { return true }
        }
        Task {
            switch a {
            case .play: await post("/SyncPlay/Unpause")
            case .pause: await post("/SyncPlay/Pause")
            case .seek(let t): await post("/SyncPlay/Seek", ["PositionTicks": max(0, t)])
            }
        }
        return true
    }

    /// The group waits, or is about to (a Seek just sent, its answer not here yet).
    private var isWaiting: Bool {
        info?.state == "Waiting" || (info?.state == "Idle" && wait != nil)   // (a new queue: its first state isn't here yet)
            || (seekSent.map { now().timeIntervalSince($0) < 5 } ?? false)
    }

    /// Play pressed: whether to tell the server. While the group waits to go on by itself an Unpause would start it
    /// without whoever is still loading; while it plays and this Mac loads, it would only make it load again.
    private func playAllowed() -> Bool {
        let waits = isWaiting
        let will = info?.state == "Waiting" ? resumes : info?.state == "Playing" || (info?.state == "Idle" && wait != nil)
        let p = playback()
        let mine = loading || p?.syncPlaySeeking == true || p?.syncPlayLoading == true
        switch Self.playStep(waiting: waits, resumes: will, loadingWhilePlaying: info?.state == "Playing" && mine) {
        case .send:
            if waits { resumes = true; log("SyncPlay: play pressed, the group plays once everyone is ready") }
            return true
        case .wait:
            log("SyncPlay: play pressed, not sent: " + (waits ? "the group starts by itself when everyone is ready"
                                                               : "the group plays, this Mac joins in once it has loaded"))
            return false
        }
    }

    /// Start anyway: the server starts the group now, without waiting for whoever isn't ready.
    func startAnyway() {
        guard isInGroup, info?.state == "Waiting" else { return }
        log("SyncPlay: Start anyway, not waiting for the others")
        canStartAnyway = false
        let twice = resumes == false   // the first Unpause only says that it shall play
        resumes = true
        Task {
            if twice { await post("/SyncPlay/Unpause") }
            await post("/SyncPlay/Unpause")
        }
    }

    /// Keep paused: the group stays paused once everyone is ready.
    func keepPaused() {
        guard info?.state == "Waiting" else { return }
        _ = intercept(.pause)
    }

    private func noteState(_ s: String, reason: String?, from old: String) {
        seekSent = nil
        resumes = Self.resumes(after: s, reason: reason, from: old, was: resumes)
        if s != "Waiting" { waitingSince = nil } else if old != "Waiting" || waitingSince == nil { waitingSince = now() }
        updateOffer()
    }

    private func updateOffer() {
        let on = Self.offersStart(waited: info?.state == "Waiting" ? waitingSince.map { now().timeIntervalSince($0) } : nil,
                                  resumes: resumes, loading: loading)
        if on != canStartAnyway { canStartAnyway = on }
    }

    // MARK: Look-ahead while the group waits

    private func updateLookAhead(_ p: SyncPlayPlayback) {
        let on = Self.holdsLookAhead(held: holdsAhead, state: info?.state, sinceReady: readyAt.map { now().timeIntervalSince($0) },
                                     ready: p.syncPlayReady, seeking: p.syncPlaySeeking, playing: p.syncPlayIsPlaying,
                                     bufferedAhead: p.syncPlayBufferedAhead, heavy: p.syncPlayHeavy)
        if on || holdsAhead { p.syncPlayHoldLookAhead(on) }
        holdsAhead = on
    }

    /// The group goes on, or somewhere else: the player loads as usual again.
    private func endLookAhead() {
        readyAt = nil
        guard holdsAhead else { return }
        holdsAhead = false
        playback()?.syncPlayHoldLookAhead(false)
    }

    // MARK: Behind the group

    private func catchUp(_ p: SyncPlayPlayback, start: Int64?, group: Int64) -> CatchUp {
        Self.catchUp(here: Double(p.syncPlayTicks) / Self.ticksPerSecond, start: start.map { Double($0) / Self.ticksPerSecond },
                     group: Double(group) / Self.ticksPerSecond, loaded: p.syncPlayLoaded, ignoreWait: ignoreWait,
                     mayPull: Self.mayPull(pulls, now: now()))
    }

    private var pullPending: Bool { pulling.map { now().timeIntervalSince($0) < 5 } ?? false }

    /// Asks the group to come to `ticks`, which this Mac has loaded: everyone goes there, waits, and plays on.
    private func pull(_ ticks: Int64, behind: Double) {
        let t = now(), anchor = driver.anchor
        pulls.append(t); pulling = t
        log("SyncPlay: \(String(format: "%.1f", behind)) s behind and nothing loaded there, bringing the group to "
            + "\(String(format: "%.2f", Double(ticks) / Self.ticksPerSecond)) s (\(pulls.count))")
        if driver.stopped() { playback()?.syncPlaySetRate(1.0) }
        Task {
            guard await post("/SyncPlay/Seek", ["PositionTicks": max(0, ticks)]) == nil else { return }
            pulling = nil
            log("SyncPlay: the group couldn't be asked, staying here")
            guard let anchor else { return }   // it doesn't play
            driver.unpaused(anchor)
            playback()?.syncPlayPlay()
        }
    }

    /// The player couldn't load up to where the group moved while its stream opened: the group comes to `seconds`, where
    /// the stream is. False: not now, it has to go there itself.
    func bringGroup(to seconds: Double, behind: Double) -> Bool {
        guard isInGroup, !ignoreWait, Self.mayPull(pulls, now: now()) else { return false }
        pull(Int64(max(0, seconds) * Self.ticksPerSecond), behind: behind)
        return true
    }

    /// The player was closed while in a group: leave it.
    func playerClosed() {
        guard isActive else { return }
        Task { await leave() }
    }

    private func report(_ path: String, ticks: Int64, playing: Bool) async {
        guard let pid = playlistItemId else { return }
        await post(path, ["When": Self.iso(clock().serverNow(local: now())), "PositionTicks": max(0, ticks),
                          "IsPlaying": playing, "PlaylistItemId": pid])
    }

    /// Buffering, then Ready once the player is ready (as jellyfin-web does after a load or a seek).
    /// Timing: Ready as soon as the item is ready, the seek has landed and enough is buffered (SyncPlayTiming.swift),
    /// or after a 10 s safety timeout. A seek still loading doesn't count towards it (owner's log: a far jump took
    /// 12 s, Ready went out after 10 s and the group started without this Mac); `seekTimeout` is the limit then.
    /// `target`: the position of the group Seek this answers (readyTicks).
    /// While it loads the group is kept waiting (holdTheGroup).
    private func reportBufferingThenReady(target: Int64? = nil) async {
        loadRun += 1
        let run = loadRun
        busy = true; loading = true; loadTarget = target
        defer { if run == loadRun { busy = false; loading = false } }
        let p = playback()
        let began = Date()
        await report("/SyncPlay/Buffering", ticks: target ?? p?.syncPlayTicks ?? 0, playing: false)
        var ok = false
        var idle = 0, polls = 0, loaded = 0, heavy = 0
        while idle < Int(Self.readyTimeout / Self.readyPoll), polls < Int(Self.seekTimeout / Self.readyPoll) {
            if let p = playback(), playingItemId == nil || p.syncPlayItemId == playingItemId,
               Self.loadedEnough(p, polls: heavy) {
                // The preroll makes the start exact: worth a moment, not a must
                if p.syncPlayPrerolled || loaded >= Int(Self.prerollWait / Self.readyPoll) { ok = true; break }
                p.syncPlayPreroll()
                loaded += 1
            }
            do { try await sleep(Self.readyPoll) } catch { return }
            polls += 1
            // Opening the film counts like a seek: Ready with nothing loaded started the group without this Mac
            let q = playback()
            if let q, Self.loadsHeavy(q, polls: heavy) { heavy += 1 }
            else if q?.syncPlaySeeking != true, q?.syncPlayLoading != true { idle += 1 }
            await holdTheGroup()
            if Task.isCancelled { return }
        }
        guard !Task.isCancelled, let p = playback() else { return }
        loading = false   // from here a Seek (the server corrects a Ready that is off) must be answered again
        let took = String(format: "%.1f s, %.1f s loaded", Date().timeIntervalSince(began), p.syncPlayBufferedAhead)
        let load = p.syncPlayLoadInfo
        if !load.isEmpty { log("SyncPlay: when ready: \(load)") }
        log("SyncPlay: Ready after \(took)" + (ok ? "" : " (timeout: ready \(p.syncPlayReady), seeking \(p.syncPlaySeeking))"))
        if ok, readyAt == nil { readyAt = now() }   // (not again when it only answered for the same position)
        // After a timeout the real position goes out: the player may not have moved at all
        await report("/SyncPlay/Ready", ticks: Self.readyTicks(current: p.syncPlayTicks, target: ok ? loadTarget : nil),
                     playing: p.syncPlayIsPlaying)
    }

    private static func loadedEnough(_ p: SyncPlayPlayback, polls: Int) -> Bool {
        readyToReport(ready: p.syncPlayReady, seeking: p.syncPlaySeeking, bufferedAhead: p.syncPlayBufferedAhead,
                      likelyToKeepUp: p.syncPlayLikelyToKeepUp, heavy: p.syncPlayHeavy, remaining: p.syncPlayRemaining,
                      waited: Double(polls) * readyPoll)
    }
    /// Open and at its position, still loading what copied HEVC needs for its start
    private static func loadsHeavy(_ p: SyncPlayPlayback, polls: Int) -> Bool {
        p.syncPlayHeavy && p.syncPlayReady && !p.syncPlaySeeking && Double(polls) * readyPoll < heavyWait
    }

    /// Still loading and the server is about to start the group without this Mac: the same Seek again gives another
    /// 30 s (SyncPlayTiming.swift, "Holding the group").
    private func holdTheGroup() async {
        guard Self.shouldHold(wait, state: info?.state, ignoreWait: ignoreWait, now: now()), var w = wait else { return }
        w.holds += 1; w.since = now()
        wait = w
        log("SyncPlay: still loading, asking the group to wait longer (\(w.holds) of \(Self.maxHolds))")
        await post("/SyncPlay/Seek", ["PositionTicks": w.target])
    }

    /// This Mac has to open the stream again by itself (converted, after an error): the group waits for it.
    func playerReloading() {
        guard isInGroup, playlistItemId != nil else { return }
        endLookAhead()
        let target = loading ? loadTarget : nil
        scheduled?.cancel()
        loadTask?.cancel()
        loadTask = Task { await reportBufferingThenReady(target: target) }
    }

    // MARK: Messages

    func handle(_ m: SocketMessage) {
        switch m {
        case .syncPlayCommand(let c): handle(c)
        case .syncPlayGroupUpdate(let u): handle(u)
        default: break
        }
    }

    private func joined(_ g: SyncPlayGroupInfo) {
        let wasIn = info?.id == g.GroupId
        state = .inGroup(Info(id: g.GroupId, name: g.GroupName, participants: g.Participants ?? [], state: g.State ?? "Idle"))
        if !wasIn || g.State != "Waiting" { resumes = nil }
        waitingSince = g.State == "Waiting" ? now() : nil
        if !wasIn { log("SyncPlay: joined \"\(g.GroupName)\" (\((g.Participants ?? []).count) watching)") }
        else if rejoining { log("SyncPlay: back in \"\(g.GroupName)\"") }
        rejoining = false
        playback()?.syncPlaySetGroupMode(true)   // timing: exact starts
        startPing()
        startDriver()
    }

    func handle(_ u: SyncPlayGroupUpdate) {
        switch u.type {
        case "GroupJoined":
            if let g = u.group { joined(g) }
        case "UserJoined":
            guard var i = info, i.id == u.GroupId, let name = u.text else { return }
            i.participants.append(name); state = .inGroup(i)
            log("SyncPlay: \(name) joined"); show("\(name) joined")
        case "UserLeft":
            guard var i = info, i.id == u.GroupId, let name = u.text else { return }
            if let k = i.participants.firstIndex(of: name) { i.participants.remove(at: k) }
            state = .inGroup(i)
            log("SyncPlay: \(name) left"); show("\(name) left")
        case "GroupLeft":
            if u.GroupId == leftId, info?.id != leftId { leftId = nil; return }   // the group left on purpose
            guard isActive else { return }
            log("SyncPlay: \(u.type)"); dropOut()
        case "NotInGroup":
            // The server forgot us (its session ended while we were away): try to get back in once
            guard isActive else { return }
            log("SyncPlay: NotInGroup")
            if isInGroup, !rejoining, lastRejoin.map({ now().timeIntervalSince($0) > 30 }) ?? true {
                Task { await rejoin() }
            } else if !rejoining {
                dropOut()
            }
        case "GroupDoesNotExist", "LibraryAccessDenied":
            log("SyncPlay: \(u.type)")
            if u.type == "GroupDoesNotExist" { show(rejoining ? Self.endedText : Self.goneText) }
            else { show(Self.deniedText) }
            dropOut()
        case "StateUpdate":
            guard var i = info, i.id == u.GroupId, let s = u.state else { return }
            let old = i.state
            i.state = s; state = .inGroup(i)
            noteState(s, reason: u.reason, from: old)
            if s != "Waiting" { selfStalled = false; endLookAhead() }
        case "PlayQueue":
            guard isInGroup, let q = u.queue else { return }
            handle(q)
        default: break
        }
    }

    func handle(_ q: SyncPlayQueueUpdate) {
        playlist = q.Playlist   // phase 4
        guard let e = q.playing else { playlistItemId = nil; return }
        playlistItemId = e.PlaylistItemId
        guard ["NewPlaylist", "SetCurrentItem", "NextItem", "PreviousItem"].contains(q.Reason) else { return }
        if let t = Self.queueToast(q.Reason) { show(t) }   // phase 4
        // Playing: the group has moved on since LastUpdate
        var ticks = q.StartPositionTicks
        if q.IsPlaying, let s = q.LastUpdate, let d = TimeSync.parseDate(s) {
            let elapsed = now().timeIntervalSince(clock().localDate(forServer: d))
            if elapsed > 0 { ticks += Int64(elapsed * Self.ticksPerSecond) }
        }
        if driver.stopped() { playback()?.syncPlaySetRate(1.0) }
        endLookAhead()
        log("SyncPlay: play queue \(q.Reason), item at \(Int(Double(ticks) / Self.ticksPerSecond)) s")
        wait = q.IsPlaying ? nil : Wait(target: q.StartPositionTicks, since: now())
        let itemId = e.ItemId
        playingItemId = itemId
        loadTask?.cancel()
        loadTask = Task {
            if let p = playback(), p.syncPlayItemId == itemId {
                p.syncPlayPause(); p.syncPlayRestart(ticks: ticks)
            } else {
                await opener(itemId, Double(ticks) / Self.ticksPerSecond)
            }
            guard !Task.isCancelled else { return }
            await reportBufferingThenReady()
        }
    }

    func handle(_ c: SyncPlayCommand) {
        guard let i = info, i.id == c.GroupId, let w = TimeSync.parseDate(c.When) else { return }
        let at = clock().localDate(forServer: w)
        let delay = at.timeIntervalSince(now())
        log("SyncPlay: \(c.Command) received, runs in \(Int(delay * 1000)) ms")
        scheduled?.cancel()
        // (a Pause doesn't end the wait: the server sends one to whoever is ready)
        if c.Command == "Unpause" || c.Command == "Stop" { endLookAhead() }
        if noteWait(c, at: min(at, now())) { return }
        if timedStart(c, delay: delay, at: at) { return }   // timing
        if delay > 0 {
            scheduled = Task {
                do { try await sleep(delay) } catch { return }
                guard !Task.isCancelled else { return }
                apply(c, late: 0)
            }
        } else {
            apply(c, late: -delay)
        }
    }

    /// Follows what the group waits for. True = nothing else to do: a Seek to the position this Mac is already loading
    /// (its own request for more time, or another Mac's), which must not start the loading over.
    private func noteWait(_ c: SyncPlayCommand, at: Date) -> Bool {
        switch c.Command {
        case "Seek":
            pulling = nil
            guard let pos = c.PositionTicks else { wait = nil; return false }
            let same = wait.map { abs($0.target - pos) <= Self.samePosition } ?? false
            wait = Self.waitAfterSeek(wait, target: pos, at: at)
            guard loading, same else { return false }
            loadTarget = pos
            if let p = playback(), p.syncPlayIsPlaying { p.syncPlayPause() }
            return true
        case "Pause":
            if let pos = c.PositionTicks {
                wait = Self.waitAfterPause(wait, target: pos, at: at)
                if loading { loadTarget = pos }
            }
        default: wait = nil   // it plays, or stopped
        }
        return false
    }

    /// Timing: an Unpause started by the player itself at the command's host time (no sleep + play()). False = not
    /// possible, the scheduled path runs instead.
    private func timedStart(_ c: SyncPlayCommand, delay: TimeInterval, at: Date) -> Bool {
        guard c.Command == "Unpause", let pos = c.PositionTicks, let p = playback(), !p.syncPlayIsPlaying,
              let w = TimeSync.parseDate(c.When) else { return false }
        let plan = Self.startPlan(positionTicks: pos, delay: delay, currentTicks: p.syncPlayTicks)
        guard p.syncPlayPlay(atItemSeconds: plan.itemSeconds, hostDelay: plan.hostDelay) else {
            log("SyncPlay: timed start not possible, playing at the scheduled time")
            return false
        }
        if driver.stopped() { p.syncPlaySetRate(1.0) }
        driver.unpaused(.init(positionTicks: pos, when: w, playlistItemId: c.PlaylistItemId, appliedAt: max(at, now())))
        return true
    }

    /// Runs a command `late` seconds after its time.
    private func apply(_ c: SyncPlayCommand, late: TimeInterval) {
        guard let p = playback() else { return }
        if c.Command != "Unpause", driver.stopped() { p.syncPlaySetRate(1.0) }
        switch c.Command {
        case "Unpause":
            if pullPending { return }   // the group is on its way here
            if let pos = c.PositionTicks {
                if let w = TimeSync.parseDate(c.When) {
                    if driver.stopped() { p.syncPlaySetRate(1.0) }
                    driver.unpaused(.init(positionTicks: pos, when: w, playlistItemId: c.PlaylistItemId, appliedAt: now()))
                }
                let target = pos + Int64(late * Self.ticksPerSecond)
                let landing = p.syncPlaySeeking || p.syncPlayLoading
                if !p.syncPlayReopening, !p.syncPlayLoading, late > 0 || abs(p.syncPlayTicks - target) > Int64(0.5 * Self.ticksPerSecond) {
                    switch catchUp(p, start: pos, group: target) {
                    case .go: p.syncPlaySeek(ticks: target)
                    case .jump where !landing: p.syncPlaySeek(ticks: target)
                    case .pull where !landing && Self.loadedEnough(p, polls: 0):
                        pull(p.syncPlayTicks, behind: Double(target - p.syncPlayTicks) / Self.ticksPerSecond)
                        return
                    default:   // still loading: no other load; settled once it's there (playWhenLanded)
                        log("SyncPlay: \(String(format: "%.1f", late)) s late, not loaded there: staying at \(p.syncPlayTicks / 10_000_000) s, no new load")
                    }
                }
            }
            playWhenLanded()
        case "Pause":
            p.syncPlayPause()
            // Already there (the server pauses whoever is ready first after a Seek): another seek would only throw
            // the preroll away
            if let pos = c.PositionTicks, p.syncPlaySeeking || abs(p.syncPlayTicks - pos) > Self.samePosition {
                p.syncPlaySeek(ticks: pos)
            }
        case "Seek":
            // Another Mac needs more time and this one is there already: keep what is loaded, answer Ready again
            let there = c.PositionTicks.map {
                Self.alreadyThere(current: p.syncPlayTicks, target: $0, ready: p.syncPlayReady,
                                  seeking: p.syncPlaySeeking, playing: p.syncPlayIsPlaying)
            } ?? false
            p.syncPlayPause()
            if !there, let pos = c.PositionTicks { endLookAhead(); p.syncPlaySeek(ticks: pos) }
            loadTask?.cancel()
            loadTask = Task { await reportBufferingThenReady(target: c.PositionTicks) }
        case "Stop":
            p.syncPlayPause()
        default: break
        }
    }

    /// Plays now, or once a running seek has landed and loaded: play() in the middle of one left the player standing
    /// still. The drift correction then catches up.
    private func playWhenLanded() {
        guard let p = playback() else { return }
        guard p.syncPlaySeeking || p.syncPlayLoading || !nearGroup(p) else { p.syncPlayPlay(); return }
        log("SyncPlay: still loading the new position, playing once it's there")
        scheduled = Task {
            var heavy = 0
            for _ in 0..<Int(Self.seekTimeout / Self.readyPoll) {
                guard let p = playback() else { return }
                if Self.loadedEnough(p, polls: heavy) { break }
                if Self.loadsHeavy(p, polls: heavy) { heavy += 1 }
                do { try await sleep(Self.readyPoll) } catch { return }
            }
            guard !Task.isCancelled, isInGroup, !pullPending, let p = playback() else { return }
            if let g = groupTicks, catchUp(p, start: nil, group: g) == .pull {
                pull(p.syncPlayTicks, behind: Double(g - p.syncPlayTicks) / Self.ticksPerSecond)
                return
            }
            p.syncPlayPlay()
        }
    }

    /// Where the group is now (nil: it doesn't play)
    private var groupTicks: Int64? {
        driver.anchor.map { SyncCorrection.expectedTicks(positionTicks: $0.positionTicks, when: $0.when,
                                                         serverNow: clock().serverNow(local: now())) }
    }

    /// Can play from here: at the group's position, or it is loaded (the drift correction goes there).
    private func nearGroup(_ p: SyncPlayPlayback) -> Bool {
        guard let g = groupTicks else { return true }
        return catchUp(p, start: nil, group: g) != .pull
    }

    /// The group plays but this player stands still with enough loaded (in a group AVPlayer doesn't wait for data by
    /// itself, it stops): start it again. Not at the end of the film: nothing is loaded ahead there.
    private func restartIfStopped(_ p: SyncPlayPlayback, now t: Date) {
        guard let a = driver.anchor, !busy, !pullPending, !driver.isBuffering, !p.syncPlayIsPlaying, !p.syncPlaySeeking, p.syncPlayReady,
              p.syncPlayBufferedAhead >= Self.readyBuffer, t.timeIntervalSince(a.appliedAt) > Self.restartAfter,
              lastRestart.map({ t.timeIntervalSince($0) > Self.restartAfter }) ?? true else { return }
        guard nearGroup(p) else {   // far behind: the group comes here instead
            if let g = groupTicks, Self.loadedEnough(p, polls: 0) {
                pull(p.syncPlayTicks, behind: Double(g - p.syncPlayTicks) / Self.ticksPerSecond)
            }
            return
        }
        lastRestart = t
        log("SyncPlay: the group plays but this player stopped, playing again")
        p.syncPlayPlay()
    }

    // MARK: Phase 3: drift correction, mid-playback buffering, rejoin, don't wait

    nonisolated static let endedText = "The group has ended"
    nonisolated static let goneText = "That group no longer exists"
    nonisolated static let deniedText = "No access to what the group is playing"

    private func startDriver() {
        guard runsDriver, driverTask == nil else { return }
        driverTask = Task {
            while !Task.isCancelled, isInGroup {
                do { try await sleep(Self.driverInterval) } catch { return }
                driverStep()
            }
        }
    }

    /// One look at the player: corrects drift, reports a stall as Buffering and its end as Ready.
    func driverStep() {
        updateOffer()
        guard isInGroup, let p = playback() else { return }
        updateLookAhead(p)
        let t = now()
        restartIfStopped(p, now: t)
        let out = driver.step(now: t, serverNow: clock().serverNow(local: t), ticks: p.syncPlayTicks,
                              playing: p.syncPlayIsPlaying, stalled: p.syncPlayStalled, busy: busy,
                              playlistItemId: playlistItemId)
        for o in out {
            switch o {
            case .resetRate: p.syncPlaySetRate(1.0)
            case .correct(let a, let d):
                switch a {
                case .speed(let rate, let duration):
                    log("SyncPlay: \(Int(abs(d))) ms \(d > 0 ? "behind" : "ahead"), SpeedToSync x"
                        + String(format: "%.2f for %.1f s", rate, duration))
                    p.syncPlaySetRate(rate)
                case .skip(let ticks):
                    let how = "SyncPlay: \(Int(abs(d))) ms \(d > 0 ? "behind" : "ahead"), "
                    switch catchUp(p, start: nil, group: ticks) {
                    case .go, .jump: log(how + "SkipToSync"); p.syncPlaySeek(ticks: ticks)
                    case .pull: pull(p.syncPlayTicks, behind: d / 1000)
                    case .play:
                        guard lastStayLog.map({ t.timeIntervalSince($0) > 15 }) ?? true else { continue }
                        lastStayLog = t
                        log(how + "not loaded there, playing on from here")
                    }
                case .none: break
                }
            case .buffering:
                // Don't wait for others: the group isn't held up by this client (the server ignores its
                // buffering too); it catches up by SkipToSync once playing again
                guard !ignoreWait else { log("SyncPlay: stalled, not holding up the group"); continue }
                log("SyncPlay: stalled, telling the group to wait")
                selfStalled = true
                let ticks = p.syncPlayTicks, playing = p.syncPlayIsPlaying
                // The clock would run on over a frozen picture, ahead of what loads: stand still until the group goes on
                if p.syncPlayRanDry, playing { p.syncPlayPause() }
                Task { await report("/SyncPlay/Buffering", ticks: ticks, playing: playing) }
            case .ready:
                selfStalled = false
                guard !ignoreWait else { continue }
                log("SyncPlay: playing again, ready")
                lastRestart = t   // the server's Unpause starts it, on time
                let ticks = p.syncPlayTicks, playing = p.syncPlayIsPlaying
                Task { await report("/SyncPlay/Ready", ticks: ticks, playing: playing) }
            }
        }
    }

    /// The socket came back (Wi-Fi, sleep): the server may have dropped us. Join the group again if it still
    /// exists (the server restores the session and sends its state and queue), else leave it.
    func rejoin() async {
        guard let i = info, !rejoining else { return }
        rejoining = true
        lastRejoin = now()
        log("SyncPlay: reconnected, checking \"\(i.name)\" still exists")
        if driver.stopped() { playback()?.syncPlaySetRate(1.0) }
        guard let d = await send("/SyncPlay/List", nil, false),
              let list = try? JSONDecoder().decode([SyncPlayGroupInfo].self, from: d) else {
            log("SyncPlay: couldn't list the groups")
            rejoining = false
            return
        }
        guard info?.id == i.id else { rejoining = false; return }
        guard list.contains(where: { $0.GroupId == i.id }) else {
            log("SyncPlay: the group has ended")
            show(Self.endedText)
            dropOut()
            return
        }
        if await post("/SyncPlay/Join", ["GroupId": i.id]) == nil {
            log("SyncPlay: joining again failed")
            rejoining = false
            return
        }
        if ignoreWait { await post("/SyncPlay/SetIgnoreWait", ["IgnoreWait": true]) }
        // GroupJoined clears `rejoining`; don't hang on it if it never comes
        Task { try? await sleep(10); rejoining = false }
    }

    /// "Don't wait for others": the group keeps playing while this client buffers (server: Group.cs
    /// SetIgnoreGroupWait; a member with IgnoreGroupWait doesn't count as buffering). This client then skips
    /// back into step when its stream recovers.
    func setIgnoreWait(_ on: Bool) async {
        guard isInGroup else { return }
        ignoreWait = on
        await post("/SyncPlay/SetIgnoreWait", ["IgnoreWait": on])
    }

    // MARK: Ping, toast

    private func startPing() {
        guard pingTask == nil else { return }
        pingTask = Task {
            while !Task.isCancelled, isInGroup {
                let ms = Int64(((clock().best?.delay ?? 0) * 1000).rounded())
                await post("/SyncPlay/Ping", ["Ping": max(0, ms)], quiet: true)
                do { try await sleep(Self.pingInterval) } catch { return }
            }
        }
    }

    private func show(_ text: String) {
        toast = text
        toastTask?.cancel()
        toastTask = Task {
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            guard !Task.isCancelled else { return }
            toast = nil
        }
    }
}

// MARK: - Phase 4: series together
// Checked against jellyfin-web (src/plugins/syncPlay/core/Controller.js nextItem / previousItem /
// setCurrentPlaylistItem, QueueCore.js updatePlayQueue) and the server (WaitingGroupState.cs): NextItem and
// PreviousItem carry the PlaylistItemId the client is on, and the server ignores one that isn't the current entry,
// so when every member asks at the end of an episode only the first request advances the group. SetPlaylistItem
// takes a PlaylistItemId. The PlayQueue update (NextItem / PreviousItem / SetCurrentItem) then loads the new item
// for everyone through the usual load path (open paused, Buffering → Ready, the server unpauses).

extension SyncPlayGroup {
    nonisolated static let queueCap = 50
    nonisolated static let nextText = "Next episode for everyone"

    nonisolated static func queueToast(_ reason: String) -> String? {
        switch reason {
        case "NextItem": return nextText
        case "PreviousItem": return "Previous episode for everyone"
        case "SetCurrentItem": return "Changed for everyone"
        default: return nil
        }
    }

    /// What a group started on `itemId` queues: the episode, then the series' following ones in the server's
    /// order (the rest of the season, then the next seasons), at most `cap`. Specials (season 0) are skipped
    /// unless the group starts on one. Not an episode of the list: just the item.
    nonisolated static func seriesQueue(from itemId: String, episodes: [Item], cap: Int = queueCap) -> [String] {
        guard let i = episodes.firstIndex(where: { $0.Id == itemId }) else { return [itemId] }
        let special = (episodes[i].ParentIndexNumber ?? 0) == 0
        let rest = episodes[(i + 1)...].filter { special || ($0.ParentIndexNumber ?? 0) != 0 }
        return Array(([episodes[i]] + rest).prefix(max(1, cap)).map(\.Id))
    }

    private var currentIndex: Int? {
        guard let pid = playlistItemId else { return nil }
        return playlist.firstIndex { $0.PlaylistItemId == pid }
    }

    /// The entry after / before the one playing
    var nextEntry: SyncPlayQueueUpdate.Entry? { currentIndex.flatMap { $0 + 1 < playlist.count ? playlist[$0 + 1] : nil } }
    var previousEntry: SyncPlayQueueUpdate.Entry? { currentIndex.flatMap { $0 > 0 ? playlist[$0 - 1] : nil } }

    /// The item ended while in a group: ask the group for the next one instead of the local autoplay. True =
    /// handled (wait for the PlayQueue update); false = not in a group, or the group's queue has nothing next.
    func itemEnded() -> Bool {
        guard isInGroup else { return false }
        guard nextEntry != nil else { log("SyncPlay: end of the group's queue"); return false }
        requestNext()
        return true
    }

    /// POST /SyncPlay/NextItem for the entry playing, once per entry.
    func requestNext() {
        guard isInGroup, let pid = playlistItemId, nextSentFor != pid else { return }
        nextSentFor = pid
        Task { await post("/SyncPlay/NextItem", ["PlaylistItemId": pid]) }
    }

    func requestPrevious() {
        guard isInGroup, let pid = playlistItemId else { return }
        Task { await post("/SyncPlay/PreviousItem", ["PlaylistItemId": pid]) }
    }

    /// The user picked an item in the player (Up next's Play now, next / previous, the Episodes panel) while in
    /// a group: the group plays it for everyone. True = sent to the group (the player doesn't switch itself).
    func pick(_ itemId: String) -> Bool {
        guard isInGroup else { return false }
        if let n = nextEntry, n.ItemId == itemId { requestNext(); return true }
        if let p = previousEntry, p.ItemId == itemId { requestPrevious(); return true }
        if let e = playlist.first(where: { $0.ItemId == itemId }) {
            Task { await post("/SyncPlay/SetPlaylistItem", ["PlaylistItemId": e.PlaylistItemId]) }
            return true
        }
        // Not in the group's queue (an earlier episode, another season): a new queue from it
        Task {
            let ids = await queueFor(itemId)
            await post("/SyncPlay/SetNewQueue", ["PlayingQueue": ids.first == itemId ? ids : [itemId],
                                                 "PlayingItemPosition": 0, "StartPositionTicks": 0])
        }
        return true
    }

    /// Play collection in a group: the whole collection as the group's queue, starting at `index`.
    func playQueue(_ ids: [String], index: Int, startTicks: Int64) {
        guard isInGroup, !ids.isEmpty else { return }
        log("SyncPlay: playing a collection (\(ids.count) films) for the group")
        Task {
            await post("/SyncPlay/SetNewQueue", ["PlayingQueue": ids, "PlayingItemPosition": min(max(0, index), ids.count - 1),
                                                 "StartPositionTicks": max(0, startTicks)])
        }
    }

    /// Dashboard → Play (PlayNow) while in a group (v1.18.8): the group starts the item for everyone, queued as
    /// a group start is (an episode → it and the series' following ones, a movie → itself), at the requested
    /// position. The PlayQueue update that follows loads it here like any group change. False = not in a group.
    func remotePlayNow(_ itemId: String, startTicks: Int64) -> Bool {
        guard isInGroup else { return false }
        log("SyncPlay: Dashboard Play now, starting it for the group")
        Task {
            let ids = await queueFor(itemId)
            await post("/SyncPlay/SetNewQueue", ["PlayingQueue": ids.first == itemId ? ids : [itemId],
                                                 "PlayingItemPosition": 0, "StartPositionTicks": max(0, startTicks)])
        }
        return true
    }
}

extension Emby {
    /// Phase 4: the queue for a group started on `itemId` (web asks for the series' episodes without missing /
    /// unaired ones, as playbackmanager does for an episode).
    func syncPlaySeriesQueue(_ itemId: String) async -> [String] {
        guard let it: Item = try? await get("/Users/\(userId)/Items/\(itemId)"), it.isEpisode, let sid = it.SeriesId,
              let r: ItemList = try? await get("/Shows/\(sid)/Episodes", ["UserId": userId, "IsMissing": "false",
                                                                          "IsVirtualUnaired": "false"]) else { return [itemId] }
        return SyncPlayGroup.seriesQueue(from: itemId, episodes: r.Items)
    }
}
