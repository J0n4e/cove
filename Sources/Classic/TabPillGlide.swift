import SwiftUI

// The selected tab's capsule glides to the newly picked tab in the top bar (both toolbar styles). Only the capsule
// moves: it follows a shared copy of the selection (`TabPillState.sel`) that changes inside withAnimation, so pages, labels
// and hover effects switch exactly as before. The capsule is ONE background view per bar, placed from the tabs' anchors (glass, rim and frost move
// together; no crossfade). A selection moving into or out of More (⋯) or Reduce Motion: an instant change.

enum TabPillGlide {
    /// The animation for a selection change: nil (instant) with Reduce Motion, or when either end isn't a tab shown
    /// in the bar (inside More: nothing flies into the menu).
    static func animation(from old: String, to new: String, visible: Set<String>?, reduceMotion: Bool) -> Animation? {
        guard !reduceMotion, old != new else { return nil }
        if let visible, !(visible.contains(old) && visible.contains(new)) { return nil }
        return Glass3DTokens.Motion.tabPill
    }
}

/// The capsule's selection, shared by every copy of the bar: it survives the bar being rebuilt (ViewThatFits'
/// candidates, page switches, toolbar style changes) and changes only inside the tab spring. The capsule's position
/// comes from this alone, never from `nav.sel` (which changes without animation, so following it snapped).
@MainActor
final class TabPillState: ObservableObject {
    static let shared = TabPillState()
    @Published var sel: String = ClassicNavState.shared.sel
}

/// Keeps the capsule selection (`TabPillState.sel`) in step with the real selection, animating only that state.
struct TabPillFollow: ViewModifier {
    let sel: String
    /// The tabs shown in the bar (nil: every tab is in the bar)
    var visible: Set<String>? = nil
    @ObservedObject private var pill = TabPillState.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    func body(content: Content) -> some View {
        content
            .onAppear { if pill.sel != sel { set(sel, nil) } }
            .onChange(of: sel) { old, new in
                set(new, TabPillGlide.animation(from: old, to: new, visible: visible, reduceMotion: reduceMotion))
            }
    }
    private func set(_ new: String, _ a: Animation?) {
        if let a {
            withAnimation(a) { pill.sel = new }
        } else {
            var t = Transaction(); t.disablesAnimations = true
            withTransaction(t) { pill.sel = new }
        }
    }
}

/// Each tab's bounds, in the bar, keyed by tab id: the one gliding capsule is placed from these.
struct TabPillFramesKey: PreferenceKey {
    static let defaultValue: [String: Anchor<CGRect>] = [:]
    static func reduce(value: inout [String: Anchor<CGRect>], nextValue: () -> [String: Anchor<CGRect>]) {
        value.merge(nextValue()) { $1 }
    }
}

extension View {
    /// Reports this tab's bounds to the bar's gliding capsule.
    func tabPillAnchor(_ id: String) -> some View {
        anchorPreference(key: TabPillFramesKey.self, value: .bounds) { [id: $0] }
    }
}

/// ONE capsule behind the bar's tabs, drawn in the bar's own coordinate space at the selected tab's frame. Only its
/// frame and offset change, inside the tab spring, so it visibly glides (glass, rim and frost together). Hidden when
/// the selected tab isn't in the bar (inside More): nothing flies there.
struct TabPillBackground<Pill: View>: ViewModifier {
    @ObservedObject private var state = TabPillState.shared
    @ViewBuilder var pill: () -> Pill
    func body(content: Content) -> some View {
        content.backgroundPreferenceValue(TabPillFramesKey.self) { anchors in
            GeometryReader { g in
                if let a = anchors[state.sel] {
                    let r = g[a]
                    pill()
                        .frame(width: r.width, height: r.height)
                        .offset(x: r.minX, y: r.minY)
                        .transition(.identity)
                }
            }
            .allowsHitTesting(false)
        }
    }
}

/// Classic style: the selected tab's lettering and hover as before (`classicSelectedPill`), without the glass,
/// which is drawn by `ClassicTabGlass` as the gliding background.
struct ClassicTabSelectedLabel: ViewModifier {
    let on: Bool
    @State private var hover = false
    @ViewBuilder func body(content: Content) -> some View {
        if on {
            content.glossyLettering()
                .background(ClassicHoverEffect(shown: hover).opacity(hover ? 1 : 0))
                .contentShape(Capsule())
                .pillHoverEffect(hover: hover, in: Capsule())
                .onHover { h in withAnimation(Glass3DTokens.Motion.fast) { hover = h } }
        } else { content }
    }
}

/// Classic style: the selected tab's glass (the banner Play button's glass, as in ClassicGlassPillStyle).
struct ClassicTabGlass: View {
    var body: some View {
        if #available(macOS 26, *) {
            Color.clear
                .background(ClassicGlassBacking(shape: Capsule()))
                .background(ClassicGlassFrost(shape: Capsule()))   // Settings → General → Glass
                .glassEffect(.clear.interactive(), in: Capsule())
        } else {
            Color.clear.background(ClassicGlassPill())
                .background(ClassicGlassFrost(shape: Capsule()))
        }
    }
}
