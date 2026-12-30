import Foundation
import os

/// Problems that are otherwise silent (failed server calls, unreadable saved data). See them in Console.app, filter "eu.jonae.cove".
let coveLog = Logger(subsystem: "eu.jonae.cove", category: "emby")

struct Item: Identifiable, Codable, Hashable {
    let Id: String
    let Name: String
    let `Type`: String?
    let Overview: String?
    let ProductionYear: Int?
    let IndexNumber: Int?
    let ParentIndexNumber: Int?
    let SeriesId: String?
    let SeriesName: String?
    let ParentBackdropItemId: String?
    let BackdropImageTags: [String]?
    // Image version tags (they change when the artwork changes); used to cache pictures safely
    let ImageTags: [String: String]?
    let ParentBackdropImageTags: [String]?
    let ParentLogoItemId: String?
    let ParentLogoImageTag: String?
    let SeriesPrimaryImageTag: String?
    /// Jellyfin only: tiny blurred previews by kind and tag ("Primary": {tag: hash}).
    let ImageBlurHashes: [String: [String: String]]?
    let CollectionType: String?
    /// Folders (collections): how many items they hold. With UserData.UnplayedItemCount it tells whether a
    /// collection is fully watched (CollectionWatched.swift).
    var ChildCount: Int? = nil
    /// Banner "Newest" only (asked for in Fields there): when a film was added / a show last got new content.
    var DateCreated: String? = nil
    var DateLastContentAdded: String? = nil
    /// Width ÷ height of the Primary image (asked for in every list's Fields). Below 1 = a portrait poster,
    /// e.g. a show poster set as an episode's picture; episode cards then pick a wide image instead (EpisodeImagePick).
    var PrimaryImageAspectRatio: Double? = nil
    /// Wide artwork of the episode's season or show (the server fills these in on episodes).
    var ParentThumbItemId: String? = nil
    var ParentThumbImageTag: String? = nil
    var SeriesThumbImageTag: String? = nil
    var UserData: UD?
    let RunTimeTicks: Int64?
    let CommunityRating: Double?
    /// 0…100 (the 🍅 score), for the line under posters (PosterCaption.swift)
    var CriticRating: Double? = nil
    let Genres: [String]?
    let EndDate: String?
    let Status: String?
    let PremiereDate: String?            // a person's birth date
    let ProductionLocations: [String]?   // a person's birthplace
    let ProviderIds: [String: String]?   // IMDb / TMDB / TVDB ids, for Trakt (ratings on posters, watched sync)
    struct UD: Codable, Hashable { let Played: Bool?; let IsFavorite: Bool?; let PlayedPercentage: Double?; let UnplayedItemCount: Int?; let PlaybackPositionTicks: Int64?
        /// When this user last played it (series Play picks the most recent episode in progress)
        var LastPlayedDate: String? = nil }
    var id: String { Id }
    var backdropId: String? { (BackdropImageTags ?? []).isEmpty ? ParentBackdropItemId : Id }
    var posterId: String { `Type` == "Episode" ? (SeriesId ?? Id) : Id }
    var heroTitle: String { SeriesName ?? Name }
    var isSeries: Bool { `Type` == "Series" }
    var isBox: Bool { `Type` == "BoxSet" }
    var playable: Bool { !isSeries && !isBox }
    var isEpisode: Bool { `Type` == "Episode" }
    /// "2012" for movies; "2007 – 2019" or "2017 – Present" for shows, as Emby shows it.
    var yearText: String {
        guard let y = ProductionYear else { return " " }
        guard isSeries else { return String(y) }
        if Status == "Continuing" { return "\(y) – Present" }
        if let e = EndDate, let ey = Int(e.prefix(4)), ey != y { return "\(y) – \(ey)" }
        return String(y)
    }
}
struct ItemList: Decodable { let Items: [Item]; let TotalRecordCount: Int? }
struct PlayRequest: Identifiable {
    let item: Item
    var sourceId: String?
    var audio: Int?
    var sub: Int?
    var maxBitrate: Int?
    var start: Double? = nil      // seconds to resume from
    var noSub = false             // user chose "Off": don't auto-load the preferred language
    var burnIn = false            // subtitle couldn't be read as text: have the server burn it in
    var trailer: URL? = nil       // a YouTube trailer of the item, played with YouTube's player instead
    var startPaused = false       // SyncPlay: loaded paused, the group starts it
    /// An embedded text subtitle carried inside the HLS stream (SubtitleMethod=Hls, WebVTT segments) and read by
    /// the app from the player item. Unlike `sub` it doesn't force a conversion and isn't sent to PlaybackInfo.
    var hlsSub: Int? = nil
    /// Play collection: the collection's films and where this one is (collection mode, CollectionPlay.swift).
    /// Nil for every other way of playing a film, which then behaves as before.
    var collection: CollectionQueue? = nil
    /// Cinema mode: this request is one of the server's intros before `cinema.movie` (PlaybackOptions.swift).
    /// Intros are not reported to the server (no resume point, never marked watched).
    var cinema: CinemaIntros? = nil
    /// Cinema mode: the movie's intros were already played or skipped.
    var introsDone = false
    var id: String { item.id }
    var transcode: Bool { audio != nil || sub != nil || maxBitrate != nil }
}

