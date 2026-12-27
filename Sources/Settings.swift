import SwiftUI
import AppKit
import UniformTypeIdentifiers

/// App settings: one glass window with a sidebar of 7 tabs (search on top, version at the bottom) and the
/// selected tab's cards in a centred column. Values live in UserDefaults (the same keys the rest of the app reads).
/// The tabs' content: Sources/Settings/*.swift (one file per tab); tabs, search index and jump: SettingsModel /
/// SettingsIndex.
struct SettingsView: View {
    @EnvironmentObject var emby: Emby
    @AppStorage("accent") private var accentName = "red"
    @State private var sidebarOpen = false
    typealias W = Glass3DTokens.Window

    var body: some View {
        GeometryReader { g in
            let wide = g.size.width >= W.settingsSidebarBreak
            HStack(spacing: 0) {
                if wide {
                    SettingsSidebar().frame(width: W.settingsSidebar)
                    Divider()
                }
                SettingsContent(showToggle: !wide, sidebarOpen: $sidebarOpen)
            }
            .overlay(alignment: .topLeading) {
                if !wide && sidebarOpen {
                    SettingsSidebar(onPick: { sidebarOpen = false })
                        .frame(width: W.settingsSidebar).frame(maxHeight: .infinity)
                        .elevation(3, radius: Glass3DTokens.Radius.panel)
                        .transition(.move(edge: .leading).combined(with: .opacity))
                }
            }
            .onChange(of: wide) { _, w in if w { sidebarOpen = false } }
        }
        .tint(Theme.accent(accentName))     // switches, menus and links inside Settings too
        // Fill the whole window; no opaque background: the content sits straight on the window's glass
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .ignoresSafeArea(.container, edges: .top)
    }
}

/// The right pane: the tab header and the tab's cards in a centred column, scrolled to a search hit.
private struct SettingsContent: View {
    let showToggle: Bool
    @Binding var sidebarOpen: Bool
    @ObservedObject private var nav = SettingsNav.shared

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    // The very top of the content, above the header's padding: a new tab scrolls here
                    Color.clear.frame(height: 0).id(SidebarScroll.topID)
                    VStack(alignment: .leading, spacing: 0) {
                        HStack(spacing: Glass3DTokens.Space.m) {
                            if showToggle {
                                Button { withAnimation(Glass3DTokens.Motion.standard) { sidebarOpen.toggle() } } label: {
                                    Image(systemName: "sidebar.left")
                                }
                                .buttonStyle(HoverButton(backing: true)).help("Show the tabs and search")
                            }
                            SettingsTabHeader(tab: nav.tab)
                        }
                        .id("settings-top")
                        .padding(.bottom, Glass3DTokens.Space.m)
                        SettingsTabBody(tab: nav.tab)
                    }
                    .frame(maxWidth: Glass3DTokens.Window.settingsContent, alignment: .leading)
                    .padding(.horizontal, Glass3DTokens.Space.xl)
                    .padding(.top, Glass3DTokens.Space.xxl + Glass3DTokens.Space.m)   // clear of the traffic lights
                    .padding(.bottom, Glass3DTokens.Space.xxl)
                    .frame(maxWidth: .infinity)
                }
            }
            .id(nav.tab)   // a new tab gets a fresh scroll view, which starts at the top
            .onChange(of: nav.tab) { _, _ in proxy.scrollTo(SidebarScroll.topID, anchor: .top) }
            .onChange(of: nav.scrollTick) { _, _ in
                guard let t = nav.scrollTarget else { return }
                if t == SidebarScroll.topID { proxy.scrollTo(t, anchor: .top); return }
                withAnimation(Glass3DTokens.Motion.standard) { proxy.scrollTo(t, anchor: .center) }
            }
        }
    }
}

/// The selected tab's cards.
private struct SettingsTabBody: View {
    let tab: SettingsTab
    var body: some View {
        switch tab {
        case .general: GeneralTab()
        case .homeLibraries: HomeLibrariesTab()
        case .playback: PlaybackTab()
        case .subtitles: SubtitlesTab()
        case .servers: ServersTab()
        case .integrations: IntegrationsTab()
        case .maintenance: MaintenanceTab()
        }
    }
}

/// The Settings window's content, with what the main window's scene injects (Background follows the setting live).
struct SettingsWindowRoot: View {
    let emby: Emby
    @AppStorage("bg") private var bgName = "black"
    var body: some View {
        SettingsView().environmentObject(emby).environment(\.appBG, Theme.bg(bgName))
            .frame(minWidth: Glass3DTokens.Window.settingsMinWidth, maxWidth: .infinity,
                   minHeight: Glass3DTokens.Window.settingsMinHeight, maxHeight: .infinity)
            .dropdownLayer()   // the glass dropdowns open over the whole window
            .preferredColorScheme(.dark).focusEffectDisabled()
    }
}

