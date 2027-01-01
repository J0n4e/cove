import SwiftUI
import AppKit

@main
struct CoveApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var emby = Emby()
    @AppStorage("accent") private var accent = "red"
    @AppStorage("bg") private var bg = "black"
    init() {
        KeychainVault.shared.loadAtLaunch()   // opt-in Keychain: the ONE read per launch, before any data loads (macOS may ask here)
        ThemeMigration.run()     // first: Glass (and every other stored theme) → the one look, before any window
        Self.importEmbyFlixSettings()
        Self.scrubEmbyFlixTokens()
        NSApplication.shared.setActivationPolicy(.regular)
        Self.applyIcon()
        ScrollActivity.start()   // hover effects pause while a page scrolls
        ClassicFont.migrate()    // removed font choices → SF Pro
        NavOrder.moveActivityLastOnce()   // Activity last in the top bar (owner, v1.19.6); legacy key only
        NavOrder.recordLegacyOnce()       // nav order per server: remember which servers the legacy order covers
        NSApplication.shared.activate(ignoringOtherApps: true)
    }
    /// Dock icon, shown exactly as drawn (newer macOS redraws .icns icons in its own style). The same icon
    /// for both themes (Classic used to switch to AppIconClassic). Loaded from the SwiftPM resource bundle;
    /// Bundle.module crashes if that bundle is missing. The .icns from Info.plist still serves Finder.
    static func applyIcon() {
        let name = "AppIcon"
        if let res = Bundle.main.url(forResource: "Cove_Cove", withExtension: "bundle"),
           let url = Bundle(url: res)?.url(forResource: name, withExtension: "png"),
           let img = NSImage(contentsOf: url) {
            NSApplication.shared.applicationIconImage = img
        }
    }

    /// Cove used to be EmbyFlix, a separate app with its own preferences. The first time Cove starts it copies
    /// those over (settings, saved servers and sign-ins), so nobody has to set it up again.
    static func importEmbyFlixSettings() {
        let d = UserDefaults.standard
        guard !d.bool(forKey: "importedEmbyFlix") else { return }
        d.set(true, forKey: "importedEmbyFlix")
        guard let old = d.persistentDomain(forName: "EmbyFlix"), !old.isEmpty else { return }
        for (key, value) in old where d.object(forKey: key) == nil { d.set(value, forKey: key) }
    }

    /// The EmbyFlix preferences still held a copy of the sign-ins after the import: remove it (Cove keeps its own copy). Runs at every launch, does nothing once it's gone.
    static func scrubEmbyFlixTokens() {
        let d = UserDefaults.standard
        guard var old = d.persistentDomain(forName: "EmbyFlix"), old["token"] != nil || old["servers"] != nil else { return }
        old["token"] = nil; old["servers"] = nil
        d.setPersistentDomain(old, forName: "EmbyFlix")
    }

    var body: some Scene {
        WindowGroup {
            ClassicRootView()
                .environmentObject(emby)
                .environment(\.appBG, Theme.bg(bg))
                .tint(Theme.accent(accent))
                .preferredColorScheme(.dark)
                // No blue macOS focus ring anywhere: it showed up at random on buttons after clicks and page changes
                .focusEffectDisabled()
                .overlay { RemoteMessageToast() }   // SyncPlay phase 4: Dashboard → Send message
                .frame(minWidth: 1000, minHeight: 650)
                .sessionExpiredAlert(emby)
                // New movies / episodes as macOS notifications (Sources/Notifications)
                .task { NewMediaService.shared.attach(to: emby); HelperFeedService.shared.attach(to: emby) }
                .task { ServerAlertService.shared.attach(to: emby) }   // server alerts (admins)
                .task {
                    await WhatsNew.onLaunch()
                    await Updater.shared.checkOnLaunch()
                }
                // Trakt: your ratings (for the posters) and, when switched on, watched sync of plays from other
                // apps; at launch and every hour
                .task(id: emby.token) {
                    while !Task.isCancelled {
                        await Trakt.shared.refresh()
                        await Trakt.shared.importWatched(emby)
                        try? await Task.sleep(for: .seconds(3600))
                    }
                }
        }
        .commands {
            // Cove → Settings… (⌘,), as in the Apple TV app
            CommandGroup(replacing: .appSettings) {
                Button("Settings…") {
                    ClassicNavState.shared.showSettings = true
                }
                    .keyboardShortcut(",", modifiers: .command)
            }
            // Cove → About Cove opens Cove's own About window (instead of the standard panel), then updates
            CommandGroup(replacing: .appInfo) {
                Button("About Cove") { AboutWindow.show() }
                Button("Check for Updates…") { Task { await Updater.shared.check(interactive: true) } }
                Button("What's New in Cove…") { WhatsNew.show() }
            }
            // No Services, Hide Cove, Hide Others or Show All in the Cove menu (Quit stays)
            CommandGroup(replacing: .systemServices) {}
            CommandGroup(replacing: .appVisibility) {}
            // Help → Cove Help (⌘?, offline topics: Sources/Help) and Report an Issue… (same sheet as About → Report an issue)
            CommandGroup(replacing: .help) {
                Button("Cove Help") { HelpWindow.show() }
                    .keyboardShortcut("?", modifiers: .command)
                Divider()
                Button("Report an Issue…") { ReportIssueWindow.show() }
            }
        }
    }
}

