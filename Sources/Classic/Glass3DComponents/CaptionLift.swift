import SwiftUI

// A poster or thumbnail grows about its centre under the mouse, so its lower edge comes down over the text below it.
// The text moves down by the same amount, with the same motion, and the gap between them stays as it is at rest.
// The library grid (PosterGridCell) does this with Core Animation; the SwiftUI cards with the modifiers below.

/// How far a card is raised now.
struct CaptionLift: Equatable {
    var zoom: CGFloat = 1
    /// Living card's spring instead of the standard ease
    var living = false

    /// How far the lower edge of a picture `height` tall comes down when it grows to `zoom` about its centre.
    static func drop(height: CGFloat, zoom: CGFloat) -> CGFloat { max(0, height * (zoom - 1) / 2) }
}

private struct CaptionLiftReportKey: EnvironmentKey {
    static let defaultValue: Binding<CaptionLift>? = nil
}
private struct CaptionLiftValueKey: EnvironmentKey {
    static let defaultValue = CaptionLift()
}

extension EnvironmentValues {
    /// Set by CaptionLiftScope: the picture inside reports here when it rises.
    var captionLiftReport: Binding<CaptionLift>? {
        get { self[CaptionLiftReportKey.self] }
        set { self[CaptionLiftReportKey.self] = newValue }
    }
    /// The same value, read by the text under the picture.
    var captionLift: CaptionLift {
        get { self[CaptionLiftValueKey.self] }
        set { self[CaptionLiftValueKey.self] = newValue }
    }
}

/// Around a card (picture + text) whose picture tracks the pointer itself (SelfHoverLift, ClassicPosterCard).
struct CaptionLiftScope: ViewModifier {
    @State private var lift = CaptionLift()
    func body(content: Content) -> some View {
        content.environment(\.captionLiftReport, $lift).environment(\.captionLift, lift)
    }
}

/// On the picture: tells the surrounding CaptionLiftScope how far it is raised (nothing outside one).
struct ReportsCaptionLift: ViewModifier {
    let lift: CaptionLift
    @Environment(\.captionLiftReport) private var report
    func body(content: Content) -> some View {
        content.onChange(of: lift) { _, l in report?.wrappedValue = l }
    }
}

/// On the text: moves down with a picture `height` tall raised by `lift`.
struct CaptionDrop: ViewModifier {
    let lift: CaptionLift
    let height: CGFloat
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    func body(content: Content) -> some View {
        content
            .offset(y: CaptionLift.drop(height: height, zoom: lift.zoom))
            .animation(lift.living ? Glass3DTokens.Motion.resolved(Glass3DTokens.Motion.livingCard, reduceMotion: reduceMotion)
                                   : Glass3DTokens.Motion.fast, value: lift)
    }
}

/// On the text inside a CaptionLiftScope.
struct CaptionFollowsLift: ViewModifier {
    let height: CGFloat
    @Environment(\.captionLift) private var lift
    func body(content: Content) -> some View { content.modifier(CaptionDrop(lift: lift, height: height)) }
}
