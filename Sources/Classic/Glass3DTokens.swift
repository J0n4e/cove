import SwiftUI

// Glass3D (key "classic") design values: one place for the radii, glass strengths, shadows, type sizes, greys and
// animation speeds the Glass3D pages use. Text sizes are base sizes: views pass them through `.cvFont(...)`, so the
// Text size setting still scales them (Default = exactly these sizes).

enum Glass3DTokens {
    // MARK: Corner radius
    enum Radius {
        static let card: CGFloat = 12
        /// Cast & Crew portrait cards on detail pages (owner, v1.20.5: 12 pt as in the approved mockup)
        static let castCard: CGFloat = 12
        /// Library grid posters (PosterGrid): soft corners (owner)
        static let poster: CGFloat = 10
        static let panel: CGFloat = 14
        static let row: CGFloat = 10
        static let field: CGFloat = 8
        static let thumb: CGFloat = 6
        static let tag: CGFloat = 4
        /// Text buttons (GlassButtonStyle primary / secondary / destructive)
        static let button: CGFloat = 9
        /// Pop-up glass menus, floating panels
        static let window: CGFloat = 16
        /// Hero / banner art and the big feature panels
        static let hero: CGFloat = 18
        /// The Home banner's info panel
        static let banner: CGFloat = 22
        /// Year in review share image cards (rendered at a fixed large pixel size)
        static let shareCard: CGFloat = 32
        /// Capsule ends for rounded-rectangle APIs (SwiftUI clamps it to half the height)
        static let pill: CGFloat = 999
    }

    // MARK: Hover shine (posters)
    /// The soft light that follows the pointer over the hovered poster: a radial highlight under the badges.
    enum Shine {
        /// Centre opacity of the highlight
        static let opacity = 0.16
        /// Centre opacity when tinted with the accent colour (a colour needs a little more than white to read)
        static let accentOpacity = 0.22
        /// Radius as a fraction of the poster's longer side
        static let radius: CGFloat = 0.7
        /// Where it rests with Reduce Motion on (top-left third; y measured from the top)
        static let rest = CGPoint(x: 0.3, y: 0.25)
    }

    // MARK: Discover pick banner, whole picture on the right
    enum HeroFit {
        /// The backdrop's own shape (Emby backdrops are 16:9)
        static let aspect: CGFloat = 16.0 / 9.0
        /// Share of the picture's width, from its leading edge, over which it fades in from the page colour
        static let fadeFraction: CGFloat = 0.4
    }

    // MARK: Ken Burns (Home banner, detail hero backdrop)
    enum KenBurns {
        /// Seconds for one zoom-in (then the same back out)
        static let period: Double = 26
        /// Largest zoom
        static let maxScale: CGFloat = 1.06
        /// How far off-centre the zoom's anchor sits (fraction of the size), which gives the slow pan
        static let pan: CGFloat = 0.3
        /// Redraw interval: slow movement needs no more than this
        static let frameInterval: Double = 1.0 / 30
    }

    // MARK: Player scrubber
    enum Scrubber {
        static let track: CGFloat = 6
        static let trackHover: CGFloat = 8
        static let knob: CGFloat = 14
        static let height: CGFloat = 18
        static let trackOpacity = 0.35
        static let fillOpacity = 0.55
    }

    // MARK: Glass fill / outline
    enum Fill {
        static let subtle = 0.05
        static let strong = 0.10
    }
    enum Stroke {
        static let subtle = 0.10
        static let strong = 0.22
    }

    // MARK: Shadows (radius, y, opacity)
    struct Shadow: Equatable { let radius: CGFloat; let y: CGFloat; let opacity: Double }
    static let shadowSmall = Shadow(radius: 2, y: 1, opacity: 0.35)
    static let shadowMedium = Shadow(radius: 8, y: 3, opacity: 0.4)
    static let shadowLarge = Shadow(radius: 16, y: 6, opacity: 0.45)
    /// The level-2 (card) shadow, for floating bits that sit at card height (tooltips)
    static var shadowCard: Shadow { elevation(2).shadow ?? shadowMedium }

    // MARK: Text sizes (base points, scaled by Text size through cvFont)
    enum Text {
        static let pageTitle: CGFloat = 30
        static let section: CGFloat = 22
        static let cardTitle: CGFloat = 15
        static let meta: CGFloat = 12
    }

    // MARK: Greys (text over the dark background)
    enum Grey {
        static let primary = Color.white.opacity(0.92)
        static let secondary = Color.white.opacity(0.62)
        static let tertiary = Color.white.opacity(0.42)
    }

