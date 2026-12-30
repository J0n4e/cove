import SwiftUI

// Glass dropdown lists (audio, subtitles, quality…), drawn by the app so they match the glass
// pills: the standard macOS menu always uses the system's blue highlight. Like the tooltips, the list is drawn in a
// layer over the whole window (`dropdownLayer()` on the root view), so nothing on the page covers or clips it.

@MainActor
final class DropdownCenter: ObservableObject {
    struct List {
        let id = UUID()
        let anchor: CGRect          // the pill's frame in the layer's coordinates
        let options: [String]
        let selected: Int
        let pick: (Int) -> Void
        /// Several ticked lines (sort field and order, status and genre…); `selected` is ignored when set
        var checked: Set<Int>? = nil
        /// Lines that are small section titles, not choices
        var headers: Set<Int> = []
        /// Closes as soon as the pointer leaves it (the player's subtitle and quality lists)
        var closeOnLeave = false
        /// Tooltips of single rows (the full name a short row label leaves out)
        var tips: [Int: String] = [:]
    }
    @Published var list: List? {
        didSet { Self.openLists += (list != nil ? 1 : 0) - (oldValue != nil ? 1 : 0) }
    }
    /// How many lists are open in any window (the main window's Esc closes a list before leaving full screen)
    static var openLists = 0
    func close() { list = nil }
}

private struct DropdownCenterKey: EnvironmentKey { static var defaultValue: DropdownCenter? { nil } }
extension EnvironmentValues {
    var dropdownCenter: DropdownCenter? {
        get { self[DropdownCenterKey.self] }
        set { self[DropdownCenterKey.self] = newValue }
    }
}

/// How tall an open list is: exactly its rows, so nothing is cut at the edges; longer ones scroll. Tested.
enum DropdownHeight {
    static let row: CGFloat = 30
    static func header(first: Bool) -> CGFloat { first ? 22 : 28 }

    /// Menus in sections (⋯) show all their rows when the window has room; plain lists stay short.
    static func list(rows: Int, headers: Set<Int>, window: CGFloat) -> CGFloat {
        let titles = headers.filter { (0..<rows).contains($0) }
        let full = CGFloat(rows - titles.count) * row + titles.reduce(CGFloat(0)) { $0 + header(first: $1 == 0) } + 2 * Glass3DTokens.Space.s
        return min(full, titles.isEmpty ? 372 : max(200, min(560, window - 2 * Glass3DTokens.Space.s)))
    }
}

/// The open list: a dark glass panel under its pill; the chosen line carries a check, the line under the pointer
/// lights up in the accent color. Clicking outside (or Esc) closes it.
private struct DropdownLayer: View {
    @ObservedObject var center: DropdownCenter
    @AppStorage("accent") private var accentName = "red"
    @Environment(\.appBG) private var bg
    @State private var hover: Int?

    var body: some View {
        GeometryReader { g in
            if let l = center.list {
                ZStack(alignment: .topLeading) {
                    // Click anywhere else: close
                    Color.black.opacity(0.001).onTapGesture { center.close() }
                    // As wide as the longest choice (at least the pill), so names are not cut
                    let longest = l.options.map { ($0 as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 13, weight: .medium)]).width }.max() ?? 0
                    let width = min(max(l.anchor.width, longest + 84), 560)
                    let rowH = DropdownHeight.row
                    let h = DropdownHeight.list(rows: l.options.count, headers: l.headers, window: g.size.height)
                    let below = l.anchor.maxY + 6 + h <= g.size.height
                    list(l, width: width, rowH: rowH, height: h)
                        .frame(width: width)
                        .offset(x: min(l.anchor.minX, g.size.width - width - 8),
                                y: below ? l.anchor.maxY + 6 : max(8, l.anchor.minY - 6 - h))
                }
                .transition(.coveMenuPopIn)   // the shared menu pop-in (GlassPopIn.swift)
            }
        }
        .animation(Glass3DTokens.Menu.animation, value: center.list?.id)
        .onExitCommand { center.close() }
    }

    func list(_ l: DropdownCenter.List, width: CGFloat, rowH: CGFloat, height: CGFloat) -> some View {
        let accent = Theme.accent(accentName)
        return ScrollView {
            VStack(spacing: 0) {
                ForEach(l.options.indices, id: \.self) { i in
                    if l.headers.contains(i) {
                        Text(l.options[i].uppercased()).cvFont(10, weight: .semibold).kerning(0.6)
                            .foregroundColor(Glass3DTokens.Grey.secondary).frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, Glass3DTokens.Space.m).padding(.bottom, 2)
                            .frame(height: DropdownHeight.header(first: i == 0), alignment: .bottom)
                    } else {
                    Button { l.pick(i); center.close() } label: {
                        HStack(spacing: Glass3DTokens.Space.s) {
                            Image(systemName: "checkmark").cvFont(11, weight: .bold)
                                .opacity((l.checked?.contains(i) ?? (i == l.selected)) ? 1 : 0)
                            Text(l.options[i]).cvFont(13, weight: .medium).lineLimit(1)
                            Spacer(minLength: 0)
                        }
                        .foregroundColor(.white)
                        .padding(.horizontal, Glass3DTokens.Space.m).frame(height: rowH)
                        .background {
                            if hover == i { Capsule().fill(accent.opacity(0.55)) }
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .tip(l.tips[i] ?? "")
                    .onHover { hover = $0 ? i : (hover == i ? nil : hover) }
                    }
                }
            }
            .padding(Glass3DTokens.Space.s)
        }
        .frame(maxHeight: height)
        .scrollIndicators(.never)
        .glassMenuSurface()   // the shared pop-up menu look (elevation 3, Radius.window)
        .onHover { inside in if !inside && l.closeOnLeave { center.close() } }
    }
}