struct MStream: Decodable, Identifiable {
    let Index: Int
    let `Type`: String?
    let DisplayTitle: String?
    let IsDefault: Bool?
    let Language: String?
    let Codec: String?
    let VideoRange: String?       // "SDR", "HDR 10", "Dolby Vision"… (video streams)
    let Width: Int?
    let Height: Int?
    let BitRate: Int?
    /// The track's own name, when the file gives one ("Director's commentary"); decoded when present
    var Title: String? = nil
    /// Audio: "5.1", "stereo"… (decoded when present)
    var ChannelLayout: String? = nil
    /// Audio: channel count (decoded when present; the preferred audio language picks the most channels)
    var Channels: Int? = nil
    /// A separate subtitle file next to the video (decoded when present)
    var IsExternal: Bool? = nil
    /// Video facts for Cast's copy/transcode choice (decoded when present): "High", 40/4.0, 8/10, interlaced
    var Profile: String? = nil
    var Level: Double? = nil
    var BitDepth: Int? = nil
    var IsInterlaced: Bool? = nil
    /// Subtitles: forced / hearing-impaired (SDH) flags (decoded when present)
    var IsForced: Bool? = nil
    var IsHearingImpaired: Bool? = nil
    /// A separate subtitle file: where it lies on the server (decoded when present)
    var Path: String? = nil
    var id: Int { Index }
}

/// A chapter or an intro/credits marker (Emby 4.8+: MarkerType IntroStart / IntroEnd / CreditsStart).
struct Chapter: Decodable {
    let StartPositionTicks: Int64
    let Name: String?
    let MarkerType: String?
    let ImageTag: String?
    var start: Double { Double(StartPositionTicks) / 10_000_000 }
    var isMarker: Bool { (MarkerType ?? "Chapter") != "Chapter" }
}

/// A client session from /Sessions (only the bits the Now Playing page shows).
struct ActiveSession: Decodable, Identifiable {
    let Id: String
    let UserName: String?
    let Client: String?
    let ApplicationVersion: String?
    let DeviceName: String?
    let RemoteEndPoint: String?
    let NowPlayingItem: NowItem?
    let PlayState: State?
    let TranscodingInfo: Transcode?
    /// The session's device (admin actions: never on Cove's own; Sign out device).
    var DeviceId: String? = nil
    var id: String { Id }
    struct NowItem: Decodable {
        let Id: String
        let Name: String
        let SeriesName: String?
        let SeriesId: String?
        let ParentIndexNumber: Int?
        let IndexNumber: Int?
        let RunTimeTicks: Int64?
        let `Type`: String?
        /// The source's streams (stream details popover: the codecs going in).
        var MediaStreams: [Stream]? = nil
    }
    struct Stream: Decodable { let `Type`: String?; let Codec: String?; var IsDefault: Bool? = nil }
    struct State: Decodable { let PositionTicks: Int64?; let IsPaused: Bool?; let PlayMethod: String? }
    struct Transcode: Decodable {
        let IsVideoDirect: Bool?
        let IsAudioDirect: Bool?
        let VideoCodec: String?
        let AudioCodec: String?
        let Bitrate: Int?
        let CompletionPercentage: Double?
        let TranscodeReasons: [String]?
    }
}