/// "v0.5Beta" style version from the app bundle (set by make-app.sh), or "dev" when run from Xcode / swift run.
enum AppVersion {
    static var label: String {
        let i = Bundle.main.infoDictionary
        if let v = i?["CoveVersion"] as? String, !v.isEmpty { return pretty(v) }
        return "dev"
    }
    /// Plain version number for the server ("1.15.12"); "1.0" when run from Xcode / swift run.
    static var number: String {
        let v = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? ""
        return v.isEmpty ? "1.0" : v
    }
    static var build: String { Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "" }
    /// "v0.4Beta" -> "v0.4 Beta"; a beta tag "v1.19.9-beta.2" -> "1.19.9 beta 2".
    nonisolated static func pretty(_ v: String) -> String {
        if v.range(of: #"^v?[0-9]+(\.[0-9]+)*-beta\.[0-9]+$"#, options: .regularExpression) != nil,
           let b = Updater.betaInfo(v) {
            return "\(b.version) beta \(b.n)"
        }
        return v.replacingOccurrences(of: #"(\d)(Beta|Alpha|RC)"#, with: "$1 $2", options: .regularExpression)
    }
}

/// Closing the window quits the app. Otherwise it kept running with no window, and clicking the Dock
/// icon didn't bring a window back.
final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { !holdAfterWait }

    /// "Quit anyway" was clicked: the next terminate goes through without asking again.
    private var repairQuitConfirmed = false
    /// "Wait" was just clicked: closing the question window (maybe the last one) must not quit right away.
    private var holdAfterWait = false

    func applicationWillTerminate(_ notification: Notification) {
        KeychainVault.shared.retryIfDirty()   // a Keychain write that failed earlier this launch
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Going to sleep mid-video: pause, so the position is reported and the server keeps the session
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.willSleepNotification, object: nil,
                                                          queue: .main) { _ in
            MainActor.assumeIsolated { PlayerModel.active?.pauseForSleep() }
        }
        // Clicks on new-media notifications, and their banners while Cove is in front
        SystemNotifier.install()
        // Keeps the subtitle cache bounded (size and age), quietly in the background
        Task.detached(priority: .utility) { SubtitleCache.shared.prune() }
        Task.detached(priority: .utility) { SoundFile.removeLeftovers() }
        // Play statistics of servers not opened for 90 days go
        Task.detached(priority: .utility) { PlaybackReportingStore.prune() }
    }

    /// Quitting while a video plays (⌘Q, or closing the last window): tell the server where playback stopped
    /// and end its conversion first. Otherwise the transcode kept running and the resume point lagged by up
    /// to 10 s. Waits 1.5 s at most, so a server that doesn't answer can't keep Cove from quitting.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        // Subtitle repairs still running or ready but not saved: ask first (RepairQueue / RepairDecision)
        let jobs = MainActor.assumeIsolated { RepairQueue.shared.jobs }
        if !repairQuitConfirmed, RepairDecision.mustAskBeforeQuit(jobs) {
            holdAfterWait = true
            Task { @MainActor in
                let (i, _) = await GlassMessage.choose("Subtitle repairs aren't finished",
                                                       RepairDecision.quitList(jobs) + "\n\nQuit anyway drops them; nothing was saved on the server.",
                                                       choices: ["Wait", "Quit anyway"], offerDontAsk: false)
                if i == 1 {
                    RepairQueue.shared.dropAll()
                    self.repairQuitConfirmed = true
                    NSApp.terminate(nil)
                } else {
                    try? await Task.sleep(for: .seconds(1))
                    self.holdAfterWait = false
                }
            }
            return .terminateCancel
        }
        guard let m = MainActor.assumeIsolated({ PlayerModel.active }) else { return .terminateNow }
        Task { @MainActor in
            await withTaskGroup(of: Void.self) { g in
                g.addTask { await m.stopForQuit() }
                g.addTask { try? await Task.sleep(for: .seconds(1.5)) }
                await g.next()          // whichever comes first
                g.cancelAll()
            }
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }
}
