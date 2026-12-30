import AppKit
import SwiftUI

/// The ⋯ button at the end of a detail page's button row (after ♡). Series and collections: everyone gets the
/// Watch section (Rewatch …, Glass3DRewatch.swift); admins also get the Admin list: Refresh metadata…, Identify… (movies/shows), Edit images…, Open in web dashboard.
struct ItemAdminButton: View {
    let item: Item
    /// Called after a change, so the page reloads (new pictures, new metadata).
    var onChange: () -> Void = {}
    /// A collection's children in page order (the first film names the Rewatch row's tooltip)
    var firstFilms: [Item] = []
    @EnvironmentObject var emby: Emby
    @ObservedObject private var profile = ProfileModel.shared
    @ObservedObject private var bazarr = BazarrConnection.shared
    @Environment(\.dismiss) private var dismissPage

    var body: some View {
        let actions = ItemAdminAPI.detailMenu(type: item.`Type`, admin: profile.admin, bazarr: bazarr.configured)
        // Delete… last, set apart under its own header (DeleteEverywhere*.swift)
        let canDelete = NexcrateAPI.canDelete(type: item.`Type`, admin: profile.admin)
        // Watch (series / collections, every user): Rewatch series… / collection… (full name as tooltip) and the whole-show marks, at the top
        let watch = Rewatch.entries(type: item.`Type`)
        if !actions.isEmpty || !watch.isEmpty {
            GlassListButton(list: {
                let films = emby.boxFilms[item.id]?.count
                let m = ItemMoreMenu.layout(watch: watch.map { Rewatch.title($0, type: item.`Type`, name: item.Name, filmCount: films) },
                                            admin: actions.map { ItemAdminAPI.menuTitle($0, bazarr: bazarr.configured) }, delete: canDelete)
                return (m.options, [], m.headers, { i in
                    switch m.target(i) {
                    case .watch(let k): RewatchActions.run(watch[k], item: item, emby: emby)
                    case .admin(let k): ItemAdminWindows.run(actions[k], item: item, emby: emby, onChange: onChange)
                    case .delete: DeleteEverywhereWindow.open(item, emby: emby)
                    case .header: break
                    }
                })
            }, tips: {
                let first = item.isBox ? CollectionWatched.films(firstFilms).first?.Name : nil
                let tips = watch.map { Rewatch.tip($0, type: item.`Type`, name: item.Name, firstFilm: first) }
                return ItemMoreMenu.tips(watch: tips)
            }) {
                MoreGlyph(label: actions.isEmpty ? "More" : "Admin")
                    .classicGlassPill(size: 44).glass3DRoundOutline()
            }
            .helpLabel(actions.isEmpty ? "More" : "More and admin tools")
            .padding(.leading, Glass3DTokens.Space.xs)
            // This page's item was deleted: back to where it was opened from (episode → season / series)
            .onReceive(DeletedItems.shared.deleted) { ids in if ids.contains(item.id) { dismissPage() } }
            .onAppear { if item.isBox { emby.ensureCollectionWatched(item) } }
            // Bazarr's live changes reload this page while it is open (BazarrLive.swift)
            .modifier(BazarrPageWatch(item: item, onChange: onChange))
        }
    }
}

/// The detail ⋯ menu's rows: Watch (everyone, series / collections), Admin, Danger zone. Pure, tested.
enum ItemMoreMenu {
    enum Target: Equatable { case watch(Int), admin(Int), delete, header }

    struct Layout {
        let options: [String]
        let headers: Set<Int>
        let targets: [Target]
        func target(_ i: Int) -> Target { targets.indices.contains(i) ? targets[i] : .header }
    }

    static func layout(watch: [String], admin: [String], delete: Bool) -> Layout {
        var o: [String] = [], h: Set<Int> = [], t: [Target] = []
        func section(_ title: String, _ rows: [String], _ make: (Int) -> Target) {
            guard !rows.isEmpty else { return }
            h.insert(o.count); o.append(title); t.append(.header)
            for (k, r) in rows.enumerated() { o.append(r); t.append(make(k)) }
        }
        section(Rewatch.header, watch) { .watch($0) }
        section("Admin", admin) { .admin($0) }
        if delete { section("Danger zone", ["Delete\u{2026}"]) { _ in .delete } }
        return Layout(options: o, headers: h, targets: t)
    }

    /// Row tooltips for the Watch section (index in the list → text). Watch is always first, under its header at 0.
    static func tips(watch: [String?]) -> [Int: String] {
        var r: [Int: String] = [:]
        for (k, t) in watch.enumerated() { if let t, !t.isEmpty { r[k + 1] = t } }
        return r
    }
}

