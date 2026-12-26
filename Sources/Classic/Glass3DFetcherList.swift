import SwiftUI

// One downloader list of Manage server → Libraries → Options…: a checkbox per source and a ≡ handle that reorders
// them by dragging, like Settings → Home & Libraries (HomeLibrariesTab.dragHandle). Rules: LibraryOptionsEdit.

struct FetcherListView: View {
    let title: String
    let rows: [FetcherRow]
    let set: ([FetcherRow]) -> Void

    /// The list as it was when the drag began: every new order is worked out from it, never from the live rows.
    private struct Drag {
        let id: String
        let rows: [FetcherRow]
        let from: Int
        var to: Int
    }
    @State private var drag: Drag?
    /// Falls back to false however the drag ends, also when macOS cancels it (then onEnded isn't called).
    @GestureState private var pressing = false
    @AppStorage("textSize") private var textSize = "default"
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    static let rowSpacing: CGFloat = 2
    static let baseRowHeight: CGFloat = 20
    /// Every row has the same height (so a drag step is exact), growing with the text size.
    static func rowHeight(scale: CGFloat) -> CGFloat { max(baseRowHeight, TextScale.scaledSize(base: baseRowHeight, scale: scale)) }

    private var rowHeight: CGFloat {
        Self.rowHeight(scale: TextScale.combined(system: TextScale.system(dynamicTypeSize), inApp: TextScale.inApp(textSize)))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Glass3DTokens.Space.xs) {
            Text(title).cvFont(12, weight: .semibold).foregroundColor(Glass3DTokens.Grey.primary)
            VStack(spacing: Self.rowSpacing) {
                ForEach(rows) { r in
                    row(r).zIndex(drag?.id == r.id ? 1 : 0)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .onChange(of: pressing) { _, on in if !on { drag = nil } }
    }

    private func row(_ r: FetcherRow) -> some View {
        HStack(spacing: Glass3DTokens.Space.s) {
            Toggle(isOn: Binding(get: { r.enabled }, set: { _ in set(LibraryOptionsEdit.toggled(rows, name: r.name)) })) {
                Text(r.name).cvFont(12).lineLimit(1).truncationMode(.tail)
                    .foregroundColor(r.enabled ? .white : Glass3DTokens.Grey.secondary)
            }.toggleStyle(.checkbox)
            Spacer(minLength: 0)
            FetcherDragHandle(size: rowHeight, active: drag?.id == r.id)
                .highPriorityGesture(dragGesture(r.id))
                .tip("Drag to reorder")
        }
        .frame(height: rowHeight)
    }

    private func dragGesture(_ id: String) -> some Gesture {
        DragGesture(minimumDistance: 2, coordinateSpace: .global)
            .updating($pressing) { _, on, _ in on = true }
            .onChanged { v in
                if drag == nil, let from = rows.firstIndex(where: { $0.id == id }) {
                    drag = Drag(id: id, rows: rows, from: from, to: from)
                }
                guard let d = drag, d.id == id else { return }
                let to = LibraryOptionsEdit.dragTarget(from: d.from, translation: v.translation.height,
                                                       step: rowHeight + Self.rowSpacing, count: d.rows.count)
                guard to != d.to else { return }
                drag?.to = to
                withAnimation(Glass3DTokens.Motion.resolved(Glass3DTokens.Motion.fast, reduceMotion: reduceMotion)) {
                    set(LibraryOptionsEdit.moved(d.rows, from: d.from, to: to))
                }
            }
            .onEnded { _ in drag = nil }
    }
}

/// The ≡ handle with the open-hand cursor (also the servers in the profile menu).
struct FetcherDragHandle: View {
    let size: CGFloat
    let active: Bool
    @State private var inside = false

    var body: some View {
        Image(systemName: "line.3.horizontal").cvFont(12, weight: .semibold)
            .foregroundColor(active ? .white : Glass3DTokens.Grey.secondary)
            .frame(width: size, height: size)
            .background(WindowDragBlocker())
            .contentShape(Rectangle())
            .onHover { hover($0) }
            .onDisappear { hover(false) }   // window closed under the pointer: don't leave the hand behind
    }

    private func hover(_ on: Bool) {
        guard on != inside else { return }
        inside = on
        if on { NSCursor.openHand.push() } else { NSCursor.pop() }
    }
}

/// Glass windows move by their background (CoveWindowLook.applyGlass). This empty view takes its own area out of
/// that, so a drag starting there never moves the window; the rest of the window still does. It takes no clicks.
struct WindowDragBlocker: NSViewRepresentable {
    final class Blocker: NSView {
        override var mouseDownCanMoveWindow: Bool { false }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
    func makeNSView(context: Context) -> Blocker { Blocker() }
    func updateNSView(_ v: Blocker, context: Context) {}
}
