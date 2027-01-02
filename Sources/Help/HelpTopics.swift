import Foundation

// Cove Help: the topics shown in the Help window (Help → Cove Help, ⌘?, or the profile menu's Cove Help row).
// Everything is offline, written from the app's own code. Pure data + search, tested in Tests/HelpTests.swift.

enum HelpGroup: String, CaseIterable, Equatable, Sendable {
    case watching = "Watching"
    case admin = "Admin"
}

/// One keyboard shortcut line: the keys (drawn as small glass caps) and what they do.
struct HelpKey: Equatable, Sendable {
    let keys: [String]
    let what: String
}

/// One piece of a section.
enum HelpBlock: Equatable, Sendable {
    case text(String)
    case bullets([String])
    case keys([HelpKey])
    /// "Where to find it": a menu path such as "Activity → Cleanup".
    case place(String)

    var plain: String {
        switch self {
        case .text(let s), .place(let s): return s
        case .bullets(let b): return b.joined(separator: "\n")
        case .keys(let k): return k.map { $0.keys.joined(separator: " ") + " " + $0.what }.joined(separator: "\n")
        }
    }
}

struct HelpSection: Equatable, Sendable {
    let heading: String
    let blocks: [HelpBlock]
}

struct HelpTopic: Identifiable, Equatable, Sendable {
    let id: String
    let group: HelpGroup
    let title: String
    let symbol: String
    let intro: String
    let sections: [HelpSection]

    /// All the words of the topic, for search.
    var bodyText: String {
        ([intro] + sections.flatMap { [$0.heading] + $0.blocks.map(\.plain) }).joined(separator: "\n")
    }
}

enum HelpSearch {
    /// Case- and accent-insensitive form used for matching.
    nonisolated static func fold(_ s: String) -> String {
        s.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
    }

    /// The query's words (empty for a blank query).
    nonisolated static func terms(_ query: String) -> [String] {
        query.split(whereSeparator: { $0.isWhitespace }).map { fold(String($0)) }.filter { !$0.isEmpty }
    }

    /// Topics the user may see: admin topics only for admins (unknown role = not admin).
    nonisolated static func visible(_ all: [HelpTopic] = HelpTopics.all, admin: Bool?) -> [HelpTopic] {
        all.filter { $0.group == .watching || admin == true }
    }

    /// Topics whose title or text contains every word of the query. Title matches come first.
    nonisolated static func filter(_ topics: [HelpTopic], query: String) -> [HelpTopic] {
        let t = terms(query)
        guard !t.isEmpty else { return topics }
        let hits = topics.filter { topic in
            let hay = fold(topic.title + "\n" + topic.bodyText)
            return t.allSatisfy { hay.contains($0) }
        }
        let inTitle = hits.filter { topic in t.allSatisfy { fold(topic.title).contains($0) } }
        return inTitle + hits.filter { h in !inTitle.contains(where: { $0.id == h.id }) }
    }

    /// Character ranges of `text` matching any query word (for highlighting).
    nonisolated static func ranges(in text: String, query: String) -> [Range<String.Index>] {
        var out: [Range<String.Index>] = []
        for term in terms(query) {
            var from = text.startIndex
            while from < text.endIndex,
                  let r = text.range(of: term, options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive],
                                     range: from..<text.endIndex) {
                out.append(r)
                from = r.upperBound
            }
        }
        return out
    }
}

enum HelpTopics {
    static let all: [HelpTopic] = watching + admin

    // MARK: - Watching (everyone)