/// Audio/subtitle choices remembered per series, and per collection ("box:<id>") in collection mode.
enum SeriesLang {
    /// Where a request's choices are kept: the collection in collection mode, else the episode's series.
    static func key(_ r: PlayRequest) -> String? {
        if let c = r.collection { return "box:" + c.id }
        if r.item.isEpisode, let sid = r.item.SeriesId { return sid }
        return nil
    }
    private static let key = "seriesLang"
    private static var all: [String: [String: String]] {
        UserDefaults.standard.dictionary(forKey: key) as? [String: [String: String]] ?? [:]
    }
    static func get(_ seriesId: String) -> [String: String]? { all[seriesId] }
    static func set(_ seriesId: String, _ k: String, _ v: String) {
        var a = all
        a[seriesId, default: [:]][k] = v
        UserDefaults.standard.set(a, forKey: key)
    }
}
struct MSource: Decodable, Identifiable {
    let Id: String
    let Name: String?
    let Path: String?
    let Container: String?
    let Size: Int64?
    let MediaStreams: [MStream]?
    var id: String { Id }
}
struct Full: Decodable {
    let Genres: [String]?
    let Studios: [Named]?
    let People: [Person]?
    let MediaSources: [MSource]?
    let CommunityRating: Double?
    let CriticRating: Double?
    let OfficialRating: String?
    let RunTimeTicks: Int64?
    let Taglines: [String]?
    let DateCreated: String?
    let ExternalUrls: [Link]?
    let RemoteTrailers: [Link]?
    let UserData: UD?
    let Chapters: [Chapter]?
    /// "Imdb": "tt…", "Tmdb": "603", "Tvdb": … (for Trakt)
    let ProviderIds: [String: String]?
    // For Trakt watched sync: what the item is, and for a season its show and number
    let `Type`: String?
    let SeriesId: String?
    let IndexNumber: Int?
    // Detail page chips (series year range); optional so older fixtures decode
    var ProductionYear: Int? = nil
    var EndDate: String? = nil
    var Status: String? = nil
    struct Named: Decodable { let Name: String }
    struct Person: Decodable, Identifiable {
        let Id: String
        let Name: String
        let Role: String?
        let `Type`: String?
        var id: String { Id + (Role ?? "") }
    }
    struct Link: Decodable { let Name: String?; let Url: String? }
    struct UD: Decodable { let LastPlayedDate: String? }
}

struct Row: Identifiable {
    /// Stable between reloads (library, feed or title), so SwiftUI updates a row in place instead of
    /// rebuilding it, which reset its scroll position every time Home refreshed.
    var id: String { libId ?? feed?.rawValue ?? title }
    let title: String; var items: [Item]
    /// What the row's "›" title opens: a feed page, a library or a saved view (`view:<id>`, a navigation id).
    var feed: Feed? = nil
    var libId: String? = nil
    /// Home's "For you" / "Because you watched" / "More with" rows (TasteHome): kept out of the banner.
    var taste = false
}

/// Full-page lists behind the home rows and the sidebar's Recently Added.
enum Feed: String, Hashable { case resume = "Continue Watching", nextUp = "Up Next", recent = "Recently Added" }

struct LibPref: Identifiable, Codable, Hashable {
    var id: String
    var name: String
    var title: String
    var visible: Bool = true     // shown in My Media
    var onHome: Bool = true      // gets a row on the home screen
    var style: String = "latest" // latest | random | top | az
    var kind: String?
}

/// The Activity section (stored id stays `NavOrder.nowPlaying`, so saved order/visibility survive): its visible
/// name and its static icon in the top bar, sidebar, page title and Settings → Home & Libraries.
enum ActivitySection {
    static let title = "Activity"
    static let icon = "chart.bar.xaxis"
}

/// Where Favorites and Now Playing sit in the sidebar / top bar, set by moving them in Settings → Home & Libraries.
/// Saved as one comma-separated order of library ids and the two section ids. Sections above the first
/// library stay in their usual place after Home; the others follow the library just above them.
enum NavOrder {
    static let key = "navOrder"
    static let favorites = "__favorites", nowPlaying = "__nowplaying"
    /// Discover (watch suggestions, Sources/Shared/Discover): a section like Favorites; never saved yet = right after Home.
    static let discover = "__discover"
    static let sections = [favorites, nowPlaying, discover]

    /// The full order for these libraries (in their own order): sections keep the slot they were saved in.
    static func rows(_ saved: String, libIds: [String]) -> [String] {
        let list = saved.split(separator: ",").map(String.init)
        var top: [String] = [], after: [String: [String]] = [:], lastLib: String?
        for id in list {
            if sections.contains(id) {
                if let l = lastLib, libIds.contains(l) { after[l, default: []].append(id) } else { top.append(id) }
            } else if libIds.contains(id) { lastLib = id }
        }
        // Sections never saved (first run) go to their usual place: Favorites first, Activity LAST (owner)
        for s in sections where !list.contains(s) && s != nowPlaying && s != discover { top.append(s) }
        // Discover never placed (first run, or an order saved before it existed): first, right after Home (owner)
        if !list.contains(discover) { top.insert(discover, at: 0) }
        var r = top
        for l in libIds { r.append(l); r += after[l] ?? [] }
        if !list.contains(nowPlaying) { r.append(nowPlaying) }
        return r
    }

