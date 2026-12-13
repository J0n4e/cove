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
        HStack(spacing: Glass3DTokens.Space.s) {
            Image(systemName: "magnifyingglass").foregroundColor(Glass3DTokens.Grey.secondary)
            TextField("Search settings", text: $query)
                .textFieldStyle(.plain).focused($focused)
                .onSubmit { pick(sel) }
                .onKeyPress(.downArrow) { sel = min(sel + 1, max(results.count - 1, 0)); return .handled }
                .onKeyPress(.upArrow) { sel = max(sel - 1, 0); return .handled }
                .onKeyPress(.escape) {
                    guard !query.isEmpty else { return .ignored }
                    query = ""; return .handled
                }
            if !query.isEmpty {
                Button { query = "" } label: { Image(systemName: "xmark.circle.fill").foregroundColor(Glass3DTokens.Grey.secondary) }
                    .buttonStyle(.plainHand).help("Clear the search")
            }
        }
        .coveFont(size: 13)
        .padding(.horizontal, Glass3DTokens.Space.s).padding(.vertical, Glass3DTokens.Space.s)
        .background(RoundedRectangle(cornerRadius: Glass3DTokens.Radius.field).fill(Color.white.opacity(Glass3DTokens.Fill.strong)))
        .overlay(RoundedRectangle(cornerRadius: Glass3DTokens.Radius.field).stroke(Color.white.opacity(Glass3DTokens.Stroke.subtle)))
        .onChange(of: query) { _, _ in sel = 0 }
    }

    private var tabList: some View {
        ForEach(SettingsTab.allCases) { t in
            let on = nav.tab == t
            Button { nav.select(t); onPick() } label: {
                HStack(spacing: Glass3DTokens.Space.m) {
                    SettingsTileIcon(tab: t)
                    Text(t.title).coveFont(size: 13, weight: on ? .semibold : .regular)
                        .foregroundColor(on ? .white : Glass3DTokens.Grey.primary).lineLimit(1)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, Glass3DTokens.Space.s).padding(.vertical, Glass3DTokens.Space.s)
                .background(RoundedRectangle(cornerRadius: Glass3DTokens.Radius.field, style: .continuous)
                    .fill(on ? accent.opacity(0.85) : Color.clear))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plainHand)
            .accessibilityAddTraits(on ? .isSelected : [])
        }
    }

    @ViewBuilder private var resultList: some View {
        let list = results
        if list.isEmpty {
            Text("No settings found").coveFont(size: 12).foregroundColor(Glass3DTokens.Grey.secondary)
                .padding(Glass3DTokens.Space.s)
        }
        ForEach(Array(list.enumerated()), id: \.element.id) { i, e in
            Button { pick(i) } label: {
                VStack(alignment: .leading, spacing: 1) {
                    Text(e.title).coveFont(size: 13).foregroundColor(.white).lineLimit(1)
                    Text(e.path).coveFont(size: 10).foregroundColor(Glass3DTokens.Grey.secondary).lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, Glass3DTokens.Space.s).padding(.vertical, Glass3DTokens.Space.xs)
                .background(RoundedRectangle(cornerRadius: Glass3DTokens.Radius.field, style: .continuous)
                    .fill(i == sel ? accent.opacity(0.35) : Color.clear))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plainHand)
        }
    }

    private func pick(_ i: Int) {
        let list = results
        guard list.indices.contains(i) else { return }
        nav.jump(list[i])
        onPick()
    }
}
