import AppKit
import SwiftUI

// Settings → General → Poster hover. Standard (the default) is the poster hover as it always was: the 1.06 zoom,
// the lit glass edge and the accent glow. Living card is the option: the poster rises to 1.08× on a spring, a 1 pt
// specular rim brightens, a soft glow in the poster's own dominant colour spreads around it, and the other posters
// of the same row / grid step back a little. Both render paths (the AppKit library grid, PosterGridCell, and the
// SwiftUI cards, ClassicPosterCardFace) branch on this one setting.

/// Settings → General → Poster hover (key "posterHoverStyle").
enum PosterHoverStyle: String, CaseIterable {
    case standard, living
    /// Home's poster rows open the poster into its wide picture (ExpandingCard.swift); as Standard elsewhere
    case expand

    static let key = "posterHoverStyle"
    static let defaultValue: PosterHoverStyle = .standard

    /// Unknown, empty or missing stored values fall back to Standard.
    static func resolve(_ raw: String?) -> PosterHoverStyle { raw.flatMap { PosterHoverStyle(rawValue: $0) } ?? defaultValue }
    static var current: PosterHoverStyle { resolve(UserDefaults.standard.string(forKey: key)) }

    var title: String {
        switch self {
        case .standard: return "Standard"
        case .living: return "Living card"
        case .expand: return "Expand"
        }
    }
    static var options: [(String, String)] { allCases.map { ($0.rawValue, $0.title) } }

    /// The hovered poster's scale. Standard keeps its 1.06 (as before, also with Reduce Motion); Living card rises
    /// to 1.08 and stays still with Reduce Motion (the rim and glow still fade).
    static func zoom(_ s: PosterHoverStyle, hover: Bool, reduceMotion: Bool) -> CGFloat {
        guard hover else { return 1 }
        switch s {
        case .standard, .expand: return PosterBadgeHit.zoom
        case .living: return reduceMotion ? 1 : Glass3DTokens.LivingCard.scale
        }
    }
}

/// Pure helpers of the Living card look (tested in LivingCardHoverTests).
enum LivingCardMath {
    struct RGB: Equatable { var r: Double; var g: Double; var b: Double }
    struct HSB: Equatable { var h: Double; var s: Double; var v: Double }

    /// Opacity of a card while `hovered` (nil: none) is the hovered card of its row / grid.
    static func dim(id: String, hovered: String?) -> Double {
        guard let hovered, hovered != id else { return 1 }
        return Glass3DTokens.LivingCard.dim
    }
    /// Saturation of a card (1 = untouched), by the same rule as `dim`.
    static func saturation(id: String, hovered: String?) -> Double {
        guard let hovered, hovered != id else { return 1 }
        return Glass3DTokens.LivingCard.dimSaturation
    }

    static func hsb(_ c: RGB) -> HSB {
        let mx = max(c.r, c.g, c.b), mn = min(c.r, c.g, c.b), d = mx - mn
        var h = 0.0
        if d > 0 {
            if mx == c.r { h = ((c.g - c.b) / d).truncatingRemainder(dividingBy: 6) }
            else if mx == c.g { h = (c.b - c.r) / d + 2 }
            else { h = (c.r - c.g) / d + 4 }
            h /= 6
            if h < 0 { h += 1 }
        }
        return HSB(h: h, s: mx > 0 ? d / mx : 0, v: mx)
    }

    static func rgb(_ c: HSB) -> RGB {
        let h = (c.h - c.h.rounded(.down)) * 6, i = Int(h) % 6, f = h - h.rounded(.down)
        let p = c.v * (1 - c.s), q = c.v * (1 - c.s * f), t = c.v * (1 - c.s * (1 - f))
        switch i {
        case 0: return RGB(r: c.v, g: t, b: p)
        case 1: return RGB(r: q, g: c.v, b: p)
        case 2: return RGB(r: p, g: c.v, b: t)
        case 3: return RGB(r: p, g: q, b: c.v)
        case 4: return RGB(r: t, g: p, b: c.v)
        default: return RGB(r: c.v, g: p, b: q)
        }
    }