    static let watching: [HelpTopic] = [
        HelpTopic(id: "getting-started", group: .watching, title: "Getting started", symbol: "sparkles",
                  intro: "Cove plays your movies and shows from an Emby or Jellyfin server. You need the server's address and your user name and password.",
                  sections: [
                    HelpSection(heading: "Add a server", blocks: [
                        .bullets(["Type the server's address, for example http://192.168.1.10:8096 or https://media.example.com.",
                                  "Sign in with the user name and password you use on that server.",
                                  "Cove finds out by itself whether it is Emby or Jellyfin."]),
                        .place("Profile circle (top right) → Add server…"),
                    ]),
                    HelpSection(heading: "Switch server or user", blocks: [
                        .text("The profile circle at the far right of the top bar shows your picture or initials. Click it to open your menu."),
                        .text("A small badge on the circle's lower right shows the server you are on: the Jellyfin logo (purple-blue triangles) or the Emby logo (green with a white play mark). It turns grey when the server can't be reached. Point at the circle to see the server type, its name and your user name."),
                        .text("After you switch to another server, a short message \u{201C}Now on\u{201D} with the server's name appears at the bottom of the window."),
                        .bullets(["Your servers are listed with a dot: green is online. A ✓ marks the one you use now. Click another one to switch.",
                                  "Drag the ≡ handle of a server up or down to change the order (with two or more servers). The sign-in screen and Settings → Servers follow it.",
                                  "Switch user… signs in a different user on the same server. Cove keeps both sign-ins, so the next switch is one click.",
                                  "Change picture… sets your user picture on the server."]),
                        .place("Profile circle → Servers / Switch user…"),
                    ]),
                    HelpSection(heading: "Several servers", blocks: [
                        .text("You can save as many servers as you like. Each keeps its own sign-in. Saved servers are also listed in Settings → Servers."),
                        .place("Settings → Servers → Saved servers"),
                    ]),
                    HelpSection(heading: "Remove a server", blocks: [
                        .bullets(["On the sign-in screen, point at a server card and click the ✕ at its top left.",
                                  "Or right-click the card and choose Remove Server.",
                                  "Cove asks first. It forgets the server and your sign-in for it; nothing on the server itself is changed.",
                                  "You can also remove a saved server with the − button in Settings → Servers."]),
                        .place("Sign-in screen → ✕ on a server card"),
                    ]),
                  ]),
        HelpTopic(id: "home", group: .watching, title: "Home", symbol: "house",
                  intro: "Home is the first page. It shows a big banner on top and rows of things to watch below it.",
                  sections: [
                    HelpSection(heading: "The banner", blocks: [
                        .text("The banner shows one title at a time. Use ← and → to go to the previous or next one."),
                        .bullets(["Banner shows: From Home rows, Newest, Random picks or Favorites.",
                                  "Refresh banner sets how often new picks come in.",
                                  "Style and Banner navigation change how it looks and moves."]),
                        .place("Settings → Home & Libraries → Home (Banner style, Banner shows; navigation and refresh under Advanced)"),
                    ]),
                    HelpSection(heading: "Rows", blocks: [
                        .bullets(["Continue Watching: things you started. Press Return to open the selected card.",
                                  "Up Next: the next episode of shows you watch (can be turned off).",
                                  "For you, Because you watched and More with: picked from your own taste (see below).",
                                  "One row per library, and Recently Added if you turn it on."]),
                        .text("Continue Watching and the other sections can each be a row or a grid. Which libraries appear on Home is set per library."),
                        .place("Settings → Home & Libraries → Home and Your libraries"),
                    ]),
                    HelpSection(heading: "Recommendations from your taste", blocks: [
                        .text("Home can show rows picked from your own taste, not from what is popular: For you (20 titles), Because you watched <a title you finished lately> (one or two rows, the server's similar titles sorted by your taste) and More with <the actor or director you watch most>. They sit right after Continue Watching and Up Next and only suggest titles you haven't watched or started. Well-rated titles come first; very low-rated ones are left out, and only a few brand-new releases appear per row."),
                        .bullets(["How it learns: from what you watch and ♡ on this server. A finished title counts most, more than half watched counts too, watching again adds a little, and stopping in the first minutes counts against it. Recent plays weigh more than old ones.",
                                  "It looks at genres, actors and directors, studios, decades, collections and tags of those titles. The more you watch, the better the rows get.",
                                  "The rows appear once you have finished about ten movies or shows on this server. Until then they stay hidden.",
                                  "Each server and each user has its own taste: switching server or user switches it.",
                                  "Privacy: learned on this Mac from your watching on this server; nothing leaves your Mac. It is not part of the settings file you save.",
                                  "Reset what Cove learned starts again from nothing for this server and user (your plays and favourites on the server stay)."]),
                        .place("Settings → Home & Libraries → Home → Recommendations from your taste / Reset what Cove learned"),
                    ]),
                    HelpSection(heading: "Shortcuts", blocks: [
                        .keys([HelpKey(keys: ["H"], what: "Go to Home (when you are not typing)"),
                               HelpKey(keys: ["←", "→"], what: "Previous / next banner")]),
                    ]),
                  ]),
        HelpTopic(id: "libraries", group: .watching, title: "Libraries & search", symbol: "square.grid.2x2",
                  intro: "Each library has its own page in the top bar. Search looks through everything on the server.",
                  sections: [
                    HelpSection(heading: "Top bar and the More menu", blocks: [
                        .text("Settings → General → Navigation → Toolbar style switches between two looks. Classic (the default) is the original bar: glossy labels, and on a narrow window icons only, then sideways scrolling. Clean is described below."),
                        .place("Settings → General → Navigation → Toolbar style"),
                        .text("Clean style: the top bar shows Home, Discover, Favorites, your libraries and Activity in one row. The selected section has a soft glass capsule around it."),
                        .text("Move, hide or rename sections in Settings → Home & Libraries → Your libraries: libraries, saved views, Discover, Favorites and Activity share one list. Drag the ≡ handle to move one; untick Sidebar to hide it. The order, Discover's name and what is hidden are kept for each server."),
                        .text("You can also arrange them right in the main window: drag a top-bar tab left or right (or a sidebar row up or down) to reorder it, drag a top-bar tab down out of the bar to hide it, and right-click a tab or row for Move Left/Right (Up/Down) and Hide. Right-click empty bar or sidebar space for Show Hidden and Reset Order. A short click still opens the tab; the drag starts only once you move. Home stays first, sidebar rows stay in their section, and the last tab can't be hidden. Settings → Home & Libraries shows the same order at once."),
                        .place("Top bar or sidebar → drag, or right-click → Move, Hide, Show Hidden, Reset Order"),
                        .text("When the window is too narrow for every section, the ones near the end of the bar move into the More menu (⋯) at the end of the bar. Home, Activity and the section you are on always stay visible. If the section you are on is inside More, the ⋯ button shows the selected capsule."),
                        .text("Each library has its own icon: Movies a film strip, TV Shows a TV, Collections stacked squares, Music a note, Home videos and Documentary libraries a video camera."),
                        .place("Top bar → ⋯ (More), on a narrow window"),
                    ]),
                    HelpSection(heading: "Search", blocks: [
                        .text("Press ⌘F to open the search bar at the bottom of the window. Results show as you type. Esc closes it."),
                        .keys([HelpKey(keys: ["⌘", "F"], what: "Search")]),
                        .place("Profile circle → Search, or ⌘F"),
                    ]),
                    HelpSection(heading: "Lists show at once", blocks: [
                        .text("Cove keeps the last list of each library (for each sort and filter) and of Home on this Mac. A page you opened before shows it right away and is brought up to date in the background. If that fails, the list stays and Try Again is under it."),
                        .text("While a big library is open, Cove also saves the posters further down (up to 1500), slowly and never during a film. The lists are deleted when you sign out or remove the server."),
                        .place("Settings → Maintenance → Storage → Lists, Images"),
                    ]),
                    HelpSection(heading: "Filter and sort", blocks: [
                        .bullets(["Tabs on a library page: the library itself, Collections, Genres and Favorites.",
                                  "Filter: show All, Unwatched or Watched, or one genre.",
                                  "Filter → Added: only what was added in the last 7, 14, 30 or 90 days, or Custom… (1–365 days). The chip \u{201C}Added: last 30 days\u{201D} clears it. TV shows count from the day the show was added.",
                                  "Sort: by Name, Recently Added, Release Date or Rating.",
                                  "Switch between grid and list with the view buttons.",
                                  "A–Z index: the slim glass strip on the right edge. Click a letter to show only titles starting with it (# for numbers); click it again to show all. Drag up or down along the strip to scrub: a glass marker follows the pointer and the letter where you let go is picked."]),
                        .text("The default view and sort of each library are in Settings."),
                        .place("Settings → Home & Libraries → Your libraries"),
                    ]),
                    HelpSection(heading: "Posters", blocks: [
                        .bullets(["Library grids (Movies, TV Shows, Collections, Favorites, saved views and search results) space posters evenly and give them soft rounded corners and a soft shadow.",
                                  "Dim watched posters makes things you have seen a bit darker.",
                                  "You can show the title, the year and the ratings under each poster (Settings → Home & Libraries → Posters). The ratings are IMDb or TMDB and the 🍅 critic score, for movies and shows; a number the server doesn't have is left out. Shows with a range of years leave out the 🍅. Collections show the year only."]),
                        .place("Settings → Home & Libraries → Posters"),
                    ]),
                  ]),
        HelpTopic(id: "discover", group: .watching, title: "Discover", symbol: "sparkles",
                  intro: "Discover suggests what to watch next, from what you watch on this server: your watched titles, your favourites, their genres and the people in them, the server's similar titles and its ratings. Each person on the server gets their own suggestions. Nothing leaves your Mac and Trakt is not needed.",
                  sections: [
                    HelpSection(heading: "Rows", blocks: [
                        .bullets(["Tonight's pick: one title in a banner, with why it was picked. Shuffle shows the next best pick.",
                                  "Continue the story: a collection you started (its next film) and shows you left for a while (the next episode).",
                                  "Because you watched …: titles the server finds similar to something you finished or marked as a favourite (one or two rows).",
                                  "More from people you like: titles with the actors and directors you watch most.",
                                  "Unwatched gems: well-rated titles you haven't started, in the genres you watch most. With little history, well-rated recent additions.",
                                  "Each card says in grey under its title why it is suggested. A row with nothing to show is left out. Titles you have watched are never suggested."]),
                    ]),
                    HelpSection(heading: "The pills", blocks: [
                        .bullets(["New for you: every suggestion you haven't watched yet, films and shows.",
                                  "Rewatch: instead of unwatched titles, ones you finished and liked (a favourite ♡, watched more than once, or very well rated) and haven't played for at least six months. Shows count when you finished them; anything you are part-way through is left out. Rows: Favourites worth a rewatch, Watched more than once, Not seen in a long time. Play starts from the beginning.",
                                  "Episodes: TV shows only, for a short sitting.",
                                  "New suggestions (right of the pills) reads your history and favourites again and draws different picks, Tonight's pick included. Watched and hidden titles still never show up; the picks stay put until you press it again."]),
                    ]),
                    HelpSection(heading: "Not interested", blocks: [
                        .bullets(["Point at a card and click the small ✕ in its bottom-right corner (or Not interested under Tonight's pick). The title disappears from Discover; for a next episode, the whole show does.",
                                  "Undo in the message at the bottom brings it back.",
                                  "The list is kept on this Mac, for each server and user, and is cleared when you sign out or remove the server."]),
                    ]),
                    HelpSection(heading: "Updates", blocks: [
                        .text("Suggestions load once when you open Discover and are read again after you play something, mark it watched or change a favourite."),
                    ]),
                    HelpSection(heading: "Move, hide or rename it", blocks: [
                        .text("Discover sits right after Home until you move it. In Settings → Home & Libraries → Your libraries it is a row like the libraries: drag its ≡ handle, untick Sidebar to hide it, click it to change its name. This is kept for each server."),
                        .place("Settings → Home & Libraries → Your libraries → Discover"),
                    ]),
                  ]),
        HelpTopic(id: "saved-views", group: .watching, title: "Saved views", symbol: "bookmark",
                  intro: "Save a library's filters, sort and layout as a view. It gets its own tab in the top bar, right after its library; move it in Settings → Home & Libraries like a library.",
                  sections: [
                    HelpSection(heading: "Save a view", blocks: [
                        .bullets(["Set up the library page: Filter (status, Added, genre), Sort, Collections or Favorites tab, Group by Collection, grid or list.",
                                  "Click More (\u{22EE}) → Save as view…, pick a name and an icon.",
                                  "Only on this server: the view shows only while you're connected to this server."]),
                        .place("A library page → More (\u{22EE}) → Save as view…"),
                    ]),
                    HelpSection(heading: "Use and change a view", blocks: [
                        .bullets(["Click its tab to open the library with the view's filters.",
                                  "Change filters or sort on the page: Update view keeps them in the view, Revert goes back.",
                                  "Right-click the tab: Edit…, Rename… or Delete….",
                                  "When the bar is narrow, views go into More (\u{22EF}) like other sections."]),
                    ]),
                    HelpSection(heading: "Order, top bar and Home", blocks: [
                        .bullets(["Views are rows in Settings → Home & Libraries → Your libraries, marked View, next to your libraries. Drag the ≡ handle to put a view anywhere in the top bar and sidebar.",
                                  "Sidebar: the view's tab shows in the top bar and sidebar (on for a new view).",
                                  "Home: a Home row named after the view with its items, in the view's filters and sort (off for a new view). › on the row opens the view.",
                                  "Click a view's row for its options: Edit… and Delete…. Only views for the server you're connected to are listed; views for other servers (or with no matching library) are counted in a line under the list and come back, in their places, on their server."]),
                        .place("Settings → Home & Libraries → Your libraries"),
                    ]),
                    HelpSection(heading: "Several servers", blocks: [
                        .text("A view opens the library with the same type and name on the server you're connected to. If there's no such name but only one library of that type, it uses that one; otherwise the view is hidden on that server. Views are stored on this Mac only."),
                    ]),
                  ]),
        HelpTopic(id: "title-page", group: .watching, title: "A title's page", symbol: "film",
                  intro: "Click a poster to open its page. The buttons under the title do the main things.",
                  sections: [
                    HelpSection(heading: "Buttons", blocks: [
                        .bullets(["Play starts from the beginning. Resume (↻ with a time) goes on where you stopped.",
                                  "✕ after the remaining time clears the resume point, for example after a short test. It also follows the time left on Continue Watching cards and episode pictures, while the mouse is on them, and in the episode list. Watched, your rating, Favorites and the history stay; Undo brings the resume point back.",
                                  "On a show's page, Play picks the episode you're in the middle of (also when you're re-watching one you'd already watched), otherwise the episode after the one you watched most recently (not the furthest one), otherwise the next episode to watch.",
                                  "⋯ on a show or collection → Rewatch series… / Rewatch collection… (point at it to see the full name) marks every episode or film as unwatched (after you confirm) and starts again from the first episode or film. Mark whole series as unwatched / watched is there too. Your watch history, statistics and Trakt stay unchanged.",
                                  "Trailer plays the trailer, when the server has one.",
                                  "✓ Watched marks it as watched or unwatched.",
                                  "♡ Favorite adds it to your Favorites.",
                                  "Watch together starts a SyncPlay group (Jellyfin only)."]),
                    ]),
                    HelpSection(heading: "Facts and ratings", blocks: [
                        .bullets(["Under the title, one plain line of facts: year · age rating · length · picture quality (for example 1080p SDR), then in grey when it ends and when it was added. ✓ Watched N× and, for admins, who watched it are the clickable pills after it.",
                                  "Under it, the ratings line: the community rating with an IMDb badge (yellow) when the server has IMDb data for the title (a 🍅 critic score and an IMDb id), otherwise a TMDB badge; then the 🍅 critic score; then your own ★.",
                                  "★ is your own rating: click it to set or change it. It is stored in Trakt, so connect Trakt first (Settings → Integrations → Trakt).",
                                  "The pickers under it choose Version, Audio, Subtitles and Quality; the row of buttons below holds the actions only."]),
                    ]),
                    HelpSection(heading: "More on the page", blocks: [
                        .bullets(["Cast & Crew has two rows: the crew first (Director, then Writers), then the cast. Someone who directed and also acts shows as Director in the crew row and with their role in the cast row.",
                                  "The About card shows the key facts (resolution, HDR, audio format, runtime, size), then video, every audio and subtitle track, the file, genres and studios.",
                                  "Click Show file path in the About card to see where the file lives; click the path to copy it.",
                                  "Cast & Crew, and More Like This, are further down.",
                                  "Series pages list seasons and episodes."]),
                        .text("Movie pages can show a big banner or a poster with details."),
                        .place("Settings → Home & Libraries → Movie & show pages (More Like This and Cast & Crew under Advanced)"),
                    ]),
                  ]),
        HelpTopic(id: "player", group: .watching, title: "Player", symbol: "play.rectangle",
                  intro: "The player shows its controls when you move the mouse and hides them again after a moment.",
                  sections: [
                    HelpSection(heading: "Controls", blocks: [
                        .bullets(["The bar at the bottom: play/pause, skip back and forward, and the timeline.",
                                  "Buttons on the right: Audio, Subtitles, Quality and speed, Playback info, Picture in Picture, Cast, AirPlay and full screen.",
                                  "Playback info (I) also shows Time (where you are, of the full length) and Remaining (time left and the clock time the film ends).",
                                  "Episodes and Chapters panels when the video has them.",
                                  "The Back pill at the top left closes the player.",
                                  "When you stop, close, switch films, play the next one or quit Cove, Cove tells the server to stop its conversion (transcode) right away, so it doesn't keep using the server's CPU."]),
                    ]),
                    HelpSection(heading: "Audio and subtitles", blocks: [
                        .text("Open the Subtitles panel to pick a track. If subtitles come too early or too late, use − and + to move them by 100 ms. The ↺ button resets the offset."),
                        .text("The first time a film with a built-in subtitle plays, the server has to read the subtitle out of the file first: the film starts at once and the subtitle appears a few seconds later (\"Subtitle loading…\"). Opening the film's page beforehand, or the film before it in a collection, gets it ready in advance."),
                        .text("Your subtitle language and the look of subtitles (size and color; shadow, background and distance under Advanced) are in Settings → Subtitles. Your audio language (File's default, or a language a film with several audio tracks should start in) is in Settings → Playback → Player."),
                        .place("Settings → Subtitles, and Settings → Playback → Player → Audio language"),
                    ]),
                    HelpSection(heading: "Up next and intros", blocks: [
                        .bullets(["Near the end of an episode, Up Next shows the next one: from the start of the credits when the server has a credits marker, otherwise in the last 30 seconds. Press Space or Return to play it now.",
                                  "When the server knows where the intro is, a Skip Intro button appears.",
                                  "Play the next episode and Skip intros can both happen by themselves."]),
                        .place("Settings → Playback → Automatically"),
                    ]),
                    HelpSection(heading: "Are you still watching?", blocks: [
                        .text("When episodes keep playing one after another, Cove can pause and ask \u{201C}Are you still watching?\u{201D} after a number of episodes in a row (2 to 5) or after 1 to 3 hours of playing, counted from your last key press or click in the player. Both are off by default. Movies are never interrupted."),
                        .bullets(["Continue watching (Space or Return) plays on and starts the count over.",
                                  "Stop (Esc) closes the player."]),
                        .place("Settings → Playback → Advanced → Are you still watching?"),
                    ]),
                    HelpSection(heading: "Cinema mode", blocks: [
                        .text("With Play intros before a movie on, a movie you start from the beginning first plays the trailers and pre-rolls your server sets up for it, one after another. Skip intros jumps straight to the movie. A resumed movie, an episode, or a server with no intros starts directly."),
                        .place("Settings → Playback → Advanced → Cinema mode"),
                    ]),
                    HelpSection(heading: "MKV files", blocks: [
                        .text("By default the server repackages MKV files into a stream without converting the video and audio, so they start quickly. If an MKV file doesn't play right, turn off Start MKV files as a stream: the server then converts it fully (slower to start)."),
                        .place("Settings → Playback → Advanced → MKV files"),
                    ]),
                    HelpSection(heading: "AirPlay", blocks: [
                        .text("While AirPlay is on, the picture is on the TV. The player shows \u{201C}Playing on\u{201D} with the device name. Click Stop AirPlay there to continue on this Mac at the same position."),
                        .text("You can pick the AirPlay device before or during a film. A 4K HDR film loads again when you open the AirPlay menu, and once more if you close it without picking a device. Cove then opens the film again for the TV at the same position. 4K films go to the TV in 1080p without HDR, also when you chose 4K, because 4K is too heavy to play smoothly this way; other films keep their original quality. If the device refuses the original, the server converts the video once. If that fails too, Cove says so and offers Try again. Back on the Mac, the film plays in its normal quality again."),
                        .text("During AirPlay the video goes from the server through this Mac to the TV, so your sign-in never travels to the TV. Keep the Mac awake and on the same network as the TV while you watch."),
                        .text("For the best picture and sound, connect this Mac to your router with a network cable. Over Wi-Fi the film goes through the air to the Mac and again to the TV: the sound can break up."),
                        .text("Subtitles on the TV: text subtitles work during AirPlay, both external files and subtitles inside the video (SRT, ASS/SSA, mov_text, WebVTT). You can change the subtitle while AirPlay runs; the video stays on the TV. Picture subtitles (PGS, DVD) aren't sent as text: the server has to burn them in."),
                        .text("The subtitle look on the TV (font, size, background box) is set on the TV, not in Cove."),
                        .place("Apple TV: Settings → Accessibility → Subtitles and Captioning → Style"),
                    ]),
                    HelpSection(heading: "Shortcuts", blocks: [
                        .keys([HelpKey(keys: ["Space"], what: "Play or pause"),
                               HelpKey(keys: ["←", "→"], what: "Skip back / forward"),
                               HelpKey(keys: ["F"], what: "Full screen on or off"),
                               HelpKey(keys: ["Esc"], what: "Close a panel, leave full screen, or close the player"),
                               HelpKey(keys: ["I"], what: "Playback info"),
                               HelpKey(keys: ["P"], what: "Picture in Picture"),
                               HelpKey(keys: ["E"], what: "Episodes panel"),
                               HelpKey(keys: ["C"], what: "Chapters panel")]),
                        .text("The skip length and the starting quality are in Settings → Playback → Player; the starting speed is under Advanced."),
                    ]),
                  ]),
        HelpTopic(id: "tv", group: .watching, title: "Watch on a TV", symbol: "tv",
                  intro: "Cove can send a video to a TV with Google Cast or AirPlay. You pick one of the two.",
                  sections: [
                    HelpSection(heading: "Choose Cast or AirPlay", blocks: [
                        .text("Pick Google Cast or AirPlay. The player then shows the matching button."),
                        .place("Settings → Playback → TV → Play on a TV with"),
                        .text("You can't change this while a cast or AirPlay is running. Stop it first."),
                    ]),
                    HelpSection(heading: "While casting", blocks: [
                        .bullets(["Play, pause and seek from Cove. The TV follows.",
                                  "Pick subtitles in the cast panel, or Off. The offset can be moved there too.",
                                  "Stop casting to watch on the Mac again."]),
                    ]),
                    HelpSection(heading: "Play on a TV with Chromecast", blocks: [
                        .text("With Google Cast, the video goes to the TV through this Mac. The TV never gets your sign-in, and a server only this Mac can reach (for example over the internet) still plays on the TV."),
                        .bullets(["Subtitles show on the TV as on the Mac: the same preferred language, including subtitles Cove draws, extracts or repairs.",
                                  "Resume, seek and pause work from Cove, and the server sees the playback start, progress and stop.",
                                  "Keep this Mac awake and on the same network as the TV while casting. Stopping the cast ends it on the server too.",
                                  "A network cable between this Mac and your router works better than Wi-Fi, above all for 4K films.",
                                  "High-quality films can be too heavy for the TV's Cast player. Cove then has the server convert the video from the start. If the TV still doesn't start or freezes, Cove switches to converted video by itself and remembers that for this film on this TV.",
                                  "If the Mac can't send the video itself, Cove gives the TV the server's address as before."]),
                    ]),
                  ]),
        HelpTopic(id: "watch-together", group: .watching, title: "Watch together", symbol: "person.2",
                  intro: "Watch together (SyncPlay) lets people on different devices watch the same thing at the same time. It needs a Jellyfin server.",
                  sections: [
                    HelpSection(heading: "How it works", blocks: [
                        .bullets(["On a movie or episode page, click Watch together to make a group or join one.",
                                  "If you already watched part of it, choose where the new group starts: Resume at your position, or From the beginning.",
                                  "On a collection page, Watch together starts the group on the whole collection: everyone plays the films in order, from the film in progress or from the first one.",
                                  "Everyone in the group plays, pauses and seeks together.",
                                  "In the player, the Watch together button starts a group from where you are, or joins one. In a group it shows the members.",
                                  "If someone is still loading, the group waits and Cove shows it. A Mac that needs long, as with a 4K film, asks the group for more time, up to about a minute and a half.",
                                  "While the group waits it starts by itself; pressing Play doesn't start it without the others. After a while Start anyway appears: it starts for everyone who is ready. Keep paused in the Watch together panel makes the group stay paused once everyone is there.",
                                  "A Mac that finishes loading far behind the others brings the group back to its own position, at most twice in five minutes. With Don't wait for others on, it jumps ahead instead.",
                                  "If the server has to convert the video for a Mac, it uses less data while in a group (about 12 Mbps at 1080p), unless you chose a quality yourself."]),
                        .place("A title's page → Watch together"),
                    ]),
                    HelpSection(heading: "Join a group that is already on", blocks: [
                        .text("A green dot on Activity means someone is watching together in a group you are not in."),
                        .bullets(["Open Activity → Now Playing. The card of the film or episode shows Watch together with the group's name and who is in it, also when only one person is in the group.",
                                  "Click the Watch together button on the card: you join the group and what it plays opens. Clicking elsewhere on the card opens the title's page.",
                                  "A group that isn't playing yet, or whose playback your account can't see, has a small card of its own at the top of the page with the same button. If nothing plays yet, you join and the video opens when the group starts one.",
                                  "If you are already in the group, the card says You're in this group."]),
                        .place("Activity → Now Playing"),
                    ]),
                  ]),
        HelpTopic(id: "collections", group: .watching, title: "Collections", symbol: "square.stack",
                  intro: "A collection groups films, such as all films of a series. You find them under a library's Collections tab.",
                  sections: [
                    HelpSection(heading: "The collection page", blocks: [
                        .bullets(["Under the title: the years of the films, the most common age rating, the number of films and their total length (the genres are in the line under the story).",
                                  "The ratings line shows the TMDB badge with the average community rating of the films (Average of N films), then your own ★.",
                                  "Under the story: the directors and writers of the films (those with the most films first) and the genres.",
                                  "Cast & Crew lists everyone across the films once, with how many films they are in: the crew row (Director(s), then Writers), then the Cast row."]),
                    ]),
                    HelpSection(heading: "Playing a collection", blocks: [
                        .bullets(["Play collection plays the films one after another. It goes on with the first unwatched film after the last one you watched (hover it to see which); when none or all are watched it starts with the first film.",
                                  "⋯ → Play collection from the beginning always starts with the first film and changes nothing.",
                                  "Resume goes on with the film you stopped in.",
                                  "A collection counts as watched when all its films are watched. ✓ on the collection marks all of them.",
                                  "On Jellyfin, a collection poster shows a small silver disc in the bottom-left corner with its number of films beside it (for example ×5). On Emby the server's own poster artwork shows them instead.",
                                  "⋯ → Rewatch collection… (its tooltip names the film it starts with) marks all films unwatched and plays the collection from the first film. Mark all films unwatched / watched is in the same menu."]),
                        .place("Library → Collections"),
                    ]),
                  ]),
        HelpTopic(id: "notifications", group: .watching, title: "Notifications", symbol: "bell",
                  intro: "Cove can tell you when new movies or episodes arrive on the server you are signed in to.",
                  sections: [
                    HelpSection(heading: "Turn them on", blocks: [
                        .bullets(["Choose New movies and/or New episodes.",
                                  "Per library, choose what to hear about. \u{201C}Series I'm watching\u{201D} means series in your Favorites or with an episode watched or started.",
                                  "Things you already started or watched are never announced.",
                                  "Send test notification checks that macOS shows them."]),
                        .place("Settings → General → Notifications (libraries, server alerts and Test under Advanced)"),
                        .text("macOS asks for permission the first time. If notifications are off for Cove, use Open System Settings."),
                        .text("On an Emby server with Cove Helper (New Items on), new movies and episodes are announced instantly. Otherwise (and on Jellyfin) Cove checks the server every 10 minutes and listens for the server's own news where it can."),
                    ]),
                    HelpSection(heading: "See them later", blocks: [
                        .text("Every notification is also kept in Activity. A red badge shows how many you haven't seen yet."),
                        .place("Activity → Notifications, or Profile circle → Notifications"),
                    ]),
                  ]),
        HelpTopic(id: "activity", group: .watching, title: "Activity", symbol: "chart.bar",
                  intro: "Activity is the last item in the top bar. It shows what is playing and your watching history.",
                  sections: [
                    HelpSection(heading: "Markers on the Activity icon", blocks: [
                        .text("Classic style (the default): the red circle with the number of streams sits after the name Activity (in the sidebar at the end of the row), and a small red dot inside the pill means unread notifications. In the Clean style (Settings → General → Navigation → Toolbar style) they sit on the icon:"),
                        .bullets(["A red circle with a number on the icon's top-right corner: how many streams are playing on the server right now.",
                                  "A small red dot on the icon's top-left corner: you have unread notifications."]),
                        .text("A small green dot on the Activity icon means someone is watching together (Jellyfin only) in a group you are not in. It sits at the icon's top right; in the Clean style it moves to the bottom right while the number of streams is shown, and when the top bar shows names only it sits at the start of the name in the Classic style. Open Now Playing and click Watch together to join."),
                        .text("All of them show in the top bar and in the sidebar, and each appears only when there is something to show."),
                        .place("Top bar → Activity, or the sidebar"),
                    ]),
                    HelpSection(heading: "Pages", blocks: [
                        .bullets(["Now Playing: who is watching what on the server right now, and the Watch together groups you can join with one click.",
                                  "Notifications: new movies and episodes.",
                                  "Statistics (the dropdown pill): Overview, History and Year in review."]),
                        .place("Activity, or Profile circle → My activity"),
                    ]),
                    HelpSection(heading: "Search and filter History", blocks: [
                        .text("History shows plays by day. Type in Search titles to find a movie, series or episode by name or year. Words can be in any order, and case and accents don't matter."),
                        .bullets(["User: all users or one person (admins).",
                                  "Type: movies or episodes.",
                                  "Play method: direct play, direct stream or transcode.",
                                  "Device: the app and device used.",
                                  "Period: 7 days, 30 days, 12 months or all."]),
                        .text("Days with no matching plays are hidden, and each day's summary counts only the plays shown. Cove remembers the filters for each server. If nothing matches, Clear filters resets the search and filters."),
                        .text("Export CSV… saves the plays shown as a file you can open in Excel or Numbers. Each play is one row, so repeats are not combined."),
                        .place("Activity → Statistics → History"),
                    ]),
                    HelpSection(heading: "Year in review", blocks: [
                        .text("A story of your year: what you watched most, how long, and more. Pick the year with the year pill."),
                        .bullets(["Save as image saves a tall share card.",
                                  "Copy image puts it on the clipboard."]),
                        .place("Activity → Statistics → Year in review"),
                    ]),
                  ]),
        HelpTopic(id: "settings", group: .watching, title: "Settings overview", symbol: "gearshape",
                  intro: "Open Settings with ⌘, or from the profile menu. Changes apply right away. Esc closes the window. Side windows such as Settings, Help and Manage server stay open until you close them (✕, Esc or ⌘W); opening one that is already open brings it to the front.",
                  sections: [
                    HelpSection(heading: "Tabs", blocks: [
                        .bullets(["General: Look (accent color, background, Glass, App text size, font), Navigation (Sidebar or Top bar, what the top bar shows, toolbar style) and Notifications (new movies and episodes). Advanced: the hover effects (top bar, pill hover, soft press, poster hover), notifications per library, Server alerts (admins) and Send test notification.",
                                  "Home & Libraries: Your libraries (order and visibility of your libraries, saved views, Discover, Favorites and Activity; drag the ≡ handle; click a row for its options: name, view, sort, filter, Home row; Discover can be renamed there), Home (banner style and what it shows, Continue Watching, Up Next, Recently Added, Recommendations from your taste and Reset what Cove learned), Posters (title, year and ratings, Dim watched posters) and Movie & show pages. Advanced: banner navigation and refresh, other Home sections, caption alignment, season and episode layouts, episode descriptions, More Like This, Cast & Crew and how new libraries open.",
                                  "Playback: Player (clicking the video, starting quality, skip length, audio language), Automatically (next episode, skip intros) and TV (Play on a TV with). Advanced: starting speed, Are you still watching?, Cinema mode (intros before a movie) and MKV files.",
                                  "Subtitles: your subtitle language, Style (Subtitle size and color, with a preview) and, for admins, Repair (Gemini API key). Advanced: shadow, Subtitle background, distance from the bottom, Restore Defaults and the picture subtitle warning.",
                                  "Servers: this server (Sign Out), saved servers (3 shown, Show all; Add Server) and Sign-in security (Keychain, Cove's sign-ins on other devices). Advanced: the live connection.",
                                  "Integrations: one card each with a Connected / Not set up dot: Trakt (connect, scrobble, sync watched status, Show stats… opens your Trakt numbers in their own window) and, for admins, Bazarr, nexcrate, Nexview and Ratings (Weekly refresh). Advanced: Trakt's Client ID and setup steps, the Emby Trakt plugin note, Follow Bazarr changes live.",
                                  "Maintenance: Updates (Check for Updates, Check automatically, Get beta versions), Storage (images up to 1 GB, saved lists, subtitles, play statistics, each with Clear; Subtitles → Clear reloads all subtitles from the server) and Backup & Reset. Advanced: the debug log.",
                                  "The full list of keyboard shortcuts is here in Help, under Keyboard shortcuts.",
                                  "Backup & Reset → Save… writes your settings to a file you can Load later or on another Mac. Servers, sign-ins and keys (Trakt, nexcrate, Nexview, Bazarr, Gemini) are never saved in that file; Load and Reset All Settings keep the ones on this Mac."]),
                        .place("Cove → Settings… (⌘,)"),
                    ]),
                    HelpSection(heading: "Search", blocks: [
                        .text("The field at the top of the sidebar finds any setting by its name, its grey hint or a related word (for example keychain, debug, chromecast, cache, gemini or backup). Results show the setting and where it lives (Tab › Card). Click one, or pick it with ↑ ↓ and Return: Settings switches to that tab, opens Advanced when needed, scrolls to the setting and outlines it for a moment. Esc clears the search; ⌘F puts the cursor in the field. Admin-only settings only show up for admins."),
                        .place("Cove → Settings… → the search field at the top of the sidebar (⌘F)"),
                    ]),
                    HelpSection(heading: "Advanced", blocks: [
                        .text("Each tab shows the everyday settings first. The rest sits under Advanced (with the number of settings in it) at the bottom of the tab: click it to open or close it. The window remembers its size and the last tab you used; below about 820 pt wide the tabs hide behind the sidebar button."),
                    ]),
                    HelpSection(heading: "About Cove", blocks: [
                        .text("Settings has no About tab. Cove → About Cove shows the version and build, What's New in Cove…, Cove on GitHub and Report an issue. The bottom of the Settings sidebar shows the version too."),
                        .place("Cove → About Cove"),
                    ]),
                    HelpSection(heading: "Hover effect", blocks: [
                        .text("Settings → General → Advanced → Hover effect picks how the top bar's sections and the view switches light up under the mouse: Fogged mirror (the default), Soft glow, Liquid lens, Sliding light (one accent light glides from section to section as you move along the top bar and fades when you leave it), Spotlight (a soft accent light follows the pointer inside the pill), Underline glow (a short glowing accent line under the name), Frosted rise (bright frosted glass that lifts a little) or Colour pulse (the accent fill brightens once and settles). With Reduce Motion on, they only fade in and the spotlight stays centred."),
                        .place("Settings → General → Advanced → Hover effect"),
                    ]),
                    HelpSection(heading: "Pill hover", blocks: [
                        .text("Settings → General → Advanced → Pill hover picks how every pill and button reacts under the mouse: Accent edge (the default, the border lights in your accent color), Light sweep (a soft shine slides across once), Glow (a soft accent glow), Lift (the pill rises a little) or None. Soft press (on by default) makes a pill dip when you click it. With Reduce Motion on, the sweep, the lift and the press stay still."),
                        .place("Settings → General → Advanced → Pill hover"),
                    ]),
                    HelpSection(heading: "Poster hover", blocks: [
                        .text("Settings → General → Advanced → Poster hover picks how a poster reacts under the mouse, in library grids and in every poster row (Home, More Like This, Discover, Favorites). Standard (the default) is the usual look: the poster zooms a little, its glass edge lights up and a soft accent glow appears. Living card shows a clean poster with a thin light rim; under the mouse it lifts higher on a soft spring above its neighbours, the rim brightens, a soft glow in the poster's own main colour spreads around it, and the other posters of the same row or grid dim a little until the mouse leaves. The ♡, ✓ and ★ badges stay where they are in both. The text under a poster moves down a little with it, so the raised poster never covers it. With Reduce Motion on, Living card doesn't lift; the rim and glow still fade in."),
                        .place("Settings → General → Advanced → Poster hover"),
                    ]),
                  ]),
        HelpTopic(id: "shortcuts", group: .watching, title: "Keyboard shortcuts", symbol: "keyboard",
                  intro: "Letter shortcuts work when you are not typing in a field.",
                  sections: [
                    HelpSection(heading: "Everywhere", blocks: [
                        .keys([HelpKey(keys: ["⌘", "F"], what: "Search"),
                               HelpKey(keys: ["H"], what: "Home"),
                               HelpKey(keys: ["F"], what: "Full screen on / off"),
                               HelpKey(keys: ["⌃", "⌘", "F"], what: "Full screen on / off"),
                               HelpKey(keys: ["Esc"], what: "Close a menu or search first, then leave full screen"),
                               HelpKey(keys: ["←", "→"], what: "Home: previous / next banner"),
                               HelpKey(keys: ["⌘", ","], what: "Settings"),
                               HelpKey(keys: ["⌘", "←"], what: "Back"),
                               HelpKey(keys: ["⌘", "["], what: "Back"),
                               HelpKey(keys: ["⌘", "?"], what: "Cove Help"),
                               HelpKey(keys: ["⌘", "."], what: "Manage server (admins; in a dialog ⌘. still cancels)")]),
                    ]),
                    HelpSection(heading: "While a video plays", blocks: [
                        .keys([HelpKey(keys: ["Space"], what: "Play or pause (on Up Next: play the next episode now)"),
                               HelpKey(keys: ["Return"], what: "Play the next episode while Up Next shows"),
                               HelpKey(keys: ["←", "→"], what: "Skip back / forward"),
                               HelpKey(keys: ["F"], what: "Full screen on or off"),
                               HelpKey(keys: ["Esc"], what: "Close a panel, leave full screen, or close the player"),
                               HelpKey(keys: ["I"], what: "Show or hide playback info"),
                               HelpKey(keys: ["P"], what: "Picture in Picture"),
                               HelpKey(keys: ["E"], what: "Episodes panel (episodes only)"),
                               HelpKey(keys: ["C"], what: "Chapters panel (when the video has chapters)")]),
                    ]),
                    HelpSection(heading: "Other", blocks: [
                        .keys([HelpKey(keys: ["Return"], what: "Open the selected Continue Watching card"),
                               HelpKey(keys: ["Return"], what: "Try Again when the server can't be reached"),
                               HelpKey(keys: ["Esc"], what: "Close Settings, About Cove, Help or another side window")]),
                        .text("The usual Mac shortcuts work too, such as ⌘Q, ⌘W and ⌘H."),
                    ]),
                  ]),
        HelpTopic(id: "updates", group: .watching, title: "Updates & troubleshooting", symbol: "wrench.and.screwdriver",
                  intro: "Cove updates itself and has a few tools for when something goes wrong.",
                  sections: [
                    HelpSection(heading: "Updates", blocks: [
                        .bullets(["Cove checks for updates when it starts, if Check for updates automatically is on.",
                                  "Check now from the Cove menu or the profile menu.",
                                  "Keep Cove in your Applications folder, so the update can replace it.",
                                  "Updates are only downloaded from GitHub and only installed when they carry Cove's update signature and are signed with the same certificate as the Cove you run.",
                                  "Turn on Get beta versions to get new versions first. Betas may have rough edges.",
                                  "Turning betas off while you run a beta opens Switch to the official version: Install puts the latest official release back (signed like every update, your settings stay); Stay on this beta keeps the beta until the next official release. Settings → Maintenance → Updates also shows Switch to official version while you are on a beta with betas off.",
                                  "Leftover \"eu.jonae.cove\" items from the Keychain test can be deleted in Keychain Access."]),
                        .place("Cove → Check for Updates…, or Settings → Maintenance → Updates"),
                    ]),
                    HelpSection(heading: "Report an issue", blocks: [
                        .text("Describe what happened. You can attach the debug log: tokens, passwords, addresses, e-mail addresses, IDs and your Mac user name are removed first."),
                        .place("Help → Report an Issue…, or About Cove → Report an issue"),
                    ]),
                    HelpSection(heading: "Debug log", blocks: [
                        .text("Turn on Write a player debug log, play the video that has the problem, then report it. The log is at ~/Library/Logs/Cove.log."),
                        .place("Settings → Maintenance → Advanced → Debug log"),
                    ]),
                    HelpSection(heading: "Where sign-ins are kept", blocks: [
                        .text("Cove's own storage (the default): sign-ins and keys are sealed in Cove's preferences with a key tied to this Mac. macOS never asks anything. It protects backups and copied files, but not against other programs running as you on this Mac."),
                        .text("The macOS Keychain (Keep sign-ins in the macOS Keychain): sign-ins and keys move into ONE Keychain item and are removed from Cove's own storage. Other apps can't read them without asking you. Because Cove isn't signed by Apple, macOS asks once after every Cove update when Cove starts: click Always Allow. If you click Deny, Cove starts signed out and asks whether to sign in again, stop using the Keychain, or try again next start. Turning it off moves everything back first, then deletes the Keychain item (if macOS doesn't let Cove, delete \u{201C}eu.jonae.cove.vault\u{201D} in Keychain Access)."),
                        .place("Settings \u{2192} Servers \u{2192} Sign-in security"),
                    ]),
                    HelpSection(heading: "Devices signed in to this account", blocks: [
                        .text("Shows only Cove's own sign-ins with your account on this server (other apps such as Jellyfin Web, Nexview or Home Assistant are not listed): This Mac, then Older Cove sign-ins: N. Sign out old Cove sign-ins (N) ends all of them at once after a confirmation; This Mac is never signed out there. Click Older Cove sign-ins to see their names and last activity. With none, it says No other Cove sign-ins. Most servers let only admins see or sign out devices; otherwise Cove says so and hides the button. Signing out and removing a saved server also end Cove's sign-in on the server."),
                        .place("Settings \u{2192} Servers \u{2192} Sign-in security"),
                    ]),
                    HelpSection(heading: "Sign out", blocks: [
                        .text("Sign out removes your sign-in for this server from this Mac and ends it on the server. If the server can't be reached, Cove says so: the sign-in may still be valid there, so remove this Mac in the server's Devices page."),
                        .place("Profile circle → Sign out"),
                    ]),
                  ]),
    ]

