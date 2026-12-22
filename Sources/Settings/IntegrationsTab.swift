import SwiftUI
import AppKit

// Settings → Integrations: one card per service with a Connected / Not set up dot: Trakt (connect, scrobble,
// sync, Show stats) · Bazarr · nexcrate · Nexview (the last three for server admins only).
// Advanced: Trakt's Client ID, setup steps and the Emby Trakt plugin note, and Follow Bazarr changes live.

struct IntegrationsTab: View {
    var body: some View {
        TraktSettingsCard()
        BazarrSettingsSection()     // Subtitles (Bazarr)… for admins (Glass3DBazarrSettings.swift)
        SettingsAdminOnly { NexcrateSettingsSection() }   // Delete… through nexcrate (Glass3DDeleteEverywhere.swift)
        SettingsAdminOnly { NexviewSettingsSection() }    // Cleanup's "Requested by" (Glass3DNexviewSettings.swift)
        SettingsAdminOnly { RatingsRefreshCard() }        // weekly ratings refresh (RatingsRefreshService)
        SettingsAdvanced(tab: .integrations) {
            TraktExtrasCard()
            BazarrLiveSection()
        }
    }
}

/// Weekly ratings refresh (admins, default on): the server refreshes the metadata of movies added in the last 60 days.
private struct RatingsRefreshCard: View {
    @AppStorage(RatingsRefreshPlan.enabledKey) private var on = true
    var body: some View {
        FormCard(title: "Ratings") {
            PrefRow(label: "Weekly refresh", hint: "Movies added in the last 60 days") {
                Toggle("Refresh ratings every week", isOn: $on)
            }
            FormHint("Once a week per server Cove asks the server to refresh new movies' information, so their IMDb and critic ratings catch up \u{00B7} never while you watch")
        }
        .settingsAnchor("ratingsRefresh")
    }
}

/// Trakt: connect / disconnect / refresh ratings, scrobble, sync watched status, Show stats.
private struct TraktSettingsCard: View {
    @EnvironmentObject var emby: Emby
    @ObservedObject private var trakt = Trakt.shared
    @AppStorage("traktScrobble") private var scrobble = false
    @AppStorage("traktSyncWatched") private var syncWatched = false

    private var status: FormStatus {
        if let u = trakt.user { return FormStatus(on: true, text: "Connected as " + u) }
        return FormStatus(on: false, text: trakt.signIn != nil ? "Waiting for Trakt\u{2026}" : "Not set up")
    }

    var body: some View {
        FormCard(title: "Trakt", status: status) {
            FormField(label: "Account") { account }
            if let e = trakt.lastError { FormMessage(text: e, warning: true) }
            if trakt.user != nil {
                PrefRow(label: "Scrobbling", hint: "Logs a play when you finish (past 80%)") {
                    Toggle("Scrobble what I watch in Cove", isOn: $scrobble)
                }
                PrefRow(label: "Watched status", hint: "Marks sync both ways, every hour") {
                    VStack(alignment: .trailing, spacing: Glass3DTokens.Space.xs) {
                        Toggle("Sync watched status", isOn: $syncWatched)
                            .onChange(of: syncWatched) { _, on in if on { Task { await trakt.importWatched(emby) } } }
                        if syncWatched {
                            HStack(spacing: Glass3DTokens.Space.m) {
                                if let t = trakt.lastWatchedSync {
                                    Text("Last synced \(t.formatted(date: .abbreviated, time: .shortened))")
                                        .coveFont(size: 11).foregroundColor(Glass3DTokens.Grey.secondary)
                                }
                                Button("Sync Now") { Task { await trakt.importWatched(emby) } }
                            }
                        }
                    }
                }
            }
            FormButtonRow(note: pendingNote) { buttons }
            FormHint("Your \u{2605} ratings and plays on Trakt \u{00B7} Client ID and setup steps in Advanced \u{2192} Trakt extras")
        }
        .settingsAnchor("trakt")
    }

