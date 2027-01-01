// Classic theme: the original Cove screens from v1.9.2 (main), used when Settings → General → Theme is Classic.
// Names carry a "Classic" prefix so they live next to the Apple TV screens.

import IOKit.pwr_mgt
import SwiftUI
import AVKit

// MARK: - Theme

// Background color, accent colors (Theme) and \.appBG are shared with the Apple TV theme (Views.swift).

struct ClassicPillStyle: ViewModifier {
    @AppStorage("accent") private var name = "red"
    let active: Bool
    func body(content: Content) -> some View {
        content.cvFont(12, weight: .medium)
            .padding(.horizontal, Glass3DTokens.Space.l).padding(.vertical, Glass3DTokens.Space.s)
            .classicGlassPill()
    }
}

extension View {
    /// Glass card finish that follows the rounded corners (posters, episode thumbnails, preview card).
    /// `size`: the card's fixed size, if it has one, so the finish is drawn once and reused (see Raster).
    func classicThinBorder(_ radius: CGFloat, size: CGSize? = nil) -> some View { modifier(ClassicGlassCard(radius: radius, size: size)) }
    func classicPill(active: Bool = false) -> some View { modifier(ClassicPillStyle(active: active)) }
    func classicOnAccent() -> some View { modifier(OnAccent()) }
    func classicCircleButton() -> some View {
        self.cvFont(15, weight: .regular).frame(width: 44, height: 44)
            .background(Color.white.opacity(0.14)).clipShape(Circle())
    }
}

extension View {
    /// Black outline around text (four hairline shadows plus a soft one) so it reads on any picture.
    func classicBlackOutline(_ w: CGFloat = 1) -> some View {
        self.shadow(color: .black, radius: 0, x: w, y: 0).shadow(color: .black, radius: 0, x: -w, y: 0)
            .shadow(color: .black, radius: 0, x: 0, y: w).shadow(color: .black, radius: 0, x: 0, y: -w)
            .shadow(color: .black.opacity(0.7), radius: 4)
    }
}

/// Top bar and switch hover: the chosen hover look (Settings) shaped like the selected section's pill, no pill itself.
struct SectionHoverGlow: ViewModifier {
    let on: Bool
    /// The section's id in the top bar: with Sliding light, the bar's sections share one gliding highlight
    var slideId: String? = nil
    @State private var hover = false
    @State private var location: CGPoint?
    @AppStorage("classicHover") private var style = "fog"
    @Environment(\.topBarSlide) private var slide
    func body(content: Content) -> some View {
        content
            .background {
                if HoverStyle.slides(style), let slide, let slideId {
                    TopBarSlideHighlight(id: on ? slideId : "", slide: slide, state: slide.state)
                } else {
                    // The chosen hover look, as the buttons
                    ClassicHoverEffect(shown: on && hover, location: location)
                        .opacity(on && hover ? 1 : 0)
                        .allowsHitTesting(false)
                }
            }
            .onHover { h in
                withAnimation(Glass3DTokens.Motion.fast) { hover = h }
                if let slide, let slideId, on { slide.state.hover(slideId, h) }
            }
            .onContinuousHover { phase in   // Spotlight follows the pointer
                if case .active(let p) = phase { location = p } else { location = nil }
            }
    }
}

/// The player's side panel: dark glass framed like the buttons in the Classic theme, the frosted panel otherwise.
struct PanelSurface: ViewModifier {
    let classic: Bool
    @Environment(\.appBG) private var bg
    @ViewBuilder func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: Glass3DTokens.Radius.hero, style: .continuous)
        if classic {
            content.background(shape.fill(bg.opacity(0.75))).clipShape(shape)
                .modifier(ClassicClearGlass(shape: shape))
                .g3Shadow(Glass3DTokens.Menu.shadow)   // the level-3 shadow
        } else {
            content.background(.ultraThinMaterial.opacity(0.95)).background(Color(white: 0.15).opacity(0.85))
                .cornerRadius(Glass3DTokens.Radius.panel)
        }
    }
}