    /// One-time move (owner, v1.19.6): Activity becomes the last item of the top bar / sidebar. Later drags in
    /// Settings → Home & Libraries are kept.
    static func moveActivityLastOnce(_ d: UserDefaults = .standard) {
        let flag = "navOrderActivityLast1"
        guard !d.bool(forKey: flag) else { return }
        d.set(true, forKey: flag)
        guard let saved = d.string(forKey: key), !saved.isEmpty else { return }
        d.set(activityLast(saved), forKey: key)
    }

    static func activityLast(_ saved: String) -> String {
        var list = saved.split(separator: ",").map(String.init).filter { $0 != nowPlaying }
        list.append(nowPlaying)
        return list.joined(separator: ",")
    }

    /// Sections in their usual place (above every library).
    static func top(_ rows: [String]) -> [String] { Array(rows.prefix { sections.contains($0) }) }

    /// Sections placed right after this library.
    static func after(_ lib: String, _ rows: [String]) -> [String] {
        guard let i = rows.firstIndex(of: lib) else { return [] }
        return Array(rows[(i + 1)...].prefix { sections.contains($0) })
    }
}

/// A server the user has signed in to; the token is kept so switching back needs no password. In the preferences
/// file the list is saved without tokens; the tokens are sealed separately (see ServerStore).

struct SavedServer: Codable, Identifiable, Hashable {
    var url: String
    var name: String
    var user: String
    var token: String?
    var userId: String?
    var id: String { url.lowercased() }
}

/// Saves the server list: the non-secret part (name, address, user) as JSON under "servers", the tokens as one
/// sealed dictionary (server id -> token, see SealedPrefs) under "serverTokens". Before 1.18 the tokens were in
/// the "servers" JSON in plain text (and before 1.15 under "token"); `load` moves them over once.
enum ServerStore {
    static let listKey = "servers"
    static let tokensKey = "serverTokens"
    static let legacyTokenKey = "token"

    static func sealedTokens(_ d: UserDefaults) -> [String: String]? {
        guard let s = SealedPrefs.get(tokensKey, in: d), let data = s.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode([String: String].self, from: data)
    }

    /// Seals the tokens, reads them back, and only then writes the list without them. If sealing fails the
    /// plaintext list is kept (never lose a sign-in). Returns true when the tokens are sealed.
    @discardableResult
    static func save(_ servers: [SavedServer], to d: UserDefaults) -> Bool {
        var tokens: [String: String] = [:]
        for e in servers { if let t = e.token, !t.isEmpty { tokens[e.id] = t } }
        var sealed = tokens.isEmpty
        if tokens.isEmpty { SealedPrefs.set(nil, for: tokensKey, in: d) }
        else if let data = try? JSONEncoder().encode(tokens), let json = String(data: data, encoding: .utf8) {
            SealedPrefs.set(json, for: tokensKey, in: d)
            sealed = sealedTokens(d) == tokens
        }
        let list = sealed ? servers.map { var x = $0; x.token = nil; return x } : servers
        if !sealed { coveLog.error("Server sign-ins could not be sealed; kept in the preferences as before") }
        if let data = try? JSONEncoder().encode(list) { d.set(data, forKey: listKey) }
        return sealed
    }

    /// Reads the list with its tokens. Moves plaintext tokens (in "servers" or the legacy "token" key) into the
    /// sealed store once; the plaintext is removed only after the sealed copy reads back the same.
    static func load(from d: UserDefaults, server: String, userId: String) -> [SavedServer] {
        let legacyToken = d.string(forKey: legacyTokenKey) ?? ""
        var list: [SavedServer] = []
        if let data = d.data(forKey: listKey) {
            do { list = try JSONDecoder().decode([SavedServer].self, from: data) }
            catch { coveLog.error("Saved servers could not be read: \(String(describing: error), privacy: .public)") }
        }
        // Remember the server from before saved servers existed.
        if list.isEmpty, !server.isEmpty, !legacyToken.isEmpty {
            list = [SavedServer(url: server, name: server, user: "", token: legacyToken, userId: userId)]
        }
        var plaintext = !legacyToken.isEmpty
        let sealed = sealedTokens(d) ?? [:]
        for i in list.indices {
            if list[i].token != nil { plaintext = true }
            if let t = sealed[list[i].id] { list[i].token = t }
            if list[i].token == nil, list[i].id == server.lowercased(), !legacyToken.isEmpty { list[i].token = legacyToken }
        }
        if plaintext, save(list, to: d) { d.removeObject(forKey: legacyTokenKey) }
        return list
    }
}

