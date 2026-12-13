import SwiftUI
import AppKit

/// Settings → General → Notifications (and its Advanced details): new movies and episodes as macOS notifications (both themes; the same
/// PrefSection / PrefRow rows as the rest of Settings).
struct NotificationsSettings: View {
    @EnvironmentObject var emby: Emby
    @ObservedObject private var service = NewMediaService.shared
    @AppStorage(NewMediaPrefs.moviesKey) private var movies = true
    @AppStorage(NewMediaPrefs.episodesKey) private var episodes = true
    @AppStorage(NewMediaPrefs.followedKey) private var onlyFollowed = false
    @AppStorage(NewMediaPrefs.libsOffKey) private var libsOff = ""
    @AppStorage(NewMediaPrefs.tvModesKey) private var tvModes = ""
    @State private var testing = false
    @ObservedObject private var profile = ProfileModel.shared

    private var libraries: [LibPref] { emby.libs.filter { NewMediaLibrary.eligible(kind: $0.kind) } }
    private var prefs: NewMediaPrefs {
        NewMediaPrefs(movies: movies, episodes: episodes, onlyFollowed: onlyFollowed,
                      libsOff: Set(libsOff.split(separator: ",").map(String.init)),
                      tvModes: NewMediaPrefs.decodeModes(tvModes))
    }

    /// On / off for this library on this server (a plain id from before applies everywhere: switching on clears it)
    private func libBinding(_ id: String) -> Binding<Bool> {
        let key = NewMediaPrefs.libKey(server: emby.server, library: id)
        return Binding(get: { prefs.libraryOn(server: emby.server, library: id) }, set: { on in
            var s = Set(libsOff.split(separator: ",").map(String.init))
            s.remove(id)
            if on { s.remove(key) } else { s.insert(key) }
            libsOff = s.sorted().joined(separator: ",")
        })
    }

    private func modeBinding(_ id: String) -> Binding<NewMediaTVMode> {
        Binding(get: { prefs.tvMode(server: emby.server, library: id) }, set: { m in
            var d = NewMediaPrefs.decodeModes(tvModes)
            d[NewMediaPrefs.libKey(server: emby.server, library: id)] = m
            tvModes = NewMediaPrefs.encodeModes(d)
        })
    }

    /// Turning a toggle on asks macOS for permission the first time.
    private func askIfOn(_ on: Bool) {
        guard on else { return }
        Task { await service.ensurePermission() }
    }

    /// General → Notifications shows the two switches; `advanced` (General → Advanced) the per-library choices,
    /// the admins' server alerts and the test.
    var advanced = false
    init(advanced: Bool = false) { self.advanced = advanced }

    var body: some View {
        if advanced { detailsCard } else { mainCard }
    }

    private var mainCard: some View {
        PrefSection(title: "Notifications") {
            PrefRow(label: "Notify me about", hint: "macOS notifications while Cove is open") {
                VStack(alignment: .leading, spacing: Glass3DTokens.Space.s) {
                    Toggle("New movies", isOn: $movies)
                    Toggle("New episodes", isOn: $episodes)
                }
            }.settingsAnchor("notify")
            if service.permission == .denied {
                PrefRow(label: "Off in System Settings", hint: "macOS blocks Cove's notifications") {
                    Button("Open System Settings") { NewMediaService.openSystemSettings() }
                }
            }
        }
        .onChange(of: movies) { _, on in askIfOn(on) }
        .onChange(of: episodes) { _, on in askIfOn(on) }
        .task {
            await service.refreshPermission()
            // Already on (the default) and never asked: ask now, while the user is looking at it
            if (movies || episodes) && service.permission == .notDetermined { await service.ensurePermission() }
        }
        // Back from System Settings: show the new answer
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            Task { await service.refreshPermission() }
        }
    }

    private var detailsCard: some View {
        PrefSection(title: "Notification details") {
            if !libraries.isEmpty {
                PrefRow(label: "Libraries", hint: "Per library, for this server") {
                    VStack(alignment: .leading, spacing: Glass3DTokens.Space.m) {
                        ForEach(libraries) { lib in
                            NotifLibraryRow(title: lib.title, tv: lib.kind != "movies", episodes: episodes,
                                            on: libBinding(lib.id), mode: modeBinding(lib.id))
                        }
                    }
                }.disabled(!movies && !episodes).settingsAnchor("notifyLibraries")
            }
            if profile.admin == true {
                PrefRow(label: "Server alerts (admins)", hint: "Checked every 5 minutes") {
                    VStack(alignment: .leading, spacing: Glass3DTokens.Space.s) {
                        ForEach(ServerAlertKind.allCases, id: \.self) { k in ServerAlertToggle(kind: k) }
                    }
                }.settingsAnchor("serverAlerts")
            }
            PrefRow(label: "Test", hint: "Sends one notification now") {
                Button("Send test notification") {
                    testing = true
                    Task { await service.sendTest(); testing = false }
                }.disabled(testing)
            }.settingsAnchor("notifyTest")
        }
    }
}

/// One library in Settings → Notifications: its switch and, for shows, which new episodes notify.
private struct NotifLibraryRow: View {
    let title: String
    let tv: Bool
    let episodes: Bool
    @Binding var on: Bool
    @Binding var mode: NewMediaTVMode

    var body: some View {
        VStack(alignment: .leading, spacing: Glass3DTokens.Space.s) {
            Toggle(title, isOn: $on)
            if tv && on && episodes {
                menuPicker($mode, [(NewMediaTVMode.all, "All new episodes"),
                                   (NewMediaTVMode.followed, "Only series I\u{2019}m watching or in Favorites")])
                    .fixedSize()
                    .padding(.leading, Glass3DTokens.Space.xl)
            }
        }
    }
}

/// One server-alert switch (its own default: everything on except "Library scan finished").
private struct ServerAlertToggle: View {
    let kind: ServerAlertKind
    @AppStorage private var on: Bool
    init(kind: ServerAlertKind) {
        self.kind = kind
        _on = AppStorage(wrappedValue: kind.defaultOn, kind.prefKey)
    }
    var body: some View { Toggle(kind.title, isOn: $on) }
}
