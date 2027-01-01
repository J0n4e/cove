import Foundation

/// One setting in the search index: where it lives (tab › card, Advanced or not), its title, a short hint,
/// extra words people search for, and the anchor the jump scrolls to. `n` is its number in the redesign plan's
/// inventory (1…106), so a test can check nothing was dropped.
struct SettingsEntry: Identifiable, Equatable, Sendable {
    let n: Int
    let tab: SettingsTab
    let card: String
    let title: String
    let hint: String
    let synonyms: [String]
    let anchor: String
    var advanced = false
    var admin = false
    /// Lives in Cove → About Cove instead of a tab (version, What's New, GitHub).
    var aboutWindow = false

    var id: Int { n }

    /// "Tab › Card" (or "Cove › About Cove").
    var path: String { aboutWindow ? "Cove \u{203A} About Cove" : "\(tab.title) \u{203A} \(card)" }
}

enum SettingsIndex {
    private static func e(_ n: Int, _ tab: SettingsTab, _ card: String, _ title: String, _ hint: String,
                          _ synonyms: [String] = [], anchor: String, adv: Bool = false, admin: Bool = false,
                          about: Bool = false) -> SettingsEntry {
        SettingsEntry(n: n, tab: tab, card: card, title: title, hint: hint, synonyms: synonyms, anchor: anchor,
                      advanced: adv, admin: admin, aboutWindow: about)
    }

    /// Every setting of the window (plan inventory + later additions, 106 entries).
    static let all: [SettingsEntry] = general + homeLibraries + playback + subtitles + servers + integrations + maintenance

    static let general: [SettingsEntry] = [
        e(1, .general, "Look", "Font", "App font, with a live sample", ["typeface", "type"], anchor: "font"),
        e(2, .general, "Hover", "Hover effect", "How the top bar lights up under the mouse", ["top bar", "highlight", "mouse"], anchor: "hoverEffect", adv: true),
        e(3, .general, "Hover", "Pill hover", "Hover look of every pill and button", ["button", "hover"], anchor: "pillHover", adv: true),
        e(4, .general, "Hover", "Soft press", "Pills dip slightly when clicked", ["click", "press"], anchor: "pillHover", adv: true),
        e(5, .general, "Hover", "Poster hover", "Standard or Living card", ["living card", "zoom"], anchor: "posterHover", adv: true),
        e(6, .general, "Look", "Glass: Follow macOS", "Use the macOS Liquid Glass setting", ["liquid glass", "transparency"], anchor: "glass"),
        e(7, .general, "Look", "Glass: Clear to Tinted", "How frosted the glass is", ["frost", "blur", "transparency"], anchor: "glass"),
        e(8, .general, "Look", "App text size", "Overall text size", ["font size", "bigger", "smaller", "accessibility"], anchor: "textSize"),
        e(9, .general, "Navigation", "Toolbar style", "Classic or Clean", ["top bar", "look"], anchor: "toolbarStyle"),
        e(10, .general, "Look", "Accent color", "Highlight colour", ["theme", "colour", "color", "red"], anchor: "accent"),
        e(11, .general, "Look", "Background", "Window background colour", ["theme", "dark", "colour", "color"], anchor: "background"),
        e(12, .general, "Navigation", "Navigation style", "Sidebar or Top bar", ["sidebar", "top bar", "layout"], anchor: "navStyle"),
        e(13, .general, "Navigation", "Top bar shows", "Icons, names or both", ["labels", "icons", "names"], anchor: "topBarLabels"),
        e(26, .general, "Notifications", "Notify about new movies", "macOS notification for new films", ["alert", "notification", "new"], anchor: "notify"),
        e(27, .general, "Notifications", "Notify about new episodes", "Notification for new episodes", ["alert", "notification", "new"], anchor: "notify"),
        e(28, .general, "Notification details", "New-episodes mode", "All new episodes or only shows you watch", ["series", "followed"], anchor: "notifyLibraries", adv: true),
        e(29, .general, "Notification details", "Notification libraries", "Which libraries notify", ["alert", "library"], anchor: "notifyLibraries", adv: true),
        e(30, .general, "Notification details", "Server alerts", "Alerts for admins", ["admin", "server", "alert"], anchor: "serverAlerts", adv: true, admin: true),
        e(31, .general, "Notification details", "Send test notification", "Sends a test", ["notification", "try"], anchor: "notifyTest", adv: true),
    ]

