import SwiftUI

// Poster hover "Expand" (Settings → General → Advanced → Poster hover), on Home's poster rows: a poster the mouse rests
// on opens sideways into its wide picture, with the logo, year and ratings; the others slide aside. Nothing in the row
// is laid out again or scrolled: the cards only move by an offset. Everywhere else Expand looks like Standard.

/// Sizes and the arithmetic of the move. Pure, tested in Tests/ExpandingCardTests.swift.
enum ExpandMath {
    static let poster: CGFloat = 150
    static let height: CGFloat = 225
    /// 16:9 at the poster's height
    static let wide: CGFloat = 400
    static var extra: CGFloat { wide - poster }
    /// Resting time before a poster opens; shorter while another one is open (moving along the row)
    static let openDelay = 0.25
    static let nextDelay = 0.12
    /// An open one stays this long after the mouse left, so crossing a gap doesn't close it
    static let closeDelay = 0.12
    /// Kept free at the window's edge, and around the pointer
    static let edge: CGFloat = 16

    /// How far the opened card moves left. `x`: its left edge at rest; `visible`: the part of the row in view; `pointer`:
    /// the mouse. All of it stays in view, and the mouse stays on it.
    static func shift(x: CGFloat, visible: ClosedRange<CGFloat>, pointer: CGFloat?) -> CGFloat {
        var s = max(0, x + wide + edge - visible.upperBound)
        s = min(s, max(0, x - visible.lowerBound))
        if let p = pointer {
            s = max(s, x + edge - p)
            s = min(s, x + wide - edge - p)
        }
        return min(extra, max(0, s))
    }

    /// Where card `index` goes while card `open` is open and moved left by `shift`.
    static func offset(index: Int, open: Int?, shift: CGFloat) -> CGFloat {
        guard let open else { return 0 }
        return index <= open ? -shift : extra - shift
    }
}

/// Where a row's cards are: read only at the moment one opens.
@MainActor
struct ExpandPlace {
    let finder: ScrollFinder
    let count: Int
    let spacing: CGFloat
    /// The row is at least this wide (few posters: room to open)
    let minWidth: CGFloat

    func shift(index: Int) -> CGFloat {
        guard let sv = finder.scrollView, let doc = sv.documentView else { return 0 }
        let step = ExpandMath.poster + spacing
        let content = max(minWidth, CGFloat(count) * step - spacing)
        let lead = max(0, (doc.frame.width - content) / 2)   // the row's margin, if it's inside the document
        let clip = sv.contentView.bounds
        let mouse = doc.window.map { doc.convert($0.mouseLocationOutsideOfEventStream, from: nil).x - lead }
        return ExpandMath.shift(x: CGFloat(index) * step, visible: (clip.minX - lead)...(clip.maxX - lead), pointer: mouse)
    }
}

/// Which poster of one row is open.
@MainActor
final class PosterExpandRow: ObservableObject {
    struct Open: Equatable { var index: Int; var shift: CGFloat }
    @Published private(set) var open: Open?
    private var pointerOn: Int?
    private var task: Task<Void, Never>?

    func hover(_ index: Int, _ inside: Bool, place: ExpandPlace) {
        if inside {
            pointerOn = index
            task?.cancel()
            guard open?.index != index else { return }
            after(open == nil ? ExpandMath.openDelay : ExpandMath.nextDelay) { row in
                row.open = Open(index: index, shift: place.shift(index: index))
            }
        } else if pointerOn == index {
            pointerOn = nil
            task?.cancel()
            guard open != nil else { return }
            after(ExpandMath.closeDelay) { row in row.open = nil }
        }
    }

    private func after(_ seconds: Double, _ act: @escaping @MainActor (PosterExpandRow) -> Void) {
        task = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled, let self else { return }
            act(self)
        }
    }
}

/// What a card in such a row gets to know: whether it's the open one, and where to report the mouse.
struct PosterExpand: Equatable {
    let index: Int
    let isOpen: Bool
    let report: @MainActor (Bool) -> Void
    nonisolated static func == (a: PosterExpand, b: PosterExpand) -> Bool { a.index == b.index && a.isOpen == b.isOpen }
}

private struct PosterExpandKey: EnvironmentKey { static var defaultValue: PosterExpand? { nil } }
extension EnvironmentValues {
    /// Set only in a row that expands its posters.
    var posterExpand: PosterExpand? {
        get { self[PosterExpandKey.self] }
        set { self[PosterExpandKey.self] = newValue }
    }
}

/// On each card of a row; `index` nil: the row doesn't expand.
struct PosterExpandSlot: ViewModifier {
    let index: Int?
    @ObservedObject var row: PosterExpandRow
    let place: ExpandPlace
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @ViewBuilder func body(content: Content) -> some View {
        if let index {
            let open = row.open
            let me = PosterExpand(index: index, isOpen: open?.index == index) { [row, place] h in row.hover(index, h, place: place) }
            content
                .environment(\.posterExpand, me)
                .offset(x: ExpandMath.offset(index: index, open: open?.index, shift: open?.shift ?? 0))
                .animation(Glass3DTokens.Motion.resolved(Glass3DTokens.Motion.spring, reduceMotion: reduceMotion), value: open)
                .zIndex(open?.index == index ? 1 : 0)
        } else {
            content
        }
    }
}