    /// The poster's dominant colour: pixels grouped by hue (grey and very dark ones skipped), weighted by how
    /// colourful and bright they are; the average of the heaviest group. nil when the picture has no colour.
    static func dominant(_ pixels: [RGB]) -> RGB? {
        let lc = Glass3DTokens.LivingCard.self
        let buckets = 12
        var weight = [Double](repeating: 0, count: buckets)
        var sum = [RGB](repeating: RGB(r: 0, g: 0, b: 0), count: buckets)
        for p in pixels {
            let c = hsb(p)
            guard c.s >= lc.sampleMinSaturation, c.v >= lc.sampleMinBrightness else { continue }
            let i = min(buckets - 1, Int(c.h * Double(buckets)))
            let w = c.s * c.v
            weight[i] += w
            sum[i].r += p.r * w; sum[i].g += p.g * w; sum[i].b += p.b * w
        }
        guard let best = weight.indices.max(by: { weight[$0] < weight[$1] }), weight[best] > 0 else { return nil }
        let w = weight[best]
        return RGB(r: sum[best].r / w, g: sum[best].g / w, b: sum[best].b / w)
    }

    /// A little more saturated (clamped) and never too dark, so the glow reads on the dark page.
    static func saturated(_ c: RGB) -> RGB {
        let lc = Glass3DTokens.LivingCard.self
        var x = hsb(c)
        x.s = min(lc.maxSaturation, x.s * lc.saturationBoost)
        x.v = max(lc.minBrightness, x.v)
        return rgb(x)
    }

    /// The glow colour: the sampled colour, saturated; the fallback (the accent) while unknown or colourless.
    static func glow(sampled: RGB?, fallback: RGB) -> RGB { sampled.map(saturated) ?? fallback }

    /// Core Animation spring values for a SwiftUI-style response / damping fraction.
    static func spring(response: Double, damping: Double) -> (stiffness: Double, damping: Double) {
        let w = 2 * Double.pi / response
        return (w * w, 2 * damping * w)
    }
}

extension LivingCardMath.RGB {
    var color: Color { Color(.sRGB, red: r, green: g, blue: b) }
    var nsColor: NSColor { NSColor(srgbRed: r, green: g, blue: b, alpha: 1) }
    init?(_ c: NSColor) {
        guard let s = c.usingColorSpace(.sRGB) else { return nil }
        self.init(r: Double(s.redComponent), g: Double(s.greenComponent), b: Double(s.blueComponent))
    }
}

/// Each poster's glow colour, sampled once off the main thread from a tiny copy of the picture and kept per item id.
/// Only asked while a poster is hovered in Living card mode.
// @unchecked: NSCache is thread-safe but not marked Sendable; everything else is immutable
final class LivingCardAccent: @unchecked Sendable {
    static let shared = LivingCardAccent()
    private final class Box { let rgb: LivingCardMath.RGB?; init(_ r: LivingCardMath.RGB?) { rgb = r } }
    private let cache: NSCache<NSString, Box> = { let c = NSCache<NSString, Box>(); c.countLimit = 2000; return c }()
    private let queue = DispatchQueue(label: "cove.livingCard", qos: .utility)

    /// Known: the sampled colour (or nil inside: the picture has no colour). nil: not sampled yet.
    func cached(_ id: String) -> LivingCardMath.RGB?? {
        guard let b = cache.object(forKey: id as NSString) else { return nil }
        return .some(b.rgb)
    }

    func accent(id: String, url: URL?) async -> LivingCardMath.RGB? {
        if let known = cached(id) { return known }
        guard let url, let img = await ImageCache.shared.image(url),
              let cg = img.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        let rgb: LivingCardMath.RGB? = await withCheckedContinuation { done in
            queue.async { done.resume(returning: Self.sample(cg)) }
        }
        cache.setObject(Box(rgb), forKey: id as NSString)
        return rgb
    }

    /// Draws the picture into a tiny bitmap and finds its dominant colour.
    static func sample(_ cg: CGImage) -> LivingCardMath.RGB? {
        let n = Glass3DTokens.LivingCard.sampleSize
        guard let ctx = CGContext(data: nil, width: n, height: n, bitsPerComponent: 8, bytesPerRow: n * 4,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.interpolationQuality = .medium
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: n, height: n))
        guard let data = ctx.data else { return nil }
        let px = data.bindMemory(to: UInt8.self, capacity: n * n * 4)
        var out: [LivingCardMath.RGB] = []
        out.reserveCapacity(n * n)
        for i in 0..<(n * n) {
            let a = Double(px[i * 4 + 3]) / 255
            guard a > 0.5 else { continue }
            out.append(LivingCardMath.RGB(r: Double(px[i * 4]) / 255 / a, g: Double(px[i * 4 + 1]) / 255 / a,
                                          b: Double(px[i * 4 + 2]) / 255 / a))
        }
        return LivingCardMath.dominant(out)
    }
}