enum LoginError: LocalizedError {
    case wrongPassword
    var errorDescription: String? { "Wrong username or password." }
}

/// The toast shown at the bottom of the main window (see Emby.toast). Only the toast overlay observes it.
@MainActor
final class ToastCenter: ObservableObject {
    @Published var toast: Emby.Toast?
}

/// Requests for the main window to open an item's page (see Emby.openRequest / openSeason). Only the root
/// navigation observes it.
@MainActor
final class NavRequests: ObservableObject {
    @Published var openRequest: Item?
    @Published var openSeason: Int?
}

@MainActor
final class Emby: ObservableObject {
    let d = UserDefaults.standard
    @Published var server = "" { didSet { updateImageAuth(); NotificationCenterStore.shared.setActiveServer(server) } }
    @Published var token = "" { didSet { updateImageAuth() } }
    @Published var userId = ""
    @Published var libs: [LibPref] = []
    @Published var playing: PlayRequest? {
        didSet {
            // Playback started from Home has ended (stopped or finished): show that movie or show, not Home
            guard playing == nil, oldValue != nil, let it = returnAfterPlay else { return }
            returnAfterPlay = nil
            DispatchQueue.main.async { self.openPage(it) }
        }
    }
    /// Set when playback starts from Home (Continue Watching, the banner): the page to open when it ends
    var returnAfterPlay: Item?
    /// Open-page requests and toasts live in their own small objects (NavRequests, ToastCenter), so setting
    /// them doesn't redraw every view that observes this object (every poster card on a page).
    let nav = NavRequests()
    let toasts = ToastCenter()
    /// Set by anything that wants the main window to open an item's page (e.g. clicking a hover preview card).
    var openRequest: Item? {
        get { nav.openRequest }
        set { nav.openRequest = newValue }
    }
    /// Season to pre-select when the opened item is a series (Continue Watching card click).
    var openSeason: Int? {
        get { nav.openSeason }
        set { nav.openSeason = newValue }
    }
    @Published var played: [String: Bool] = [:] {
        // A collection's ✓ follows its films: any change recomputes the collections whose films are known
        didSet {
            SavedLists.shared.note(listAccount, played: SavedLists.changed(oldValue, played))
            if !boxFilms.isEmpty { syncCollections() }
        }
    }
    /// Collections whose films are known (collection id → film ids), from the collection page or the badges.
    /// Their ✓ is derived from the films' (CollectionWatched.swift).
    var boxFilms: [String: [String]] = [:]
    /// Collections whose films are being fetched (one fetch each)
    var boxLoading: Set<String> = []
    @Published var faved: [String: Bool] = [:] {
        didSet { SavedLists.shared.note(listAccount, favorite: SavedLists.changed(oldValue, faved)) }
    }
    /// Whose saved lists these are (SavedLists); nil while signed out
    var listAccount: SavedLists.Account? { SavedLists.Account(server: server, user: userId) }
    /// Home rows the last `loadHome` couldn't read (row ids), and whether the libraries themselves couldn't be read
    var homeFailed: Set<String> = []
    var homeLibsFailed = false
    /// Favorite people from the last `favoritePeople()` call (cast tiles have no favorite flag of their own)
    @Published var favPeopleIds: Set<String> = []
    /// Goes up once the server has taken a favorite change, so the Favorites page can reload what it shows
    @Published var favRevision = 0
    /// Short confirmation shown at the bottom of the window ("Added … to Favorites")
    struct Toast: Equatable { let id = UUID(); let text: String; let icon: String; var undo: ToastUndo? = nil }
    /// The message's Undo button
    struct ToastUndo: Equatable {
        let id = UUID()
        let action: @MainActor () -> Void
        init(_ action: @escaping @MainActor () -> Void) { self.action = action }
        nonisolated static func == (a: ToastUndo, b: ToastUndo) -> Bool { a.id == b.id }
    }
    var toast: Toast? {
        get { toasts.toast }
        set { toasts.toast = newValue }
    }
    func isPersonFav(_ id: String) -> Bool { faved[id] ?? favPeopleIds.contains(id) }
    @Published var servers: [SavedServer] = []
    /// The saved entry for the server we're signed in to.
    var currentServer: SavedServer? { servers.first { $0.id == server.lowercased() } }
    var currentServerName: String {
        if let n = currentServer?.name, !n.isEmpty { return n }
        return URL(string: server)?.host ?? server
    }
    /// Resume positions (seconds) saved during this session; overrides what the server sent with the item.
    @Published var positions: [String: Double] = [:] {
        didSet { SavedLists.shared.note(listAccount, seconds: SavedLists.changed(oldValue, positions)) }
    }
    /// Subtitle track identities (see cueFile)
    var subtitleFingerprints: [String: String] = [:]
    var loggedIn: Bool { !token.isEmpty }