/// The card: a poster that opens into its wide picture. Its slot in the row stays 150 pt wide.
struct ExpandingPosterFace: View {
    let item: Item
    let played: Bool
    let imageURL: URL?
    let backdropURL: URL?
    let logoURL: URL?
    let resume: Double?
    let accent: Color
    let showTitle: Bool
    let showYear: Bool
    let showRatings: Bool
    let centered: Bool
    let expand: PosterExpand
    @State private var hover = false
    /// The wide picture and the logo are only loaded once the mouse was on the poster
    @State private var wanted = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var open: Bool { expand.isOpen }

    var body: some View {
        VStack(alignment: .leading, spacing: Glass3DTokens.Space.s) {
            picture
            if showTitle || showYear || showRatings { caption }
        }
        .contentShape(Rectangle())
        .scrollHover($hover)
        .onChange(of: hover) { _, h in
            if h { wanted = true }
            expand.report(h)
        }
        .onDisappear { expand.report(false) }
    }

    private var picture: some View {
        layers
            .frame(width: open ? ExpandMath.wide : ExpandMath.poster, height: ExpandMath.height, alignment: .leading)
            .background(Color.black)
            .clipShape(RoundedRectangle(cornerRadius: Glass3DTokens.Radius.field, style: .circular))
            .overlay { edge }
            .overlay { PosterBadgesOverlay(item: item, hover: hover).environment(\.posterBadgeHalo, hover) }
            .animation(Glass3DTokens.Motion.resolved(Glass3DTokens.Motion.spring, reduceMotion: reduceMotion), value: open)
    }

    private var layers: some View {
        ZStack(alignment: .leading) {
            poster
            if wanted { backdrop.opacity(open ? 1 : 0) }
            if let resume { ResumeRingMark(fraction: resume) }
        }
    }

    private var poster: some View {
        CachedImage(url: imageURL) { p in
            p.resizable().aspectRatio(contentMode: .fill)
        } placeholder: {
            ZStack { Color(white: 0.15); Text(item.Name).cvFont(10, weight: .regular).padding(Glass3DTokens.Space.s) }
        }
        .frame(width: ExpandMath.poster, height: ExpandMath.height).clipped()
        .watchedDim(played)
    }

    private var backdrop: some View {
        CachedImage(url: backdropURL) { p in
            p.resizable().aspectRatio(contentMode: .fill)
        } placeholder: {
            Color.clear
        }
        .frame(width: ExpandMath.wide, height: ExpandMath.height).clipped()
        .overlay {
            LinearGradient(colors: [.black.opacity(0.8), .clear], startPoint: .bottomLeading, endPoint: .center)
        }
        .overlay(alignment: .bottomLeading) { info }
        .allowsHitTesting(false)
    }

    private var info: some View {
        VStack(alignment: .leading, spacing: Glass3DTokens.Space.s) {
            logo
            PosterCaptionText(item: item, showYear: true, showRatings: true, size: 12, color: .white)
        }
        .padding(Glass3DTokens.Space.l)
        // A collection's disc and film count sit in this corner
        .padding(.bottom, item.isBox ? Glass3DTokens.Space.xl : 0)
    }

    private var logo: some View {
        CachedImage(url: logoURL) { phase in
            if let img = phase.image {
                img.resizable().aspectRatio(contentMode: .fit).frame(maxWidth: 190, maxHeight: 64, alignment: .bottomLeading)
            } else if logoURL == nil || phase.error != nil {
                Text(item.heroTitle).cvFont(18, weight: .bold).foregroundColor(.white).lineLimit(2).frame(maxWidth: 250, alignment: .leading)
            }
        }
    }

    /// At rest the other posters' glass edge, open a bright rim around the wide picture
    private var edge: some View {
        ZStack(alignment: .leading) {
            Color.clear.frame(width: ExpandMath.poster, height: ExpandMath.height)
                .modifier(ClassicLightCard(radius: Glass3DTokens.Radius.field, hover: hover, accent: accent,
                                           size: CGSize(width: ExpandMath.poster, height: ExpandMath.height), glow: false))
                .opacity(open ? 0 : 1)
            LivingRim(radius: Glass3DTokens.Radius.field, lit: true).opacity(open ? 1 : 0)
        }
        .allowsHitTesting(false)
    }

    /// Fades while open: the wide picture shows the same
    private var caption: some View {
        VStack(alignment: centered ? .center : .leading, spacing: Glass3DTokens.Space.xs) {
            if showTitle { Text(item.Name).cvFont(12, weight: .regular).lineLimit(1) }
            if showYear || showRatings { PosterCaptionText(item: item, showYear: showYear, showRatings: showRatings) }
        }
        .multilineTextAlignment(centered ? .center : .leading)
        .frame(width: ExpandMath.poster, alignment: centered ? .center : .leading)
        .opacity(open ? 0 : 1)
        .animation(Glass3DTokens.Motion.fast, value: open)
    }
}
