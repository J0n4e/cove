import AppKit
import SwiftUI

// MARK: - Cove Helper tab: status, Pause Keeper and update settings of the Cove Helper Emby plugin

struct ServerCoveHelperTab: View {
    @StateObject private var model: CoveHelperManageModel
    @ObservedObject private var admin: ServerAdmin
    @EnvironmentObject var emby: Emby
    @AppStorage("accent") private var accentName = "red"

    init(admin: ServerAdmin, pluginId: String) {
        self.admin = admin
        _model = StateObject(wrappedValue: CoveHelperManageModel(api: admin.api, pluginId: pluginId))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Glass3DTokens.Space.m) {
            if model.forbidden {
                ServerAdminNotice(icon: "lock", text: "Admin rights needed")
            } else if model.config == nil && model.status == nil && model.configError == nil && model.statusError == nil {
                SkeletonShimmer(rows: 4).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top).skeletonCrossfade()
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: Glass3DTokens.Space.l) {
                        statusCard
                        if let e = model.configError {
                            ServerAdminCard { Text(e).cvFont(13).foregroundColor(Glass3DTokens.Status.danger) }
                        } else {
                            pauseKeeperCard
                            if model.config?.hasResumeKeeper == true { resumeKeeperCard }
                            if model.config?.hasSubtitleWatcher == true { subtitleWatcherCard }
                            if model.config?.hasNewItems == true { newItemsCard }
                            if model.config?.hasMarkers == true { markersCard }
                            if model.config?.hasPlaybackInsight == true { playbackInsightCard }
                            if model.config?.hasLibraryStats == true { libraryStatsCard }
                        }
                        updatesCard
                        if emby.coveHelper?.hasNewerSettings == true {
                            Text("Some settings of this Cove Helper version can only be changed in the Emby dashboard.")
                                .cvFont(11).foregroundColor(Glass3DTokens.Grey.secondary).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .padding(.bottom, Glass3DTokens.Space.s)
                }
                .scrollIndicators(.never)
                if model.config != nil { footer }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .task { await model.load() }
        .task { await model.poll() }   // every 5 s while the tab is shown; cancelled when it goes away
        .keepsWindowOpen(model.dirty || model.saving || model.restart == .restarting)
    }

    // MARK: Status

    var statusCard: some View {
        ServerAdminCard(title: "Status", status: headerStatus) {
            if let s = model.status {
                let pk = s.pauseKeeper
                HStack(spacing: Glass3DTokens.Space.s) {
                    Circle().fill(dotColor(pk?.state ?? .notRunning)).frame(width: 8, height: 8)
                    Text("Cove Helper" + (s.version.map { " " + $0 } ?? "")).cvFont(13, weight: .semibold).foregroundColor(.white)
                    Text("· Pause Keeper " + (pk?.stateText ?? "Not running").lowercased())
                        .cvFont(13).foregroundColor(Glass3DTokens.Grey.primary)
                }
                if let d = pk?.started, pk?.running == true {
                    ServerMetaLine(label: "Running since", value: ServerAdminDate.relative(d))
                }
                Text(s.countsLine).cvFont(12).foregroundColor(Glass3DTokens.Grey.primary)
                Text("Paused now").cvFont(12, weight: .semibold).foregroundColor(Glass3DTokens.Grey.secondary)
                    .padding(.top, Glass3DTokens.Space.xs)
                let paused = pk?.paused ?? []
                if paused.isEmpty {
                    Text("Nothing paused right now").cvFont(12).foregroundColor(Glass3DTokens.Grey.tertiary)
                } else {
                    ForEach(Array(paused.enumerated()), id: \.offset) { _, p in
                        HStack(spacing: Glass3DTokens.Space.s) {
                            Image(systemName: "pause.circle").cvFont(12).foregroundColor(Glass3DTokens.Grey.secondary)
                            Text(p.line).cvFont(12).foregroundColor(.white).lineLimit(1).truncationMode(.middle)
                        }
                    }
                }
            } else {
                Text(model.statusError ?? "Loading…").cvFont(13).foregroundColor(Glass3DTokens.Status.danger)
            }
        }
    }

    /// "● Cove Helper 0.4.1" (green while Pause Keeper runs) on the right of the Status title.
    var headerStatus: FormStatus? {
        guard let s = model.status else { return nil }
        return FormStatus(on: s.pauseKeeper?.state == .running, text: "Cove Helper" + (s.version.map { " " + $0 } ?? ""))
    }

    func dotColor(_ s: CoveHelperStatus.PauseKeeper.State) -> Color {
        switch s {
        case .running: return Glass3DTokens.Status.success
        case .disabled: return Glass3DTokens.Status.warning
        case .notRunning: return Glass3DTokens.Status.danger
        }
    }

