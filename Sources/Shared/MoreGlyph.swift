import SwiftUI

/// The ONE More / overflow glyph of the app (Trakt-like): a vertical ⋮ at rest that turns a quarter clockwise
/// into a horizontal ⋯ while its menu is open, and back when the menu closes (pick, click outside, Esc).
/// The open state comes from `GlassListButton` (or any opener) through `\.moreMenuOpen`.
/// Reduce Motion: no turn, an instant swap. The rotation does not change layout, so pill size and hit area stay.
struct MoreGlyph: View {
    /// Accessibility label (the tooltip stays on the button).
    var label: String = "More"
    @Environment(\.moreMenuOpen) private var open
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// Rest -90° (⋮), open 0° (⋯): going from -90° up to 0° is a clockwise turn on screen (SwiftUI's y points down).
    static func angle(open: Bool) -> Double { open ? 0 : -90 }
    static func animation(reduceMotion: Bool) -> Animation? {
        Glass3DTokens.Motion.resolved(Glass3DTokens.Motion.turn, reduceMotion: reduceMotion)
    }

    var body: some View {
        Image(systemName: "ellipsis")
            .rotationEffect(.degrees(Self.angle(open: open)))
            .animation(Self.animation(reduceMotion: reduceMotion), value: open)
            .accessibilityLabel(label)
    }
}

private struct MoreMenuOpenKey: EnvironmentKey { static let defaultValue = false }
extension EnvironmentValues {
    /// True while the menu of the enclosing More button is open.
    var moreMenuOpen: Bool {
        get { self[MoreMenuOpenKey.self] }
        set { self[MoreMenuOpenKey.self] = newValue }
    }
}

/// Watches the dropdown layer and tells the label whether ITS list (by id) is the open one.
struct DropdownOpenReader<C: View>: View {
    @ObservedObject var center: DropdownCenter
    let listID: UUID?
    let content: C
    static func isOpen(current: UUID?, mine: UUID?) -> Bool { mine != nil && current == mine }
    var body: some View {
        content.environment(\.moreMenuOpen, Self.isOpen(current: center.list?.id, mine: listID))
    }
}