    private var pendingNote: String? {
        let n = trakt.pending.count
        return n == 0 ? nil : "\(n) rating\(n == 1 ? "" : "s") waiting to be sent"
    }

    /// The account line: who is connected, the sign-in code while connecting, or how to start.
    @ViewBuilder private var account: some View {
        if let u = trakt.user {
            FormBox { Text("Connected as ").foregroundColor(.white) + Text(u).bold().foregroundColor(.white) }
        } else if let s = trakt.signIn {
            FormBox {
                Text("Enter").foregroundColor(Glass3DTokens.Grey.secondary)
                Text(s.userCode).coveFont(size: 15, weight: .bold, design: .monospaced).textSelection(.enabled)
                Text("on \(s.url)").foregroundColor(Glass3DTokens.Grey.secondary).lineLimit(1)
                Spacer(minLength: 0)
                Spinner().controlSize(.small)
            }
        } else if trakt.isConfigured {
            FormBox { Text("Not connected").foregroundColor(Glass3DTokens.Grey.secondary) }
        } else {
            FormBox { Text("Not set up yet: see Advanced \u{2192} Trakt extras.").foregroundColor(Glass3DTokens.Grey.secondary) }
        }
    }

    @ViewBuilder private var buttons: some View {
        if trakt.user != nil {
            Button("Show stats\u{2026}") { TraktStatsWindow.show() }
            Button("Refresh Ratings") { Task { await trakt.refresh(force: true) } }
            Button("Disconnect") { trakt.disconnect() }.buttonStyle(FormDangerButtonStyle())
        } else if trakt.signIn != nil {
            Button("Cancel") { trakt.cancelSignIn() }
        } else if trakt.isConfigured {
            Button("Connect Trakt\u{2026}") { trakt.connect() }
        }
    }
}

/// Advanced: the Emby Trakt plugin note (connected), or the Client ID and the setup steps (not connected).
private struct TraktExtrasCard: View {
    @ObservedObject private var trakt = Trakt.shared
    @State private var clientIdDraft = ""
    let redirectURI = "urn:ietf:wg:oauth:2.0:oob"

    func saveClientId() {
        let id = clientIdDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !id.isEmpty else { return }
        trakt.setClientId(id)
        clientIdDraft = ""
    }