    // MARK: Window sizes (Settings redesign, Trakt stats)
    enum Window {
        /// Settings: default size, smallest size, the centred content column and the sidebar
        static let settingsWidth: CGFloat = 900
        static let settingsHeight: CGFloat = 680
        static let settingsMinWidth: CGFloat = 760
        static let settingsMinHeight: CGFloat = 520
        static let settingsContent: CGFloat = 680
        static let settingsSidebar: CGFloat = 200
        /// Below this window width the sidebar hides behind a toggle button
        static let settingsSidebarBreak: CGFloat = 820
        /// Coloured icon tiles: sidebar rows and the tab header
        static let settingsTile: CGFloat = 22
        static let settingsHeaderTile: CGFloat = 34
        /// Settings → Integrations → Trakt → Show stats
        static let traktStatsWidth: CGFloat = 640
        /// Manage server: default and smallest size (the same sidebar layout as Settings)
        static let manageWidth: CGFloat = 940
        static let manageHeight: CGFloat = 660
        static let manageMinWidth: CGFloat = 780
        static let manageMinHeight: CGFloat = 520
        /// The label column of the left-aligned form cards (GlassFormKit)
        static let formLabel: CGFloat = 90
        static let traktStatsHeight: CGFloat = 640
    }

    // MARK: Spacing (padding / stack spacing scale)
    enum Space {
        static let xs: CGFloat = 4
        /// Gap between the More Like This poster cards on detail pages (owner)
        static let moreLikeThis: CGFloat = 12
        /// Room around a card so its lit edge is never clipped
        static let edgeRoom: CGFloat = 2
        static let s: CGFloat = 6
        static let m: CGFloat = 10
        static let l: CGFloat = 14
        static let xl: CGFloat = 20
        static let xxl: CGFloat = 28
        /// Page side inset (Home rows, banner card)
        static let page: CGFloat = 32
        /// Wide page side inset (detail pages, library)
        static let pageWide: CGFloat = 40
        /// Gap between library grid posters, across and down (PosterGrid; owner: 16–20 pt)
        static let posterGutter: CGFloat = 18
    }

    // MARK: Library grid poster shadows (PosterGrid)
    /// Two layered shadows under every grid poster: a tight dark contact shadow plus a wide, faint ambient one.
    /// In Living card mode the hovered poster's colour glow takes the ambient shadow's place.
    enum PosterShadow {
        static let contact = Shadow(radius: 3, y: 2, opacity: 0.45)
        static let ambient = Shadow(radius: 18, y: 8, opacity: 0.22)
    }

    // MARK: A–Z index (library pages, right edge)
    /// The slim frosted capsule with the letters, and the glass indicator behind the active / hovered letter.
    enum AZIndex {
        /// Capsule width = each letter's hit area (the whole width)
        static let width: CGFloat = 26
        static let letterSize: CGFloat = 11
        /// Light fill over the frosted material: at rest and while the pointer is on the capsule
        static let restFill = 0.04
        static let hoverFill = 0.10
        /// The 1 pt specular border: brighter top, faint bottom
        static let rimWidth: CGFloat = 1
        static let rimTop = 0.40
        static let rimBottom = 0.08
        /// The indicator pill behind the active / hovered letter
        static let indicator: CGFloat = 20
        static let indicatorFill = 0.30
        static let indicatorRimTop = 0.75
        static let indicatorRimBottom = 0.20
        /// Letters without the indicator
        static let letterOpacity = 0.62
        /// The capsule brightening on hover, and the indicator gliding to the next letter
        static let hover = Motion.fast
        static let glide = Motion.spring
    }

    // MARK: Animation
    /// Three speeds and one spring. Views that animate on their own should go through `resolved(_:reduceMotion:)`
    /// (or `.g3Animation`), so Reduce Motion turns movement into an instant change.
    enum Motion {
        enum Speed: CaseIterable { case fast, standard, slow }
        static func duration(_ s: Speed) -> Double {
            switch s { case .fast: return 0.15; case .standard: return 0.22; case .slow: return 0.3 }
        }
        /// The duration actually used: 0 with Reduce Motion on.
        static func duration(_ s: Speed, reduceMotion: Bool) -> Double { reduceMotion ? 0 : duration(s) }