/// The admin ⋯ button at the top right of a library page: Items without poster / backdrop.
struct ItemAdminLibraryButton: View {
    let lib: LibPref
    @EnvironmentObject var emby: Emby
    @ObservedObject private var profile = ProfileModel.shared

    var body: some View {
        let actions = ItemAdminAPI.libraryMenu(kind: lib.kind, admin: profile.admin)
        if !actions.isEmpty {
            GlassListButton(list: {
                (["Admin"] + actions.map(\.title), [], [0], { i in
                    guard i >= 1, i <= actions.count else { return }
                    ItemAdminWindows.missing(actions[i - 1] == .missingPosters ? .poster : .backdrop, lib: lib, emby: emby)
                })
            }) {
                MoreGlyph(label: "Admin")
                    .classicGlassPill(size: 44).glass3DRoundOutline()
            }
            .helpLabel("Admin tools")
        }
    }
}

/// The admin tools' glass windows (same look as Settings / Change picture: fixed size, Esc and ⌘W close).
@MainActor
enum ItemAdminWindows {
    private static var windows: [String: NSWindow] = [:]

    /// `fitsContent`: the window follows its content's measured height afterwards (`fit`), so the SwiftUI view
    /// fills whatever height the window has instead of a fixed one.
    static func show<V: View>(_ id: String, title: String, size wanted: NSSize, emby: Emby, fitsContent: Bool = false, _ view: V) {
        // Already open for this item: bring it to the front (keeps its edits; never a second copy)
        if let w = windows[id], w.isVisible { NSApp.activate(ignoringOtherApps: true); w.makeKeyAndOrderFront(nil); return }
        // Never taller than the screen's free area (owner: the editor's Save row was cut off at the bottom)
        let free = (NSApp.keyWindow?.screen ?? NSScreen.main)?.visibleFrame.height ?? wanted.height
        let size = NSSize(width: wanted.width, height: min(wanted.height, free - 60))
        let accent = UserDefaults.standard.string(forKey: "accent") ?? "red"
        let host = NSHostingView(rootView: view.environmentObject(emby).tint(Theme.accent(accent))
            .preferredColorScheme(.dark).focusEffectDisabled()   // no blue macOS focus ring (as the main window)
            .frame(width: size.width, height: fitsContent ? nil : size.height)
            .frame(maxHeight: fitsContent ? .infinity : nil, alignment: .top))
        host.sizingOptions = []
        let w = PanelWindow(contentRect: NSRect(origin: .zero, size: size),
                            styleMask: [.titled, .closable, .fullSizeContentView], backing: .buffered, defer: false)
        w.title = title
        w.isReleasedWhenClosed = false
        w.standardWindowButton(.miniaturizeButton)?.isHidden = true
        w.standardWindowButton(.zoomButton)?.isHidden = true
        CoveWindowLook.applyGlass(w, content: host, size: size)
        windows[id] = w
        if let h = pendingFit.removeValue(forKey: id) { fit(id, contentHeight: h, animate: false) }   // measured before it showed
        NSApp.activate(ignoringOtherApps: true)
        w.center()
        w.makeKeyAndOrderFront(nil)
    }

    static func close(_ id: String) { windows[id]?.close() }

    private static var pendingFit: [String: CGFloat] = [:]

    /// Sizes a `fitsContent` window to its content's measured height (clamped to the screen's free area),
    /// growing AND shrinking; the top edge stays put. Before the window exists the height waits for `show`.
    static func fit(_ id: String, contentHeight: CGFloat, animate: Bool = true) {
        guard let w = windows[id] else { pendingFit[id] = contentHeight; return }
        let free = (w.screen ?? NSScreen.main)?.visibleFrame.height ?? contentHeight
        // Full-size content view: the titlebar strip sits inside the content and the ScrollView's top safe-area inset
        // isn't in the measured height, so add it (frame minus the layout rect under the titlebar)
        let topInset = max(0, w.frame.height - w.contentLayoutRect.height)
        let target = WindowFit.frameHeight(content: contentHeight, topInset: topInset, screenFree: free)
        let old = w.frame.height
        guard WindowFit.shouldResize(from: old, to: target) else { return }
        var f = w.frame
        f.origin.y += f.height - target
        f.size.height = target
        if let vis = w.screen?.visibleFrame, f.minY < vis.minY { f.origin.y = vis.minY }   // never below the Dock
        w.setFrame(f, display: true, animate: animate && w.isVisible)
        w.invalidateShadow()
    }