    static let homeLibraries: [SettingsEntry] = [
        e(14, .homeLibraries, "Home", "Also show Recently Added", "Recently Added in the navigation", ["new", "latest"], anchor: "showRecent"),
        e(15, .homeLibraries, "Posters", "Show title under poster", "Poster caption", ["caption", "label", "name"], anchor: "posterLabels"),
        e(16, .homeLibraries, "Posters", "Show year under poster", "Poster caption", ["caption", "label"], anchor: "posterLabels"),
        e(17, .homeLibraries, "Home extras", "Caption alignment", "Centred or left", ["poster", "align"], anchor: "labelAlign", adv: true),
        e(109, .homeLibraries, "Posters", "Show ratings under poster", "IMDb or TMDB and 🍅 next to the year", ["imdb", "tmdb", "rotten tomatoes", "rating", "caption"], anchor: "posterLabels"),
        e(18, .homeLibraries, "Posters", "Dim watched posters", "Watched items shown darker", ["watched", "dark", "seen"], anchor: "dimWatched"),
        e(19, .homeLibraries, "Home", "Banner style", "Cinematic, Glass panel or Framed card", ["hero", "banner"], anchor: "bannerStyle"),
        e(20, .homeLibraries, "Home extras", "Banner navigation", "How you step through the banner", ["hero", "arrows"], anchor: "bannerNav", adv: true),
        e(21, .homeLibraries, "Home", "Banner shows", "Which titles the banner cycles", ["hero", "banner"], anchor: "bannerSource"),
        e(22, .homeLibraries, "Home extras", "Refresh banner", "How often a fresh set is picked", ["hero", "banner"], anchor: "bannerRefresh", adv: true),
        e(23, .homeLibraries, "Home", "Continue Watching layout", "Row or Grid", ["resume", "in progress"], anchor: "resumeLayout"),
        e(24, .homeLibraries, "Home extras", "Other sections layout", "Rows or Grid", ["home rows", "grid"], anchor: "homeLayout", adv: true),
        e(25, .homeLibraries, "Home", "Up Next row", "Next episode row on Home", ["next episode"], anchor: "upNext"),
        e(32, .homeLibraries, "Your libraries", "Library list", "Order, Sidebar and Home per library", ["reorder", "hide", "sidebar", "order", "favorites", "activity"], anchor: "libraries"),
        e(33, .homeLibraries, "Your libraries", "Library name", "Rename a library", ["rename"], anchor: "libraryOptions"),
        e(34, .homeLibraries, "Your libraries", "Library view", "Grid or List", ["layout", "grid", "list"], anchor: "libraryOptions"),
        e(35, .homeLibraries, "Your libraries", "Sort by", "Default sort of a library", ["order", "sort"], anchor: "libraryOptions"),
        e(36, .homeLibraries, "Your libraries", "Show all / unwatched / watched", "Default filter of a library", ["filter", "unwatched"], anchor: "libraryOptions"),
        e(37, .homeLibraries, "Your libraries", "Home row shows", "Latest, Top rated, Random or A–Z", ["home row"], anchor: "libraryOptions"),
        e(38, .homeLibraries, "Pages", "Season layout", "Row, Grid or Cards (TV)", ["tv", "seasons", "deck"], anchor: "seasonLayout", adv: true),
        e(39, .homeLibraries, "Pages", "Episode layout", "Row, Grid or List (TV)", ["tv", "episodes"], anchor: "episodeLayout", adv: true),
        e(40, .homeLibraries, "Pages", "Show episode descriptions", "Text under episodes", ["overview", "summary"], anchor: "episodeLayout", adv: true),
        e(41, .homeLibraries, "Your libraries", "Favorites view", "Row, Grid or List", ["favourites", "hearts"], anchor: "libraries"),
        e(42, .homeLibraries, "Your libraries", "Saved view: Edit / Delete", "Manage a saved view", ["saved view", "filter"], anchor: "libraries"),
        e(43, .homeLibraries, "Your libraries", "Discover name", "Rename Discover", ["suggestions", "rename"], anchor: "libraries"),
        e(44, .homeLibraries, "Your libraries", "Activity", "What plays on the server now", ["now playing", "stats"], anchor: "libraries"),
        e(45, .homeLibraries, "Movie & show pages", "Movie pages", "Big banner or Poster and details", ["detail page", "movie"], anchor: "moviePage"),
        e(46, .homeLibraries, "Pages", "More Like This layout", "Row, Grid or List", ["similar"], anchor: "similarLayout", adv: true),
        e(47, .homeLibraries, "Pages", "Cast & Crew size", "Normal or Large", ["actors", "people"], anchor: "castSize", adv: true),
        e(48, .homeLibraries, "Pages", "New libraries open as", "Default layout, Apply to All", ["default layout"], anchor: "defaultLayout", adv: true),
        e(105, .homeLibraries, "Home", "Recommendations from your taste", "For you, Because you watched, More with rows",
          ["recommendations", "for you", "suggestions", "taste", "because you watched"], anchor: "tasteRecs"),
        e(106, .homeLibraries, "Home", "Reset what Cove learned", "Forget the taste learned on this server",
          ["recommendations", "for you", "suggestions", "taste", "reset", "forget"], anchor: "tasteReset"),
    ]

