import SwiftUI
import AppKit

// Drag-to-arrange for the top bar's tabs (both toolbar styles) and the sidebar's rows, plus their right-click menus.
// The decisions and the saving live in NavArranger (Sources/Shared/NavArrange.swift), shared with Settings.
//
// Click vs drag: the drag only starts after `startDistance` of movement, so a click or a trackpad tap still opens the
// tab/row. While dragging, the item follows the pointer and the others shift live (the order is saved at each step,
// so Settings → Home & Libraries updates at once). Top bar only: dragged more than `hideDistance` below the bar, the
// pointer turns into the disappearing-item cursor and letting go hides the tab with a small poof.

extension Glass3DTokens {
    enum NavDrag {
        /// Movement before a press becomes a drag (clicks and trackpad taps never reorder)
        static let startDistance: CGFloat = 4
        /// Dragged this far below the bar: let go to hide the tab
        static let hideDistance: CGFloat = 40
        /// The lifted item
        static let liftScale: CGFloat = 1.04
        static let hideScale: CGFloat = 0.6
        static let hideOpacity = 0.45
    }
}

/// Which bar an item belongs to: the top bar (left/right, drag down to hide) or the sidebar (up/down, in its section).
enum NavDragAxis { case bar, sidebar }

struct NavDragReorder: ViewModifier {
    /// Navigation id of the item (`ClassicNavState.sel` value)
    let id: String
    let axis: NavDragAxis
    @EnvironmentObject private var emby: Emby
    @State private var size: CGSize = .zero
    @State private var startIndex: Int?
    @State private var translation: CGSize = .zero
    @State private var poof = false

    /// One place per item length crossed (its own width/height plus the bar's gap).
    private var step: CGFloat {
        let s = axis == .bar ? size.width : size.height
        return max(s + (axis == .bar ? Glass3DTokens.Space.s : 2), 1)
    }

    /// The offset left after the live moves: the item stays under the pointer.
    private var residual: CGSize {
        guard let start = startIndex, let cur = NavArranger.index(id, emby) else { return .zero }
        let moved = CGFloat(cur - start) * step
        return axis == .bar ? CGSize(width: translation.width - moved, height: max(0, translation.height))
                            : CGSize(width: 0, height: translation.height - moved)
    }

    func body(content: Content) -> some View {
        let dragging = startIndex != nil
        content
            .background(GeometryReader { g in
                Color.clear.onAppear { size = g.size }.onChange(of: g.size) { _, s in size = s }
            })
            .offset(dragging ? residual : .zero)
            .scaleEffect(poof ? Glass3DTokens.NavDrag.hideScale : dragging ? Glass3DTokens.NavDrag.liftScale : 1)
            .opacity(poof ? Glass3DTokens.NavDrag.hideOpacity : 1)
            .zIndex(dragging ? 1 : 0)
            .highPriorityGesture(drag)
    }

    private var drag: some Gesture {
        DragGesture(minimumDistance: Glass3DTokens.NavDrag.startDistance, coordinateSpace: .global)
            .onChanged { v in
                if startIndex == nil {
                    startIndex = NavArranger.index(id, emby)
                    NSCursor.closedHand.set()
                }
                translation = v.translation
                let out = axis == .bar && v.translation.height > Glass3DTokens.NavDrag.hideDistance && NavArranger.canHide(id, emby)
                if out != poof {
                    withAnimation(Glass3DTokens.Motion.fast) { poof = out }
                    (out ? NSCursor.disappearingItem : NSCursor.closedHand).set()
                }
                guard !out, let start = startIndex else { return }
                let along = axis == .bar ? v.translation.width : v.translation.height
                let target = start + Int((along / step).rounded())
                guard target != NavArranger.index(id, emby) else { return }
                withAnimation(Glass3DTokens.Motion.fast) {
                    if axis == .bar { NavArranger.move(id, to: target, emby) } else { NavArranger.moveInSidebar(id, to: target, emby) }
                }
            }
            .onEnded { _ in
                NSCursor.arrow.set()
                let hide = poof
                withAnimation(Glass3DTokens.Motion.fast) {
                    startIndex = nil; translation = .zero
                    if hide { NavArranger.hide(id, emby) }
                    poof = false
                }
            }
    }
}

/// Right-click on a tab/row: the saved view's own items (if any), Move left/right (up/down), Hide, Show hidden…,
/// Reset order.
struct NavItemMenu: View {
    let id: String
    let axis: NavDragAxis
    var view: SavedView? = nil
    @EnvironmentObject private var emby: Emby
    var body: some View {
        if let view {
            SavedViewContextMenu(view: view)
            Divider()
        }
        let i = NavArranger.index(id, emby) ?? 0
        let count = NavArranger.shown(emby).count
        Button(axis == .bar ? "Move Left" : "Move Up") { move(i - 1) }.disabled(i == 0)
        Button(axis == .bar ? "Move Right" : "Move Down") { move(i + 1) }.disabled(i >= count - 1)
        Button("Hide") { withAnimation(Glass3DTokens.Motion.fast) { NavArranger.hide(id, emby) } }
            .disabled(!NavArranger.canHide(id, emby))
        Divider()
        NavBarMenu()
    }
    private func move(_ t: Int) {
        withAnimation(Glass3DTokens.Motion.fast) {
            if axis == .bar { NavArranger.move(id, to: t, emby) } else { NavArranger.moveInSidebar(id, to: t, emby) }
        }
    }
}

/// Right-click on empty bar / sidebar space (and the end of every item menu): Show hidden… and Reset order.
struct NavBarMenu: View {
    @EnvironmentObject private var emby: Emby
    var body: some View {
        let hidden = NavArranger.hidden(emby)
        Menu("Show Hidden") {
            ForEach(hidden, id: \.0) { h in Button(h.1) { withAnimation(Glass3DTokens.Motion.fast) { NavArranger.unhide(h.0, emby) } } }
        }.disabled(hidden.isEmpty)
        Button("Reset Order") { NavArranger.reset(emby) }
    }
}

extension View {
    /// A draggable, right-clickable top-bar tab or sidebar row.
    func navArrangeable(_ id: String, _ axis: NavDragAxis, view: SavedView? = nil) -> some View {
        modifier(NavDragReorder(id: id, axis: axis))
            .contextMenu { NavItemMenu(id: id, axis: axis, view: view) }
    }

    /// Empty bar / sidebar space: Show hidden… and Reset order.
    func navArrangeMenu() -> some View {
        contentShape(Rectangle()).contextMenu { NavBarMenu() }
    }
}