        static let fast = Animation.easeOut(duration: duration(.fast))
        static let standard = Animation.easeInOut(duration: duration(.standard))
        static let slow = Animation.easeInOut(duration: duration(.slow))
        /// Panels, pop-ups: a soft spring without bounce.
        static let springResponse: Double = 0.32
        static let springDamping: Double = 0.86
        static let spring = Animation.spring(response: springResponse, dampingFraction: springDamping)
        /// The selected top-bar tab's capsule gliding to the newly picked tab (both toolbar styles; `TabPillGlide`).
        static let tabPillResponse: Double = 0.32
        static let tabPillDamping: Double = 0.78
        static let tabPill = Animation.spring(response: tabPillResponse, dampingFraction: tabPillDamping)
        /// The ⋮ → ⋯ turn of every More button while its menu is open (`MoreGlyph`).
        static let turnResponse: Double = 0.25
        static let turn = Animation.spring(response: turnResponse, dampingFraction: springDamping)
        /// The card-deck move (Home banner deck, season / collection deck): one slow eased step.
        static let deckSeconds: Double = 0.7
        static let deck = Animation.easeInOut(duration: deckSeconds)
        /// Shimmer sweep of skeleton placeholders (one pass).
        static let shimmerPeriod: Double = 1.4
        /// Cast & Crew cards' hover scale: the posters' zoom motion, a gentler 1.03× size (owner)
        static let castHover = fast
        static let castHoverScale: CGFloat = 1.03
        /// Living card poster hover (Settings → General → Poster hover): the lift to 1.08×, a soft spring.
        static let livingCardResponse: Double = 0.36
        static let livingCardDamping: Double = 0.78
        static let livingCard = Animation.spring(response: livingCardResponse, dampingFraction: livingCardDamping)

        static func animation(_ s: Speed) -> Animation {
            switch s { case .fast: return fast; case .standard: return standard; case .slow: return slow }
        }
        /// nil (no animation) with Reduce Motion on.
        static func resolved(_ a: Animation, reduceMotion: Bool) -> Animation? { reduceMotion ? nil : a }
        /// Whether a looping effect (shimmer, Ken Burns) may run.
        static func allowsLoop(reduceMotion: Bool) -> Bool { !reduceMotion }
    }

    // MARK: Detail page, below the fold (Cast & Crew, About)
    /// The light specular edges of the cast cards and the About card (brighter top-left, low opacity).
    /// Detail page info block: fact chips, rating line, tagline, credits line, Cast & Crew group dividers (owner, v1.20.5)
    enum DetailText {
        static let chipRadius: CGFloat = 7
        static let chipGap: CGFloat = 8
        static let chipPadH: CGFloat = 9
        static let chipPadV: CGFloat = 3
        static let chipFont: CGFloat = 11
        static let chipKerning: CGFloat = 0.5
        static let chipFill = 0.08
        static let chipStroke = 0.22
        static let lineGap: CGFloat = 16
        static let rowGap: CGFloat = 8
        static let taglineFont: CGFloat = 14
        static let tagline = Color(red: 200 / 255, green: 200 / 255, blue: 208 / 255)
        /// The community rating badge ("TMDB" on TMDB blue, as in the approved mockup)
        static let tmdb = Color(red: 1 / 255, green: 180 / 255, blue: 228 / 255)
        static let badgeText = Color(red: 0, green: 0.07, blue: 0.13)
        /// The IMDb badge (beta 4): IMDb yellow #F5C518, black bold text
        static let imdb = Color(red: 245 / 255, green: 197 / 255, blue: 24 / 255)
        static let imdbText = Color.black
        static let badgeFont: CGFloat = 10.5
        static let badgeRadius: CGFloat = 5
        static let badgePadV: CGFloat = 2
        static let creditsFont: CGFloat = 12.5
        static let creditsNames = Color.white.opacity(0.9)
        /// Cast row: the thin divider + vertical small-caps label before Writers / Cast
        static let groupLabelFont: CGFloat = 10
        static let groupLabelKerning: CGFloat = 2
        static let groupLabelWidth: CGFloat = 14
        static let groupGap: CGFloat = 8
    }

    enum DetailRim {
        /// Cast cards: one 1 pt gradient stroke
        static let castTop = 0.32
        static let castBottom = 0.06
        static let width: CGFloat = 1
        /// About card: an outer thin rim plus a fainter inner rim inset by 1 pt
        static let outerTop = 0.30
        static let outerBottom = 0.06
        static let innerTop = 0.12
        static let innerBottom = 0.02
        static let innerInset: CGFloat = 1
    }