// MARK: - SwiftUI path

/// The hovered card of one row / grid (Living card only): ONE value per container, set by its cards.
struct LivingCardFocus {
    var hovered: String?
    var set: (String?) -> Void
}

private struct LivingCardFocusKey: EnvironmentKey { static var defaultValue: LivingCardFocus? { nil } }
extension EnvironmentValues {
    var livingCardFocus: LivingCardFocus? {
        get { self[LivingCardFocusKey.self] }
        set { self[LivingCardFocusKey.self] = newValue }
    }
}

/// Put on a row / grid of poster cards: with Living card, its other cards step back while one is hovered.
/// With Standard it adds nothing.
struct LivingCardGroup: ViewModifier {
    @AppStorage(PosterHoverStyle.key) private var raw = PosterHoverStyle.defaultValue.rawValue
    @State private var hovered: String?
    @ViewBuilder func body(content: Content) -> some View {
        if PosterHoverStyle.resolve(raw) == .living {
            content.environment(\.livingCardFocus, LivingCardFocus(hovered: hovered, set: { id in
                withAnimation(Glass3DTokens.Motion.standard) { hovered = id }
            }))
        } else {
            content
        }
    }
}

extension View {
    /// A row or grid of poster cards (Settings → General → Poster hover → Living card dims the others).
    func livingCardGroup() -> some View { modifier(LivingCardGroup()) }
}

/// The 1 pt specular rim: a light gradient stroke, brighter top-left, low opacity; brighter when lit.
struct LivingRim: View {
    let radius: CGFloat
    let lit: Bool
    var body: some View {
        let lc = Glass3DTokens.LivingCard.self
        RoundedRectangle(cornerRadius: radius, style: .circular)
            .strokeBorder(LinearGradient(colors: [.white.opacity(lit ? lc.rimLitTop : lc.rimRestTop),
                                                  .white.opacity(lit ? lc.rimLitBottom : lc.rimRestBottom)],
                                         startPoint: .topLeading, endPoint: .bottomTrailing),
                          lineWidth: lc.rimWidth)
            .allowsHitTesting(false)
    }
}

/// Living card on a SwiftUI poster: the rim and the ambient glow (under the badges, like the lit edge).
struct LivingCardSurface: ViewModifier {
    let hover: Bool
    let radius: CGFloat
    let glow: Color
    func body(content: Content) -> some View {
        let lc = Glass3DTokens.LivingCard.self
        let shape = RoundedRectangle(cornerRadius: radius, style: .circular)
        return content
            .overlay {
                ZStack {
                    LivingRim(radius: radius, lit: false).opacity(hover ? 0 : 1)
                    LivingRim(radius: radius, lit: true).opacity(hover ? 1 : 0)
                }
                .animation(Glass3DTokens.Motion.fast, value: hover)   // a fade, also with Reduce Motion
            }
            .background {
                if hover {
                    // Only outside the card: a see-through watched poster must not be tinted by it
                    shape.fill(glow).blur(radius: lc.glowRadius).opacity(lc.glowOpacity)
                        .mask {
                            Rectangle().padding(-lc.glowRadius * 3)
                                .overlay(shape.blendMode(.destinationOut))
                                .compositingGroup()
                        }
                        .allowsHitTesting(false)
                        .transition(.opacity.animation(Glass3DTokens.Motion.fast))
                }
            }
    }
}

/// Living card lift: 1.08× on the Living card spring, above its neighbours; no scale with Reduce Motion.
struct LivingLift: ViewModifier {
    let hover: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    func body(content: Content) -> some View {
        content
            .scaleEffect(PosterHoverStyle.zoom(.living, hover: hover, reduceMotion: reduceMotion))
            .animation(Glass3DTokens.Motion.resolved(Glass3DTokens.Motion.livingCard, reduceMotion: reduceMotion), value: hover)
            .zIndex(hover ? 1 : 0)
    }
}

/// The card steps back while another card of its row / grid is hovered, and tells the row when it's hovered.
struct LivingCardDim: ViewModifier {
    let id: String
    let hover: Bool
    @Environment(\.livingCardFocus) private var focus
    func body(content: Content) -> some View {
        content
            .opacity(LivingCardMath.dim(id: id, hovered: focus?.hovered))
            .saturation(LivingCardMath.saturation(id: id, hovered: focus?.hovered))
            .onChange(of: hover) { _, h in
                guard let focus else { return }
                if h { focus.set(id) } else if focus.hovered == id { focus.set(nil) }
            }
    }
}