/// Classic progress on a card, bottom-right, styled like the glass Play button: a glass ring (dark see-through
/// track lit from the top, light-catching rims) and the watched part in see-through accent with a shine and a glow.
/// Drawn by hand (no system glass), so a row of cards stays smooth to scroll.
struct ClassicProgressCircle: View {
    let progress: Double   // 0...1
    var size: CGFloat = 26
    @AppStorage("accent") private var accentName = "red"
    @Environment(\.displayScale) private var scale
    var body: some View {
        // Drawn once per whole percent, size and accent (see Raster): it's eight layers with glowing shadows
        let pct = Int((min(1, max(0.03, progress)) * 100).rounded())
        Raster.view("ring\(pct)|\(size)|\(accentName)", scale: scale, pad: 12) { drawing(CGFloat(pct) / 100) }
    }
    @ViewBuilder func drawing(_ p: CGFloat) -> some View {
        let accent = Theme.accent(accentName)
        let w: CGFloat = 5
        ZStack {
            // glass track
            Circle().stroke(Color.black.opacity(0.4), lineWidth: w)
            Circle().stroke(LinearGradient(colors: [.white.opacity(0.2), .white.opacity(0.04)], startPoint: .top, endPoint: .bottom),
                            lineWidth: w)
            Circle().stroke(Color.white.opacity(0.35), lineWidth: 0.5).frame(width: size + w, height: size + w)
            Circle().stroke(Color.white.opacity(0.2), lineWidth: 0.5).frame(width: size - w, height: size - w)
            // watched part
            Group {
                Circle().trim(from: 0, to: p)
                    .stroke(accent.opacity(0.42), style: StrokeStyle(lineWidth: w - 1, lineCap: .round))
                    .shadow(color: accent.opacity(0.9), radius: 4)
                    .shadow(color: accent.opacity(0.5), radius: 8)
                Circle().trim(from: 0, to: p)
                    .stroke(Color.white.opacity(0.45), style: StrokeStyle(lineWidth: 1, lineCap: .round))
                    .frame(width: size + 1.5, height: size + 1.5)
            }.rotationEffect(.degrees(-90))
        }
        .frame(width: size, height: size)
        .frame(width: size + w, height: size + w)
        .shadow(color: .black.opacity(0.5), radius: 2, y: 1)
    }
}

/// Year and ratings under a poster card (PosterCaption.swift); the library grid draws the same line itself.
struct PosterCaptionText: View {
    let item: Item
    let showYear: Bool
    let showRatings: Bool
    var size: CGFloat = 10
    var color: Color = .secondary

    var body: some View {
        line.cvFont(size, weight: .regular).foregroundColor(color).lineLimit(1)
    }

    private var line: Text {
        let parts = PosterCaption.parts(item, showYear: showYear, showRatings: showRatings)
        guard !parts.isEmpty else { return Text(" ") }   // keeps the line's height: the cards of a row stay level
        var out = Text("")
        for p in parts {
            switch p {
            case .text(let s): out = out + Text(s)
            case .source(let s):
                let tint = s == .imdb ? Glass3DTokens.DetailText.imdb : Glass3DTokens.DetailText.tmdb
                out = out + Text(s.title).fontWeight(.bold).foregroundColor(tint)
            }
        }
        return out
    }
}

struct ClassicPosterCard: View {
    @EnvironmentObject var emby: Emby
    @AppStorage("accent") private var accentName = "red"
    let item: Item
    // Settings → Home & Libraries → Poster labels
    @AppStorage("posterShowTitle") private var showTitle = true
    @AppStorage("posterShowYear") private var showYear = true
    @AppStorage(PosterCaption.ratingsKey) private var showRatings = true
    @AppStorage("posterLabelAlign") private var labelAlign = "center"
    // Settings → General → Poster hover: Standard (default) or Living card
    @AppStorage(PosterHoverStyle.key) private var posterHoverStyle = PosterHoverStyle.defaultValue.rawValue
    /// Home's rows with Poster hover = Expand (ExpandingCard.swift)
    @Environment(\.posterExpand) private var expand
    var body: some View {
        if let expand, let wide = item.backdropId { expanding(expand, wide) } else { card }
    }

    private func expanding(_ expand: PosterExpand, _ wide: String) -> some View {
        let logoId: String? = item.ImageTags?["Logo"] != nil ? item.Id : item.ParentLogoItemId
        return NavigationLink(value: item) {
            ExpandingPosterFace(item: item, played: emby.isPlayed(item),
                                imageURL: emby.image(item.posterId, width: 360),
                                backdropURL: emby.image(wide, "Backdrop", width: 800),
                                logoURL: logoId.flatMap { emby.image($0, "Logo", width: 400) },
                                resume: emby.showsResume(item) ? emby.progressFraction(item) : nil,
                                accent: Theme.accent(accentName), showTitle: showTitle, showYear: showYear, showRatings: showRatings,
                                centered: labelAlign == "center", expand: expand)
        }.buttonStyle(.plainHand)
        .frame(width: ExpandMath.poster, alignment: .leading)   // the slot in the row stays as it is
    }