    // MARK: Living card (Settings → General → Poster hover → Living card)
    /// The optional poster hover: elevation, a 1 pt specular rim, an ambient glow in the poster's own colour and
    /// the neighbours stepping back. Standard (the default) uses none of these.
    enum LivingCard {
        /// Hovered poster scale (Standard: 1.06)
        static let scale: CGFloat = 1.08
        /// Neighbours while another card of the same row / grid is hovered: opacity and saturation
        static let dim = 0.85
        static let dimSaturation = 0.9
        /// The 1 pt specular rim: top-left / bottom-right opacity at rest and lit
        static let rimWidth: CGFloat = 1
        static let rimRestTop = 0.30
        static let rimRestBottom = 0.05
        static let rimLitTop = 0.70
        static let rimLitBottom = 0.16
        /// Ambient glow behind the hovered poster, in its dominant colour
        static let glowRadius: CGFloat = 26
        static let glowOpacity = 0.42
        /// Sampled colour: saturation boost, clamp, and the darkest brightness used (so a dark poster still glows)
        static let saturationBoost = 1.25
        static let maxSaturation = 0.85
        static let minBrightness = 0.55
        /// Pixels ignored when sampling: too grey or too dark to give a colour
        static let sampleMinSaturation = 0.18
        static let sampleMinBrightness = 0.15
        /// Size of the thumbnail the colour is sampled from
        static let sampleSize = 16
    }

    // MARK: Pill hover (Settings → General → Pill hover)
    /// The shared pill hover / press effect's values (PillHoverEffect).
    enum PillFX {
        /// Accent edge: border opacity, width and inset (so the stroke is never clipped)
        static let edgeOpacity = 0.85
        static let edgeWidth: CGFloat = 1.5
        static let edgeInset: CGFloat = 0.5
        /// Light sweep: one pass on mouse enter
        static let sweepSeconds: Double = 0.6
        static let sweepOpacity = 0.3
        /// Width of the shine band as a share of the pill's width
        static let sweepBand: CGFloat = 0.6
        static let sweepAnimation = Animation.easeInOut(duration: sweepSeconds)
        /// Glow: soft accent shadow around the pill
        static let glowRadius: CGFloat = 10
        static let glowOpacity = 0.5
        /// Lift: a slight scale and a deeper shadow
        static let liftScale: CGFloat = 1.02
        static let liftShadow = Shadow(radius: 10, y: 4, opacity: 0.45)
        /// Soft press: the pill dips while clicked and springs back
        static let pressScale: CGFloat = 0.96
    }

    // MARK: Top bar hover (Settings → General → Hover effect)
    /// Values for the Sliding light, Spotlight, Underline glow, Frosted rise and Colour pulse hover looks.
    enum TopBarHover {
        /// Sliding light: the shared highlight glides with the spring; it fades out this long after the bar is left
        static let slide = Motion.spring
        static let slideLeaveDelay: Double = 0.08
        static let slideFill = 0.30
        /// Spotlight: radial accent light around the pointer
        static let spotOpacity = 0.45
        static let spotRadius: CGFloat = 46
        static let spotBase = 0.06
        /// Underline glow: a short accent line under the label
        static let underlineHeight: CGFloat = 2
        static let underlineWidth: CGFloat = 0.6
        static let underlineInset: CGFloat = 5
        static let underlineGlow: CGFloat = 4
        static let underlineGlowOpacity = 0.8
        /// Frosted rise: bright frosted glass that lifts a little
        static let frostTint = 0.18
        static let frostStroke = 0.45
        static let riseScale: CGFloat = 1.03
        static let riseShadow = Shadow(radius: 6, y: 3, opacity: 0.35)
        /// Colour pulse: accent fill that brightens once and settles
        static let pulseFill = 0.38
        static let pulsePeak = 0.15
        static let pulsePeakSeconds: Double = 0.25
        static let pulseUp = Motion.fast
        static let pulseSettle = Motion.standard
    }

    // MARK: Status colours (accent-independent)
    /// ONE fixed red for every destructive / error / unread use, whatever the accent; success, warning, info likewise.
    enum Status {
        static let danger = Color(red: 1, green: 0.27, blue: 0.27)
        static let success = Color(red: 0.30, green: 0.82, blue: 0.42)
        static let warning = Color(red: 1, green: 0.62, blue: 0.04)
        static let info = Color(red: 0.35, green: 0.65, blue: 1)
    }

    // MARK: Brand colours (server badge logos on the profile circle, Glass3DServerBadge.swift)
    enum Brand {
        /// Jellyfin logo gradient #AA5CC3 → #00A4DC
        static let jellyfinStart = Color(red: 0xAA / 255.0, green: 0x5C / 255.0, blue: 0xC3 / 255.0)
        static let jellyfinEnd = Color(red: 0x00 / 255.0, green: 0xA4 / 255.0, blue: 0xDC / 255.0)
        /// Dark disc behind both logos
        static let logoBackdrop = Color(red: 0.07, green: 0.07, blue: 0.11)
        /// Emby green #52B54B (fill of the official Emby icon SVG)
        static let emby = Color(red: 0x52 / 255.0, green: 0xB5 / 255.0, blue: 0x4B / 255.0)
    }