    // MARK: Pause Keeper

    var pauseKeeperCard: some View {
        ServerAdminCard(title: "Pause Keeper") {
            toggle("Keep paused sessions alive", $model.edit.enabled)
            HStack(spacing: Glass3DTokens.Space.s) {
                Text("Max pause").cvFont(13).foregroundColor(.white)
                TextField("", value: minutes, format: .number).textFieldStyle(.roundedBorder).cvFont(12).frame(width: 70)
                Stepper("", value: minutes, in: 0...CoveHelperSettings.maxMinutes, step: 5).labelsHidden()
                Text("minutes · 0 = unlimited").cvFont(12).foregroundColor(Glass3DTokens.Grey.secondary)
            }
            toggle("Stop the player when the limit is reached", $model.edit.stopPlayerAtMax)
            toggle("Show a message before stopping", $model.edit.showStopMessage)
            FormField(label: "Message") {
                FormTextField(placeholder: "Message", text: $model.edit.stopMessage).cvFont(12)
                    .disabled(!model.edit.showStopMessage)
                    .opacity(model.edit.showStopMessage ? 1 : 0.5)
            }
            toggle("Verbose logging", $model.edit.verboseLogging)
        }
    }

    // MARK: Resume Keeper / Subtitle Watcher (plugin 0.3.0-beta.5+; hidden for older plugins)

    var resumeKeeperCard: some View {
        ServerAdminCard(title: "Resume Keeper") {
            toggle("Keep short resume points on the server", $model.edit.keepShortResume)
            if model.config?.raw["MinResumeSeconds"] != nil {
                HStack(spacing: Glass3DTokens.Space.s) {
                    Text("Minimum position").cvFont(13).foregroundColor(model.edit.keepShortResume ? .white : Glass3DTokens.Grey.tertiary)
                    TextField("", value: resumeSeconds, format: .number).textFieldStyle(.roundedBorder).cvFont(12).frame(width: 70)
                    Stepper("", value: resumeSeconds, in: 0...CoveHelperSettings.maxResumeSeconds, step: 10).labelsHidden()
                    Text("seconds").cvFont(12).foregroundColor(Glass3DTokens.Grey.secondary)
                }
                .disabled(!model.edit.keepShortResume)
            }
            if model.config?.hasKeepResumeForPlayed == true {
                VStack(alignment: .leading, spacing: Glass3DTokens.Space.xs) {
                    toggle("Also for titles already watched (rewatching)", $model.edit.keepResumeForPlayed)
                    Text("Keeps the position; the title stays marked as watched.").cvFont(11)
                        .foregroundColor(Glass3DTokens.Grey.secondary)
                }
                .disabled(!model.edit.keepShortResume)
            }
            if let r = model.status?.resumeKeeper {
                Text(r.line()).cvFont(12)
                    .foregroundColor(r.errorText != nil ? Glass3DTokens.Status.warning : Glass3DTokens.Grey.primary)
                    .lineLimit(1).truncationMode(.middle)
                if r.errorText == nil, let skipped = r.skippedLine() {
                    Text(skipped).cvFont(12).foregroundColor(Glass3DTokens.Grey.secondary)
                        .lineLimit(1).truncationMode(.middle)
                }
            }
        }
    }

    var subtitleWatcherCard: some View {
        ServerAdminCard(title: "Subtitle Watcher") {
            toggle("Find new subtitle files automatically", $model.edit.watchSubtitles)
            if let w = model.status?.subtitleWatcher {
                Text(w.line()).cvFont(12)
                    .foregroundColor(w.unavailable ? Glass3DTokens.Status.warning : Glass3DTokens.Grey.primary)
                    .lineLimit(1).truncationMode(.middle)
            }
        }
    }

    // MARK: New Items (plugin 0.3.0-beta.6+; hidden for older plugins)

    var newItemsCard: some View {
        ServerAdminCard(title: "New Items") {
            toggle("Notify Cove instantly about new films and episodes", $model.edit.notifyNewItems)
            if model.config?.raw["NotifyDelaySeconds"] != nil {
                HStack(spacing: Glass3DTokens.Space.s) {
                    Text("Wait before announcing").cvFont(13).foregroundColor(model.edit.notifyNewItems ? .white : Glass3DTokens.Grey.tertiary)
                    TextField("", value: delaySeconds, format: .number).textFieldStyle(.roundedBorder).cvFont(12).frame(width: 70)
                    Stepper("", value: delaySeconds, in: CoveHelperSettings.delayRange, step: 10).labelsHidden()
                    Text("seconds").cvFont(12).foregroundColor(Glass3DTokens.Grey.secondary)
                }
                .disabled(!model.edit.notifyNewItems)
            }
            if let a = model.status?.newItems {
                Text(a.line()).cvFont(12)
                    .foregroundColor(a.errorText != nil ? Glass3DTokens.Status.warning : Glass3DTokens.Grey.primary)
                    .lineLimit(1).truncationMode(.middle)
            }
        }
    }

