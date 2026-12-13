import SwiftUI

// Classic theme pills, copied from the reference "Play S7:E21" button and tinted with the accent from Settings:
// flat frosted glass that fades from left to right until almost clear, crisp hairline rim and fine light lines at the top and the
// bottom.

/// The glass behind a Classic pill on macOS before 26 (drawn by hand).
struct ClassicGlassPill: View {
    @AppStorage("accent") private var accentName = "red"
    var body: some View {
        let accent = Theme.accent(accentName)
        GeometryReader { g in
            let w = g.size.width, h = g.size.height
            ZStack {
                // frosted, dark accent-tinted glass on the left, fading to almost clear on the right
                Group {
                    Capsule().fill(.ultraThinMaterial).opacity(0.6)
                    Capsule().fill(Color.black.opacity(0.25))
                    Capsule().fill(accent.opacity(0.35))
                }.mask(Capsule().fill(LinearGradient(colors: [.black, .black.opacity(0.05)], startPoint: .leading, endPoint: .trailing)))
                // light lines: a fine white one at the top, a bright accent one at the bottom
                Capsule().fill(LinearGradient(colors: [.clear, .white.opacity(0.55), .clear], startPoint: .leading, endPoint: .trailing))
                    .frame(width: w * 0.6, height: 1).position(x: w / 2, y: 1)
                Capsule().fill(LinearGradient(colors: [.clear, accent, .clear], startPoint: .leading, endPoint: .trailing))
                    .frame(width: w * 0.6, height: 1.5).position(x: w / 2, y: h - 1)
                Capsule().fill(LinearGradient(colors: [.clear, .white.opacity(0.45), .clear], startPoint: .leading, endPoint: .trailing))
                    .frame(width: w * 0.45, height: 1).position(x: w / 2, y: h - 1)
                // crisp rim: accent hairline lit white at the top and bottom, a dark hairline just inside it
                Capsule().strokeBorder(accent.opacity(0.8), lineWidth: 1)
                Capsule().strokeBorder(LinearGradient(colors: [.white.opacity(0.5), .clear, .white.opacity(0.35)],
                                                      startPoint: .top, endPoint: .bottom), lineWidth: 1)
                Capsule().strokeBorder(Color.black.opacity(0.35), lineWidth: 0.5).padding(1)
            }
            .clipShape(Capsule())
        }
        .brightness(0.08)
        .shadow(color: .black.opacity(0.4), radius: 1, y: 1)    // tight contact shadow for a sharp outline
    }
}

/// White label on accent glass.
struct ClassicGlassPillStyle: ViewModifier {
    /// Set: this tall; with `iconOnly` a circle showing just the icon (the title is the tooltip).
    var size: CGFloat? = nil
    var iconOnly = true
    @AppStorage("accent") private var accentName = "red"
    @State private var hover = false
    func body(content: Content) -> some View {
        styled(content).contentShape(Capsule())   // the whole pill clicks
            .pillHoverEffect(hover: hover, in: Capsule())   // Settings → General → Advanced → Pill hover (press: the button style)
            .onHover { h in withAnimation(Glass3DTokens.Motion.fast) { hover = h } }
    }
    /// Under the mouse: Settings → General → Hover effect (fogged mirror or soft accent glow).
    var hoverTint: some View { ClassicHoverEffect(shown: hover).opacity(hover ? 1 : 0) }
    @ViewBuilder func styled(_ content: Content) -> some View {
        if #available(macOS 26, *) {
            // System glass, untinted: lenses the page behind it, with light catching the edges and reacting to the
            // pointer
            sized(content).glossyLettering()
                .background(hoverTint)
                .background(ClassicGlassBacking(shape: Capsule()))
                .background(ClassicGlassFrost(shape: Capsule()))   // Settings → General → Glass
                .glassEffect(.clear.interactive(), in: Capsule())   // the clearest glass
        } else {
            sized(content).glossyLettering().background(hoverTint).background(ClassicGlassPill())
                .background(ClassicGlassFrost(shape: Capsule()))
        }
    }
    private var accent: Color { Theme.accent(accentName) }
    @ViewBuilder func sized(_ content: Content) -> some View {
        if let size, iconOnly {
            content.labelStyle(.iconOnly).cvFont(size * 0.36, weight: .medium)
                .frame(width: size, height: size)
        } else if let size {
            // One line, as wide as its text (owner: "59:15" wrapped to two lines when the row was tight)
            content.cvFont(size * 0.36, weight: .medium).monospacedDigit()
                .lineLimit(1).fixedSize(horizontal: true, vertical: false)
                .padding(.horizontal, size * 0.38)
                .frame(minWidth: size, minHeight: size, maxHeight: size)
        } else { content }
    }
}