/// Settings in their own window with the traffic lights (one at a time; opening again brings it to the front).
/// Resizable (default 900 × 680, at least 760 × 520); its size and place are remembered ("CoveSettings"), the
/// last tab too (SettingsNav). Every setting applies as soon as it's changed; closing (red button, Esc or ⌘W)
/// saves the library choices and reloads the pages, as Done did.
@MainActor
final class SettingsWindow: NSObject, NSWindowDelegate {
    static let shared = SettingsWindow()
    static let frameName = "CoveSettings"
    private var window: NSWindow?
    private var onClose: () -> Void = {}
    private weak var emby: Emby?

    static func show(emby: Emby, onClose: @escaping () -> Void) { shared.show(emby: emby, onClose: onClose) }
    /// Opens Settings at a row (search anchor, SettingsIndex) — the same as `SettingsLink.open`.
    static func show(emby: Emby, target: String?, onClose: @escaping () -> Void) {
        SettingsNav.shared.pending = target
        shared.show(emby: emby, onClose: onClose)
    }
    /// Closes the window (runs the close work); used before quitting for an update.
    static func close() { shared.window?.close() }

    private func show(emby: Emby, onClose: @escaping () -> Void) {
        self.emby = emby
        self.onClose = onClose
        if window == nil {
            let W = Glass3DTokens.Window.self
            let size = NSSize(width: W.settingsWidth, height: W.settingsHeight)
            let host = NSHostingView(rootView: SettingsWindowRoot(emby: emby))
            host.sizingOptions = []   // the window drives the size; never let SwiftUI layout resize the window
            let w = PanelWindow(contentRect: NSRect(origin: .zero, size: size),
                                styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                                backing: .buffered, defer: false)
            w.title = "Settings"
            w.isReleasedWhenClosed = false
            CoveWindowLook.applyGlass(w, content: host, size: size)   // see-through glass like the update alert
            w.contentMinSize = NSSize(width: W.settingsMinWidth, height: W.settingsMinHeight)
            // The remembered size and place, else centred at the default size
            if !w.setFrameUsingName(Self.frameName) { w.center() }
            w.setFrameAutosaveName(Self.frameName)
            w.delegate = self
            window = w
        }
        guard let w = window else { return }
        NSApp.activate(ignoringOtherApps: true)
        w.makeKeyAndOrderFront(nil)
        if let p = SettingsNav.shared.pending {
            SettingsNav.shared.pending = nil
            SettingsNav.shared.jump(anchor: p)
        }
    }

    func windowWillClose(_ notification: Notification) {
        emby?.saveLibs()
        onClose()
    }
}

// MARK: - Building blocks

/// Width of the label column of a row (the label and its grey hint), shared by every row so controls line up.
let prefLabelW: CGFloat = 200

/// A card of related rows: a small-caps title inside a rounded glass card (System Settings style).
/// `anchor` makes the whole card a search target; `status` adds a Connected / Not set up dot to the title.
struct PrefSection<C: View>: View {
    var title: String? = nil
    var last = false
    var anchor: String? = nil
    var status: Bool? = nil
    @ViewBuilder var content: C
    var body: some View {
        let card = VStack(alignment: .leading, spacing: Glass3DTokens.Space.m) {
            if let title {
                HStack(spacing: Glass3DTokens.Space.s) {
                    Text(title.uppercased()).coveFont(size: 11, weight: .semibold).foregroundColor(Glass3DTokens.Grey.secondary)
                    if let status { PrefStatusDot(on: status) }
                }
            }
            content
        }
        // Buttons without a style of their own (Clear, Save…, Connect…) get the shared secondary button
        .buttonStyle(GlassButtonStyle(.secondary))
        .padding(.vertical, Glass3DTokens.Space.m).padding(.horizontal, Glass3DTokens.Space.l)
        .frame(maxWidth: .infinity, alignment: .leading)
        // The shared GlassCard surface (elevation 2), with the panel radius
        .elevation(2, radius: Glass3DTokens.Radius.panel)
        .padding(.vertical, Glass3DTokens.Space.s)
        if let anchor { card.settingsAnchor(anchor) } else { card }
    }
}

/// "● Connected" / "● Not set up" after an integration card's title.
struct PrefStatusDot: View {
    let on: Bool
    var body: some View {
        HStack(spacing: Glass3DTokens.Space.xs) {
            Circle().fill(on ? Glass3DTokens.Status.success : Glass3DTokens.Grey.tertiary).frame(width: 7, height: 7)
            Text(on ? "Connected" : "Not set up").coveFont(size: 10).foregroundColor(Glass3DTokens.Grey.secondary)
        }
    }
}

/// One setting on one line: the label (and an optional one-line grey hint under it) on the left, the control on
/// the right. Without a label the control starts at the left edge (toggles with their own text, tables).
struct PrefRow<C: View>: View {
    var label: String = ""
    var hint: String? = nil
    @ViewBuilder var control: C
    var body: some View {
        if label.isEmpty && hint == nil {
            HStack(spacing: Glass3DTokens.Space.m) { control; Spacer(minLength: 0) }
        } else {
            HStack(alignment: .center, spacing: Glass3DTokens.Space.m) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(label).foregroundColor(.white).glassReadable()
                    if let hint {
                        Text(hint).coveFont(size: 11).foregroundColor(Glass3DTokens.Grey.secondary).lineLimit(1)
                    }
                }
                .frame(minWidth: 0, maxWidth: prefLabelW, alignment: .leading)
                Spacer(minLength: 0)
                control
            }
        }
    }
}