    private var card: some View {
        NavigationLink(value: item) {
            // Hover lives in the child: hovering redraws only it, not this view's server lookups
            ClassicPosterCardFace(item: item, played: emby.isPlayed(item),
                                  imageURL: emby.image(item.posterId, width: 360),
                                  resume: emby.showsResume(item) ? emby.progressFraction(item) : nil,
                                  accent: Theme.accent(accentName), showTitle: showTitle, showYear: showYear, showRatings: showRatings,
                                  centered: labelAlign == "center",
                                  living: PosterHoverStyle.resolve(posterHoverStyle) == .living)
        }.buttonStyle(.plainHand)
    }
}

/// What ClassicPosterCard draws, given its values; owns the hover state (see ClassicPosterCard).
struct ClassicPosterCardFace: View {
    let item: Item
    let played: Bool
    let imageURL: URL?
    /// The Resume ring's fraction, nil = no ring
    let resume: Double?
    let accent: Color
    let showTitle: Bool
    let showYear: Bool
    let showRatings: Bool
    let centered: Bool
    /// Settings → General → Poster hover is Living card (false: Standard, the body below unchanged)
    var living = false
    @State private var hover = false
    /// Living card: the poster's own colour for the glow (nil: the accent until it's sampled)
    @State private var glowColour: Color?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var lift: CaptionLift {
        CaptionLift(zoom: PosterHoverStyle.zoom(living ? .living : .standard, hover: hover, reduceMotion: reduceMotion), living: living)
    }
    var body: some View {
        Group {
            if living { livingBody } else { standardBody }
        }
        .modifier(ReportsCaptionLift(lift: lift))   // Discover's reason line under the card
    }

    /// Standard poster hover: exactly the look from before the Poster hover setting.
    var standardBody: some View {
            VStack(alignment: .leading, spacing: Glass3DTokens.Space.s) {
                ZStack(alignment: .topTrailing) {
                    CachedImage(url: imageURL) { p in
                        p.resizable().aspectRatio(contentMode: .fill)
                    } placeholder: {
                        ZStack { Color(white: 0.15); Text(item.Name).cvFont(10, weight: .regular).padding(Glass3DTokens.Space.s) }
                    }
                    .frame(width: 150, height: 225).clipped()
                    .watchedDim(played)
                }
                .overlay {
                    // the Resume ring (owner: no bottom progress lines)
                    if let resume { ResumeRingMark(fraction: resume) }
                }
                .cornerRadius(Glass3DTokens.Radius.field)
                .modifier(ClassicLightCard(radius: Glass3DTokens.Radius.field, hover: hover, accent: accent, size: CGSize(width: 150, height: 225)))
                // Soft light following the pointer on the hovered poster, under the badges (owner: no tilt)
                .posterShine(hover: hover, radius: Glass3DTokens.Radius.field)
                // ♡ ★ ✓ as on the library grid: after the clip and the glass edge, so their soft shadow isn't cut off
                // and the lit hover edge / sheen never wash over their dark glass (the grid masks them out too)
                .overlay { PosterBadgesOverlay(item: item, hover: hover).environment(\.posterBadgeHalo, hover) }
                .modifier(HoverLift(hover: hover))
                if showTitle || showYear || showRatings {
                    VStack(alignment: centered ? .center : .leading, spacing: 2) {
                        if showTitle { Text(item.Name).cvFont(12, weight: .regular).lineLimit(1) }
                        if showYear || showRatings { PosterCaptionText(item: item, showYear: showYear, showRatings: showRatings) }
                    }
                    .multilineTextAlignment(centered ? .center : .leading)
                    .frame(width: 150, alignment: centered ? .center : .leading)
                    .modifier(CaptionDrop(lift: lift, height: 225))   // keeps clear of the raised poster
                }
            }
            .frame(width: 150, alignment: .leading)
            .contentShape(Rectangle())
            .scrollHover($hover)   // not while scrolling past
            .zIndex(hover ? 1 : 0)
    }