/// Play-button glass behind any shape (the top bar's sections, search box, info pill); a faint fill on macOS
/// before 26.
struct ClassicClearGlass<S: Shape>: ViewModifier {
    let shape: S
    /// false: still glass that does not react to the pointer (labels, not buttons)
    var interactive = true
    /// false: a panel or card (not a control), which the Glass setting leaves alone
    var frost = true
    @ViewBuilder func body(content: Content) -> some View {
        if #available(macOS 26, *) {
            content.background(ClassicGlassBacking(shape: shape))
                .background { if frost { ClassicGlassFrost(shape: shape) } }
                .glassEffect(interactive ? .clear.interactive() : .clear, in: shape)
                .contentShape(shape)   // the whole glass shape clicks
        }
        else {
            content.background(shape.fill(Color.white.opacity(0.1)))
                .background { if frost { ClassicGlassFrost(shape: shape) } }
                .contentShape(shape)
        }
    }
}

/// Faint light under the glass: a top-lit fill and a hairline rim. Clear glass over a plain background (the top
/// bar, the search box once results fill the page) otherwise shows almost nothing; with this it keeps the look it
/// has over a picture.
struct ClassicGlassBacking<S: Shape>: View {
    let shape: S
    var body: some View {
        shape.fill(LinearGradient(colors: [.white.opacity(0.12), .white.opacity(0.03)], startPoint: .top, endPoint: .bottom))
            .overlay(shape.stroke(LinearGradient(colors: [.white.opacity(0.35), .white.opacity(0.08), .white.opacity(0.2)],
                                                 startPoint: .top, endPoint: .bottom), lineWidth: 0.75))
    }
}

/// Cards framed as a pane of glass: light catches the edge at the top-left and bottom-right corners (fading along
/// the sides), the edge itself looks frosted (a soft light bevel just inside it), and a faint sheen lies over the
/// top. Under the mouse the edge lights up and the card gives off a soft accent glow.
struct ClassicGlassCard: ViewModifier {
    let radius: CGFloat
    /// The card's size, when it's fixed: the finish is then drawn once into a picture and reused (see Raster)
    var size: CGSize? = nil
    @AppStorage("accent") private var accentName = "red"
    @State private var hover = false
    @Environment(\.displayScale) private var scale
    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .circular)
        let accent = Theme.accent(accentName)
        return content
            .overlay {
                if let size {
                    Raster.view("glass\(size.width)x\(size.height)r\(radius)h\(hover)", scale: scale, pad: 0) {
                        finish(shape).frame(width: size.width, height: size.height)
                    }
                    .allowsHitTesting(false)
                } else {
                    finish(shape)
                }
            }
            // accent glow behind a hovered card; drawn only then (a shadow on every card made scrolling drag)
            .background { if hover { HoverGlow(shape: shape, accent: accent) } }
            .scrollHover($hover, animation: Glass3DTokens.Motion.standard)
    }

    func finish(_ shape: RoundedRectangle) -> some View {
        let lit = hover ? 1.0 : 0.7
        return ZStack {
                    // faint sheen over the upper part
                    shape.fill(LinearGradient(stops: [.init(color: .white.opacity(0.12), location: 0),
                                                      .init(color: .clear, location: 0.4)],
                                              startPoint: .top, endPoint: .bottom))
                    // frosted bevel: soft light just inside the edge, as stacked strokes (a blur per card made
                    // scrolling drag)
                    let bevel = hover ? 0.08 : 0.05
                    shape.strokeBorder(Color.white.opacity(bevel), lineWidth: 7)
                    shape.strokeBorder(Color.white.opacity(bevel), lineWidth: 4)
                    shape.strokeBorder(Color.white.opacity(bevel), lineWidth: 2)
                    // edge light: bright at the top-left and bottom-right corners, fading along the sides
                    shape.strokeBorder(LinearGradient(stops: [.init(color: .white.opacity(0.9 * lit), location: 0),
                                                              .init(color: .white.opacity(0.12 * lit), location: 0.3),
                                                              .init(color: .white.opacity(0.06 * lit), location: 0.5),
                                                              .init(color: .white.opacity(0.12 * lit), location: 0.7),
                                                              .init(color: .white.opacity(0.9 * lit), location: 1)],
                                                      startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: 1.2)
                }
                .clipShape(shape)
                .allowsHitTesting(false)
    }
}