/// Grey help text under a row (short; the long explanations are in Help).
struct PrefNote: View {
    let text: String
    init(_ t: String) { text = t }
    var body: some View {
        Text(text).coveFont(size: 11).foregroundColor(Glass3DTokens.Grey.secondary)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

@MainActor
func menuPicker<T: Hashable>(_ sel: Binding<T>, _ opts: [(T, String)]) -> some View {
    SettingsMenuPicker(sel: sel, opts: opts)
}

/// A Settings choice: Cove's glass dropdown.
struct SettingsMenuPicker<T: Hashable>: View {
    let sel: Binding<T>
    let opts: [(T, String)]
    var body: some View { GlassPicker(selection: sel, options: opts) }
}

/// The languages offered for audio and subtitles (Playback → Audio language, Subtitles → Language, the episode
/// subtitle menu); AudioLanguage.swift maps each to its codes.
enum SeriesSettings {
    static let languages = ["English", "Romanian", "Spanish", "French", "German", "Italian", "Portuguese",
                            "Dutch", "Hungarian", "Polish", "Russian", "Turkish", "Greek", "Swedish",
                            "Norwegian", "Danish", "Finnish", "Czech", "Arabic", "Hebrew", "Japanese",
                            "Korean", "Chinese"]
}

// MARK: - Settings file (Maintenance → Backup & Reset)

/// Preferences that are app state rather than settings: saved servers and sign-ins, the device id, which
/// servers are Jellyfin (they contain server addresses) and one-time migration flags. Reset keeps them, and
/// settings files never contain them.
enum InternalPrefs {
    /// Every sealed secret (SealedPrefs) and the connection it belongs to: server and user sign-ins, Trakt,
    /// nexcrate, Nexview, Bazarr, and the seed of the sealing key. Never saved to a settings file, never
    /// overwritten by Load, never removed by Reset.
    static let secretKeys: Set<String> = ["serverTokens", "serverUserTokens",
                                          "traktClientId", "traktAccess", "traktRefresh", "traktExpires", "traktUser",
                                          "nexcrateKey", "nexcrateAddress", "nexcrateScopes",
                                          "nexviewToken", "nexviewAddress",
                                          "bazarrApiKey", "bazarrAddress", "geminiApiKey",
                                          "sealedSeed"]
    static let keys: Set<String> = Set(["server", "token", "uid", "servers", "did", "importedEmbyFlix",
                                        "imageCacheTokenFree", "imageCacheNoHeaders", NewMediaStore.key,
                                        NavOrder.legacyServersKey, NavOrder.legacyActiveKey, NavOrder.lastServerKey])
                                    .union(secretKeys).union(KeychainTrialLeftovers.keys).union([KeychainVault.modeKey])
    static let prefixes = ["jellyfin-"]
    static func contains(_ key: String) -> Bool { keys.contains(key) || prefixes.contains { key.hasPrefix($0) } }
}

/// Save / Load / Reset of the settings, on any defaults (tests use their own suite). Nothing in InternalPrefs is
/// ever written to the file, overwritten from it or removed.
enum SettingsBackup {
    /// What goes into the settings file: the app's own preferences without servers, sign-ins and keys.
    static func exportable(_ domain: [String: Any]) -> [String: Any] {
        domain.filter { !InternalPrefs.contains($0.key) }
    }

    /// Replaces the current settings (`current` = the app's own domain) with a file's; sign-ins and keys stay.
    static func load(_ loaded: [String: Any], into d: UserDefaults, current: [String: Any]) {
        for key in current.keys where !InternalPrefs.contains(key) { d.removeObject(forKey: key) }
        for (key, value) in loaded where !InternalPrefs.contains(key) { d.set(value, forKey: key) }
    }

    /// Back to defaults; sign-ins and keys stay.
    static func reset(_ d: UserDefaults) {
        for key in d.dictionaryRepresentation().keys where !InternalPrefs.contains(key) { d.removeObject(forKey: key) }
    }
}

// MARK: - Library defaults

/// Per-library view defaults, stored in the same "lf-<id>" dictionary the library page uses.
struct LibraryDefaults {
    let id: String
    var key: String { "lf-" + id }
    func get(_ k: String, _ def: String) -> String {
        (UserDefaults.standard.dictionary(forKey: key)?[k] as? String) ?? def
    }
    func set(_ k: String, _ v: Any) {
        var d = UserDefaults.standard.dictionary(forKey: key) ?? [:]
        d[k] = v
        if k == "sort" { d["desc"] = (v as? String) != "name" }
        UserDefaults.standard.set(d, forKey: key)
    }
}
