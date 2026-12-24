import SwiftUI
import AppKit

extension View {
    /// Tooltip plus the name VoiceOver reads, for controls that show only an icon (`.help` alone is only a hint).
    func helpLabel(_ text: String) -> some View { tip(text).accessibilityHint(text).accessibilityLabel(text) }

    /// Tooltip: a small bubble under the control in the background color from Settings. SwiftUI's `.help`
    /// restarts its timer whenever the view redraws, and cards redraw on hover, so its tooltips often never showed.
    /// An empty text shows none.
    func tip(_ text: String) -> some View { modifier(HoverTip(text: text)) }
}

/// Tooltip bubbles of one window. They are drawn in a layer on top of the whole window (`tipLayer()` on the
/// root view), so text and pictures drawn after the control never cover them.
final class TipCenter: ObservableObject {
    struct Tip: Equatable { let id: UUID; let text: String; let frame: CGRect }
    @Published var tip: Tip?
    func show(_ t: Tip) { tip = t }
    func hide(_ id: UUID) { if tip?.id == id { tip = nil } }
}

private struct TipCenterKey: EnvironmentKey { static var defaultValue: TipCenter? { nil } }
extension EnvironmentValues {
    var tipCenter: TipCenter? {
        get { self[TipCenterKey.self] }
        set { self[TipCenterKey.self] = newValue }
    }
}

/// The bubble: white text on the background color chosen in Settings, slightly see-through, with a thin light edge.
private struct TipBubble: View {
    let text: String
    @Environment(\.appBG) private var bg
    @Environment(\.classicGlass) private var classic   // Classic theme: the same glass as the buttons
    var body: some View {
        if classic {
            // Glass pill like the buttons, over a dark tint so the text always reads
            Text(text).cvFont(12, weight: .semibold).foregroundColor(.white).lineLimit(1)
                .padding(.horizontal, Glass3DTokens.Space.m).frame(height: 28)
                .background(Capsule().fill(bg.opacity(0.6)))
                .classicClearGlass()
                .g3Shadow(Glass3DTokens.shadowCard)
                .fixedSize()
        } else {
            Text(text).coveFont(size: 12, weight: .medium).foregroundColor(.white).lineLimit(1)
                .padding(.horizontal, Glass3DTokens.Space.m).frame(height: 24)
                .background(Capsule().fill(bg.opacity(0.85)))   // a little see-through
                .overlay(Capsule().strokeBorder(Color.white.opacity(0.2), lineWidth: 0.75))
                .g3Shadow(Glass3DTokens.shadowMedium)
                .fixedSize()
        }
    }
}

/// Where a tooltip goes: centred under its control, above it when there is no room below, and always wholly
/// inside the window (8 pt from every edge), however long its text.
enum TipPlacement {
    static let margin: CGFloat = 8
    static let gap: CGFloat = 8
    /// Whether the whole bubble has room under or above its control. In a popover there may be none: no tip then.
    static func fits(anchor: CGRect, bubble: CGSize, container: CGSize) -> Bool {
        let needed = gap + bubble.height + margin
        return bubble.width + 2 * margin <= container.width
            && (anchor.maxY + needed <= container.height || anchor.minY - needed >= 0)
    }
    static func position(anchor: CGRect, bubble: CGSize, container: CGSize) -> CGPoint {
        let halfW = bubble.width / 2, halfH = bubble.height / 2
        let minX = margin + halfW, maxX = container.width - margin - halfW
        let x = maxX >= minX ? min(max(anchor.midX, minX), maxX) : container.width / 2
        let below = anchor.maxY + gap + halfH
        let above = anchor.minY - gap - halfH
        var y = below + halfH + margin <= container.height ? below : above
        y = min(max(y, margin + halfH), max(container.height - margin - halfH, margin + halfH))
        return CGPoint(x: x, y: y)
    }
    /// The bubble's size before it has been measured: the text's width at 12 pt plus its padding.
    static func estimate(_ text: String) -> CGSize {
        let w = (text as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 12, weight: .semibold)]).width
        return CGSize(width: ceil(w) + 26, height: 28)
    }
}

/// Draws the window's tooltip on top of everything, centered just below its control (kept inside the window).
private struct TipLayer: View {
    @ObservedObject var center: TipCenter
    /// Popovers: a tip without room isn't shown
    var onlyIfItFits = false
    @State private var measured: (text: String, size: CGSize)?
    var body: some View {
        GeometryReader { g in
            if let t = center.tip {
                let size = measured.flatMap { $0.text == t.text ? $0.size : nil } ?? TipPlacement.estimate(t.text)
                TipBubble(text: t.text)
                    .background(GeometryReader { b in
                        Color.clear
                            .onAppear { measured = (t.text, b.size) }
                            .onChange(of: b.size) { _, s in measured = (t.text, s) }
                    })
                    .position(TipPlacement.position(anchor: t.frame, bubble: size, container: g.size))
                    .opacity(!onlyIfItFits || TipPlacement.fits(anchor: t.frame, bubble: size, container: g.size) ? 1 : 0)
                    .transition(.opacity)
            }
        }
        .allowsHitTesting(false)
        .animation(Glass3DTokens.Motion.fast, value: center.tip)
    }
}

private struct TipLayerModifier: ViewModifier {
    var onlyIfItFits = false
    @StateObject private var center = TipCenter()
    func body(content: Content) -> some View {
        content
            .environment(\.tipCenter, center)
            .coordinateSpace(name: "tipLayer")
            .overlay { TipLayer(center: center, onlyIfItFits: onlyIfItFits) }
    }
}

extension View {
    /// Root of a window: tooltips inside it are drawn over everything else.
    func tipLayer() -> some View { modifier(TipLayerModifier()) }

    /// The content of every `.popover(`: it is a window of its own, but inherits the main window's tooltips, which
    /// then showed at the main window's top left. Its tooltips are drawn inside it, or not at all without room.
    func popoverTips() -> some View { modifier(TipLayerModifier(onlyIfItFits: true)) }
}

/// The bubble exists only while the pointer rests on the view, so idle controls carry nothing extra. Inside a
/// `tipLayer()` it is drawn on top of the window; elsewhere (sheets) under the control itself.
private struct HoverTip: ViewModifier {
    let text: String
    @State private var hover = false
    @State private var shown = false
    @State private var id = UUID()
    @Environment(\.tipCenter) private var center
    func body(content: Content) -> some View {
        content
            // The frame reader exists only while the bubble shows (a reader on every badge of every poster
            // was laid out again on each scroll frame)
            .overlay {
                if shown && !text.isEmpty {
                GeometryReader { g in
                        if let center {
                            let f = g.frame(in: .named("tipLayer"))
                            Color.clear
                                .onAppear { center.show(.init(id: id, text: text, frame: f)) }
                                .onDisappear { center.hide(id) }
                        } else {
                            TipBubble(text: text).position(x: g.size.width / 2, y: g.size.height + 8 + 12)
                        }
                }
                .allowsHitTesting(false)
                }
            }
            .zIndex(shown ? 1 : 0)
            .scrollHover($hover, hand: false)   // a tooltip isn't clickable
            .onHover { if !$0 { shown = false } }
            .onDisappear { center?.hide(id) }
            // Shows after the pointer rests a moment, as a system tooltip does
            .task(id: hover) {
                guard hover else { return }
                try? await Task.sleep(nanoseconds: 600_000_000)
                if !Task.isCancelled { shown = true }
            }
    }
}