/// The accent glow behind a hovered card: the card's outline casting a soft accent shadow, as the AppKit poster
/// grid draws it (a shadow layer, see PosterGridCell), so both look the same. Only the part outside the card shows:
/// a watched poster is see-through, and the shape under it turned it red.
struct HoverGlow: View {
    let shape: RoundedRectangle
    let accent: Color
    var body: some View {
        shape.fill(accent).shadow(color: accent.opacity(0.45), radius: 14)
            .mask {
                Rectangle().padding(-60)
                    .overlay(shape.blendMode(.destinationOut))
                    .compositingGroup()
            }
    }
}

/// ClassicGlassCard's look in two layers, for posters in long grids: the top sheen and the bright corner edge,
/// without the bevel strokes, the clip and a hover tracker of its own (the poster passes its hover in). The
/// accent glow is drawn only behind the hovered poster.
struct ClassicLightCard: ViewModifier {
    let radius: CGFloat
    var hover = false
    var accent: Color = .clear
    /// The card's size, when it's fixed: the edge is then drawn once into a picture and reused (see Raster)
    var size: CGSize? = nil
    /// For cards that don't pass their hover in (episodes): follows the pointer itself
    var tracksHover = false
    /// The accent glow behind a hovered card; the AppKit poster grid draws its own (a layer, see PosterGridCell)
    var glow = true
    @State private var ownHover = false
    /// The card's size when it isn't fixed (episode tiles follow the window width), measured once per change
    @State private var measured: CGSize?
    @Environment(\.displayScale) private var scale
    /// The pointer is on one of the card's own controls (centre Play, Resume ring): the card stays unlit
    @Environment(\.thumbnailInnerHovered) private var innerHovered
    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .circular)
        let hover = ThumbnailHover.cardLit(hover: self.hover || ownHover, innerControl: innerHovered)
        let lit = hover ? 1.0 : 0.7
        return content
            .modifier(MeasureSize(enabled: size == nil, size: $measured))
            .overlay {
                Group {
                    if let size = size ?? measured, size.width > 0 {
                        Raster.view("edge\(size.width)x\(size.height)r\(radius)l\(lit)", scale: scale, pad: 0) {
                            edge(shape, lit: lit).frame(width: size.width, height: size.height)
                        }
                    } else {
                        edge(shape, lit: lit)
                    }
                }
                // The edge is only light: clicks go through it to the buttons under it (Resume, Watched, Favorite)
                .allowsHitTesting(false)
            }
            .background { if hover && glow { HoverGlow(shape: shape, accent: accent).allowsHitTesting(false) } }
            .scrollHover($ownHover, animation: Glass3DTokens.Motion.standard, enabled: tracksHover)
    }

    func edge(_ shape: RoundedRectangle, lit: Double) -> some View {
                ZStack {
                    shape.fill(LinearGradient(stops: [.init(color: .white.opacity(0.12), location: 0),
                                                      .init(color: .clear, location: 0.4)],
                                              startPoint: .top, endPoint: .bottom))
                    shape.strokeBorder(LinearGradient(stops: [.init(color: .white.opacity(0.9 * lit), location: 0),
                                                              .init(color: .white.opacity(0.12 * lit), location: 0.3),
                                                              .init(color: .white.opacity(0.06 * lit), location: 0.5),
                                                              .init(color: .white.opacity(0.12 * lit), location: 0.7),
                                                              .init(color: .white.opacity(0.9 * lit), location: 1)],
                                                      startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: 1.2)
                }
                .allowsHitTesting(false)
    }
}

