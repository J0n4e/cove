import SwiftUI

// Shared pieces of the sidebar windows (Settings, Manage server): the coloured icon tile, the section header
// (tile + title + one-line subtitle), the search field, a sidebar row and a search-result row.

/// A rounded coloured tile with a white SF Symbol (like System Settings).
struct SidebarTile: View {
    let icon: String
    let color: Color
    var size: CGFloat = Glass3DTokens.Window.settingsTile
    var body: some View {
        Image(systemName: icon)
            .coveFont(size: size * 0.55, weight: .semibold)
            .foregroundColor(.white)
            .frame(width: size, height: size)
            .background(RoundedRectangle(cornerRadius: Glass3DTokens.Radius.thumb, style: .continuous).fill(color))
    }
}

/// The section's icon tile, title and one-line grey subtitle at the top of the content column.
struct SidebarSectionHeader: View {
    let icon: String
    let color: Color
    let title: String
    let subtitle: String
    var body: some View {
        HStack(spacing: Glass3DTokens.Space.m) {
            SidebarTile(icon: icon, color: color, size: Glass3DTokens.Window.settingsHeaderTile)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).coveFont(size: Glass3DTokens.Text.section, weight: .bold).foregroundColor(.white).glassReadable()
                Text(subtitle).coveFont(size: Glass3DTokens.Text.meta).foregroundColor(Glass3DTokens.Grey.secondary)
            }
            Spacer(minLength: 0)
        }
    }
}

/// The search field on top of a sidebar: ↑↓ move the selection, Return picks, Esc clears.
struct SidebarSearchField: View {
    let placeholder: String
    @Binding var query: String
    var focus: FocusState<Bool>.Binding
    var onSubmit: () -> Void
    var onUp: () -> Void
    var onDown: () -> Void

    var body: some View {
        HStack(spacing: Glass3DTokens.Space.s) {
            Image(systemName: "magnifyingglass").foregroundColor(Glass3DTokens.Grey.secondary)
            TextField(placeholder, text: $query)
                .textFieldStyle(.plain).focused(focus)
                .onSubmit { onSubmit() }
                .onKeyPress(.downArrow) { onDown(); return .handled }
                .onKeyPress(.upArrow) { onUp(); return .handled }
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
    }
}

/// One sidebar entry: tile + title, the selected one filled with the accent colour; an optional small badge.
struct SidebarItemRow: View {
    let icon: String
    let color: Color
    let title: String
    let selected: Bool
    let accent: Color
    var badge: String? = nil
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: Glass3DTokens.Space.m) {
                SidebarTile(icon: icon, color: color)
                Text(title).coveFont(size: 13, weight: selected ? .semibold : .regular)
                    .foregroundColor(selected ? .white : Glass3DTokens.Grey.primary).lineLimit(1)
                Spacer(minLength: 0)
                if let badge {
                    Text(badge).coveFont(size: 10, weight: .semibold).foregroundColor(.white)
                        .padding(.horizontal, Glass3DTokens.Space.xs)
                        .background(Capsule().fill(selected ? Color.white.opacity(Glass3DTokens.Stroke.strong) : Glass3DTokens.Status.danger))
                }
            }
            .padding(.horizontal, Glass3DTokens.Space.s).padding(.vertical, Glass3DTokens.Space.s)
            .background(RoundedRectangle(cornerRadius: Glass3DTokens.Radius.field, style: .continuous)
                .fill(selected ? accent.opacity(0.85) : Color.clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plainHand)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// A search result in the sidebar: the title and a grey "Section › Card" path.
struct SidebarResultRow: View {
    let title: String
    let path: String
    let selected: Bool
    let accent: Color
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 1) {
                Text(title).coveFont(size: 13).foregroundColor(.white).lineLimit(1)
                Text(path).coveFont(size: 10).foregroundColor(Glass3DTokens.Grey.secondary).lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, Glass3DTokens.Space.s).padding(.vertical, Glass3DTokens.Space.xs)
            .background(RoundedRectangle(cornerRadius: Glass3DTokens.Radius.field, style: .continuous)
                .fill(selected ? accent.opacity(0.35) : Color.clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plainHand)
    }
}

/// The scroll position rule shared by Settings and Manage server: picking another tab/section always starts at
/// the very top of the content (the top anchor sits above the header and its padding); a search jump then
/// scrolls on to its row.
enum SidebarScroll {
    static let topID = "sidebar-content-top"
}