    /// Why the last server request failed, shown on Home with Retry (nil again after one succeeds).
    @Published var lastFailure: String?
    /// The server no longer accepts our sign-in (confirmed with /Users/{id}): the app asks to sign in again.
    @Published var sessionExpired = false
    var checkingSession = false

    /// The signed-in server is Jellyfin (not Emby). Jellyfin speaks the same API, but takes the token in the
    /// `Authorization` header and as `ApiKey=` in links, where Emby uses `X-Emby-Token` and `api_key=`.
    @Published var isJellyfin = false
    /// The optional Cove Helper plugin on this server (nil = absent or not checked yet). See CoveHelper.swift.
    @Published var coveHelper: CoveHelperInfo?
    var coveHelperCache: [String: CoveHelperInfo?] = [:]
    /// SyncPlay phase 1 (Jellyfin only): socket, time sync, capabilities. Follows this object's sign-in state itself.
    let syncPlay = SyncPlayService()
    /// Query name for the token in image / stream / subtitle links.
    var keyName: String { isJellyfin ? "ApiKey" : "api_key" }

    let deviceId: String = {
        if let x = UserDefaults.standard.string(forKey: "did") { return x }
        let x = UUID().uuidString
        UserDefaults.standard.set(x, forKey: "did")
        return x
    }()