    static let playback: [SettingsEntry] = [
        e(49, .playback, "Player", "Audio language", "Preferred audio track", ["language", "audio", "dub", "track"], anchor: "audioLang"),
        e(58, .playback, "Player", "Clicking the video plays or pauses", "Otherwise it shows the controls", ["click", "pause"], anchor: "clickToPause"),
        e(59, .playback, "TV", "Play on a TV with", "Google Cast or AirPlay", ["chromecast", "apple tv", "airplay", "cast", "google tv"], anchor: "tvTarget"),
        e(61, .playback, "Player", "Start quality", "Original to 480p", ["bitrate", "transcode", "resolution"], anchor: "quality"),
        e(62, .playback, "Player extras", "Start speed", "0.5× to 2×", ["speed", "faster", "slower"], anchor: "speed", adv: true),
        e(63, .playback, "Player", "Skip back / forward", "5 to 30 seconds", ["seek", "jump"], anchor: "skip"),
        e(64, .playback, "Automatically", "Play the next episode", "Autoplay", ["autoplay", "binge"], anchor: "autoNext"),
        e(65, .playback, "Automatically", "Skip intros", "Skip them by itself", ["intro", "opening"], anchor: "autoSkipIntro"),
        e(66, .playback, "Player extras", "Still watching: after episodes", "Ask after N episodes", ["are you still watching", "pause"], anchor: "stillWatching", adv: true),
        e(67, .playback, "Player extras", "Still watching: after hours", "Ask after N hours", ["are you still watching", "pause"], anchor: "stillWatching", adv: true),
        e(68, .playback, "Player extras", "Cinema mode intros", "Trailers before a movie", ["trailers", "pre-roll", "cinema"], anchor: "cinemaIntros", adv: true),
        e(69, .playback, "Player extras", "Start MKV as stream", "Remux instead of convert", ["mkv", "remux", "transcode"], anchor: "mkvAsStream", adv: true),
    ]

    static let subtitles: [SettingsEntry] = [
        e(50, .subtitles, "Language", "Always load my subtitle language", "Subtitles on by default", ["captions", "srt", "auto"], anchor: "subAlways"),
        e(51, .subtitles, "Language", "Subtitle language", "Which language", ["captions", "srt", "language"], anchor: "subLang"),
        e(52, .subtitles, "Style", "Subtitle size", "Subtitle text size, with preview", ["captions", "font size", "bigger"], anchor: "subSize"),
        e(53, .subtitles, "Style", "Subtitle color", "Subtitle text colour", ["captions", "colour", "yellow"], anchor: "subColor"),
        e(54, .subtitles, "Style extras", "Subtitle shadow", "Shadow or outline", ["captions", "outline"], anchor: "subShadow", adv: true),
        e(55, .subtitles, "Style extras", "Subtitle background", "Box behind the text", ["captions", "box"], anchor: "subBg", adv: true),
        e(56, .subtitles, "Style extras", "Distance from bottom", "Height of the subtitles", ["captions", "position"], anchor: "subBottom", adv: true),
        e(57, .subtitles, "Style extras", "Restore subtitle defaults", "Resets the style", ["captions", "reset"], anchor: "subRestore", adv: true),
        e(60, .subtitles, "Style extras", "Warn before picture subtitles", "Emby with Cove Helper", ["pgs", "vobsub", "transcode", "captions"], anchor: "insightWarn", adv: true),
        e(84, .subtitles, "Repair", "Gemini API key", "AI diacritics and translating for subtitles", ["translate", "create subtitles", "ai", "gemini", "diacritics", "key", "token"], anchor: "gemini", admin: true),
    ]