/// Reports a view's size (rounded to whole points) when it changes, on macOS 15 and later; earlier, nothing.
private struct MeasureSize: ViewModifier {
    let enabled: Bool
    @Binding var size: CGSize?
    func body(content: Content) -> some View {
        if enabled, #available(macOS 15, *) {
            content.onGeometryChange(for: CGSize.self) {
                CGSize(width: $0.size.width.rounded(), height: $0.size.height.rounded())
            } action: { size = $0 }
        } else {
            content
        }
    }
}

/// The Glass3D hover look, as chosen in Settings → General → Hover effect.
struct ClassicHoverEffect: View {
    /// Whether the pointer is on it (callers fade it with opacity; the Liquid lens also scales in)
    var shown = true
    /// Spotlight: the pointer inside the pill (nil: centred)
    var location: CGPoint? = nil
    @AppStorage("classicHover") private var style = "fog"   // HoverStyle.options keys; unknown → "fog"
    @AppStorage("accent") private var accentName = "red"
    var body: some View {
        let style = HoverStyle.normalized(style)
        if style == "slide" {
            SlidingLight()   // outside the top bar (or before the bar's shared light): a plain fade
        } else if style == "spot" {
            HoverSpotlight(location: location)
        } else if style == "underline" {
            HoverUnderline(shown: shown)
        } else if style == "frost" {
            HoverFrostedRise(shown: shown)
        } else if style == "pulse" {
            HoverColourPulse(shown: shown)
        } else if style == "glass" {
            Glass3DLiquidLens(shown: shown)   // Liquid lens (replaces the old flat "Glass pill")
        } else if style == "glow" {
            SoftAccentGlow(shape: Capsule())
        } else {
            FoggedGlass(shape: Capsule())
        }
    }
}

/// A fogged mirror (polished): an even frosted pane instead of random mist patches. What's behind goes soft,
/// a milky layer that is denser at the bottom (as fog settles), a light top edge like breath on glass catching
/// the light, a faint accent breath, and a hairline inner rim. Only drawn while hovered.
struct FoggedGlass<S: Shape>: View {
    let shape: S
    @AppStorage("accent") private var accentName = "red"
    var body: some View {
        let accent = Theme.accent(accentName)
        ZStack {
            shape.fill(.ultraThinMaterial)                                  // frosted: what is behind goes soft
            shape.fill(LinearGradient(stops: [.init(color: .white.opacity(0.10), location: 0),
                                              .init(color: .white.opacity(0.16), location: 0.55),
                                              .init(color: .white.opacity(0.24), location: 1)],
                                      startPoint: .top, endPoint: .bottom))  // milky, settling low
            shape.fill(accent.opacity(0.08))                                 // a breath of the accent
            shape.fill(LinearGradient(colors: [.white.opacity(0.22), .clear], startPoint: .top, endPoint: .center))
                .blendMode(.plusLighter).opacity(0.6)                        // light on the top edge
            shape.stroke(LinearGradient(colors: [.white.opacity(0.45), .white.opacity(0.10)],
                                        startPoint: .top, endPoint: .bottom), lineWidth: 1.5)   // half clipped: a 0.75 pt inner rim
        }
        .clipShape(shape)
        .compositingGroup()
    }
}