    init() {
        server = d.string(forKey: "server") ?? ""
        userId = d.string(forKey: "uid") ?? ""
        var list = ServerStore.load(from: d, server: server, userId: userId)
        // Test builds of the Keychain change put tokens in the Keychain: move any such token back once and delete
        // the item (Macs that never ran those builds have none, so nothing is asked)
        var moved = false
        for i in list.indices where list[i].token == nil {
            if let t = TokenStore.get(list[i].id) { list[i].token = t; moved = true }
        }
        servers = list
        if moved {
            saveServers()
            for e in list { TokenStore.set(nil, for: e.id) }
        }
        // Signed in = a user id for the current server and its token
        token = userId.isEmpty ? "" : (servers.first { $0.id == server.lowercased() }?.token ?? "")
        if token.isEmpty { userId = "" }
        isJellyfin = d.bool(forKey: "jellyfin-" + server.lowercased())
        if !server.isEmpty { Task { await refreshServerKind() } }
        updateImageAuth()      // didSet doesn't run inside init
        syncPlay.attach(to: self)
        // The Keychain test's own switches/counters (UserDefaults only; Keychain items are never touched)
        KeychainTrialLeftovers.clean(in: d)
        // Opt-in Keychain storage: a failed write shows a toast; a refused launch read asks once what to do
        KeychainVault.shared.onWriteFailed = { [weak self] s in
            Task { @MainActor in
                self?.toast = Toast(text: "Couldn't save to the macOS Keychain (error \(s)). Cove tries again later.", icon: "key.fill")
            }
        }
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(2))
            await self?.askAfterKeychainRefusal()
        }
    }

    /// Turns a server answer into Cove's data away from the main thread: a big answer (a library page,
    /// every episode of a long series) used to freeze the window for a moment while it was read.
    nonisolated static func decodeOffMain<T: Decodable>(_ type: T.Type, _ data: Data) async throws -> T {
        try JSONDecoder().decode(type, from: data)
    }

    func get<T: Decodable>(_ path: String, _ q: [String: String] = [:]) async throws -> T {
        var q = q
        // The server leaves the year out unless asked; posters show it under the title
        // ProviderIds: posters show your Trakt rating, matched by IMDb / TMDB / TVDB id
        // CommunityRating, CriticRating: the ratings under posters (Jellyfin always sends them, Emby only when asked)
        var fields = q["Fields"].map { $0.split(separator: ",").map(String.init) } ?? []
        for extra in ["ProductionYear", "ProviderIds", "ChildCount", "PrimaryImageAspectRatio", "CommunityRating", "CriticRating"] where !fields.contains(extra) { fields.append(extra) }
        q["Fields"] = fields.joined(separator: ",")
        guard var c = URLComponents(string: server + path) else { throw URLError(.badURL) }
        c.queryItems = q.map { URLQueryItem(name: $0.key, value: $0.value) }
        // URLComponents leaves "+" as is, and servers read it as a space ("C++", "Love + Death" would fail)
        c.percentEncodedQuery = c.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        guard let u = c.url else { throw URLError(.badURL) }
        var r = URLRequest(url: u)
        authorize(&r)
        let v: T
        do {
            // Capped (ResponseCap.json): an endless body from a broken server is stopped, not buffered
            let (data, resp) = try await ResponseCap.data(for: r, session: Net.session, limit: ResponseCap.json, what: "GET")
            // Errors used to be decoded as if they were answers, so screens just stayed empty
            switch (resp as? HTTPURLResponse)?.statusCode ?? 200 {
            case 200..<300: break
            case 401: checkSession(); throw URLError(.userAuthenticationRequired)
            default: throw URLError(.badServerResponse)
            }
            v = try await Self.decodeOffMain(T.self, data)
            if lastFailure != nil { lastFailure = nil }
        } catch {
            if !(error is CancellationError) && (error as? URLError)?.code != .cancelled {
                coveLog.error("GET \(path, privacy: .public) failed: \(String(describing: error), privacy: .public)")
                if (error as? URLError)?.code != .userAuthenticationRequired { noteFailure(error) }
            }
            throw error
        }
        if let l = v as? ItemList { Self.remember(l.Items) }
        else if let l = v as? [Item] { Self.remember(l) }
        else if let i = v as? Item { Self.remember([i]) }
        return v
    }

    /// This device's session as the server sees it (play state + transcode info).
    func sessionInfo() async -> [String: Any]? {
        guard let u = URL(string: "\(server)/Sessions?DeviceId=\(deviceId)") else { return nil }
        var r = URLRequest(url: u)
        authorize(&r)
        guard let (d, _) = try? await Net.session.data(for: r),
              let arr = try? JSONSerialization.jsonObject(with: d) as? [[String: Any]] else { return nil }
        return arr.first
    }

    /// All sessions currently playing something (all users for admins, otherwise just yours).
    func nowPlaying() async -> [ActiveSession] {
        let all: [ActiveSession]? = try? await get("/Sessions", ["ActiveWithinSeconds": "960"])
        return Self.playingSessions(all ?? [])
    }
    /// The sessions that are playing something, in a stable order (polling and the live socket's Sessions messages).
    nonisolated static func playingSessions(_ all: [ActiveSession]) -> [ActiveSession] {
        all.filter { $0.NowPlayingItem != nil }
            .sorted { ($0.UserName ?? "", $0.Id) < ($1.UserName ?? "", $1.Id) }
    }

    /// Thumbnail strip for scrubbing previews (Roku BIF format), if the server has generated one.
    func bifData(_ id: String, _ sourceId: String?) async -> Data? {
        var s = "\(server)/Videos/\(id)/index.bif?Width=320"
        if let sourceId { s += "&MediaSourceId=\(sourceId)" }
        guard let u = URL(string: s) else { return nil }
        var req = URLRequest(url: u)
        authorize(&req)
        guard let (d, r) = try? await Net.session.data(for: req),
              (r as? HTTPURLResponse)?.statusCode == 200, d.count > 64 else { return nil }
        return d
    }

    /// Debug: this device's session as the server sees it (play state + transcode info), as raw JSON.
    func mySessionJSON() async -> String {
        guard let s = await sessionInfo() else { return "no session" }
        var out: [String: Any] = [:]
        if let ps = s["PlayState"] as? [String: Any] {
            out["pos"] = (ps["PositionTicks"] as? Double ?? 0) / 10_000_000
            out["paused"] = ps["IsPaused"]; out["method"] = ps["PlayMethod"]
        }
        if let t = s["TranscodingInfo"] as? [String: Any] {
            for k in ["IsPaused", "CompletionPercentage", "TranscodingPositionTicks", "TranscodingStartPositionTicks", "Framerate", "CurrentThrottle"] { out[k] = t[k] }
        } else { out["transcode"] = "none" }
        let j = try? JSONSerialization.data(withJSONObject: out, options: [.sortedKeys])
        return j.flatMap { String(data: $0, encoding: .utf8) } ?? ""
    }

    // MARK: Libraries

    var libsFlight = SingleFlight<Void>()

    /// Sessions stopped recently, whose transcode may still (or again) be running on the server.
    var recentStopped: [PlaySession] = []

    /// Why the last resolveStream returned nil, when the server said so (shown by the player).
    var lastStreamError: String?
    /// The chosen media source's container ("mkv"…), for the Playback info overlay.
    var lastStreamContainer: String?
}


/// Subtitle formats the server can only burn into the video (pictures, not text).
let imageSubCodecs: Set<String> = ["pgs", "pgssub", "hdmv_pgs_subtitle", "dvdsub", "dvd_subtitle", "dvbsub", "dvb_subtitle", "vobsub", "xsub"]