    /// Living card: a clean poster with a 1 pt specular rim; on hover it rises on a spring, the rim brightens, a
    /// glow in the poster's own colour spreads around it and the row's other cards step back (LivingCard.swift).
    /// The ♡ ✓ ★ badges and the shine stay as in Standard and zoom with the poster (no swap).
    var livingBody: some View {
            VStack(alignment: .leading, spacing: Glass3DTokens.Space.s) {
                ZStack(alignment: .topTrailing) {
                    CachedImage(url: imageURL) { p in
                        p.resizable().aspectRatio(contentMode: .fill)
                    } placeholder: {
                        ZStack { Color(white: 0.15); Text(item.Name).cvFont(10, weight: .regular).padding(Glass3DTokens.Space.s) }
                    }
                    .frame(width: 150, height: 225).clipped()
                    .watchedDim(played)
                }
                .overlay {
                    if let resume { ResumeRingMark(fraction: resume) }
                }
                .cornerRadius(Glass3DTokens.Radius.field)
                .modifier(LivingCardSurface(hover: hover, radius: Glass3DTokens.Radius.field, glow: glowColour ?? accent))
                .posterShine(hover: hover, radius: Glass3DTokens.Radius.field)
                .overlay { PosterBadgesOverlay(item: item, hover: hover).environment(\.posterBadgeHalo, hover) }
                .modifier(LivingLift(hover: hover))
                if showTitle || showYear || showRatings {
                    VStack(alignment: centered ? .center : .leading, spacing: 2) {
                        if showTitle { Text(item.Name).cvFont(12, weight: .regular).lineLimit(1) }
                        if showYear || showRatings { PosterCaptionText(item: item, showYear: showYear, showRatings: showRatings) }
                    }
                    .multilineTextAlignment(centered ? .center : .leading)
                    .frame(width: 150, alignment: centered ? .center : .leading)
                    .modifier(CaptionDrop(lift: lift, height: 225))   // keeps clear of the raised poster
                }
            }
            .frame(width: 150, alignment: .leading)
            .contentShape(Rectangle())
            .scrollHover($hover)
            .modifier(LivingCardDim(id: item.id, hover: hover))
            .zIndex(hover ? 1 : 0)
            .task(id: hover) {
                // Sampled once per item (cached), only when hovered
                guard hover, glowColour == nil,
                      let rgb = await LivingCardAccent.shared.accent(id: item.id, url: imageURL) else { return }
                withAnimation(Glass3DTokens.Motion.fast) { glowColour = LivingCardMath.saturated(rgb).color }
            }
    }
}

extension View {
    /// `play`: size of the play button shown on hover (0 = none).
    func classicHoverLift(play: CGFloat = 0, playTip: String? = nil, lift: Bool = true, onPlay: (() -> Void)? = nil) -> some View {
        modifier(SelfHoverLift(play: play, onPlay: onPlay, playTip: playTip, lift: lift))
    }
}

/// A page's name at the top left (a library, Favorites): its icon and name in 3D lettering.
struct ClassicPageTitle: View {
    let text: String
    var icon: String? = nil
    static func icon(_ kind: String?, name: String = "", style: ToolbarStyle = .classic) -> String {
        LibraryIcon.symbol(kind: kind, name: name, style: style)
    }
    var body: some View {
        HStack(spacing: 8) {
            if let icon { Text3D(image: Image(systemName: icon), size: 18) }
            Text3D(text: text, size: 22)
        }
    }
}

/// Lettering with depth: glossy white (light on top, shade at the bottom), grey layers stepped down-right under
/// it as its thickness, and a soft shadow.
struct Text3D: View {
    var text: String = ""
    var image: Image? = nil
    var size: CGFloat
    /// The grey thickness under the letters (off: just the glossy face and its shadow).
    var thick = false
    var weight: Font.Weight = .heavy
    @ViewBuilder var glyph: some View {
        if let image { image.cvFont(size * 0.85, weight: .bold) } else { Text(text).cvFont(size, weight: weight).lineLimit(1).fixedSize() }   // never wraps (owner: "Pla/y")
    }
    var body: some View {
        let depth = max(2, Int(size / 6))
        ZStack {
            // Thickness: dark layers stepped down-right
            if thick { ForEach(1...depth, id: \.self) { i in
                glyph.foregroundColor(Color(white: 0.5 - Double(i) * 0.05))   // grey, so it shows on a black page
                    .offset(x: CGFloat(i) * 0.7, y: CGFloat(i) * 1.0)
            } }
            glyph.foregroundStyle(LinearGradient(colors: [.white, Color(white: 0.92), Color(white: 0.62)],
                                                 startPoint: .top, endPoint: .bottom))
        }
        .shadow(color: .black.opacity(0.6), radius: 3, x: 1, y: 3)
    }
}
