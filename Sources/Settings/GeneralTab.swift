import SwiftUI

// Settings → General: Look (accent, background, glass, app text size, font), Navigation, Notifications;
// Advanced: the hover effects and the notification details.

struct GeneralTab: View {
    var body: some View {
        GeneralLookCard()
        GeneralNavigationCard()
        NotificationsSettings()
        SettingsAdvanced(tab: .general) {
            GeneralHoverCard()
            NotificationsSettings(advanced: true)
        }
    }
}

/// Accent, background, glass, app text size and font.
private struct GeneralLookCard: View {
    @AppStorage("accent") private var accent = "red"
    @AppStorage("bg") private var bg = "black"
    @AppStorage("classicFont") private var classicFont = ClassicFont.defaultValue
    @AppStorage("textSize") private var textSize = "default"

    var body: some View {
        PrefSection(title: "Look") {
            PrefRow(label: "Accent color", hint: "Highlights, switches and the selected tab") {
                AccentSwatches(selection: $accent)
            }.settingsAnchor("accent")
            PrefRow(label: "Background", hint: "The windows' colour") { BackgroundTiles(selection: $bg) }
                .settingsAnchor("background")
            GlassRow().settingsAnchor("glass")
            PrefRow(label: "App text size", hint: "Every text in Cove") { menuPicker($textSize, TextScale.choices) }
                .settingsAnchor("textSize")
            PrefRow(label: "Font", hint: "Fonts that ship with macOS") {
                VStack(alignment: .trailing, spacing: Glass3DTokens.Space.s) {
                    menuPicker($classicFont, ClassicFont.choices)
                    ClassicFontPreview(choice: classicFont)
                }
            }.settingsAnchor("font")
        }
    }
}

/// The accent colour swatches (the selected one ringed).
private struct AccentSwatches: View {
    @Binding var selection: String
    var body: some View {
        HStack(spacing: Glass3DTokens.Space.s) {
            ForEach(Theme.accents, id: \.0) { name, color in
                Button { selection = name } label: {
                    Circle().fill(color).frame(width: 26, height: 26)
                        .overlay(Circle().stroke(Color.white.opacity(0.25), lineWidth: 1))
                        // selection ring sits outside the swatch so it also shows on the white one
                        .overlay(Circle().stroke(Color.white, lineWidth: 2).padding(-4)
                            .opacity(selection == name ? 1 : 0))
                        .frame(width: 34, height: 34).contentShape(Circle())
                }.buttonStyle(.plainHand).tip(name.capitalized)
            }
        }
    }
}

/// Background picker: small labelled tiles, the selected one ringed in the accent colour.
private struct BackgroundTiles: View {
    @Binding var selection: String
    var body: some View {
        HStack(spacing: Glass3DTokens.Space.s) {
            ForEach(Theme.backgrounds, id: \.0) { name, color in
                let on = selection == name
                Button { selection = name } label: {
                    VStack(spacing: Glass3DTokens.Space.xs) {
                        RoundedRectangle(cornerRadius: Glass3DTokens.Radius.field).fill(color).frame(width: 48, height: 32)
                            .overlay(RoundedRectangle(cornerRadius: Glass3DTokens.Radius.field)
                                .stroke(on ? AnyShapeStyle(TintShapeStyle()) : AnyShapeStyle(Color.white.opacity(0.15)), lineWidth: on ? 3 : 1))
                        Text(name.capitalized).coveFont(size: 10).foregroundColor(on ? .primary : .secondary)
                    }.contentShape(Rectangle())
                }.buttonStyle(.plainHand)
            }
        }
    }
}

/// Glass: Follow macOS and the Clear ↔ Tinted slider, with the preview.
private struct GlassRow: View {
    @AppStorage(GlassFrost.followKey) private var glassFollow = true
    @AppStorage(GlassFrost.frostKey) private var glassFrost = GlassFrost.defaultFrost

    var body: some View {
        PrefRow(label: "Glass", hint: GlassFrost.hasLiquidGlass ? "Top bar, pills and player controls" : "From clear to tinted") {
            VStack(alignment: .trailing, spacing: Glass3DTokens.Space.s) {
                if GlassFrost.hasLiquidGlass { Toggle("Follow macOS", isOn: $glassFollow) }
                HStack(spacing: Glass3DTokens.Space.s) {
                    Text("Clear").coveFont(size: 10).foregroundColor(Glass3DTokens.Grey.secondary)
                    Slider(value: $glassFrost, in: 0...1).frame(width: 140)
                    Text("Tinted").coveFont(size: 10).foregroundColor(Glass3DTokens.Grey.secondary)
                }
                .disabled(GlassFrost.hasLiquidGlass && glassFollow)
                .opacity(GlassFrost.hasLiquidGlass && glassFollow ? 0.5 : 1)
                GlassFrostPreview()
            }
        }
    }
}

/// Navigation style, what the top bar shows, toolbar style.
private struct GeneralNavigationCard: View {
    @AppStorage("navStyle") private var navStyle = "sidebar"
    @AppStorage("topBarLabels") private var topBarLabels = "both"
    @AppStorage(ToolbarStyle.key) private var toolbarStyle = ToolbarStyle.defaultValue.rawValue

    var body: some View {
        PrefSection(title: "Navigation") {
            PrefRow(label: "Style", hint: "Sidebar, or a bar across the top") {
                menuPicker($navStyle, [("sidebar", "Sidebar"), ("topbar", "Top bar")])
            }.settingsAnchor("navStyle")
            // One choice, not two switches: the bar can never end up with neither icons nor names
            PrefRow(label: "Top bar shows", hint: navStyle == "topbar" ? "Icons, names or both" : "Only with the Top bar style") {
                menuPicker($topBarLabels, [("both", "Icons and Names"), ("names", "Names"), ("icons", "Icons")])
            }.disabled(navStyle != "topbar").settingsAnchor("topBarLabels")
            PrefRow(label: "Toolbar style", hint: "Classic, or Clean with a More (⋯) menu") { menuPicker($toolbarStyle, ToolbarStyle.options) }
                .settingsAnchor("toolbarStyle")
        }
    }
}

/// Advanced: hover effect (top bar), pill hover + soft press, poster hover.
private struct GeneralHoverCard: View {
    @AppStorage("classicHover") private var classicHover = "fog"
    @AppStorage(PillHoverStyle.key) private var pillHover = PillHoverStyle.defaultValue.rawValue
    @AppStorage(PillHoverStyle.softPressKey) private var pillSoftPress = PillHoverStyle.defaultSoftPress
    @AppStorage(PosterHoverStyle.key) private var posterHover = PosterHoverStyle.defaultValue.rawValue

    var body: some View {
        PrefSection(title: "Hover") {
            PrefRow(label: "Hover effect", hint: "The top bar and switches under the mouse") { menuPicker($classicHover, HoverStyle.options) }
                .settingsAnchor("hoverEffect")
            PrefRow(label: "Pill hover") {
                VStack(alignment: .trailing, spacing: Glass3DTokens.Space.s) {
                    menuPicker($pillHover, PillHoverStyle.options).tip("Hover effect")
                    Toggle("Soft press", isOn: $pillSoftPress)
                    PillHoverPreview()
                }
            }.settingsAnchor("pillHover")
            PrefRow(label: "Poster hover") { menuPicker($posterHover, PosterHoverStyle.options) }
                .settingsAnchor("posterHover")
        }
    }
}