    func step<V: View>(_ n: Int, @ViewBuilder _ text: () -> V) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: Glass3DTokens.Space.s) {
            Text("\(n).").bold().frame(width: 14, alignment: .trailing)
            text().fixedSize(horizontal: false, vertical: true)
        }
    }

    var body: some View {
        PrefSection(title: "Trakt extras", anchor: "traktExtras") {
            if trakt.user != nil {
                pluginNote
            } else if trakt.signIn == nil {
                FormField(label: "Client ID") {
                    // "•••• saved" once saved; Replace… turns it into a field again
                    FormSecretField(saved: trakt.isConfigured, placeholder: "Paste the Client ID", draft: $clientIdDraft) { saveClientId() }
                        .help("Stored in Cove's preferences, scrambled with a key tied to this Mac. Not readable if the file is copied elsewhere.")
                }
                if trakt.isConfigured {
                    FormButtonRow(note: "Sealed on this Mac") {
                        Button("Remove") { trakt.setClientId(""); clientIdDraft = "" }.buttonStyle(FormDangerButtonStyle())
                    }
                }
                setupSteps
            } else {
                PrefNote("Finish connecting Trakt first.")
            }
        }
        .keepsWindowOpen(!clientIdDraft.isEmpty)
    }

    private var pluginNote: some View {
        PrefRow {
            VStack(alignment: .leading, spacing: Glass3DTokens.Space.s) {
                Text("Emby Trakt plugin").foregroundColor(.white)
                Text("If your Emby server also has the Trakt plugin, turn these off for your user (Emby → your user's preferences → Trakt), or plays get logged twice and marking a show unwatched removes its plays from Trakt:")
                    .fixedSize(horizontal: false, vertical: true)
                Label("Sync Manual Playstate Changes to Trakt", systemImage: "xmark.circle").fontWeight(.semibold)
                Label("Update Trakt watched history during Scheduled Task", systemImage: "xmark.circle").fontWeight(.semibold)
                Text("The plugin's scrobbling always stays on, so leave Cove's Scrobble switch off when the plugin is installed. Keep \u{201C}Skip unwatched import from Trakt\u{201D} on.")
                    .foregroundColor(Glass3DTokens.Grey.secondary).fixedSize(horizontal: false, vertical: true)
            }
            .coveFont(size: 12)
        }
    }

    private var setupSteps: some View {
        PrefRow {
            VStack(alignment: .leading, spacing: Glass3DTokens.Space.s) {
                Text("How to set up").foregroundColor(.white)
                step(1) {
                    Text("Sign in on trakt.tv, then open ") +
                    Text("[trakt.tv/oauth/applications](https://trakt.tv/oauth/applications)") +
                    Text(" and click **New Application**.")
                }
                step(2) { Text("Name it **Cove**. As Redirect URI enter:") }
                HStack(spacing: Glass3DTokens.Space.s) {
                    Text(redirectURI).coveFont(size: 12, design: .monospaced).textSelection(.enabled)
                    Button {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(redirectURI, forType: .string)
                    } label: { Image(systemName: "doc.on.doc") }
                        .buttonStyle(HoverButton(backing: true)).tip("Copy")
                }.padding(.leading, Glass3DTokens.Space.xl)
                step(3) { Text("Leave the rest empty and click **Save App**.") }
                step(4) { Text("Copy the **Client ID** (there's no secret), paste it above and click **Save**.") }
                step(5) { Text("Click **Connect Trakt…** in the Trakt card, enter the code Cove shows on trakt.tv/activate and allow Cove.") }
            }
            .coveFont(size: 12)
            .environment(\.openURL, OpenURLAction { u in
                if let u = SafeLink.url(u.absoluteString) { NSWorkspace.shared.open(u) }
                return .handled
            })
        }
    }
}

/// Settings → Integrations → Trakt → Show stats: your Trakt numbers in their own glass window.
@MainActor
enum TraktStatsWindow {
    static let id = "traktStats"
    static func show() {
        let W = Glass3DTokens.Window.self
        CoveWindows.show(id, title: "Trakt stats", size: NSSize(width: W.traktStatsWidth, height: W.traktStatsHeight),
                         TraktStatsWindowView())
    }
}

private struct TraktStatsWindowView: View {
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                Text("Trakt stats").coveFont(size: Glass3DTokens.Text.section, weight: .bold).foregroundColor(.white)
                    .padding(.bottom, Glass3DTokens.Space.s)
                TraktStatsSettings()
            }
            .padding(.horizontal, Glass3DTokens.Space.xxl).padding(.bottom, Glass3DTokens.Space.xxl)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - Trakt stats

/// Your Trakt numbers: all time, this month against last month, the last 12 months, your ratings and the latest
/// plays, in the Trakt stats window (Settings → Integrations → Trakt → Show stats). Loaded when it opens (the last
/// numbers show meanwhile).
struct TraktStatsSettings: View {
    @ObservedObject private var trakt = Trakt.shared
    @AppStorage("accent") private var accentName = "red"
    var accent: Color { Theme.accent(accentName) }

