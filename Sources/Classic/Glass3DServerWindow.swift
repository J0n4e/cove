import AppKit
import SwiftUI

/// "Manage server…" (profile menu, admins only): a glass window in the Settings layout — a sidebar with search and
/// one coloured tile per section (Overview, Cove Helper when it can be managed, Users, Libraries, Tasks, Devices,
/// Plugins, Logs; Trash under a divider at the bottom), the server's name and version at the sidebar's foot, and the
/// section's header + cards on the right. One at a time; opening again brings it to the front (a new server → new
/// model). Resizable; its size and place are remembered ("CoveManageServer"), the last section too.
@MainActor
final class ServerAdminWindow: NSObject, NSWindowDelegate {
    static let shared = ServerAdminWindow()
    static let frameName = "CoveManageServer"
    static let size = NSSize(width: Glass3DTokens.Window.manageWidth, height: Glass3DTokens.Window.manageHeight)
    private var window: NSWindow?
    private var server = ""

    static func show(emby: Emby, tab: Int? = nil) {
        if let tab { ServerAdminNav.shared.select(ServerAdmin.Tab.from(stored: tab)) }
        shared.show(emby: emby)
    }
    static func close() { shared.window?.close() }

    private func show(emby: Emby) {
        if window != nil && server != emby.server { window?.close(); window = nil }
        if window == nil {
            server = emby.server
            let title = emby.currentServerName
            let root = ServerAdminRoot(model: ServerAdmin.live(emby), title: title).environmentObject(emby)
            let host = NSHostingView(rootView: root)
            host.sizingOptions = []   // the window drives the size; never let SwiftUI layout resize the window
            let w = PanelWindow(contentRect: NSRect(origin: .zero, size: Self.size),
                                styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                                backing: .buffered, defer: false)
            w.title = title
            w.isReleasedWhenClosed = false
            CoveWindowLook.applyGlass(w, content: host, size: Self.size)
            w.contentMinSize = NSSize(width: Glass3DTokens.Window.manageMinWidth, height: Glass3DTokens.Window.manageMinHeight)
            if !w.setFrameUsingName(Self.frameName) { w.center() }
            w.setFrameAutosaveName(Self.frameName)
            w.delegate = self
            window = w
        }
        guard let w = window else { return }
        NSApp.activate(ignoringOtherApps: true)
        w.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) {
        // Drop the model so its polling stops and the next open starts fresh (the last section is kept)
        window = nil
    }
}

/// The selected section (remembered; a server alert's click opens the window on its section), the search jump
/// (scroll + short highlight). A new section always starts scrolled to the very top.
@MainActor
final class ServerAdminNav: ObservableObject {
    static let shared = ServerAdminNav()
    static let lastTabKey = "serverAdminLastTab"

    @Published var tab = ServerAdmin.Tab.from(stored: UserDefaults.standard.object(forKey: ServerAdminNav.lastTabKey) as? Int).rawValue
    @Published var highlight: String?
    @Published var scrollTarget: String?
    @Published var scrollTick = 0

    func select(_ t: ServerAdmin.Tab) {
        tab = t.rawValue
        UserDefaults.standard.set(t.rawValue, forKey: Self.lastTabKey)
        scrollTarget = SidebarScroll.topID
        scrollTick += 1
    }

    /// Switches section, then scrolls to the card and lights it up for about 1.5 s.
    func jump(_ e: ServerAdminEntry) {
        select(e.tab)
        guard let anchor = e.anchor else { return }
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 250_000_000)   // the section draws first
            self.scrollTarget = anchor
            self.scrollTick += 1
            withAnimation(Glass3DTokens.Motion.standard) { self.highlight = anchor }
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            if self.highlight == anchor { withAnimation(Glass3DTokens.Motion.slow) { self.highlight = nil } }
        }
    }
}

struct ServerAdminRoot: View {
    @StateObject var model: ServerAdmin
    let title: String
    @AppStorage("bg") private var bgName = "black"
    @AppStorage("accent") private var accentName = "red"
    @ObservedObject private var nav = ServerAdminNav.shared
    @EnvironmentObject var emby: Emby

    init(model: ServerAdmin, title: String) {
        _model = StateObject(wrappedValue: model)
        self.title = title
    }