    static let servers: [SettingsEntry] = [
        e(70, .servers, "Connection", "Live connection to the server", "Websocket for live updates", ["socket", "websocket", "remote control"], anchor: "liveSocket", adv: true),
        e(72, .servers, "This server", "Connected to / Sign Out", "Who and where you're signed in", ["logout", "sign out", "account", "login"], anchor: "currentServer"),
        e(73, .servers, "Saved servers", "Saved servers", "Rename, Connect, Remove", ["switch server", "emby", "jellyfin"], anchor: "savedServers"),
        e(74, .servers, "Saved servers", "Add Server", "Opens the sign-in", ["new server", "login"], anchor: "addServer"),
        e(103, .servers, "Sign-in security", "Keep sign-ins in the Keychain", "Opt-in macOS Keychain storage", ["keychain", "password", "token", "login", "security"], anchor: "keychain"),
        e(104, .servers, "Sign-in security", "Devices signed in", "Sign out other devices", ["devices", "sessions", "sign out", "security"], anchor: "devices"),
    ]

    static let integrations: [SettingsEntry] = [
        e(75, .integrations, "nexcrate", "nexcrate address", "Where nexcrate runs", ["delete", "torrent", "qbittorrent", "recycle"], anchor: "nexcrate", admin: true),
        e(76, .integrations, "nexcrate", "nexcrate connect / key", "Pair, enter a key, disconnect", ["delete", "torrent", "key", "token"], anchor: "nexcrate", admin: true),
        e(77, .integrations, "Nexview", "Nexview address", "Where Nexview runs", ["requests", "requested by"], anchor: "nexview", admin: true),
        e(78, .integrations, "Nexview", "Nexview API token", "Read-only token", ["requests", "token", "key"], anchor: "nexview", admin: true),
        e(79, .integrations, "Nexview", "Nexview status / disconnect", "Test or disconnect", ["requests"], anchor: "nexview", admin: true),
        e(80, .integrations, "Bazarr", "Bazarr address", "Where Bazarr runs", ["subtitles", "captions"], anchor: "bazarr", admin: true),
        e(81, .integrations, "Bazarr", "Bazarr API key", "From Bazarr's security settings", ["key", "token", "subtitles"], anchor: "bazarr", admin: true),
        e(82, .integrations, "Bazarr", "Bazarr status / test", "Test or disconnect", ["subtitles"], anchor: "bazarr", admin: true),
        e(83, .integrations, "Bazarr extras", "Follow Bazarr changes live", "Changes in Bazarr show at once", ["live", "subtitles"], anchor: "bazarrLive", adv: true, admin: true),
        e(85, .integrations, "Trakt", "Trakt connect / disconnect", "Ratings and history on Trakt", ["scrobble", "ratings", "stars", "trakt"], anchor: "trakt"),
        e(86, .integrations, "Trakt", "Scrobble to Trakt", "Log what you watch", ["scrobble", "history"], anchor: "trakt"),
        e(87, .integrations, "Trakt", "Sync watched status", "Watched marks both ways, Sync Now", ["watched", "sync"], anchor: "trakt"),
        e(88, .integrations, "Trakt extras", "Emby Trakt plugin", "Avoid double plays", ["plugin", "emby"], anchor: "traktExtras", adv: true),
        e(89, .integrations, "Trakt extras", "Trakt Client ID", "Your own Trakt app ID", ["client id", "key", "token", "api"], anchor: "traktExtras", adv: true),
        e(90, .integrations, "Trakt extras", "How to set up Trakt", "Steps to create the Trakt app", ["setup", "help"], anchor: "traktExtras", adv: true),
        e(91, .integrations, "Trakt", "Trakt stats", "Show stats opens your numbers", ["statistics", "numbers", "chart", "ratings"], anchor: "trakt"),
        e(107, .integrations, "Ratings", "Weekly rating refresh", "Refresh new movies' ratings every week", ["imdb", "ratings", "refresh", "metadata", "rotten tomatoes"], anchor: "ratingsRefresh", admin: true),
    ]