/// Preferred-language subtitle track: text formats first, then any.
func preferredSub(_ streams: [MStream], lang: String) -> Int? {
    let subs = streams.filter { $0.`Type` == "Subtitle" && subLangName($0).lowercased() == lang.lowercased() }
    return bestTextSub(subs)?.Index
}

/// Among subtitle tracks of one language: an external text file first (an .srt next to the film: loads at once
/// and is drawn in sync), then an embedded text track (SUBRIP inside the MKV), then any (picture subs) (owner).
func bestTextSub(_ subs: [MStream]) -> MStream? {
    let text = subs.filter { !imageSubCodecs.contains(($0.Codec ?? "").lowercased()) }
    return text.first { $0.IsExternal == true } ?? text.first ?? subs.first
}

/// The track's language in English ("Romanian"), so tracks match the language chosen in Settings on both
/// servers: from the language code when there is one ("ron", "rum", "ro" → Romanian), otherwise from the title
/// (Emby writes "Romanian (SRT)", Jellyfin "Romanian - SUBRIP - External").
func subLangName(_ st: MStream) -> String {
    if let code = st.Language?.trimmingCharacters(in: .whitespaces), !code.isEmpty,
       let name = Locale(identifier: "en").localizedString(forLanguageCode: code),
       name.lowercased() != code.lowercased(), !name.lowercased().contains("unknown") {
        return name
    }
    let t = st.DisplayTitle ?? st.Language ?? "Unknown"
    return (t.components(separatedBy: " (").first ?? t).components(separatedBy: " - ").first ?? t
}

struct Cue {
    let start: Double
    let end: Double
    let text: String

    static func parseSRT(_ srt: String) -> [Cue] {
        func secs(_ t: String) -> Double? {
            let p = t.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: ".").split(separator: ":")
            guard p.count == 3, let h = Double(p[0]), let m = Double(p[1]), let s = Double(p[2]) else { return nil }
            return h * 3600 + m * 60 + s
        }
        var out: [Cue] = []
        let blocks = srt.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n\n")
        for b in blocks {
            let lines = b.split(separator: "\n", omittingEmptySubsequences: true).map(String.init)
            guard let ti = lines.firstIndex(where: { $0.contains("-->") }) else { continue }
            let parts = lines[ti].components(separatedBy: "-->")
            guard parts.count == 2, let a = secs(parts[0]), let e = secs(String(parts[1].prefix(13))) else { continue }
            let text = lines[(ti + 1)...].joined(separator: "\n")
                .replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
                .replacingOccurrences(of: "\\{[^}]*\\}", with: "", options: .regularExpression)
            if !text.isEmpty { out.append(Cue(start: a, end: e, text: text)) }
        }
        return out.sorted { $0.start < $1.start }
    }
}


/// Positions Cove saved when playback stopped, kept across launches (per server and user, last 40), so Continue
/// Watching can show items the server doesn't list yet. Finished items are dropped.
enum LocalResume {
    struct Entry: Codable, Equatable { let id: String; let seconds: Double; let date: Date }
    static let limit = 40
    static func key(server: String, user: String) -> String { "localResume|" + server + "|" + user }

    static func entries(server: String, user: String, defaults: UserDefaults = .standard) -> [Entry] {
        guard let d = defaults.data(forKey: key(server: server, user: user)),
              let list = try? JSONDecoder().decode([Entry].self, from: d) else { return [] }
        return list
    }

    /// The saved position of one item (cached; read on every card)
    private static let cache = Locked<[String: [String: Double]]>([:])
    static func position(server: String, user: String, id: String) -> Double? {
        let k = key(server: server, user: user)
        if let hit = cache.withLock({ $0[k] }) { return hit[id] }
        let loaded = Dictionary(entries(server: server, user: user).map { ($0.id, $0.seconds) }, uniquingKeysWith: { a, _ in a })
        cache.withLock { $0[k] = loaded }
        return loaded[id]
    }

    static func record(server: String, user: String, id: String, seconds: Double, now: Date = Date(),
                       defaults: UserDefaults = .standard) {
        cache.withLock { $0[key(server: server, user: user)] = nil }
        var list = entries(server: server, user: user, defaults: defaults).filter { $0.id != id }
        if seconds > 30 { list.insert(Entry(id: id, seconds: seconds, date: now), at: 0) }
        list = Array(list.prefix(limit))
        if let d = try? JSONEncoder().encode(list) { defaults.set(d, forKey: key(server: server, user: user)) }
    }
}
