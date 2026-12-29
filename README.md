# Cove

A native macOS client for [Emby](https://emby.media) and [Jellyfin](https://jellyfin.org), written in SwiftUI.

**[Download the latest release](https://github.com/J0n4e/cove/releases/latest)**: for Macs with Apple Silicon (M1 or later), macOS 14 or later. Intel Macs are not supported.

## Install

1. Download `Cove.zip` from [Releases](https://github.com/J0n4e/cove/releases/latest) and unzip it.
2. Move **Cove.app** to **Applications**.
3. The first time, right-click the app and choose **Open** (or try to open it, then go to **System Settings → Privacy & Security** and click **Open Anyway**). Cove is self-signed, not notarized by Apple, so macOS asks once.

**Coming from EmbyFlix?** Cove is the new name of EmbyFlix and a separate download. The first time Cove opens it copies your EmbyFlix settings, saved servers and sign-in. You can delete EmbyFlix afterwards.

### Updates
Cove keeps itself up to date. It checks at launch and shows a **Software Update** window with the release notes (**Install and Restart**, **Later** or **Skip This Version**); you can also use **Check for Updates…** in the Cove menu or the profile menu. Every update is signed and verified before it is installed. After an update, **What's New** shows the notes once.

**Beta versions:** turn on **Settings → Maintenance → Updates → Get beta versions** to get new versions first (published as GitHub pre-releases). Betas may have rough edges. Turning it off never downgrades you; you move to the next official release when it comes out. Official releases come out about once a week.

## Requirements

- A Mac with Apple Silicon, **macOS 14 or later**. Liquid Glass needs **macOS 26** or later; on older macOS Cove uses its own frosted look.
- An **Emby** or **Jellyfin** server.
- **Watch together** (SyncPlay) needs **Jellyfin 10.8 or later** and an account allowed to use SyncPlay.
- Optional server plugins add features, see [Server plugins that help](#server-plugins-that-help).

## Logs and bug reports

- Something wrong? Turn on **Settings → Maintenance → Advanced → Debug log**, reproduce it, and find the log at `~/Library/Logs/Cove.log`. Leave it off otherwise.
- **Help → Report an Issue…** (also in About) opens a prefilled GitHub bug report. You can attach a cleaned copy of the debug log: tokens, ids, IP addresses, server hosts and e-mail addresses are removed before you see it.
- Or use the [bug report form](https://github.com/J0n4e/cove/issues/new/choose). Security problems go privately, see [SECURITY.md](SECURITY.md).
- **Help → Cove Help** (⌘?) explains every feature offline.

## Features

### Look and navigation
- One look: 3D glass buttons, cards and lists, with Apple's **Liquid Glass** on macOS 26+. **Glass** follows macOS or goes from Clear to Tinted.
- A **top bar** or a **sidebar** (Settings → General). Arrange either one by dragging; drag a tab down to hide it, right-click for Show Hidden and Reset Order. The order is saved per server.
- Your **profile picture** sits top right. Its menu switches server or user, adds a server, changes your picture, and opens Settings, Help, updates and Sign out. Drag the ≡ handle to reorder your servers.
- **Search** with **⌘F**: movies, shows and people.
- **Hover effects**, **fonts** (SF Pro, SF Rounded, SF Pro Expanded, Avenir Next, Futura, New York, Seravek), **text size** and an **accent colour**.
- **Full screen:** F or ⌃⌘F; Esc leaves it.

### Home and Discover
- A full-size **banner** (from your Home rows, newest, random picks or favourites; Cards or Bullets navigation), **Continue Watching**, **Next Up** and rows per library.
- **Recommendations from your taste:** For you, Because you watched…, More with… — learned on this Mac from what you watch.
- **Discover:** Tonight's pick, Continue the story, Because you watched…, More from people you like, with **New suggestions** and **✕ Not interested**.

### Libraries and pages
- **Pages show at once:** Cove keeps the last list of Home and each library on your Mac, shows it right away and updates it in the background.
- Grid or list, sort and filters with an A–Z bar, **Group by Collection**, and **saved views** (save a library's filters and sort as its own tab).
- **Posters:** ♡ (favourite) and ✓ (watched) are buttons; with Trakt connected, ★ shows your rating. The IMDb or TMDB rating and the 🍅 score stand next to the year. Watched posters can be dimmed.
- **Film, series and collection pages:** a plain info line (year, age rating, length, picture quality), one ratings line (IMDb or TMDB, 🍅 and your ★), and **Cast & Crew** in two rows: Director and Writers, then Cast.
- **Series:** a season deck or dropdown, episode cards or a list, **Show all / Hide watched**. Play continues after the episode you watched last.
- **Rewatch** a series or collection from **⋯ → Watch** (marks everything unwatched and starts from the beginning), or mark a whole series or collection watched or unwatched.
- **Actor pages**, **Favorites** and **✓ Watched N×** history (Trakt or server).

### Player
- **Direct play**, **Direct stream** (MKV remuxed, picture and sound copied) or transcode. Surround sound (AC3, EAC3/Atmos) passes through; DTS and TrueHD convert to EAC3 5.1. **Original** quality has no caps.
- **On Jellyfin,** resuming a film or turning on a separate subtitle file keeps the original video, and far jumps land exactly on the right scene.
- **Control bar:** Episodes/Collection · Chapters · Subtitles · Audio · Quality & speed · Watch together · Info · Picture in Picture · Full screen, plus Cast or AirPlay.
- **Subtitles:** external SRT files first, embedded text tracks in the stream when the server provides them, picture subtitles burned in. Offset, size, colour and position in the Subtitles panel. Audio and subtitle choices are remembered per series and per collection.
- **Skip intro**, **Up next** at the credits (or in the last 30 seconds), **Are you still watching?**, Cinema mode, thumbnail previews on the timeline, and a **Playback info** overlay with the play method and why anything is converted.
- Keyboard: Space, ← →, F, E (episodes), C (chapters), I (info), P (picture in picture), Esc. The full list is in Help.

### Play collection
- On a collection page, **Play collection** plays the films one after another. It goes on with the first unwatched film after the last one you watched (hover the button to see which); when none or all are watched it starts with the first film. **⋯ → Play collection from the beginning** always starts with film 1.
- **Resume** continues the film you stopped in, then the rest of the collection.
- **Up next** for the next film appears when the credits start (server credits marker, else near the end). A **Collection** panel in the player jumps between films.
- Works with **Watch together**.

### TV: Chromecast and AirPlay
- **Settings → Playback → Play on a TV with:** Chromecast or AirPlay; one button shows on detail pages and in the player.
- **Chromecast** (Google Cast TVs and devices): the TV streams through this Mac, so it never gets your sign-in. A glass remote controls play, seek, volume, subtitles and the next episode or film. Films too heavy for the TV are converted by the server.
- **AirPlay:** Cove keeps playing and sends picture and sound to the TV, with subtitles, next episode and Play collection unchanged. 4K films go to the TV in 1080p. **Stop AirPlay** in the player continues the film on the Mac at the same position.
- **Best over a network cable:** the film goes through this Mac to the TV, so connect the Mac by cable for smooth playback.

### Watch together (Jellyfin)
- Start or join a group from a title's page or in the player, and choose **Resume** or **From the beginning**. A green dot on Activity shows a group you haven't joined.
- Play in sync: same start on every Mac, shared pause, play and seek, drift correction and rejoin. The group waits for a slow Mac; **Start anyway** appears after a while.
- Series and collections play on for the whole group with a shared countdown. **Play now** from the Jellyfin Dashboard starts an item for everyone.

### Activity
The **Activity** section shows a count of streams playing and has these pages:
- **Now Playing** (every stream as a card; admins can send a message, stop playback or sign out a device), **Notifications** and **Cleanup** (admins: find little-watched titles and delete them).
- A statistics menu: **Overview**, **History**, **Users**, **Graphs**, **Libraries**, **Insights** and **Year in review** (saveable as an image). These need the **Playback Reporting** plugin and an admin account; others see their recently watched items.
- **History** has search, filters (user, type, play method, device, period) and **Export CSV…**.

### Notifications
- New movies and episodes on the server you are signed in to, per library, as macOS banners or an in-app toast, with pictures. Several episodes or movies arrive as one notification.
- Admins can also get **server alerts**: restart needed, server offline and back, updates, failed tasks and failed sign-ins.

### Manage server (admins)
- From the profile menu or with **⌘.**: Overview (update, restart, shut down), Users, Libraries, **Subtitles** (finds Romanian subtitle files that need a repair), Tasks, Devices, Plugins, Logs and **Trash**.
- **Library options:** metadata and image sources, their order, and common settings per library.
- On titles, the **⋯** menu has Refresh metadata, Identify, Edit images, **Edit metadata** and **Delete**. With [nexcrate](https://github.com/DerKezorm/nexcrate) connected, a delete also removes the download, and it can be undone for 7 days from Trash.

### Integrations (Settings → Integrations)
- **Trakt:** ratings, watch history and optional scrobbling of what you watch in Cove.
- **Bazarr** (admins): a title's subtitles and missing languages, manual search, download, sync, translate and delete, with live updates. **Sync** works with Bazarr or with Cove, which compares the times with another subtitle of the video and shows a preview. **Add .ro** (or another language code) fixes subtitle files without a language in the name.
- **Subtitle Repair** (admins): fixes broken characters and missing Romanian diacritics (built-in word list or Gemini) in the background, with a review list and Undo. On Jellyfin it also works for films Bazarr doesn't know, and **Save as separate file** turns a text subtitle inside the video into an .srt file you can repair.
- **Ratings** (admins): a weekly refresh for films added in the last 60 days.
- **nexcrate:** deleting media together with its downloads.

### Settings (⌘,)
Seven tabs in a glass window with a search field: **General**, **Home & Libraries**, **Playback**, **Subtitles**, **Servers**, **Integrations** and **Maintenance** (updates, storage, backup and reset).

### Security and privacy
- Signed updates (Ed25519), installed only when the signature and Cove's own certificate check out, and only from GitHub.
- Sign-ins are sealed on your Mac, or optionally kept in the **Keychain** (Settings → Servers → Sign-in security). Sign-out also ends the sign-in on the server; **Sign out old Cove sign-ins** cleans up old ones.
- https first, a warning before sending a password over plain http outside your home network, and TVs never receive your sign-in token.
- Settings files you save never contain sign-ins or keys.

## Server plugins that help

Cove works without them, but these optional server plugins add features:
- **Playback Reporting**: the Overview, History and Users tabs in Activity. Emby: [faush01/playback_reporting](https://github.com/faush01/playback_reporting); Jellyfin: [jellyfin-plugin-playbackreporting](https://github.com/jellyfin/jellyfin-plugin-playbackreporting).
- **TheIntroDB** or **EmbyCredits** (Emby): intro and credits markers, used for intro skipping and the Up next card in Play collection. [TheIntroDB/emby-plugin](https://github.com/TheIntroDB/emby-plugin), [yocksers/EmbyCredits](https://github.com/yocksers/EmbyCredits).
- **Intro Skipper** (Jellyfin): intro and credits (Outro) segments. [intro-skipper/intro-skipper](https://github.com/intro-skipper/intro-skipper).

## Cove Helper (optional Emby server plugin)

[**Cove Helper**](https://github.com/J0n4e/cove-helper) is a small Emby server plugin that makes Cove work better on Emby:

- **Pause Keeper** – keeps paused sessions alive, so the server doesn't report them as stopped, and can optionally stop the player after a long pause.
- **Resume Keeper** – keeps short resume points that Emby drops below its minimum resume percentage, on every device.
- **Subtitle Watcher** – new subtitle files are picked up automatically.
- **New Items** – instant notifications for new movies and episodes, one per item even when it is in several libraries.
- **Self-updating**, with opt-in beta versions.

Manage it from Cove: **Manage server → Cove Helper** tab (admins) – live status, all settings, **Check for updates** and **Restart Emby**. Manage server → Overview shows a summary card.

Without Cove Helper:

- Cove saves resume points locally.
- Admin menu → **Look for new subtitles**.
- Cove checks for new items every 10 minutes.
- Everything else works the same.

Install: copy `CoveHelper.dll` (from the [releases](https://github.com/J0n4e/cove-helper/releases)) into the Emby server's `plugins` folder and restart Emby.

## Build from source

Requires macOS 14+ and Xcode 26 (Swift 6).

```sh
swift run                         # run in development
swift test                        # unit tests
./make-app.sh                     # build dist/Cove.app (Apple Silicon, ad-hoc signed)
VERSION=v1.21.0 ./make-app.sh     # set the version shown in the app (default: latest git tag)
```

## Development and releases

- Work goes to the **`Development`** branch through pull requests; CI runs the tests, a build and a launch test on every PR.
- **Betas** (`vX.Y.Z-beta.N`) are tagged on `Development` and published as pre-releases for **Get beta versions**.
- **Releases** (`vX.Y.Z`) are tagged on `main` after `Development` is merged into it. The **Build Cove.app** workflow builds and tests without secrets, then a separate job signs the app and the update (Ed25519), attests the build and creates a draft release. The updater installs only published releases whose signature verifies. See [RELEASING.md](RELEASING.md) and [SECURITY.md](SECURITY.md).

## License

See [LICENSE](LICENSE).

Jellyfin logo © Jellyfin contributors, CC BY-SA 4.0; Emby is a trademark of Emby LLC, used to identify the server.
