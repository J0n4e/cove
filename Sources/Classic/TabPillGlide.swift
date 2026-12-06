import SwiftUI

// The selected tab's capsule glides to the newly picked tab in the top bar (both toolbar styles). Only the capsule
// moves: it follows a bar-local copy of the selection (`pill`) that changes inside withAnimation, so pages, labels
// and hover effects switch exactly as before. The capsule is ONE matched background (glass, rim and frost move
// together; no crossfade). A selection moving into or out of More (⋯) or Reduce Motion: an instant change.

enum TabPillGlide {
    static let id = "tabPill"
    /// The animation for a selection change: nil (instant) with Reduce Motion, or when either end isn't a tab shown
    /// in the bar (inside More: nothing flies into the menu).
    static func animation(from old: String, to new: String, visible: Set<String>?, reduceMotion: Bool) -> Animation? {
        guard !reduceMotion, old != new else { return nil }
        if let visible, !(visible.contains(old) && visible.contains(new)) { return nil }
        return Glass3DTokens.Motion.tabPill
    }
}

/// Keeps the bar's capsule selection (`pill`) in step with the real selection, animating only that state.
struct TabPillFollow: ViewModifier {
    let sel: String
    @Binding var pill: String?
    /// The tabs shown in the bar (nil: every tab is in the bar)
    var visible: Set<String>? = nil
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    func body(content: Content) -> some View {
        content.onChange(of: sel) { old, new in
            if let a = TabPillGlide.animation(from: old, to: new, visible: visible, reduceMotion: reduceMotion) {
                withAnimation(a) { pill = new }
            } else {
                var t = Transaction(); t.disablesAnimations = true
                withTransaction(t) { pill = new }
            }
        }
    }
}

/// The capsule behind the tab that holds the selection: one matched background per bar, no fade in/out.
struct TabPillBackground<Pill: View>: ViewModifier {
    let shown: Bool
    let ns: Namespace.ID
    @ViewBuilder var pill: () -> Pill
    @ViewBuilder func body(content: Content) -> some View {
        content.background {
            if shown {
                pill().matchedGeometryEffect(id: TabPillGlide.id, in: ns).transition(.identity)
            }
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
