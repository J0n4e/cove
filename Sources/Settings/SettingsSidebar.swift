import SwiftUI

/// The Settings sidebar: the search field on top (⌘F), the 7 tabs with coloured icon tiles (the selected one in the
/// accent colour) or, while searching, the results ("Title" + grey "Tab › Card"; ↑↓ and Return, or a click, jump
/// there; Esc clears), and a small grey "Cove <version> (<build>)" line at the bottom.
struct SettingsSidebar: View {
    var onPick: () -> Void
    @ObservedObject private var nav = SettingsNav.shared
    @ObservedObject private var profile = ProfileModel.shared
    @AppStorage("accent") private var accentName = "red"
    @State private var query = ""
    @State private var sel = 0
    @FocusState private var focused: Bool

    init(onPick: @escaping () -> Void = {}) { self.onPick = onPick }

    private var accent: Color { Theme.accent(accentName) }
    private var results: [SettingsEntry] { SettingsSearch.results(query, admin: profile.admin == true) }
    private var searching: Bool { !query.trimmingCharacters(in: .whitespaces).isEmpty }

    /// "Cove 1.20.4 (123)".
    static var versionLine: String {
        let b = AppVersion.build
        let v = AppVersion.label.hasPrefix("v") ? String(AppVersion.label.dropFirst()) : AppVersion.label
        return b.isEmpty ? "Cove \(v)" : "Cove \(v) (\(b))"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Glass3DTokens.Space.s) {
            searchField
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    if searching { resultList } else { tabList }
                }
            }
            .scrollIndicators(.never)
            Text(Self.versionLine).coveFont(size: 11).foregroundColor(Glass3DTokens.Grey.tertiary)
                .textSelection(.enabled).lineLimit(1)
                .padding(.horizontal, Glass3DTokens.Space.s)
        }
        .padding(.horizontal, Glass3DTokens.Space.m)
        .padding(.top, Glass3DTokens.Space.xxl + Glass3DTokens.Space.l)   // under the traffic lights
        .padding(.bottom, Glass3DTokens.Space.m)
        .background(Color.white.opacity(Glass3DTokens.Fill.subtle).ignoresSafeArea())
        .background {
            // ⌘F puts the cursor in the search field
            Button("") { focused = true }.keyboardShortcut("f", modifiers: .command)
                .opacity(0).frame(width: 0, height: 0)
        }
    }

    private var searchField: some View {
        SidebarSearchField(placeholder: "Search settings", query: $query, focus: $focused,
                           onSubmit: { pick(sel) },
                           onUp: { sel = max(sel - 1, 0) },
                           onDown: { sel = min(sel + 1, max(results.count - 1, 0)) })
            .onChange(of: query) { _, _ in sel = 0 }
    }

    private var tabList: some View {
        ForEach(SettingsTab.allCases) { t in
            SidebarItemRow(icon: t.icon, color: t.tile, title: t.title, selected: nav.tab == t, accent: accent) {
                nav.select(t); onPick()
            }
        }
    }

    @ViewBuilder private var resultList: some View {
        let list = results
        if list.isEmpty {
            Text("No settings found").coveFont(size: 12).foregroundColor(Glass3DTokens.Grey.secondary)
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
        onPick()
    }
}