    static let maintenance: [SettingsEntry] = [
        e(71, .maintenance, "Troubleshooting", "Debug log", "Writes ~/Library/Logs/Cove.log", ["log", "debug", "troubleshooting", "bug"], anchor: "debugLog", adv: true),
        e(92, .maintenance, "About Cove", "Version", "Cove → About Cove", ["about", "build", "version"], anchor: "about", about: true),
        e(93, .maintenance, "Updates", "Check for updates", "Install, or switch to the official version", ["update", "upgrade", "new version"], anchor: "updates"),
        e(94, .maintenance, "Updates", "Check automatically", "Look for updates by itself", ["update", "auto"], anchor: "updates"),
        e(95, .maintenance, "Updates", "Get beta versions", "Betas arrive first", ["beta", "update", "pre-release"], anchor: "updates"),
        e(96, .maintenance, "About Cove", "What's New in Cove", "Release notes of this version", ["release notes", "changes", "changelog"], anchor: "about", about: true),
        e(97, .maintenance, "About Cove", "Cove on GitHub", "Source and releases", ["github", "source", "code"], anchor: "about", about: true),
        e(98, .maintenance, "Storage", "Clear image cache", "Posters saved on this Mac", ["cache", "disk", "space", "images"], anchor: "storage"),
        e(108, .maintenance, "Storage", "Clear saved lists", "Last list of each library and Home", ["cache", "disk", "space", "library", "home"], anchor: "storage"),
        e(99, .maintenance, "Storage", "Clear subtitle cache", "Reload all subtitles from the server", ["cache", "disk", "space", "captions", "reload all subtitles", "refresh subtitles", "clear subtitle cache", "old subtitle"], anchor: "storage"),
        e(100, .maintenance, "Storage", "Clear play statistics", "Playback Reporting plays", ["cache", "disk", "space", "insights"], anchor: "storage"),
        e(101, .maintenance, "Backup & Reset", "Settings file Save / Load", "Export or import your settings", ["backup", "export", "import", "file"], anchor: "backup"),
        e(102, .maintenance, "Backup & Reset", "Reset All Settings", "Everything back to default", ["reset", "defaults", "factory"], anchor: "reset"),
    ]

    static func entry(anchor: String) -> SettingsEntry? { all.first { $0.anchor == anchor } }

    /// Settings this user can see (admin-only ones only for admins).
    static func visible(admin: Bool) -> [SettingsEntry] { all.filter { admin || !$0.admin } }

    /// How many settings sit under a tab's Advanced fold.
    static func advancedCount(_ tab: SettingsTab, admin: Bool) -> Int {
        visible(admin: admin).filter { $0.tab == tab && $0.advanced && !$0.aboutWindow }.count
    }
}

/// The sidebar search: every word must match the title, hint, card, tab or a synonym; title matches first.
enum SettingsSearch {
    nonisolated static func fold(_ s: String) -> String {
        s.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
    }

    nonisolated static func results(_ query: String, admin: Bool) -> [SettingsEntry] {
        let words = fold(query).split(whereSeparator: { $0.isWhitespace }).map(String.init)
        guard !words.isEmpty else { return [] }
        let hits = SettingsIndex.visible(admin: admin).filter { e in
            let text = fold(([e.title, e.hint, e.card, e.tab.title] + e.synonyms).joined(separator: " "))
            return words.allSatisfy { text.contains($0) }
        }
        let q = fold(query.trimmingCharacters(in: .whitespaces))
        return hits.enumerated().sorted { a, b in
            let ra = rank(a.element, q), rb = rank(b.element, q)
            return ra != rb ? ra < rb : a.offset < b.offset
        }.map(\.element)
    }

    private nonisolated static func rank(_ e: SettingsEntry, _ q: String) -> Int {
        let t = fold(e.title)
        if t.hasPrefix(q) { return 0 }
        if t.contains(q) { return 1 }
        return 2
    }
}