    // MARK: - Admin (server admins only)

    static let admin: [HelpTopic] = [
        HelpTopic(id: "manage-server", group: .admin, title: "Manage server", symbol: "server.rack",
                  intro: "If you are an admin on the server, Cove can do the common dashboard jobs.",
                  sections: [
                    HelpSection(heading: "Sections", blocks: [
                        .text("Manage server looks like Settings: the sections are in a sidebar on the left, each with a coloured icon; the selected one is in your accent colour. Picking a section always starts at its top."),
                        .bullets(["Overview: Now (playing now, transcoding, tasks running, users) and Open Activity; Server (version, OS, a running library scan, Scan all libraries, addresses and paths); Cove Helper; Power (Restart… and Shut down…, both ask first).",
                                  "Cove Helper (Emby, when the plugin can be managed): right after Overview.",
                                  "Users: add, rename and delete users, change a password, pick which libraries they can open, and see when they were last active.",
                                  "Libraries: each card has Options…, Scan library and Refresh metadata…; add a library or a folder, rename or remove one. Scan all libraries stays under Overview.",
                                  "Subtitles: checks the Romanian subtitle files of your library and lists the ones with a problem.",
                                  "Tasks: the server's scheduled tasks. Run now starts one.",
                                  "Devices: the devices that use the server. Rename one, or remove it to sign it out.",
                                  "Plugins: installed plugins, install updates, or uninstall one.",
                                  "Logs: read the server's log files.",
                                  "Trash: at the bottom of the sidebar, under a line: titles you deleted in the last 7 days, with Undo for each."]),
                        .text("Search server at the top of the sidebar (⌘F) finds sections and cards, such as Restart server or Pause Keeper: ↑↓ and Return, or a click, jump there. The server's name, an online dot and its version are at the bottom of the sidebar. The window remembers its size and the last section."),
                        .text("Anything that can't be undone, such as a restart or removing a user, asks you first."),
                        .place("Profile circle → Manage server… (⌘.)"),
                    ]),
                    HelpSection(heading: "Library options and downloader order", blocks: [
                        .text("Manage server → Libraries → Options… opens a library's options. For each kind of item the library has (movies; shows, seasons and episodes) you see the Metadata downloaders and Image downloaders in order. Tick a source to use it and drag its ≡ handle up or down to move it: higher sources win, lower ones only fill what's missing. For example, put The Open Movie Database first for Movies to take the ratings from IMDb."),
                        .text("Common options the server offers show as switches (real-time monitoring, save artwork into media folders, …) and dropdown pills (metadata language, country). Save… first lists what changes, then Save changes writes it; everything else in the server's options stays as it was. After a new Movies metadata order Cove offers Refresh ratings now: only that library's movie ratings, three at a time in the background, with Stop, and a message with how many changed."),
                        .text("Scan library looks for new and changed files. Refresh metadata… searches for missing metadata or replaces all of it; Replace all asks first, because it rewrites descriptions and your own edits. A running scan shows its progress on the card."),
                        .place("Manage server… → Libraries → Options… / Scan library / Refresh metadata…"),
                    ]),
                    HelpSection(heading: "Subtitle check", blocks: [
                        .text("Check reads the Romanian text subtitles next to your films and episodes and lists the ones that need attention. It changes nothing: Open… shows the title's Subtitles window, where you decide. After a repair or delete there, that title is checked again. You can do this while the check is still running."),
                        .bullets(["Wrong letters: some characters are damaged.",
                                  "Maybe another film: the subtitle goes on after the video ends, or its times and names don't fit another subtitle file of the same video. The other file can be the wrong one, so check both before you delete one.",
                                  "Not Romanian: the file is marked as Romanian, but the text isn't.",
                                  "No diacritics: ă, â, î, ș and ț are missing.",
                                  "Old encoding: the letters are right, but the file isn't UTF-8."]),
                        .text("A big library takes a few minutes. You can close the window; the check waits while someone is watching. Stop keeps what was found so far: Continue goes on from there, Start over reads every file again; the titles found before stay listed until their file was read. Subtitles inside a video aren't checked, because the server would have to read every film completely. A subtitle of another film can only be noticed when it is too long, or when the video has a second subtitle file to compare with."),
                        .place("Manage server… → Subtitles → Check"),
                    ]),
                    HelpSection(heading: "Weekly rating refresh", blocks: [
                        .text("Once a week per server, Cove updates only the ratings (community and critic) of the movies added in the last 60 days, on Emby and Jellyfin, three at a time and never while you watch. Descriptions, genres, taglines, people and everything else stay exactly as they were, and movies whose ratings are locked are left alone. It is on by default; switch it off in Settings → Integrations → Ratings."),
                        .place("Settings → Integrations → Ratings → Weekly refresh"),
                    ]),
                    HelpSection(heading: "Cove Helper (optional server plugin)", blocks: [
                        .bullets(["Paused sessions are kept alive, so the server doesn't report them as stopped.",
                                  "Optionally stops the player after a long pause.",
                                  "Resume Keeper: keeps short resume points (from a minimum position you choose) on the server, so other apps can resume them too. Newer versions can also keep them when you rewatch a title you already watched (it stays marked as watched).",
                                  "Subtitle Watcher: finds subtitle files you add next to your media and adds them to the title automatically.",
                                  "New Items: tells Cove instantly about new movies and episodes, so notifications arrive right away (each film once, even when it is in two libraries).",
                                  "Markers: fills in missing intro and credits markers (from chapter names, and optionally from the other episodes of the season), so Skip Intro shows on more episodes and Up next starts at the credits. Markers from Emby itself are never changed.",
                                  "Playback Insight: tells Cove about the server before a video starts (hardware conversion, how busy it is, your account's limits, which subtitles force a conversion).",
                                  "Library Stats: calculates Activity → Insights, Year in review and Cleanup on the server (every night, after library changes, or when an admin asks), so those pages open almost instantly. They then show \"Calculated … on the server\" (and \"newer plays since\" when there were plays after that); admins get Refresh there. Your own ★ ratings, Nexview requests and titles you deleted in Cove are still added by Cove. Without an answer within a few seconds, when the server hasn't calculated them yet, or on Jellyfin, Cove calculates everything itself, exactly as without the plugin.",
                                  "Updates itself."]),
                        .text("Cove works the same without Resume Keeper and Subtitle Watcher: it still remembers its own resume positions and shows them in Continue Watching, and admins can still use Look for new subtitles on a title."),
                        .text("Cove works without it. Emby only. Manage server → Overview shows whether it is installed. Get it at https://github.com/J0n4e/cove-helper."),
                        .place("Manage server… → Overview → Cove Helper"),
                    ]),
                    HelpSection(heading: "Playback Insight", blocks: [
                        .text("On an Emby server with Cove Helper and Playback Insight on, Cove asks the server about a video right before it starts. It waits at most 1.5 seconds; without an answer (or on Jellyfin) playback is exactly as without the plugin."),
                        .bullets(["Playback info (I) shows a Server line (hardware conversion and how many conversions are running), what was Expected and the server's notes.",
                                  "A picture subtitle (PGS, VobSub) the server would have to burn into the video: Cove asks first and offers a text subtitle (same language first), playing without subtitles, or Play anyway. Don't ask again switches the question off. Choosing such a subtitle while playing shows a short note instead.",
                                  "Your account's internet limit: Cove starts at just below it, unless you chose a lower quality.",
                                  "A busy server: when the video has to be converted and the quality is Original, Cove starts at 1080p · 10 Mbps and says so.",
                                  "An account that may not convert videos: Cove says so right away when a video would need converting, instead of trying.",
                                  "HDR video, a screen without HDR and a server that can't convert HDR: a short note that colours may look washed out."]),
                        .place("Settings → Subtitles → Advanced → Picture subtitles"),
                    ]),
                    HelpSection(heading: "Manage server → Cove Helper tab", blocks: [
                        .text("Admins on an Emby server with a Cove Helper that can be managed get a Cove Helper section in the sidebar, right after Overview."),
                        .bullets(["Status: the version, whether Pause Keeper is running (green), switched off (orange) or not running (red), since when, its counts and who is paused right now. Refreshes every 5 seconds while the section is open.",
                                  "Pause Keeper: keep paused sessions alive, the longest pause in minutes (0 = unlimited), stop the player at that limit, show a message first (and its text), verbose logging.",
                                  "Resume Keeper (newer Cove Helper versions): keep short resume points on the server and the minimum position in seconds, also for titles already watched (rewatching; the title stays marked as watched), with how many were kept and the last one, and the last title it skipped with the reason (for example already watched while rewatch keeping is off).",
                                  "Subtitle Watcher (newer Cove Helper versions): find new subtitle files automatically, with how many folders are watched, the scans and the last file found. Shown in orange when it isn't available.",
                                  "New Items (newer Cove Helper versions): notify Cove instantly about new films and episodes and how many seconds to wait before announcing (10–600), with how many were sent, how many duplicates were merged, how many are waiting and the last one. Shown in orange when there is an error.",
                                  "Markers (newer Cove Helper versions): fill missing intro and credits markers and use the season for missing credits, with how many intros and credits were filled and the last run (or Running…; errors in orange). Run now fills them right away; Remove added markers deletes every marker Cove Helper added (markers from Emby stay) and turns filling off, after you confirm. When an episode has a credits marker, Up next appears from the credits.",
                                  "Playback Insight (newer Cove Helper versions): tell Cove about the server before playback, with how many requests were answered, the server's hardware conversion and how many conversions are running now (errors in orange).",
                                  "Library Stats (newer Cove Helper versions): pre-compute statistics on the server, with when they were last computed, how long it took and how many titles Cleanup has (or Computing now…; errors in orange), and whether the server found Playback Reporting. Compute now calculates them right away. When it's off, Cove calculates Insights, Year in review and Cleanup itself.",
                                  "Updates: installed and latest version, last check and result, channel; install updates automatically, restart Emby after an update when nothing is playing, get beta versions. Check now looks for an update; Restart Emby now (when the plugin can) restarts the server after you confirm.",
                                  "Save stores the changes on the server, Revert drops them. Settings Cove doesn't know are kept as they are and can be changed in the Emby dashboard."]),
                        .place("Manage server… → Cove Helper"),
                    ]),
                  ]),
        HelpTopic(id: "title-tools", group: .admin, title: "Title tools", symbol: "ellipsis.circle",
                  intro: "Admins get a ⋯ menu on movie, series, season, episode and collection pages. On shows and collections everyone gets the same ⋯ with Rewatch at the top; the admin tools follow below.",
                  sections: [
                    HelpSection(heading: "The ⋯ menu", blocks: [
                        .bullets(["Edit metadata…: title, story, dates, genres and other fields.",
                                  "Refresh metadata…: fetch the information and images again.",
                                  "Look for new subtitles: one click; picks up subtitle files you added next to the video (movies, shows, seasons, episodes). Look for new subtitles also reloads subtitles you edited or re-synced. The page updates by itself after the scan (a few seconds), and a title that is playing gets the new timing without restarting.",
                                  "Subtitles (Bazarr)… / Subtitles…: a movie's or episode's subtitle window. The name tells you whether Bazarr is connected: Subtitles (Bazarr)… has Bazarr's list and tools plus Subtitle files on the server; Subtitles… (no Bazarr) lists the subtitle files the server knows next to the video. 🗑 deletes a file on the server after a confirmation — that works without Bazarr. Subtitles inside the video are listed under Inside the video; they can't be deleted.",
                                  "Subtitles… on a show or season: all its episodes with their subtitle languages. Choose a language to see which episodes don't have it, or tick Only without. Episodes spoken in that language say so in grey (for example Romanian audio) and don't count as missing. Click an episode to open its subtitle window.",
                                  "Identify…: search by name, year or IMDb/TMDb/TVDb id and pick the right match (movies and shows).",
                                  "Edit images…: change the poster, backdrops, logo and more.",
                                  "Open in web dashboard.",
                                  "Items without poster / Items without backdrop: lists of titles that are missing artwork."]),
                        .place("A title's page → ⋯"),
                    ]),
                    HelpSection(heading: "Find to edit", blocks: [
                        .text("On a library page, Find to edit… searches the library and opens Edit metadata for the title you pick."),
                        .place("Library page → Find to edit…"),
                    ]),
                  ]),
        HelpTopic(id: "statistics", group: .admin, title: "Statistics", symbol: "chart.xyaxis.line",
                  intro: "Full statistics need the Playback Reporting plugin on the server. It only records plays from the day it is installed.",
                  sections: [
                    HelpSection(heading: "Pages", blocks: [
                        .bullets(["Overview: totals and what is popular.",
                                  "History: every play, newest first. The small icon at a poster's top left shows the device and, as a coloured dot, how it was played (point at it for details).",
                                  "Users: each user's watch time, or sorted by Last active.",
                                  "Graphs: plays by day, hour, device and more.",
                                  "Libraries: how much each library is watched.",
                                  "Insights: habits such as binges and favourite times."]),
                        .place("Activity → Statistics"),
                    ]),
                    HelpSection(heading: "Loading speed", blocks: [
                        .text("Cove reads all plays from Playback Reporting in one go and keeps them on this Mac, so Insights, Year in review and a title's watch history open quickly; later visits only fetch the newest plays. If the server doesn't allow that, Cove asks day by day as before (slower, same numbers). The saved plays are listed under Storage and can be cleared there."),
                        .place("Settings → Maintenance → Storage → Play statistics"),
                    ]),
                    HelpSection(heading: "How long data is kept", blocks: [
                        .text("The plugin deletes old plays after its Max data age. To keep everything, set it to keep data forever in the server's dashboard."),
                        .place("Server dashboard → Playback Reporting → Max data age"),
                    ]),
                  ]),
        HelpTopic(id: "cleanup", group: .admin, title: "Cleanup", symbol: "trash.circle",
                  intro: "Cleanup lists your movies and series so you can find what nobody watches and delete it.",
                  sections: [
                    HelpSection(heading: "Columns and sorting", blocks: [
                        .bullets(["Columns: Title, Watched, Rating, Added, Last played, Size and Requested by.",
                                  "Click a column header to sort by it. Click again to reverse. Items with no value always come last."]),
                    ]),
                    HelpSection(heading: "Filters and search", blocks: [
                        .bullets(["Never watched by anyone, Watched by nobody in 1 year, Low rated, Not watched and added more than 6 months ago.",
                                  "Requested via Nexview, and Requested but the requester never watched it (needs Nexview).",
                                  "Rating: Rated by you, Has a server rating, No server rating.",
                                  "Movies, series or both, and a search field for titles.",
                                  "Added: only titles added in the last 7, 14, 30 or 90 days, or Custom… (1–365 days)."]),
                        .text("\u{201C}Your rating\u{201D} is your own ★ from Trakt. \u{201C}Server rating\u{201D} is the server's community rating."),
                    ]),
                    HelpSection(heading: "Deleting", blocks: [
                        .text("Select several rows to delete them in one go. See Delete & Undo."),
                        .place("Activity → Cleanup"),
                    ]),
                  ]),
        HelpTopic(id: "delete", group: .admin, title: "Delete & Undo", symbol: "arrow.uturn.backward.circle",
                  intro: "Admins can delete a movie, series, season or episode with Delete…. A window shows exactly what goes before anything happens.",
                  sections: [
                    HelpSection(heading: "Two ways", blocks: [
                        .bullets(["With nexcrate connected and the title in nexcrate: the torrents leave qBittorrent and the files go to nexcrate's recycle bin for 7 days. You can Undo.",
                                  "Without nexcrate: the server deletes the files for good. There is no Undo."]),
                    ]),
                    HelpSection(heading: "Undo", blocks: [
                        .text("Right after deleting, an Undo pill shows for 15 seconds where the search box sits (top bar layout; at the bottom of the window otherwise). Later, open Trash at the bottom of the Manage server sidebar: it lists each delete for 7 days, with Undo."),
                        .place("Manage server → Trash"),
                    ]),
                    HelpSection(heading: "If the server says no", blocks: [
                        .text("Your account needs Allow media deletion. Turn it on for your user in Manage server → Users."),
                    ]),
                  ]),
        HelpTopic(id: "connect", group: .admin, title: "Connect nexcrate & Nexview", symbol: "link",
                  intro: "nexcrate gives deletes a 7-day Undo. Nexview shows who requested each title in Cleanup.",
                  sections: [
                    HelpSection(heading: "nexcrate", blocks: [
                        .bullets(["Enter nexcrate's address and click Connect.",
                                  "Cove shows a pairing code. Confirm that code in nexcrate.",
                                  "Or click Enter key… and paste a key made in nexcrate. It needs the read and request scopes.",
                                  "Test checks the connection. Disconnect removes it."]),
                        .place("Settings → Integrations → nexcrate"),
                    ]),
                    HelpSection(heading: "Nexview", blocks: [
                        .bullets(["Make a token in Nexview: Profile → Account → Security → API tokens. \u{201C}May only read\u{201D} is enough.",
                                  "The Nexview account must be an admin or approver.",
                                  "Enter the address, paste the token and click Save."]),
                        .place("Settings → Integrations → Nexview"),
                        .text("Keys and tokens are kept sealed on this Mac. Bazarr has its own card there too (see the Bazarr topic)."),
                    ]),
                  ]),
        HelpTopic(id: "bazarr", group: .admin, title: "Bazarr", symbol: "captions.bubble",
                  intro: "With Bazarr connected, admins can search, download, sync, translate and delete a title's subtitles from Cove. Movies and episodes, on Emby and Jellyfin alike: Bazarr works on the files. It works whatever feeds Bazarr (Radarr and Sonarr, or nexcrate), in the top bar and the side panel layout alike.",
                  sections: [
                    HelpSection(heading: "Set up", blocks: [
                        .bullets(["Enter Bazarr's address, paste its API key (Bazarr → Settings → General → Security) and click Save.",
                                  "Test connection shows Bazarr's version. Disconnect removes the key.",
                                  "The address and key belong to this Mac (not to a media server) and are kept sealed. They are never saved in a settings file. Only admins see the card and the tools.",
                                  "An http:// address only works for a Bazarr on your home network. For a Bazarr reached over the internet, use its https:// address; Save refuses plain http there, because the API key would travel unencrypted."]),
                        .place("Settings → Integrations → Bazarr"),
                    ]),
                    HelpSection(heading: "The Subtitles window", blocks: [
                        .bullets(["Subtitle files: the files Bazarr knows next to the video, with language, HI and Forced marks and the file name. Missing languages are listed under them.",
                                  "Sync…: corrects the times of a subtitle that runs early or late. Choose who does it: Cove or Bazarr.",
                                  "Sync with Cove compares the times with another text subtitle of the same video, a file or one inside the video. The language doesn't matter, but that subtitle must be timed right. It corrects a fixed shift and a subtitle that drifts during the film. You see the change and a few sample lines first; nothing is saved until you click Save. If parts of the film don't fit, Cove warns you: the subtitle is probably for another cut, and sync can't fix that.",
                                  "Sync with Bazarr can also compare with the video's sound: pick the Reference (a subtitle, or an audio track), then Max offset (Bazarr's default), Don't fix framerate and Golden-section search, then Sync. Bazarr saves right away, without a preview.",
                                  "Both ways keep the original on this Mac: Undo puts it back.",
                                  "Translate…: pick the language to translate to (the languages set up in Bazarr). The window shows which translator Bazarr uses. It can take a few minutes: under the file Cove shows \"Translating to Romanian…\" with a progress bar (lines done, when Bazarr's translator reports them; otherwise how long it has been running), and the Missing line says \"Romanian: translating…\". You can close the window: reopening it shows the same progress. When Bazarr is done Cove shows \"Romanian ready\" and the new subtitle appears in the list by itself; if Bazarr fails, its reason is shown in plain words. After 30 minutes Cove stops waiting (\"Still running in Bazarr — check later\"). Sync waits for Bazarr the same way.",
                                  "🗑: deletes that subtitle file through Bazarr, after a confirmation. Only the title's own files can be deleted: in the video's folder AND named after the video (the file name starts with the video's file name). Subtitles inside the video can't be deleted.",
                                  "Search missing and Scan disk: Bazarr looks for the missing languages, or reads the files on the disk again. On an episode both work on the whole show (Bazarr has no per-episode version).",
                                  "Manual search: Search providers asks every provider Bazarr uses (10 to 60 seconds; Cancel stops waiting). Results are sorted by score, with the release name and HI / Forced marks; Download fetches one.",
                                  "Repair…: Bazarr's fixes and, for Romanian, missing or broken diacritics, with a backup and Undo (see the Subtitle Repair topic).",
                                  "Other files on the server: the subtitle files the media server lists for the title that Bazarr's list doesn't show (for example \"1.srt\"), each with its language, format and External as small tags. 🗑 asks once, then the server deletes the file; a title playing that subtitle switches subtitles off, and the page and player reload. This works without Bazarr too: with Bazarr not connected the menu entry is called Subtitles… and shows only the server's files and the subtitles inside the video.",
                                  "Inside the video: the subtitles that are part of the video file. Save as separate file (Jellyfin, admins, text subtitles only) writes one as an .srt file next to the video, which you can then repair. The video isn't changed. The first time, the server reads the whole video, so a big film can take a few minutes; you can close the window. Picture subtitles (PGS/VobSub) have no text to save."]),
                        .place("A movie's or episode's page → ⋯ → Subtitles (Bazarr)…"),
                        .text("After every action Cove asks the media server to rescan the title, forgets its saved copy of the subtitles, refreshes the page and, if the title is playing, reloads the subtitle in place (a deleted one is switched off). A note confirms it: Subtitle downloaded / synced / translated / deleted."),
                    ]),
                    HelpSection(heading: "Live updates", blocks: [
                        .bullets(["With Follow Bazarr changes live on (the default), Cove keeps a connection to Bazarr. When something changes there (Bazarr's own page, its automatic searches and upgrades), an open page or a playing title reloads its subtitles by itself and shows “Subtitles changed in Bazarr”.",
                                  "If the live connection can't be opened, Cove checks Bazarr's history every 30 s while a title page or the Subtitles window is open, and once when a title starts playing.",
                                  "The card shows the state: Live, Checking every 30 s, or Off."]),
                        .place("Settings → Integrations → Advanced → Follow Bazarr changes live"),
                    ]),
                    HelpSection(heading: "Not in Bazarr", blocks: [
                        .text("Cove finds the title in Bazarr by its IMDb id (shows: TVDB, then IMDb; episodes by season and number). When Bazarr has no such title, the window shows a Not in Bazarr card: Bazarr only knows the titles that nexcrate (or, without nexcrate, Radarr / Sonarr) sends it, so add the title there and try again. The technical reason (for example the IMDb id it looked for) is written to the debug log."),
                    ]),
                    HelpSection(heading: "Files in other folders", blocks: [
                        .text("Bazarr sometimes lists subtitle files of other titles. Cove only shows and changes the title's own files: in its own folder and named after the video, so in a folder shared by several films or by a season's episodes the other titles' files stay out. The others are counted but hidden, and can never be deleted or used as a Sync reference from Cove."),
                    ]),
                  ]),
        HelpTopic(id: "subtitle-repair", group: .admin, title: "Subtitle Repair", symbol: "wand.and.stars",
                  intro: "Repair… fixes a subtitle file in place: Bazarr's own clean-ups and, for Romanian subtitles, broken characters and missing diacritics (ă â î ș ț). Admins, with Bazarr connected; .srt files only.",
                  sections: [
                    HelpSection(heading: "Where", blocks: [
                        .place("A movie's or episode's page → ⋯ → Subtitles (Bazarr)… → Repair… on a subtitle file"),
                        .text("Romanian files show ⚠ No diacritics (almost no ă â î ș ț) or ⚠ Broken characters (letters like Ã¢, º or þ from a file saved or read with the wrong encoding, or a file that isn't UTF-8, such as an old Windows-1250 file). Cove reads the file through the media server when the window opens."),
                        .text("A file that isn't UTF-8 (Windows-1250, ISO-8859-2) is read with its real encoding, so no letters are lost, and Save writes it back as UTF-8 through Bazarr; the summary then starts with \"The file was Windows-1250; it will be saved as UTF-8\". Bazarr's own fixes don't change a file's encoding (they write it back in the encoding it had), so they aren't needed for this."),
                        .text("Cove never saves damaged text: if the text it read already has lost letters (shown as �), Repair stops with \"The server can't read this file's characters — Cove won't save it\", and Save is refused when the result has fewer letters than the original."),
                    ]),
                    HelpSection(heading: "No language in the file name", blocks: [
                        .text("A file named Film.srt instead of Film.ro.srt shows ⚠ No language in the file name: the media server doesn't know its language, so the player calls it Track 2 or similar. Click Add .ro (or the code of that language). Cove saves the same text again through Bazarr, checks that the new file is there and complete, and then deletes the old one. If something isn't right, the old file stays."),
                        .text("If Bazarr's own default fixes changed something in the text, the original is kept on this Mac and can be put back with Undo. The button isn't shown when a file of that language with the code in its name is already there."),
                    ]),
                    HelpSection(heading: "What each fix does", blocks: [
                        .bullets(["Common fixes: spacing, punctuation and line breaks (Bazarr).",
                                  "OCR fixes: letters a text scanner misread, like l for I (Bazarr).",
                                  "Remove hearing-impaired: sound descriptions like [door slams] and speaker names (Bazarr). Not offered on a file marked HI: Bazarr would save the result as a second, non-HI file.",
                                  "Remove tags: font, colour and style tags (Bazarr).",
                                  "Fix uppercase: a subtitle written all in capitals (Bazarr).",
                                  "Fix Romanian diacritics (Cove, Romanian only): repairs broken characters, changes ş ţ (cedilla) to ș ț (comma below), then adds the missing diacritics."]),
                        .text("Bazarr's fixes run first and change the file straight away. Then Cove shows the diacritics result for review: a summary, \"N changes\" and every changed line with a tick (all ticked at first), the old line struck through above the new one and only the changed words marked. Untick a line to keep its original words; Select all / Select none tick or untick every line. Save uploads the repaired file with only the ticked changes through Bazarr for the same language, forced and HI marks, so Bazarr and the media server pick it up, and the options close by themselves once it is saved; Cancel leaves the file as Bazarr's fixes left it. Timings are never changed."),
                        .text("An unticked line keeps its original words, but the automatic fixes still apply to it: broken characters repaired, ş ţ changed to ș ț, and the file saved as UTF-8. These never change a word, so they are always saved."),
                    ]),
                    HelpSection(heading: "AI or the built-in word list", blocks: [
                        .bullets(["With a Gemini API key (Settings → Subtitles → Repair), Cove asks Google's Gemini to add the diacritics: \"Using AI (Gemini)\". The subtitle's text (never its timings) is sent to Google in batches of about 80 lines, one after the other (\"Gemini: batch 3 of 19\", with a thin progress bar under the line that moves on with every finished batch; with the built-in word list the bar fills quickly; while the Repair panel is closed, a small ring next to the file shows the same progress), with Gemini's slow \"thinking\" switched off. When Gemini is busy (error 503, 429 or another 5xx), Cove waits and tries that batch again up to three times (after 2, 6 and 15 seconds, or as long as Gemini asks, at most a minute; the progress line says \"Gemini is busy… again in 6 s\" and the progress bar under it holds still); a batch that times out is tried once more. If it still fails, only that part uses the built-in word list and the result line says how many parts did. Every answer is checked: a word is only taken when it is the same word with other diacritics, so the AI can't change the wording. Gemini is also told the Romanian ca / că rule, and Cove checks it afterwards: a \"ca\" Gemini turned into \"că\" goes back to \"ca\" in a comparison (ca un, ca o, ca și, mai mult ca) or before a later \"să\" (ca să, ca nimic din asta să nu…), but stays \"că\" after verbs like este, știu, cred or before \"o să\" (este că o să poți). Such words count as left unsure.",
                                  "Untick Use AI (Gemini) in the repair options (shown when a key is saved) to repair without the AI: Cove then uses the built-in word list, which is faster, and sends nothing to Google. Your key stays saved and Cove remembers your last choice.",
                                  "Without a key, with Use AI off, or when Gemini fails, Cove uses its built-in word list: \"Using the built-in word list\". It only changes words with exactly one possible spelling (dupa → după, cand → când). Words with several readings (fata: fata / fața / fată, si, sa, ca) stay as they are, and so do real words that are right without diacritics, like tati or mami; the summary says \"7 words fixed, 3 words left as they were (unsure)\" (or \"No missing diacritics found\"); the notification uses the same words.",
                                  "Web addresses, e-mails and user names (www.subtitrari-noi.ro, name@mail.com, Agentuoo7) are never changed, by the word list or by Gemini.",
                                  "The key is kept sealed on this Mac, never saved in a settings file and never written to the log. Get one at aistudio.google.com.",
                                  "The word list comes from the Romanian spelling dictionary of the rospell project (ro_RO, © Rospell Team, GPL 2.0 / LGPL 2.1 / MPL 1.1)."]),
                        .place("Settings → Subtitles → Repair → Gemini key"),
                    ]),
                    HelpSection(heading: "Backup, Undo and delete backup", blocks: [
                        .bullets(["Before anything changes, Cove keeps the ORIGINAL text on this Mac (Application Support/Cove/SubtitleBackups). No extra file is put on the server, so the player never shows a second subtitle.",
                                  "The window then shows \"1 backup waiting\" and the file shows how it was repaired: \"Repaired with Gemini · backup kept\", \"Repaired with Gemini + word list\" (some parts fell back to the word list) or \"Repaired with word list\" (plain \"Repaired\" for backups made before this, or when only Bazarr's fixes ran).",
                                  "Undo uploads the original back through Bazarr and removes the backup. Bazarr applies its own default fixes (Settings → Subtitles in Bazarr) to every upload, so those may show in the restored file too.",
                                  "Repair looks good — delete backup removes the backup after a confirmation; Undo is no longer possible then.",
                                  "Repairing the same file again keeps the first original as the backup."]),
                    ]),
                    HelpSection(heading: "On all your Macs", blocks: [
                        .bullets(["Repaired subtitles show on all your Macs automatically: after Save, Cove asks the media server to rescan that title, and every Mac checks its saved copy of a subtitle file against the server's before using it (when its page opens or it starts playing). A changed file is read again; a film that is already playing gets the repaired text without restarting.",
                                  "If an old subtitle still shows somewhere, Settings → Maintenance → Storage → Subtitles → Clear reloads all subtitles on that Mac (search Settings for \"Reload all subtitles\")."]),
                        .place("Settings → Maintenance → Storage → Subtitles → Clear"),
                    ]),
                    HelpSection(heading: "Running in the background", blocks: [
                        .bullets(["A repair keeps running when you close the Subtitles window; only its Cancel button stops it. Several repairs run one after the other (\"Waiting for the other repairs to finish…\").",
                                  "Open the Subtitles window for that title again to see the progress, and the preview with Save and Cancel once it's ready.",
                                  "When a repair is ready, Cove posts a notification \"Subtitle repair ready for “X”\" (a click opens the review) and shows a popup with the summary: Review & Save opens the Subtitles window at the preview, Later leaves it waiting there. Nothing is saved until you click Save.",
                                  "While a film plays in Cove, the popup appears over the player (also in full screen); the film keeps playing, and Review & Save opens the Subtitles window next to it.",
                                  "A repair that fails shows a notification and a short message with the reason.",
                                  "Quitting Cove while a repair runs or waits for Save asks first (\"Subtitle repairs aren't finished\"): Wait keeps Cove open, Quit anyway drops them; nothing was saved on the server."]),
                    ]),
                    HelpSection(heading: "Films Bazarr doesn't know", blocks: [
                        .text("When the Subtitles window says \"Not in Bazarr\", you have two ways: Sync Bazarr now, or Repair the server file directly (Jellyfin)."),
                        .bullets(["Sync Bazarr now asks Bazarr to read its films (or shows) again and looks for the title every 5 seconds for up to a minute. It only helps once nexcrate has sent the film to Bazarr; otherwise the card says \"Still not in Bazarr\".",
                                  "Repair… on a file under \"Other files on the server\" repairs the media server's own file without Bazarr: the same preview, ticks, progress and backup with Undo. Sync… next to it corrects the times with Cove. Save uploads the repaired file as .srt and removes the old one only after the new one is listed."]),
                        .place("A movie's or episode's page → ⋯ → Subtitles (Bazarr)… → Not in Bazarr → Sync Bazarr now / Repair…"),
                    ]),
                    HelpSection(heading: "Create subtitles (Jellyfin, admins)", blocks: [
                        .text("Makes a new subtitle for a title that has none in your language. Cove takes the words from an English text subtitle if there is one, else from the sound, and Gemini translates them."),
                        .bullets(["From: the English subtitle files and the ones inside the video, or The sound. An existing subtitle is faster and more exact, so Cove picks it first.",
                                  "The sound needs macOS 26 or newer. The server sends only the sound, and macOS writes down the words on your Mac; the sound never goes to Google. The first time, macOS downloads the language. Cove shows how much is loaded and which minute it listens to; a whole film takes a while. It then listens a second time, in short pieces, where it heard nothing.",
                                  "Translating needs a Gemini key (Settings → Subtitles → Repair). Google gets the lines, the title, the plot and the names of the characters, never the times. Names are not translated. Lines from the sound are also checked: Gemini first corrects words that were misheard, then translates, and Cove asks again for lines that lost a name, have a misspelled word or don't belong to their place.",
                                  "Also save the English subtitle (on at first, only for the sound): keeps the English lines as their own file, in the language that is spoken. For another language Cove then starts from that file and doesn't have to listen again.",
                                  "You see every line before anything is saved. Save adds a new file next to the video, with a short line that says it was made with AI; your other files stay.",
                                  "It runs in the background, one title after the other, and you can close the window. When today's free limit of Gemini's better models is used up, Cove stops and tells you when it starts again. Click Create then: Cove goes on from there, as long as it stays open. Use the smaller model goes on at once, with more mistakes. A subtitle with many lines left in the original language isn't offered; Try again asks only for those lines.",
                                  "Music, shouting and several people talking at once lose lines. Clear speech works best. Lines that are only a sound (\"Huh?\") and song lyrics are left out."]),
                        .place("A movie's or episode's page → ⋯ → Subtitles… → Create subtitles"),
                    ]),
                    HelpSection(heading: "Subtitles on Emby", blocks: [
                        .text("Emby has no way to upload a subtitle, so Cove can't save one to an Emby server by itself."),
                        .bullets(["Save as separate file and Create subtitles aren't available on Emby. They say \"Needs Jellyfin\".",
                                  "Repair… and Sync… on a file under \"Other files on the server\" aren't available either.",
                                  "What works on Emby: seeing the subtitle files and the subtitles inside the video, and deleting files (admins).",
                                  "With Bazarr connected, you can repair, sync, translate and download subtitles for the films and shows Bazarr knows, also on Emby."]),
                    ]),
                    HelpSection(heading: "Limits of server Repair", blocks: [
                        .bullets(["Works only on Jellyfin (10.8 or newer). Emby has no way to upload a subtitle, so on Emby use Bazarr (the row says \"Needs Jellyfin\").",
                                  "Needs an admin account (or a user allowed to manage subtitles; deleting the old file needs an admin). Other accounts see \"Admins only\".",
                                  "Only text subtitles (SRT, ASS/SSA, VTT) can be repaired, not picture subtitles (PGS/VobSub) (\"Picture subtitles can't be repaired\"). A text subtitle inside the video: use Save as separate file first, then repair that file. ASS/SSA/VTT files are saved back as SRT, so their styling is lost.",
                                  "Other languages get only the automatic fixes (broken characters, UTF-8); the diacritics step is for Romanian.",
                                  "Sync Bazarr now only helps once nexcrate has sent the film to Bazarr."]),
                    ]),
                  ]),
        HelpTopic(id: "server-alerts", group: .admin, title: "Server alerts", symbol: "exclamationmark.triangle",
                  intro: "Cove can warn you about the server you are signed in to. It checks every 5 minutes while Cove is open.",
                  sections: [
                    HelpSection(heading: "What can trigger an alert", blocks: [
                        .bullets(["Server restart needed",
                                  "Server restarting / unreachable / back online",
                                  "Server update available",
                                  "Plugin updates available",
                                  "Scheduled task failed",
                                  "Failed sign-in attempts",
                                  "Library scan finished"]),
                        .text("Turn each one on or off. Clicking an alert opens Manage server."),
                        .place("Settings → General → Advanced → Server alerts (admins)"),
                    ]),
                  ]),
        HelpTopic(id: "watch-history", group: .watching, title: "Watch history", symbol: "clock.arrow.circlepath",
                  intro: "On a movie or episode page, \u{201C}✓ Watched 3×\u{201D} in the row of facts under the title (year, rating, length, quality) shows how often you watched it. On a show's page it reads \u{201C}34 of 52 episodes watched\u{201D}.",
                  sections: [
                    HelpSection(heading: "The history panel", blocks: [
                        .bullets(["Click the label once to open the panel below it with every viewing, date and time, newest first. Click again to close it.",
                                  "With Trakt connected, a Trakt | Emby switch (Jellyfin on Jellyfin servers) at the top shows one source at a time. It starts on Trakt and remembers your last choice.",
                                  "The label's count follows the chosen source: your Trakt plays, or the server's play count. Without Trakt only the server is shown.",
                                  "On Jellyfin the count and the list show real viewings: plays of one title that follow each other within 6 hours count as one viewing once they add up to at least 70% of its length (20 minutes when the length is unknown), dated when you stopped watching. Short starts that were abandoned don't count. When the number of viewings isn't known (marked watched by hand, or no Playback Reporting), the label just reads \u{201C}✓ Watched\u{201D}.",
                                  "Admins with the Playback Reporting plugin see every play; otherwise the server only knows the last viewing.",
                                  "Admins can switch on All users to see everyone's plays with their names."]),
                        .place("A title's page → ✓ Watched label"),
                    ]),
                    HelpSection(heading: "Removing plays", blocks: [
                        .bullets(["In the Trakt view, the trash button removes one play from your Trakt history (after a confirmation). Server plays can't be removed.",
                                  "In the Emby view, Mark as unwatched (on a show: Mark whole show as unwatched) clears the server's watched mark and progress. The history stays, and Trakt plays aren't removed."]),
                    ]),
                  ]),
        HelpTopic(id: "watch-activity", group: .admin, title: "Watch activity", symbol: "eye",
                  intro: "On a title's page, the 👁 pill shows how many of the server's users watched it, for example \u{201C}3/10 watched\u{201D}.",
                  sections: [
                    HelpSection(heading: "Details", blocks: [
                        .bullets(["Click the pill to see each user: watched, how far they got, or Not started.",
                                  "It also shows the date added and when it was last played, and by whom.",
                                  "On Jellyfin, \u{201C}Watched 2×\u{201D} counts real viewings of a film or episode, from Playback Reporting: starts less than 6 hours apart are one viewing, and it counts from 70% of the running time. Resumes and short tests don't add up. Without a real viewing, or for a whole show, there is no number.",
                                  "Last active (in Manage server → Users and Activity → Users) shows when each account last used the server."]),
                        .place("A title's page → 👁 pill"),
                    ]),
                  ]),
    ]
}