    // MARK: Markers (plugin 0.3.0-beta.7+; hidden for older plugins)

    var markersCard: some View {
        ServerAdminCard(title: "Markers") {
            toggle("Fill missing intro and credits markers", $model.edit.fillMarkers)
            if model.config?.raw["FillCreditsFromSeason"] != nil {
                toggle("Use the season for missing credits", $model.edit.fillCreditsFromSeason)
                    .disabled(!model.edit.fillMarkers)
            }
            if let m = model.status?.markers {
                Text(m.line()).cvFont(12)
                    .foregroundColor(m.errorText != nil ? Glass3DTokens.Status.warning : Glass3DTokens.Grey.primary)
                    .lineLimit(1).truncationMode(.middle)
            }
            HStack(spacing: Glass3DTokens.Space.m) {
                Button { Task { await runMarkers() } } label: { Label("Run now", systemImage: "play.circle") }
                    .buttonStyle(AboutButton(accentName: accentName))
                    .disabled(model.runningMarkers || model.undoingMarkers || model.status?.markers?.busy == true)
                if model.runningMarkers || model.undoingMarkers || model.status?.markers?.busy == true { Spinner().controlSize(.small) }
                Spacer()
                Button { Task { await confirmUndoMarkers() } } label: { Label("Remove added markers", systemImage: "trash") }
                    .buttonStyle(GlassButtonStyle(.destructive)).disabled(model.undoingMarkers || model.runningMarkers)
            }
        }
    }

    // MARK: Playback Insight (plugin 0.3.0-beta.8+; hidden for older plugins)

    var playbackInsightCard: some View {
        ServerAdminCard(title: "Playback Insight") {
            toggle("Tell Cove about the server before playback", $model.edit.playbackInsight)
            if let p = model.status?.playbackInsight {
                Text(p.line()).cvFont(12)
                    .foregroundColor(p.errorText != nil ? Glass3DTokens.Status.warning : Glass3DTokens.Grey.primary)
                    .lineLimit(1).truncationMode(.middle)
            }
        }
    }

    // MARK: Library Stats (plugin 0.3.0-beta.9+; hidden for older plugins)

    var libraryStatsCard: some View {
        ServerAdminCard(title: "Library Stats") {
            toggle("Pre-compute statistics on the server", $model.edit.libraryStats)
            if let s = model.status?.libraryStats {
                Text(s.line()).cvFont(12)
                    .foregroundColor(s.errorText != nil && s.running != true ? Glass3DTokens.Status.warning : Glass3DTokens.Grey.primary)
                    .lineLimit(1).truncationMode(.middle)
                if let p = s.playbackReportingLine {
                    Text(p).cvFont(12)
                        .foregroundColor(s.playbackReportingAvailable == false ? Glass3DTokens.Status.warning : Glass3DTokens.Grey.secondary)
                        .lineLimit(1).truncationMode(.middle)
                }
            }
            HStack(spacing: Glass3DTokens.Space.m) {
                Button { Task { await computeStats() } } label: { Label("Compute now", systemImage: "chart.bar.xaxis") }
                    .buttonStyle(AboutButton(accentName: accentName))
                    .disabled(model.computingStats || model.status?.libraryStats?.running == true || !model.saved.libraryStats)
                if model.computingStats || model.status?.libraryStats?.running == true { Spinner().controlSize(.small) }
                Spacer()
            }
        }
    }

    var delaySeconds: Binding<Int> {
        Binding(get: { model.edit.notifyDelaySeconds }, set: { model.edit.notifyDelaySeconds = CoveHelperSettings.clampDelay($0) })
    }

    var resumeSeconds: Binding<Int> {
        Binding(get: { model.edit.minResumeSeconds }, set: { model.edit.minResumeSeconds = CoveHelperSettings.clampSeconds($0) })
    }

    var minutes: Binding<Int> {
        Binding(get: { model.edit.maxPauseMinutes }, set: { model.edit.maxPauseMinutes = CoveHelperSettings.clampMinutes($0) })
    }

    func toggle(_ title: String, _ b: Binding<Bool>) -> some View {
        Toggle(isOn: b) { Text(title).cvFont(13).foregroundColor(.white) }.toggleStyle(.switch).controlSize(.small)
    }

    // MARK: Updates