    /// The sections shown (Cove Helper only for a manageable plugin); nav.tab keeps the raw value.
    var tabs: [ServerAdmin.Tab] { ServerAdmin.Tab.visible(kind: model.kind, isAdmin: !model.forbidden, helper: emby.coveHelper) }
    var currentTab: ServerAdmin.Tab {
        let t = ServerAdmin.Tab(rawValue: nav.tab) ?? .overview
        return tabs.contains(t) ? t : .overview
    }

    var body: some View {
        ZStack {
            HStack(spacing: 0) {
                ServerAdminSidebarView(model: model, title: title, tabs: tabs, current: currentTab)
                    .frame(width: Glass3DTokens.Window.settingsSidebar)
                Divider()
                ServerAdminContent(model: model, tab: currentTab)
            }
            if let m = model.message { ServerAdminToast(text: m) { model.message = nil } }
        }
        .animation(Glass3DTokens.Toast.animation, value: model.message)
        .task { await model.checkAdmin() }
        .task { await emby.probeCoveHelper() }   // cached: decides whether the Cove Helper section shows
        .environment(\.appBG, Theme.bg(bgName))
        .tint(Theme.accent(accentName))
        .frame(minWidth: Glass3DTokens.Window.manageMinWidth, maxWidth: .infinity,
               minHeight: Glass3DTokens.Window.manageMinHeight, maxHeight: .infinity)
        .ignoresSafeArea(.container, edges: .top)
        .dropdownLayer()
        .preferredColorScheme(.dark).focusEffectDisabled()
        .keepsWindowOpen(model.power == .restarting || model.power == .shuttingDown)
    }
}

/// The right pane: the section header and the section's cards. Each section is its own view keyed by the section,
/// so picking another one always starts at the very top; a search jump then scrolls to its card.
private struct ServerAdminContent: View {
    @ObservedObject var model: ServerAdmin
    let tab: ServerAdmin.Tab
    @ObservedObject private var nav = ServerAdminNav.shared

    var body: some View {
        ScrollViewReader { proxy in
            VStack(alignment: .leading, spacing: Glass3DTokens.Space.l) {
                SidebarSectionHeader(icon: tab.icon, color: tab.tile, title: tab.title, subtitle: tab.subtitle)
                    .id(SidebarScroll.topID)
                if model.forbidden {
                    ServerAdminNotice(icon: "lock", text: "You need to be an administrator to manage this server.")
                } else {
                    ServerAdminSectionBody(model: model, tab: tab)
                        .id(tab)   // fresh scroll position for every section
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                }
            }
            .padding(.horizontal, Glass3DTokens.Space.xl)
            .padding(.top, Glass3DTokens.Space.xxl + Glass3DTokens.Space.m)   // clear of the traffic lights
            .padding(.bottom, Glass3DTokens.Space.xl)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .onChange(of: nav.scrollTick) { _, _ in
                guard let t = nav.scrollTarget, t != SidebarScroll.topID else { return }
                withAnimation(Glass3DTokens.Motion.standard) { proxy.scrollTo(t, anchor: .center) }
            }
        }
    }
}

/// The selected section's content.
private struct ServerAdminSectionBody: View {
    @ObservedObject var model: ServerAdmin
    let tab: ServerAdmin.Tab
    @EnvironmentObject var emby: Emby

    var body: some View {
        switch tab {
        case .overview: ServerOverviewTab(model: model)
        case .tasks: ServerTasksTab(model: model)
        case .users: ServerUsersTab(admin: model)
        case .libraries: ServerLibrariesTab(admin: model)
        case .devices: ServerDevicesTabHost(admin: model)
        case .plugins: ServerPluginsTab(admin: model)
        case .logs: ServerLogsTab(admin: model)
        case .trash: ServerTrashTab()
        case .subtitles: ServerSubtitlesTab()
        case .coveHelper: ServerCoveHelperTab(admin: model, pluginId: emby.coveHelper?.configPluginId ?? CoveHelperInfo.defaultPluginId)
        }
    }
}

/// The sidebar: "Search server" (⌘F), the sections with coloured tiles (Trash under a divider), or the search
/// results; at the bottom the server's name with an online dot and "<Jellyfin|Emby> <version> · admin".
private struct ServerAdminSidebarView: View {
    @ObservedObject var model: ServerAdmin
    let title: String
    let tabs: [ServerAdmin.Tab]
    let current: ServerAdmin.Tab
    @ObservedObject private var nav = ServerAdminNav.shared
    @ObservedObject private var trash = DeletedItems.shared
    @EnvironmentObject var emby: Emby
    @AppStorage("accent") private var accentName = "red"
    @State private var query = ""
    @State private var sel = 0
    @FocusState private var focused: Bool