    // MARK: Icons
    enum Icon {
        /// Default SF Symbol weight next to text.
        static let weight: Font.Weight = .semibold
    }

    // MARK: Elevation 0–4 (fill + stroke + top highlight + shadow)
    /// 0 flat rows · 1 inline rows, chips, fields · 2 cards · 3 popovers, menus, toasts · 4 windows, hero panels.
    struct ElevationRecipe: Equatable {
        /// White fill opacity over what's behind
        let fill: Double
        /// Background colour (Settings → Background) fill opacity underneath, for floating surfaces (0 = none)
        let backgroundFill: Double
        let stroke: Double
        /// Top-edge specular highlight opacity (fades out towards the middle)
        let highlight: Double
        let shadow: Shadow?
    }
    static func elevation(_ level: Int) -> ElevationRecipe {
        switch min(4, max(0, level)) {
        case 0: return ElevationRecipe(fill: 0, backgroundFill: 0, stroke: 0, highlight: 0, shadow: nil)
        case 1: return ElevationRecipe(fill: 0.05, backgroundFill: 0, stroke: 0.10, highlight: 0.10, shadow: nil)
        case 2: return ElevationRecipe(fill: 0.07, backgroundFill: 0, stroke: 0.14, highlight: 0.22,
                                       shadow: Shadow(radius: 8, y: 3, opacity: 0.35))
        case 3: return ElevationRecipe(fill: 0.04, backgroundFill: 0.75, stroke: 0.18, highlight: 0.28,
                                       shadow: Shadow(radius: 16, y: 6, opacity: 0.45))
        default: return ElevationRecipe(fill: 0.04, backgroundFill: 0.75, stroke: 0.22, highlight: 0.30,
                                        shadow: Shadow(radius: 28, y: 12, opacity: 0.5))
        }
    }

    // MARK: Pure helpers (tested)

    /// The library sort button's text: "Sort: Name ↑".
    static func sortLabel(field: String, ascending: Bool) -> String {
        "Sort: \(field) \(ascending ? "↑" : "↓")"
    }

    /// "1,170 items" (grouped number; "1 item").
    static func itemCount(_ n: Int) -> String {
        let f = NumberFormatter()
        f.numberStyle = .decimal
        f.locale = Locale(identifier: "en_US")
        return "\(f.string(from: NSNumber(value: n)) ?? String(n)) \(n == 1 ? "item" : "items")"
    }
}

extension View {
    /// The thin outline round glass buttons get next to Play / Resume, so they read as one set of the same height.
    func glass3DRoundOutline() -> some View {
        overlay(Circle().strokeBorder(Color.white.opacity(Glass3DTokens.Stroke.strong), lineWidth: 1).allowsHitTesting(false))
    }
    func g3Shadow(_ s: Glass3DTokens.Shadow) -> some View {
        shadow(color: .black.opacity(s.opacity), radius: s.radius, y: s.y)
    }
}

// MARK: - Thumbnails

/// A soft dark gradient at the bottom and top of a thumbnail, behind its code / time left / title, so the text reads
/// over bright frames.
struct ThumbnailScrim: View {
    var body: some View {
        VStack(spacing: 0) {
            LinearGradient(colors: [.black.opacity(0.55), .clear], startPoint: .top, endPoint: .bottom)
                .frame(maxHeight: .infinity)
            Color.clear.frame(maxHeight: .infinity)
            LinearGradient(colors: [.clear, .black.opacity(0.7)], startPoint: .top, endPoint: .bottom)
                .frame(maxHeight: .infinity)
        }
        .allowsHitTesting(false)
    }
}

// MARK: - Rows

/// A Home / page row heading at the section size, with an optional "See all ›" glass pill on the right.
struct Glass3DRowHeading: View {
    let title: String
    var seeAll: (() -> Void)? = nil
    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            SectionHeader(title: title, style: .page)
            Spacer(minLength: 12)
            if let seeAll {
                Button(action: seeAll) {
                    HStack(spacing: 3) {
                        SwiftUI.Text("See all")
                        Image(systemName: "chevron.right").cvFont(10, weight: .bold)
                    }
                    .cvFont(Glass3DTokens.Text.meta, weight: .semibold)
                    .foregroundColor(Glass3DTokens.Grey.primary)
                    .padding(.horizontal, 12).frame(height: 26)
                    .modifier(ClassicClearGlass(shape: Capsule()))
                }
                .buttonStyle(HoverButton())
                .helpLabel("See all \(title)")
            }
        }
    }
}