    var body: some View {
        if !trakt.isConnected {
            PrefSection(title: "Trakt", last: true) {
                PrefRow(label: "Stats") {
                    Text("Connect Trakt in Settings → Integrations → Trakt to see your numbers here.").foregroundColor(Glass3DTokens.Grey.secondary)
                }
            }
        } else {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: Glass3DTokens.Space.m) {
                    Text("Connected as ") + Text(trakt.user ?? "").bold()
                    Spacer()
                    if trakt.loadingStats { Spinner().controlSize(.small) }
                    else if let s = trakt.stats {
                        Text("Updated \(s.updated.formatted(date: .omitted, time: .shortened))").foregroundColor(Glass3DTokens.Grey.secondary)
                    }
                    Button("Refresh") { Task { await trakt.loadStats() } }.disabled(trakt.loadingStats)
                }
                .coveFont(size: 12).padding(.top, Glass3DTokens.Space.s).padding(.horizontal, Glass3DTokens.Space.s)
                if let e = trakt.lastError { Text(e).coveFont(size: 12).foregroundColor(Glass3DTokens.Status.warning).padding(.horizontal, Glass3DTokens.Space.s) }
                if let s = trakt.stats { content(s) }
                else if trakt.loadingStats { Text("Loading your stats…").foregroundColor(Glass3DTokens.Grey.secondary).padding(Glass3DTokens.Space.xl) }
            }
            .task { await trakt.loadStats() }
        }
    }

    @ViewBuilder func content(_ s: Trakt.Stats) -> some View {
        PrefSection(title: "All time") {
            HStack(spacing: Glass3DTokens.Space.m) {
                tile("Movies", "\(s.movies.watched)", "\(s.movies.plays) plays · \(hours(s.movies.minutes))")
                tile("Shows", "\(s.shows)", "\(s.episodes.plays) episodes · \(hours(s.episodes.minutes))")
                tile("Time watched", hours(s.movies.minutes + s.episodes.minutes), days(s.movies.minutes + s.episodes.minutes))
            }.padding(.horizontal, Glass3DTokens.Space.m)
        }
        let cur = s.months.last, prev = s.months.dropLast().last
        PrefSection(title: "This month") {
            HStack(spacing: Glass3DTokens.Space.m) {
                tile("Movies", "\(cur?.movies ?? 0)", change(cur?.movies ?? 0, prev?.movies ?? 0))
                tile("Episodes", "\(cur?.episodes ?? 0)", change(cur?.episodes ?? 0, prev?.episodes ?? 0))
                tile("Time", hours(cur?.minutes ?? 0), change(cur?.minutes ?? 0, prev?.minutes ?? 0))
            }.padding(.horizontal, Glass3DTokens.Space.m)
            if let t = s.topShowThisMonth {
                (Text("Most watched: ").foregroundColor(Glass3DTokens.Grey.secondary) + Text(t).bold()
                 + Text(" · \(s.topShowEpisodes) episode\(s.topShowEpisodes == 1 ? "" : "s")").foregroundColor(Glass3DTokens.Grey.secondary))
                    .coveFont(size: 12).padding(.horizontal, Glass3DTokens.Space.l)
            }
        }
        PrefSection(title: "Last 12 months · hours watched") { monthsChart(s.months).padding(.horizontal, Glass3DTokens.Space.l) }
        PrefSection(title: "Your ratings · \(s.ratingsTotal)") { ratingsChart(s.distribution).padding(.horizontal, Glass3DTokens.Space.l) }
        PrefSection(title: "Recently watched", last: true) {
            VStack(alignment: .leading, spacing: Glass3DTokens.Space.s) {
                ForEach(Array(s.recent.enumerated()), id: \.offset) { _, r in
                    HStack(spacing: Glass3DTokens.Space.m) {
                        Image(systemName: r.isMovie ? "film" : "tv").foregroundColor(Glass3DTokens.Grey.secondary).frame(width: 18)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(r.title).fontWeight(.semibold).lineLimit(1)
                            Text(r.subtitle).coveFont(size: 10).foregroundColor(Glass3DTokens.Grey.secondary).lineLimit(1)
                        }
                        Spacer(minLength: 8)
                        Text(r.date.formatted(.relative(presentation: .named))).coveFont(size: 10).foregroundColor(Glass3DTokens.Grey.secondary)
                    }
                }
            }.padding(.horizontal, Glass3DTokens.Space.l)
        }
    }

    func tile(_ title: String, _ value: String, _ detail: String) -> some View {
        VStack(alignment: .leading, spacing: Glass3DTokens.Space.xs) {
            Text(title.uppercased()).coveFont(size: 10, weight: .semibold).foregroundColor(Glass3DTokens.Grey.secondary)
            Text(value).coveFont(size: 26, weight: .bold).foregroundColor(accent).lineLimit(1).minimumScaleFactor(0.6)
            Text(detail).coveFont(size: 10).foregroundColor(Glass3DTokens.Grey.secondary).lineLimit(1).minimumScaleFactor(0.8)
        }
        .padding(Glass3DTokens.Space.m).frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: Glass3DTokens.Radius.field).fill(Color.white.opacity(0.05)))
    }

    func monthsChart(_ months: [Trakt.Stats.Month]) -> some View {
        let maxH = max(1, months.map(\.minutes).max() ?? 1)
        return HStack(alignment: .bottom, spacing: Glass3DTokens.Space.s) {
            ForEach(Array(months.enumerated()), id: \.offset) { i, m in
                VStack(spacing: Glass3DTokens.Space.xs) {
                    Text(m.minutes > 0 ? "\(m.minutes / 60)" : "").coveFont(size: 9).foregroundColor(Glass3DTokens.Grey.secondary)
                    RoundedRectangle(cornerRadius: Glass3DTokens.Radius.tag)
                        .fill(i == months.count - 1 ? accent : accent.opacity(0.45))
                        .frame(height: max(2, CGFloat(m.minutes) / CGFloat(maxH) * 90))
                    Text(monthLetter(m.key)).coveFont(size: 10).foregroundColor(Glass3DTokens.Grey.secondary)
                }
                .frame(maxWidth: .infinity)
                .help("\(monthName(m.key)): \(m.movies) movie\(m.movies == 1 ? "" : "s"), \(m.episodes) episode\(m.episodes == 1 ? "" : "s"), \(hours(m.minutes))")
            }
        }.frame(height: 125)
    }

    func ratingsChart(_ dist: [Int]) -> some View {
        let maxN = max(1, dist.max() ?? 1)
        return HStack(alignment: .bottom, spacing: Glass3DTokens.Space.s) {
            ForEach(0..<10, id: \.self) { i in
                VStack(spacing: Glass3DTokens.Space.xs) {
                    Text(dist[i] > 0 ? "\(dist[i])" : "").coveFont(size: 9).foregroundColor(Glass3DTokens.Grey.secondary)
                    RoundedRectangle(cornerRadius: Glass3DTokens.Radius.tag).fill(accent.opacity(0.35 + 0.065 * Double(i)))
                        .frame(height: max(2, CGFloat(dist[i]) / CGFloat(maxN) * 70))
                    Text("\(i + 1)").coveFont(size: 10, weight: .semibold).foregroundColor(Glass3DTokens.Grey.secondary)
                }.frame(maxWidth: .infinity)
            }
        }.frame(height: 105)
    }

    func hours(_ minutes: Int) -> String {
        let h = Double(minutes) / 60
        return h >= 100 ? "\(Int(h.rounded())) h" : String(format: "%.1f h", h)
    }
    func days(_ minutes: Int) -> String {
        let d = Double(minutes) / 1440
        return d >= 1 ? String(format: "%.1f days", d) : "less than a day"
    }
    /// "+12% vs last month", "same as last month", "new this month".
    func change(_ now: Int, _ before: Int) -> String {
        if before == 0 { return now > 0 ? "none last month" : "none last month either" }
        let p = Int((Double(now - before) / Double(before) * 100).rounded())
        return p == 0 ? "same as last month" : "\(p > 0 ? "+" : "")\(p)% vs last month"
    }
    func monthDate(_ key: String) -> Date? {
        let f = DateFormatter(); f.dateFormat = "yyyy-MM"; return f.date(from: key)
    }
    func monthLetter(_ key: String) -> String {
        guard let d = monthDate(key) else { return "" }
        let f = DateFormatter(); f.dateFormat = "MMM"; return String(f.string(from: d).prefix(3))
    }
    func monthName(_ key: String) -> String {
        guard let d = monthDate(key) else { return key }
        let f = DateFormatter(); f.dateFormat = "MMMM yyyy"; return f.string(from: d)
    }
}