    private var accent: Color { Theme.accent(accentName) }
    private var results: [ServerAdminEntry] { ServerAdminIndex.results(query, visible: model.forbidden ? [] : tabs) }
    private var searching: Bool { !query.trimmingCharacters(in: .whitespaces).isEmpty }

    var body: some View {
        VStack(alignment: .leading, spacing: Glass3DTokens.Space.s) {
            SidebarSearchField(placeholder: "Search server", query: $query, focus: $focused,
                               onSubmit: { pick(sel) },
                               onUp: { sel = max(sel - 1, 0) },
                               onDown: { sel = min(sel + 1, max(results.count - 1, 0)) })
                .onChange(of: query) { _, _ in sel = 0 }
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    if searching { resultList } else if !model.forbidden { sectionList }
                }
            }
            .scrollIndicators(.never)
            ServerAdminSidebarFooter(model: model, title: title)
        }
        .padding(.horizontal, Glass3DTokens.Space.m)
        .padding(.top, Glass3DTokens.Space.xxl + Glass3DTokens.Space.l)   // under the traffic lights
        .padding(.bottom, Glass3DTokens.Space.m)
        .background(Color.white.opacity(Glass3DTokens.Fill.subtle).ignoresSafeArea())
        .background {
            Button("") { focused = true }.keyboardShortcut("f", modifiers: .command)
                .opacity(0).frame(width: 0, height: 0)
        }
    }

    @ViewBuilder private var sectionList: some View {
        let g = ServerAdminSidebar.groups(tabs)
        ForEach(g.main) { t in row(t) }
        if !g.bottom.isEmpty {
            Rectangle().fill(Color.white.opacity(Glass3DTokens.Stroke.subtle)).frame(height: 0.5)
                .padding(.vertical, Glass3DTokens.Space.s).padding(.horizontal, Glass3DTokens.Space.s)
            ForEach(g.bottom) { t in row(t) }
        }
    }

    private func row(_ t: ServerAdmin.Tab) -> some View {
        SidebarItemRow(icon: t.icon, color: t.tile, title: t.title, selected: current == t, accent: accent,
                       badge: t == .trash ? ServerTrashTab.badge(emby: emby) : nil) {
            nav.select(t)
        }
    }

    @ViewBuilder private var resultList: some View {
        let list = results
        if list.isEmpty {
            Text("Nothing found").coveFont(size: 12).foregroundColor(Glass3DTokens.Grey.secondary)
                .padding(Glass3DTokens.Space.s)
        }
        ForEach(Array(list.enumerated()), id: \.element.id) { i, e in
            SidebarResultRow(title: e.title, path: e.path, selected: i == sel, accent: accent) { pick(i) }
        }
    }

    private func pick(_ i: Int) {
        let list = results
        guard list.indices.contains(i) else { return }
        nav.jump(list[i])
    }
}

/// "● jellyfin.example.com" + "Jellyfin 10.11 · admin" at the bottom of the sidebar.
private struct ServerAdminSidebarFooter: View {
    @ObservedObject var model: ServerAdmin
    let title: String

    var online: Bool {
        guard model.info != nil else { return false }
        switch model.power {
        case .restarting, .shuttingDown, .shutDown, .timedOut: return false
        default: return true
        }
    }

    var line: String {
        let product = model.info?.product ?? model.kind.product
        let version = model.info?.version ?? ""
        let base = version.isEmpty ? product : product + " " + version
        return model.forbidden ? base : base + " \u{00B7} admin"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            HStack(spacing: Glass3DTokens.Space.xs) {
                Circle().fill(online ? Glass3DTokens.Status.success : Glass3DTokens.Grey.tertiary).frame(width: 7, height: 7)
                Text(title).coveFont(size: 12, weight: .medium).foregroundColor(Glass3DTokens.Grey.primary).lineLimit(1)
            }
            Text(line).coveFont(size: 11).foregroundColor(Glass3DTokens.Grey.tertiary).lineLimit(1)
        }
        .padding(.horizontal, Glass3DTokens.Space.s)
        .help(online ? "The server is online" : "The server isn't answering right now")
    }
}

