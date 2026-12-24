import SwiftUI
import AppKit
import UniformTypeIdentifiers

// Settings → Maintenance: Updates, Storage, Backup & Reset; Advanced: the debug log.
// Version, What's New and the GitHub link moved to Cove → About Cove (AboutWindow.swift).

struct MaintenanceTab: View {
    var body: some View {
        PrefSection(title: "Updates", anchor: "updates") {
            PrefRow { UpdateRow() }
        }
        MaintenanceSettings()
        SettingsAdvanced(tab: .maintenance) {
            TroubleshootingCard()
        }
    }
}

/// Storage (the four caches, sizes read off the main thread) and Backup & Reset.
struct MaintenanceSettings: View {
    @EnvironmentObject var emby: Emby
    @State private var cacheBytes = 0
    @State private var subtitleBytes = 0
    @State private var playStatsBytes = 0
    @State private var listBytes = 0
    @State private var confirmReset = false
    @State private var backupMessage: String?


    /// Forgets every saved preference (colors, layout, filters, hover, subtitle and player settings, library
    /// order and window positions). The saved servers and sign-ins are kept.
    func resetAllSettings() {
        SettingsBackup.reset(UserDefaults.standard)
        Task { await emby.loadLibs() }
    }

    /// The app's own preferences (not the system-wide ones UserDefaults also reports), without servers and sign-ins.
    var ownSettings: [String: Any] {
        let domain = Bundle.main.bundleIdentifier ?? ProcessInfo.processInfo.processName
        return SettingsBackup.exportable(UserDefaults.standard.persistentDomain(forName: domain) ?? [:])
    }

    /// Writes the settings to a property list file the user picks.
    func saveSettings() {
        let panel = NSSavePanel()
        panel.title = "Save Settings"
        panel.nameFieldStringValue = "Cove Settings.plist"
        panel.allowedContentTypes = [.propertyList]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let data = try PropertyListSerialization.data(fromPropertyList: ownSettings, format: .xml, options: 0)
            try data.write(to: url, options: .atomic)
            backupMessage = "Settings saved to \(url.lastPathComponent)."
        } catch {
            backupMessage = "Couldn't save the settings: \(error.localizedDescription)"
        }
    }

    /// Replaces the current settings with the ones in a file saved earlier. Servers and sign-ins stay as they are.
    func loadSettings() {
        let panel = NSOpenPanel()
        panel.title = "Load Settings"
        panel.allowedContentTypes = [.propertyList]
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let data = try Data(contentsOf: url)
            guard let loaded = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else {
                backupMessage = "That file doesn't contain settings."; return
            }
            SettingsBackup.load(loaded, into: UserDefaults.standard, current: ownSettings)
            Task { await emby.loadLibs() }
            backupMessage = "Settings loaded. Quit and reopen the app so the window and player pick up every change."
        } catch {
            backupMessage = "Couldn't load the settings: \(error.localizedDescription)"
        }
    }

    /// Sizes are read off the main thread so Settings opens at once.
    private func refreshStorage() {
        Task {
            let (img, subs, plays, lists) = await Task.detached(priority: .userInitiated) {
                (ImageCache.shared.diskUsage, SubtitleCache.shared.totalBytes(), PlaybackReportingStore.totalBytes(), SavedLists.shared.totalBytes())
            }.value
            cacheBytes = img; subtitleBytes = subs; playStatsBytes = plays; listBytes = lists
        }
    }

    var body: some View {
        PrefSection(title: "Storage", anchor: "storage") {
            storageRow("Images", hint: "Posters and banners, up to 500 MB", bytes: cacheBytes) { ImageCache.shared.clear() }
            storageRow("Lists", hint: "Last list of each library and Home, up to 50 MB", bytes: listBytes) { SavedLists.shared.clear() }
            storageRow("Subtitles", hint: "Subtitle tracks, up to 100 MB", bytes: subtitleBytes) { emby.reloadAllSubtitles() }
            storageRow("Play statistics", hint: "Playback Reporting plays for Insights", bytes: playStatsBytes) { PlaybackReportingStore.shared.clear() }
        }
        .onAppear { refreshStorage() }
        PrefSection(title: "Backup & Reset") {
            PrefRow(label: "Settings file", hint: "Servers, sign-ins and keys are never included") {
                HStack(spacing: Glass3DTokens.Space.m) {
                    Button("Save…") { saveSettings() }
                    Button("Load…") { loadSettings() }
                }
            }.settingsAnchor("backup")
            PrefRow(label: "Reset", hint: "Your servers, sign-ins and keys are kept") {
                Button("Reset All Settings…") { confirmReset = true }.buttonStyle(GlassButtonStyle(.destructive))
            }.settingsAnchor("reset")
        }
        .alert(backupMessage ?? "", isPresented: Binding(get: { backupMessage != nil }, set: { if !$0 { backupMessage = nil } })) {
            Button("OK", role: .cancel) {}
        }
        .alert("Reset all settings?", isPresented: $confirmReset) {
            Button("Reset", role: .destructive) { resetAllSettings() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Everything goes back to its default. You stay signed in, and Trakt, nexcrate, Nexview and Bazarr stay connected. Quit and reopen the app afterwards so the window starts fresh.")
        }
    }

    private func storageRow(_ label: String, hint: String, bytes: Int, clear: @escaping () -> Void) -> some View {
        PrefRow(label: label, hint: hint) {
            HStack(spacing: Glass3DTokens.Space.m) {
                Text(ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file))
                    .foregroundColor(Glass3DTokens.Grey.secondary).monospacedDigit()
                Button("Clear") { clear(); refreshStorage() }
            }
        }
    }
}

/// Advanced: the player debug log.
private struct TroubleshootingCard: View {
    @AppStorage("debugLog") private var debugLog = false
    var body: some View {
        PrefSection(title: "Troubleshooting") {
            PrefRow(label: "Debug log", hint: "~/Library/Logs/Cove.log, under about 1 MB") {
                Toggle("Write a player debug log", isOn: $debugLog)
            }.settingsAnchor("debugLog")
        }
    }
}