private struct DropdownLayerModifier: ViewModifier {
    @StateObject private var center = DropdownCenter()
    func body(content: Content) -> some View {
        content
            .environment(\.dropdownCenter, center)
            .coordinateSpace(name: "dropdownLayer")
            .overlay { DropdownLayer(center: center) }
    }
}

extension View {
    /// Root of a window: glass dropdown lists opened inside it are drawn over everything else.
    func dropdownLayer() -> some View { modifier(DropdownLayerModifier()) }
}

/// A choice (audio, subtitles, quality…) as a glass pill showing the current value; clicking opens the glass list.
struct GlassPicker<T: Hashable>: View {
    @Binding var selection: T
    let options: [(T, String)]
    var maxWidth: CGFloat = 260
    @Environment(\.dropdownCenter) private var center
    @State private var frame: CGRect = .zero

    var body: some View {
        Button {
            guard let center else { return }
            if center.list != nil { center.close(); return }
            let sel = options.firstIndex { $0.0 == selection } ?? 0
            center.list = .init(anchor: frame, options: options.map(\.1), selected: sel) { i in
                selection = options[i].0
            }
        } label: {
            HStack(spacing: Glass3DTokens.Space.s) {
                Text(options.first { $0.0 == selection }?.1 ?? "—").lineLimit(1).truncationMode(.tail)
                    .frame(maxWidth: maxWidth - 44, alignment: .leading)
                Image(systemName: "chevron.up.chevron.down").cvFont(9, weight: .bold).opacity(0.7)
            }
            .cvFont(13, weight: .medium)
            .padding(.horizontal, Glass3DTokens.Space.l).frame(height: 32)
            .classicGlassPill()
            .fixedSize()
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .background(GeometryReader { g in
            Color.clear
                .onAppear { frame = g.frame(in: .named("dropdownLayer")) }
                .onChange(of: g.frame(in: .named("dropdownLayer"))) { _, f in frame = f }
        })
    }
}

/// A round glass icon button (player controls) that opens the glass list: subtitles, quality.
struct GlassMenuButton: View {
    let icon: String
    var on = false
    let options: [String]
    let selected: Int
    let pick: (Int) -> Void
    var size: CGFloat = 42
    @Environment(\.dropdownCenter) private var center
    @State private var frame: CGRect = .zero

    var body: some View {
        Button {
            guard let center else { return }
            if center.list != nil { center.close(); return }
            center.list = .init(anchor: frame, options: options, selected: selected, pick: pick, closeOnLeave: true)
        } label: {
            Label(icon, systemImage: icon).classicGlassPill(size: size)
                .overlay { if on { Circle().strokeBorder(Color.white.opacity(0.6), lineWidth: 1) } }
        }
        .buttonStyle(HoverButton())
        .background(GeometryReader { g in
            Color.clear
                .onAppear { frame = g.frame(in: .named("dropdownLayer")) }
                .onChange(of: g.frame(in: .named("dropdownLayer"))) { _, f in frame = f }
        })
    }
}

/// Any label (a glass pill or button) that opens the glass list; `list` builds it when clicked.
struct GlassListButton<L: View>: View {
    let list: () -> (options: [String], checked: Set<Int>, headers: Set<Int>, pick: (Int) -> Void)
    /// Row tooltips (index → text), built when the list opens
    var tips: () -> [Int: String] = { [:] }
    @ViewBuilder let label: () -> L
    @Environment(\.dropdownCenter) private var center
    @State private var frame: CGRect = .zero
    /// The list this button opened (its `MoreGlyph` label turns while that list is open)
    @State private var openID: UUID?

    var body: some View {
        Button {
            guard let center else { return }
            if center.list != nil { center.close(); return }
            let l = list()
            center.list = .init(anchor: frame, options: l.options, selected: -1, pick: l.pick,
                                checked: l.checked, headers: l.headers, tips: tips())
            openID = center.list?.id
        } label: {
            if let center { DropdownOpenReader(center: center, listID: openID, content: label()) } else { label() }
        }
        .buttonStyle(HoverButton())
        .background(GeometryReader { g in
            Color.clear
                .onAppear { frame = g.frame(in: .named("dropdownLayer")) }
                .onChange(of: g.frame(in: .named("dropdownLayer"))) { _, f in frame = f }
        })
    }
}