/// Soft glow (polished): the accent light rises from the bottom inside the pill and fades out upward, with a
/// thin accent rim and a gentle halo around it, instead of a blurred blob that bled past the edges.
struct SoftAccentGlow<S: Shape>: View {
    let shape: S
    @AppStorage("accent") private var accentName = "red"
    var body: some View {
        let a = Theme.accent(accentName)
        ZStack {
            shape.fill(LinearGradient(stops: [.init(color: a.opacity(0.0), location: 0),
                                              .init(color: a.opacity(0.18), location: 0.5),
                                              .init(color: a.opacity(0.42), location: 1)],
                                      startPoint: .top, endPoint: .bottom))
            shape.fill(RadialGradient(colors: [a.opacity(0.35), .clear], center: .bottom,
                                      startRadius: 0, endRadius: 60))
            shape.stroke(LinearGradient(colors: [a.opacity(0.25), a.opacity(0.75)],
                                        startPoint: .top, endPoint: .bottom), lineWidth: 2)   // half clipped: a 1 pt inner rim
        }
        .clipShape(shape)
        .shadow(color: a.opacity(0.45), radius: 8, y: 2)                   // a soft halo, not a smear
    }
}

/// True inside the main window (set by ClassicRootView): tooltips there use the glass bubble; the separate
/// windows (Settings, About…) keep the plain one.
private struct ClassicGlassKey: EnvironmentKey { static let defaultValue = false }
extension EnvironmentValues {
    var classicGlass: Bool {
        get { self[ClassicGlassKey.self] }
        set { self[ClassicGlassKey.self] = newValue }
    }
}

extension View {
    /// The top bar's glossy lettering (white fading to light grey, soft shadow) for a button's name and icon.
    /// Parts that set their own color (the rating star, the heart) keep it.
    func glossyLettering() -> some View {
        foregroundStyle(LinearGradient(colors: [.white, Color(white: 0.92), Color(white: 0.62)],
                                       startPoint: .top, endPoint: .bottom))
            .shadow(color: .black.opacity(0.6), radius: 3, x: 1, y: 3)
    }
    func classicClearGlass() -> some View { modifier(ClassicClearGlass(shape: Capsule())) }
    /// The banner Play button's glass pill, only when `on` (the selected top-bar section).
    @ViewBuilder func classicSelectedPill(_ on: Bool) -> some View {
        if on { classicGlassPill() } else { self }
    }
    /// The selected option of a strip of choices (top bar sections, view switches): Play-button glass.
    @ViewBuilder func classicSelectedGlass(_ on: Bool) -> some View {
        if on { modifier(ClassicClearGlass(shape: Capsule())) } else { self }
    }
    /// Classic pill look: white label on accent glass.
    func classicGlassPill(size: CGFloat? = nil, iconOnly: Bool = true) -> some View {
        modifier(ClassicGlassPillStyle(size: size, iconOnly: iconOnly))
    }
    /// The primary action (Sign In, Try Again): the glass pill over an accent fill.
    func classicPrimaryPill(size: CGFloat? = nil, iconOnly: Bool = false) -> some View {
        modifier(ClassicPrimaryFill()).classicGlassPill(size: size, iconOnly: iconOnly)
    }
}

/// The accent fill under a primary Glass3D pill.
struct ClassicPrimaryFill: ViewModifier {
    @AppStorage("accent") private var accentName = "red"
    func body(content: Content) -> some View {
        let a = Theme.accent(accentName)
        return content.background(Capsule().fill(LinearGradient(colors: [a.opacity(0.85), a.opacity(0.6)],
                                                                startPoint: .top, endPoint: .bottom)))
    }
}