// MARK: - Building blocks

/// A glass card on the window's glass (the Settings card look): the shared GlassCard.
/// A titled card is a search target in the sidebar (id ServerAdminIndex.anchor(title), accent outline while lit).
/// Form-like cards show a status (dot + text) on the right of the small-caps title, like the Settings forms.
struct ServerAdminCard<C: View>: View {
    var title: String? = nil
    var status: FormStatus? = nil
    @ViewBuilder var content: C
    var body: some View {
        let card = GlassCard(title: nil, padding: Glass3DTokens.Space.l, spacing: Glass3DTokens.Space.s, radius: Glass3DTokens.Radius.panel) {
            if let title {
                HStack(spacing: Glass3DTokens.Space.s) {
                    SectionHeader(title: title, style: .eyebrow)
                    Spacer(minLength: Glass3DTokens.Space.m)
                    if let status { FormStatusLabel(status: status) }
                }
            }
            content
        }
        if let title { card.serverAdminAnchor(ServerAdminIndex.anchor(title)) } else { card }
    }
}

/// The search-jump target in Manage server: an id for ScrollViewReader and the accent outline while highlighted.
struct ServerAdminAnchorMark: ViewModifier {
    let id: String
    @ObservedObject private var nav = ServerAdminNav.shared
    @AppStorage("accent") private var accentName = "red"
    func body(content: Content) -> some View {
        content.id(id).overlay {
            if nav.highlight == id {
                let shape = RoundedRectangle(cornerRadius: Glass3DTokens.Radius.panel, style: .continuous)
                shape.stroke(Theme.accent(accentName), lineWidth: 2)
                    .allowsHitTesting(false)
                    .transition(.opacity)
            }
        }
    }
}

extension View {
    func serverAdminAnchor(_ id: String) -> some View { modifier(ServerAdminAnchorMark(id: id)) }
}

/// One compact row in an admin card: title + grey one-line hint on the left, the control on the right.
struct ServerAdminRow<C: View>: View {
    let title: String
    var hint: String? = nil
    @ViewBuilder var trailing: C
    var body: some View {
        HStack(alignment: .center, spacing: Glass3DTokens.Space.m) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).cvFont(13).foregroundColor(.white).lineLimit(1)
                if let hint { Text(hint).cvFont(11).foregroundColor(Glass3DTokens.Grey.secondary).lineLimit(1) }
            }
            Spacer(minLength: Glass3DTokens.Space.m)
            trailing
        }
        .padding(.vertical, 2)
    }
}

/// The thin line between rows of an admin card.
struct ServerAdminRowDivider: View {
    var body: some View { Rectangle().fill(Color.white.opacity(Glass3DTokens.Stroke.subtle)).frame(height: 0.5) }
}

struct ServerAdminNotice: View {
    let icon: String
    let text: String
    var body: some View {
        VStack(spacing: Glass3DTokens.Space.m) {
            Image(systemName: icon).cvFont(28).foregroundColor(Glass3DTokens.Grey.secondary)
            Text(text).cvFont(14).foregroundColor(Glass3DTokens.Grey.primary).multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

struct ServerAdminToast: View {
    let text: String
    let dismiss: () -> Void
    var body: some View {
        VStack {
            Spacer()
            Text(text).cvFont(13, weight: .semibold)
                .toastStyle(height: nil)   // the shared toast look
                .padding(.bottom, Glass3DTokens.Space.xl)
        }
        .transition(.toast())
        .task {
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            dismiss()
        }
    }
}

struct ServerMetaLine: View {
    let label: String
    let value: String
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: Glass3DTokens.Space.s) {
            Text(label).cvFont(12).foregroundColor(Glass3DTokens.Grey.tertiary).frame(width: 110, alignment: .leading)
            Text(value).cvFont(12).foregroundColor(Glass3DTokens.Grey.secondary).lineLimit(1).truncationMode(.middle)
                .textSelection(.enabled)
        }
    }
}

/// A thin accent progress bar (0…100).
struct ServerProgressBar: View {
    let percent: Double
    var body: some View {
        GeometryReader { g in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.white.opacity(0.15))
                Capsule().fill(.tint).frame(width: max(4, g.size.width * CGFloat(percent / 100)))
            }
        }
        .frame(height: 4)
        .animation(Glass3DTokens.Motion.slow, value: percent)
    }
}
