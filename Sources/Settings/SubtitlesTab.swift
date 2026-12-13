import SwiftUI

// Settings → Subtitles: Language (always load, language), Style (size, colour, with the preview), Repair (admins:
// Gemini key); Advanced: shadow, background, distance, Restore Defaults, the picture-subtitle warning.

struct SubtitlesTab: View {
    var body: some View {
        SubtitleLanguageCard()
        SubtitleSettings()
        GeminiRepairSection()   // admins only (Glass3DBazarrSettings.swift)
        SettingsAdvanced(tab: .subtitles) {
            SubtitleStyleExtrasCard()
        }
    }
}

private struct SubtitleLanguageCard: View {
    @AppStorage("subAlways") private var subAlways = false
    @AppStorage("subLang") private var subLang = "english"
    var body: some View {
        PrefSection(title: "Language") {
            PrefRow { Toggle("Always load my subtitle language", isOn: $subAlways) }.settingsAnchor("subAlways")
            PrefRow(label: "Language", hint: "You can still turn them off in the player") {
                menuPicker($subLang, SeriesSettings.languages.map { ($0.lowercased(), $0) })
            }.disabled(!subAlways).settingsAnchor("subLang")
        }
    }
}

/// Style: subtitle size and colour beside the preview (the Advanced fold has the rest of the look).
struct SubtitleSettings: View {
    @AppStorage("subTextSize") private var subTextSize = "normal"
    @AppStorage("subColor") private var subColor = "white"
    @AppStorage("subShadowStyle") private var subShadow = "drop"
    @AppStorage("subBg") private var subBg = "none"
    @AppStorage("subBottom") private var subBottom = 10.0

    var body: some View {
        PrefSection(title: "Style") {
            HStack(alignment: .center, spacing: Glass3DTokens.Space.l) {
                VStack(alignment: .leading, spacing: Glass3DTokens.Space.m) {
                    PrefRow(label: "Subtitle size") { menuPicker($subTextSize, PlayerView.sizes.map { ($0.0, $0.1) }) }
                        .settingsAnchor("subSize")
                    PrefRow(label: "Subtitle color") { menuPicker($subColor, PlayerView.colors.map { ($0.0, $0.1) }) }
                        .settingsAnchor("subColor")
                }
                .fixedSize(horizontal: true, vertical: false)
                // As big as the space beside the menus allows, kept 16:9
                Color.clear.aspectRatio(16 / 9, contentMode: .fit)
                    .overlay(GeometryReader { g in preview(h: g.size.height) })
                    .frame(maxWidth: .infinity)
            }
        }
    }

    func preview(h: CGFloat) -> some View {
        let fs = h * (PlayerView.sizes.first { $0.0 == subTextSize }?.2 ?? 0.045) * 1.6
        let color = PlayerView.colors.first { $0.0 == subColor }?.2 ?? .white
        return ZStack(alignment: .bottom) {
            LinearGradient(colors: [Color(red: 0.25, green: 0.3, blue: 0.4), Color(red: 0.75, green: 0.7, blue: 0.6)],
                           startPoint: .top, endPoint: .bottom)
            Text("This is how subtitles will look.")
                .coveFont(size: fs, weight: .medium)
                .foregroundColor(color)
                .modifier(SubShadow(style: subShadow, color: subColor == "black" ? .white : .black))
                .padding(.horizontal, Glass3DTokens.Space.m).padding(.vertical, Glass3DTokens.Space.xs)
                .background(Color.black.opacity(PlayerView.bgs.first { $0.0 == subBg }?.2 ?? 0))
                .cornerRadius(Glass3DTokens.Radius.tag)
                .padding(.bottom, h * subBottom / 100)
        }
        .frame(height: h).frame(maxWidth: .infinity).cornerRadius(Glass3DTokens.Radius.field)
    }
}

/// Advanced: shadow, background, distance from the bottom, Restore Defaults, picture-subtitle warning.
private struct SubtitleStyleExtrasCard: View {
    @AppStorage("subTextSize") private var subTextSize = "normal"
    @AppStorage("subColor") private var subColor = "white"
    @AppStorage("subShadowStyle") private var subShadow = "drop"
    @AppStorage("subBg") private var subBg = "none"
    @AppStorage("subBottom") private var subBottom = 10.0
    @AppStorage(InsightPlan.warnKey) private var insightSubWarn = true

    var body: some View {
        PrefSection(title: "Style extras") {
            PrefRow(label: "Subtitle shadow") { menuPicker($subShadow, PlayerView.shadows) }.settingsAnchor("subShadow")
            PrefRow(label: "Subtitle background") { menuPicker($subBg, PlayerView.bgs.map { ($0.0, $0.1) }) }.settingsAnchor("subBg")
            PrefRow(label: "Distance from bottom") {
                menuPicker($subBottom, [0, 5, 10, 15, 20, 25, 30].map { (Double($0), "\($0)%") })
            }.settingsAnchor("subBottom")
            PrefRow(label: "Subtitle look") {
                Button("Restore Defaults") {
                    subTextSize = "normal"; subColor = "white"; subShadow = "drop"; subBg = "none"; subBottom = 10
                }
            }.settingsAnchor("subRestore")
            PrefRow(label: "Picture subtitles", hint: "Emby with Cove Helper (Playback Insight)") {
                Toggle("Warn before subtitles that force a conversion", isOn: $insightSubWarn)
            }.settingsAnchor("insightWarn")
        }
    }
}