    var updatesCard: some View {
        ServerAdminCard(title: "Updates") {
            let u = model.status?.update
            if let line = u?.restartPendingLine {
                HStack(spacing: Glass3DTokens.Space.s) {
                    Image(systemName: "arrow.clockwise.circle.fill").cvFont(12).foregroundColor(Glass3DTokens.Status.warning)
                    Text(line).cvFont(12, weight: .semibold).foregroundColor(.white)
                }
                .padding(.horizontal, Glass3DTokens.Space.m).padding(.vertical, Glass3DTokens.Space.s)
                .background(RoundedRectangle(cornerRadius: Glass3DTokens.Radius.field, style: .continuous)
                    .fill(Glass3DTokens.Status.warning.opacity(0.15)))
            }
            VStack(alignment: .leading, spacing: Glass3DTokens.Space.xs) {
                ServerMetaLine(label: "Installed", value: u?.installedVersion ?? model.status?.version ?? "—")
                ServerMetaLine(label: "Latest seen", value: u?.latestSeenVersion ?? "—")
                ServerMetaLine(label: "Last check", value: u?.lastCheck.map { ServerAdminDate.relative($0) } ?? "Never")
                if let r = u?.lastResult, !r.isEmpty { ServerMetaLine(label: "Last result", value: r) }
                ServerMetaLine(label: "Channel", value: u?.channelText ?? "Stable")
            }
            if model.config != nil {
                toggle("Install updates automatically", $model.edit.autoUpdate)
                toggle("Restart Emby after an update when nothing is playing", $model.edit.autoRestart)
                toggle("Get beta versions", $model.edit.betaUpdates)
            }
            HStack(spacing: Glass3DTokens.Space.m) {
                Button { Task { await check() } } label: { Label("Check now", systemImage: "arrow.triangle.2.circlepath") }
                    .buttonStyle(AboutButton(accentName: accentName)).disabled(model.checking || u?.checking == true)
                if model.checking || u?.checking == true { Spinner().controlSize(.small) }
                Spacer()
                if u?.canSelfRestart == true {
                    Button { Task { await confirmRestart() } } label: { Label("Restart Emby now", systemImage: "arrow.clockwise") }
                        .buttonStyle(GlassButtonStyle(.destructive)).disabled(model.restart == .restarting)
                }
            }
            restartStatus
        }
    }

    @ViewBuilder var restartStatus: some View {
        switch model.restart {
        case .none: EmptyView()
        case .restarting:
            HStack(spacing: Glass3DTokens.Space.s) {
                Spinner().controlSize(.small)
                Text("Restarting…").cvFont(12).foregroundColor(Glass3DTokens.Grey.secondary)
            }
        case .back: Text("Emby is back.").cvFont(12).foregroundColor(Glass3DTokens.Status.success)
        case .failed(let m): Text(m).cvFont(12).foregroundColor(Glass3DTokens.Status.danger)
        }
    }

    // MARK: Footer

    var footer: some View {
        HStack(spacing: Glass3DTokens.Space.s) {
            Spacer()
            if model.saving { Spinner().controlSize(.small) }
            Button("Revert") { model.revert() }
                .buttonStyle(AboutButton(accentName: accentName)).disabled(!model.dirty || model.saving)
            Button("Save") { Task { await save() } }
                .buttonStyle(AboutButton(primary: true, accentName: accentName))
                .disabled(!model.dirty || model.saving).opacity(model.dirty ? 1 : 0.5)
                .keyboardShortcut("s", modifiers: .command)
        }
    }

    // MARK: Actions

    func save() async {
        if let e = await model.save() {
            GlassMessage.show("Couldn't save the Cove Helper settings", e)
        } else {
            admin.message = "Cove Helper settings saved"
            await emby.probeCoveHelper(force: true)   // the Overview card shows the new Pause Keeper state
        }
    }

    func check() async {
        if let e = await model.checkNow() { GlassMessage.show("Couldn't check for updates", e) }
    }

    func runMarkers() async {
        if let e = await model.runMarkers() { GlassMessage.show("Couldn't run the marker filler", e) }
    }

    func computeStats() async {
        if let e = await model.computeStats() { GlassMessage.show("Couldn't compute the statistics", e) }
    }

    func confirmUndoMarkers() async {
        guard await GlassMessage.confirm("Remove added markers?",
                                         "Remove all markers Cove Helper added? Markers from Emby stay. Filling is turned off.",
                                         confirm: "Remove") else { return }
        switch await model.undoMarkers() {
        case .success(let a):
            admin.message = a.toast
            await emby.probeCoveHelper(force: true)   // the Overview card shows the new Markers state
        case .failure(let e):
            GlassMessage.show("Couldn't remove the added markers", e.text)
        }
    }

    func confirmRestart() async {
        guard await GlassMessage.confirm("Restart Emby now?", "Playback on all devices stops.", confirm: "Restart") else { return }
        await model.restartEmby { [emby] in await emby.probeCoveHelper(force: true) }
    }
}
