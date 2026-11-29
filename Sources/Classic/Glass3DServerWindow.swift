import AppKit
import SwiftUI

/// "Manage server…" (profile menu, admins only): a glass window like Settings, titled with the server's name,
/// with the tabs Overview · Tasks. One at a time; opening again brings it to the front (a new server → new model).
@MainActor
final class ServerAdminWindow: NSObject, NSWindowDelegate {
    static let shared = ServerAdminWindow()
    static let size = NSSize(width: 860, height: 620)
    private var window: NSWindow?
    private var server = ""

    static func show(emby: Emby, tab: Int? = nil) {
        if let tab { ServerAdminNav.shared.tab = tab }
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
            host.sizingOptions = []   // fixed size; never let SwiftUI layout drive the window frame
            let w = PanelWindow(contentRect: NSRect(origin: .zero, size: Self.size),
                                styleMask: [.titled, .closable, .miniaturizable, .fullSizeContentView],
                                backing: .buffered, defer: false)
            w.title = title
            w.isReleasedWhenClosed = false
            CoveWindowLook.applyGlass(w, content: host, size: Self.size)
            w.standardWindowButton(.zoomButton)?.isEnabled = false
            w.delegate = self
            window = w
        }
        guard let w = window else { return }
        if !w.isVisible { w.center() }
        NSApp.activate(ignoringOtherApps: true)
        w.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) {
        ServerAdminNav.shared.tab = 0
        // Drop the model so its polling stops and the next open starts fresh
        window = nil
    }
}

/// The selected tab (a server alert's click opens the window on its tab).
@MainActor
final class ServerAdminNav: ObservableObject {
    static let shared = ServerAdminNav()
    @Published var tab = 0
}

struct ServerAdminRoot: View {
    @StateObject var model: ServerAdmin
    let title: String
    @AppStorage("bg") private var bgName = "black"
    @AppStorage("accent") private var accentName = "red"
    @ObservedObject private var nav = ServerAdminNav.shared
    @EnvironmentObject var emby: Emby
    @ObservedObject private var trash = DeletedItems.shared

    init(model: ServerAdmin, title: String) {
        _model = StateObject(wrappedValue: model)
        self.title = title
    }

    /// The tabs shown (Cove Helper only for a manageable plugin); nav.tab keeps the raw value, the segments an index.
    var tabs: [ServerAdmin.Tab] { ServerAdmin.Tab.visible(kind: model.kind, isAdmin: !model.forbidden, helper: emby.coveHelper) }
    var currentTab: ServerAdmin.Tab {
        let t = ServerAdmin.Tab(rawValue: nav.tab) ?? .overview
        return tabs.contains(t) ? t : .overview
    }
    var tabIndex: Binding<Int> {
        Binding(get: { tabs.firstIndex(of: currentTab) ?? 0 },
                set: { i in if tabs.indices.contains(i) { nav.tab = tabs[i].rawValue } })
    }

    var body: some View {
        ZStack {
            VStack(alignment: .leading, spacing: Glass3DTokens.Space.l) {
                HStack(alignment: .center) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(title).cvFont(Glass3DTokens.Text.section, weight: .bold).foregroundColor(.white).lineLimit(1)
                        Text("Manage server").cvFont(Glass3DTokens.Text.meta).foregroundColor(Glass3DTokens.Grey.secondary)
                    }
                    Spacer()
                    if !model.forbidden {
                        Glass3DSegmentTabs(titles: tabs.map(\.title), selection: tabIndex,
                                           badges: ServerTrashTab.badge(emby: emby).flatMap { b in tabs.firstIndex(of: .trash).map { [$0: b] } } ?? [:])
                    }
                }
                if model.forbidden {
                    ServerAdminNotice(icon: "lock", text: "You need to be an administrator to manage this server.")
                } else {
                    switch currentTab {
                    case .overview: ServerOverviewTab(model: model)
                    case .tasks: ServerTasksTab(model: model)
                    case .users: ServerUsersTab(admin: model)
                    case .libraries: ServerLibrariesTab(admin: model)
                    case .devices: ServerDevicesTabHost(admin: model)
                    case .plugins: ServerPluginsTab(admin: model)
                    case .logs: ServerLogsTab(admin: model)
                    case .trash: ServerTrashTab()
                    case .coveHelper: ServerCoveHelperTab(admin: model, pluginId: emby.coveHelper?.configPluginId ?? CoveHelperInfo.defaultPluginId)
                    }
                }
            }
            .padding(.horizontal, Glass3DTokens.Space.xxl).padding(.top, Glass3DTokens.Space.page).padding(.bottom, Glass3DTokens.Space.xl)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            if let m = model.message { ServerAdminToast(text: m) { model.message = nil } }
        }
        .animation(Glass3DTokens.Toast.animation, value: model.message)
        .task { await model.checkAdmin() }
        .task { await emby.probeCoveHelper() }   // cached: decides whether the Cove Helper tab shows
        .environment(\.appBG, Theme.bg(bgName))
        .tint(Theme.accent(accentName))
        .frame(width: ServerAdminWindow.size.width, height: ServerAdminWindow.size.height)
        .dropdownLayer()
        .preferredColorScheme(.dark).focusEffectDisabled()
        .keepsWindowOpen(model.power == .restarting || model.power == .shuttingDown)
    }
}

// MARK: - Building blocks

/// A glass card on the window's glass (the Settings card look): the shared GlassCard.
struct ServerAdminCard<C: View>: View {
    var title: String? = nil
    @ViewBuilder var content: C
    var body: some View {
        GlassCard(title: title, padding: Glass3DTokens.Space.l, spacing: Glass3DTokens.Space.s, radius: Glass3DTokens.Radius.panel) { content }
    }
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