    static func run(_ a: ItemAdminAPI.Action, item: Item, emby: Emby, onChange: @escaping () -> Void) {
        switch a {
        case .editMetadata: MetadataEditorWindow.open(item.id, name: item.Name, emby: emby, onChange: onChange)
        case .refresh: refresh(item, emby: emby, onChange: onChange)
        case .subtitles:
            // One click, no window: the scan picks up subtitle files added next to the video and edited / re-synced
            // ones. scanSubtitles waits for the server's scan, forgets Cove's cached cues of the item (and of a
            // show's episodes), reloads an open player's cues; then the page reloads (keeping its picks)
            Task {
                emby.toast = Emby.Toast(text: "Looking for new subtitles…", icon: "captions.bubble")
                let r = await ItemAdminService.scanSubtitles(item, emby: emby)
                if let err = r.error {
                    emby.toast = Emby.Toast(text: err, icon: "exclamationmark.triangle.fill")
                } else {
                    emby.toast = Emby.Toast(text: ItemAdminAPI.subtitleScanMessage(found: r.found, name: item.Name),
                                            icon: "checkmark.circle.fill")
                    onChange()
                }
            }
        case .bazarr:   // Subtitles (Bazarr)… / Subtitles… (no Bazarr: only the server's files, Glass3DSubtitleFiles.swift)
            if BazarrConnection.shared.configured { BazarrWindow.open(item, emby: emby, onChange: onChange) }   // Glass3DBazarrWindow.swift
            else { SubtitleFilesWindow.open(item, emby: emby, onChange: onChange) }
        case .episodeSubtitles: ShowSubtitlesWindow.open(item, emby: emby, onChange: onChange)
        case .identify: identify(item, emby: emby, onChange: onChange)
        case .images: images(item, emby: emby, onChange: onChange)
        case .web: ItemAdminService.openWeb(item.id, emby: emby)
        case .missingPosters, .missingBackdrops: break
        }
    }

    static func refresh(_ item: Item, emby: Emby, onChange: @escaping () -> Void = {}) {
        let id = "admin-refresh-" + item.id
        show(id, title: "Refresh Metadata", size: NSSize(width: 480, height: 470), emby: emby,
             ItemRefreshView(item: item, close: { close(id) }, onChange: onChange))
    }

    static func identify(_ item: Item, emby: Emby, onChange: @escaping () -> Void = {}) {
        let id = "admin-identify-" + item.id
        show(id, title: "Identify", size: NSSize(width: 660, height: 640), emby: emby,
             ItemIdentifyView(item: item, close: { close(id) }, onChange: onChange))
    }

    static func images(_ item: Item, emby: Emby, onChange: @escaping () -> Void = {}) {
        let id = "admin-images-" + item.id
        show(id, title: "Edit Images", size: NSSize(width: 780, height: 660), emby: emby,
             ItemImagesView(item: item, onChange: onChange))
    }

    static func missing(_ kind: ItemAdminAPI.Missing, lib: LibPref, emby: Emby) {
        show("admin-missing-" + kind.rawValue + lib.id, title: kind.title, size: NSSize(width: 760, height: 640), emby: emby,
             ItemMissingView(kind: kind, lib: lib))
    }
}

// MARK: - Shared pieces

/// Title + optional grey line at the top of an admin window (under the transparent title bar).
struct ItemAdminHeader: View {
    let title: String
    var subtitle: String? = nil
    var body: some View {
        VStack(alignment: .leading, spacing: Glass3DTokens.Space.xs) {
            Text(title).cvFont(18, weight: .bold).glassReadable()
            if let subtitle { Text(subtitle).cvFont(12).foregroundColor(.white.opacity(0.7)).lineLimit(1) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.top, Glass3DTokens.Space.page)
    }
}

/// A picture from the server (with Cove's image auth) or from a provider's link, loaded through the image cache.
struct ItemAdminThumb: View {
    let url: URL?
    var placeholder = "photo"
    @State private var image: NSImage?
    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: Glass3DTokens.Radius.thumb).fill(Color.white.opacity(Glass3DTokens.Fill.subtle))
            if let image { Image(nsImage: image).resizable().scaledToFit() }
            else { Image(systemName: placeholder).cvFont(18).foregroundColor(.white.opacity(0.35)) }
        }
        .clipShape(RoundedRectangle(cornerRadius: Glass3DTokens.Radius.thumb))
        .task(id: url) {
            image = nil
            guard let url else { return }
            image = await ImageCache.shared.image(url)
        }
    }
}

/// A dark glass card used by the admin windows' sections and rows.
struct ItemAdminCard: ViewModifier {
    func body(content: Content) -> some View {
        content.glassCard(padding: Glass3DTokens.Space.m, radius: Glass3DTokens.Radius.card)
    }
}
extension View { func itemAdminCard() -> some View { modifier(ItemAdminCard()) } }
