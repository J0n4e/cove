import AppKit
import SwiftUI

// A title's ⋯ → Subtitles (Bazarr)… (admins, Bazarr connected; movies and episodes): the subtitles Bazarr knows
// for the title (only files in the title's OWN folder), with Sync…, Translate… and 🗑 per file; Search missing,
// Scan disk; Manual search with Download per result. After every action: BazarrReload (rescan on the media server,
// Cove's saved cues forgotten, page + player reloaded) and a toast. Requests: BazarrClient.swift.

@MainActor
enum BazarrWindow {
    static func id(_ item: Item) -> String { "bazarr-" + item.id }

    static func open(_ item: Item, emby: Emby, onChange: @escaping () -> Void) {
        let model = BazarrWindowModel(item: item, emby: emby, onChange: onChange)
        emby.toast = Emby.Toast(text: "Looking up \u{201C}\(item.Name)\u{201D} in Bazarr\u{2026}", icon: "captions.bubble")
        Task { @MainActor in
            let sf = model.serverFiles   // the server's list, in parallel (Glass3DSubtitleFiles.swift)
            async let files: Void = sf.load()
            await model.load()
            await files
            model.repair.openRunningRepair()   // a repair running / ready in the background for this title
            emby.toast = nil
            ItemAdminWindows.show(id(item), title: "Subtitles \u{2014} \(item.Name)",
                                  size: NSSize(width: 640, height: model.preferredHeight), emby: emby, fitsContent: true,
                                  BazarrWindowView(model: model))
        }
    }
}

@MainActor
final class BazarrWindowModel: ObservableObject {
    enum Phase: Equatable { case loading, notFound(String), ready }
    enum Open: Equatable { case sync(String), translate(String), delete(String), repair(String) }

    let item: Item
    let emby: Emby
    let onChange: () -> Void
    private var conn: BazarrConnection { .shared }
    /// The server's own external files that Bazarr doesn't list (Glass3DSubtitleFiles.swift)
    lazy var serverFiles = ServerSubtitleFilesModel(item: item, emby: emby, onChange: onChange)

    @Published var phase: Phase = .loading
    @Published var target: BazarrAPI.Target?
    @Published var mediaPath = ""
    @Published var subs: [BazarrSubtitle] = []
    @Published var foreign = 0
    @Published var missing: [BazarrLanguage] = []
    @Published var defaults = BazarrSyncDefaults()
    @Published var languages: [BazarrLanguage] = []
    @Published var open: Open?
    @Published var busy: Set<String> = []
    @Published var rowError: [String: String] = [:]
    @Published var notice: String?
    /// Not in Bazarr → "Sync Bazarr now": nil = not started, true = syncing, false = still not found
    @Published var resyncing: Bool?
    private var resyncTask: Task<Void, Never>?

    // Sync / translate choices
    @Published var references: [BazarrSyncReference] = []
    @Published var syncRef = ""
    /// Sync… with Cove (Glass3DCoveSync.swift) or with Bazarr
    @Published var syncWithCove = true
    @Published var coveSync: CoveSyncModel?
    @Published var syncOptions = BazarrAPI.SyncOptions()
    @Published var translateTo = ""

    // Manual search
    @Published var candidates: [BazarrCandidate]?
    @Published var searching = false
    @Published var searchError: String?
    private var searchTask: Task<Void, Never>?
    /// Running actions (Translate / Sync wait for Bazarr's job): cancelled when the window closes.
    private var actionTasks: [String: Task<Void, Never>] = [:]
    /// Repair… (Glass3DSubtitleRepair.swift)
    lazy var repair = SubtitleRepairModel(host: self)

    init(item: Item, emby: Emby, onChange: @escaping () -> Void) {
        self.item = item; self.emby = emby; self.onChange = onChange
    }

    var anyBusy: Bool { !busy.isEmpty || searching }

    /// The first guess before the content is measured; afterwards the window follows the measured content
    /// (BazarrWindowView → ItemAdminWindows.fit), growing and shrinking with it.
    var preferredHeight: CGFloat {
        // Not in Bazarr: header + the message card + the server's files, so there's no empty gap and no scrollbar
        if case .notFound = phase { return CGFloat(BazarrWindowText.notFoundHeight(files: serverFiles.files.count)) }
        let base: Int = 330 + 52 * max(1, subs.count) + (missing.isEmpty ? 0 : 24) + (foreign > 0 ? 24 : 0)
        let others: Int = 52 * serverFiles.files.count   // Other subtitle files (Glass3DSubtitleFiles.swift)
        return CGFloat(base + others)
    }

    func load() async {
        let m = await BazarrStore.shared.match(item, emby: emby)
        guard let t = m.target else {
            if case .notFound(let why) = m {
                DebugLog.write("bazarr: \(item.id) not matched: \(why)")   // the technical reason (IMDb id …) stays in the log
                phase = .notFound(why)
            }
            return
        }
        target = t
        apply(m)
        phase = .ready
        async let s = conn.send(BazarrAPI.settings())
        async let l = conn.send(BazarrAPI.languages())
        let (sc, sd) = await s
        let (lc, ld) = await l
        if (200..<300).contains(sc) { defaults = BazarrDecode.syncDefaults(sd) }
        if (200..<300).contains(lc) { languages = BazarrDecode.enabledLanguages(ld); serverFiles.languages = languages.map(\.name) }
        syncOptions = .init(reference: nil, maxOffsetSeconds: defaults.maxOffsetSeconds,
                            noFixFramerate: defaults.noFixFramerate, gss: defaults.gss)
    }

    private func apply(_ m: BazarrMatch) {
        var path = "", all: [BazarrSubtitle] = [], miss: [BazarrLanguage] = []
        switch m {
        case .movie(let mv): path = mv.path; all = mv.subtitles; miss = mv.missing
        case .episode(let e, _): path = e.path; all = e.subtitles; miss = e.missing
        case .notFound: return
        }
        mediaPath = path
        let own = BazarrMatcher.ownSubtitles(all, mediaPath: path)
        subs = own.shown; foreign = own.foreign; missing = miss
    }

    /// Reads the title again from Bazarr (after an action or a change Bazarr announced).
    func reloadTitle() async {
        switch target {
        case .movie(let r)?:
            if let m = await BazarrStore.shared.refreshMovie(r) { apply(.movie(m)) }
        case .episode(let s, let e)?:
            if let ep = await BazarrStore.shared.refreshEpisode(seriesId: s, episodeId: e) {
                apply(.episode(ep, BazarrSeries(sonarrSeriesId: s, title: "", imdbId: "", tvdbId: nil, path: "")))
            }
        case nil: break
        }
    }

    // MARK: Actions

    /// Every action: busy row, Bazarr's call, plain error — or the reload pipeline + toast.
    /// `job` names the subtitle (and the languages for Translate) so the wait finds Bazarr's job for THIS file.
    private func perform(_ key: String, _ action: BazarrAPI.Action, _ req: BazarrAPI.Request?, deleted: BazarrSubtitle? = nil,
                         job: (path: String?, from: String?, to: String?) = (nil, nil, nil),
                         ended: @escaping @MainActor (_ changed: Bool) -> Void = { _ in }) {
        guard let req else { rowError[key] = "This subtitle can't be changed from Cove."; return }
        busy.insert(key); rowError[key] = nil; notice = nil
        let toName = translateName
        actionTasks[key] = Task { @MainActor in
            defer { busy.remove(key); actionTasks[key] = nil }
            // Translate / Sync run as a background job in Bazarr: note the queue first, then wait for that job
            let lastJob = BazarrJobs.waits(action) ? await conn.lastJobId() : 0
            if Task.isCancelled { return }
            if let err = await conn.run(req, action) { rowError[key] = err; ended(false); return }
            if Task.isCancelled { ended(true); return }
            open = nil
            if BazarrJobs.waits(action) {
                emby.toast = Emby.Toast(text: BazarrReload.workingMessage(action, name: item.Name, to: toName),
                                        icon: "captions.bubble")
                let err = await conn.waitForJobs(after: lastJob, action: action, subtitlePath: job.path, from: job.from, to: job.to)
                // Window closed while waiting: stop quietly (no toast, no rescan)
                if Task.isCancelled { ended(true); return }
                if let err {
                    rowError[key] = err
                    ended(true)   // it may have changed the file
                    emby.toast = Emby.Toast(text: err, icon: "exclamationmark.triangle.fill")
                    return
                }
            }
            ended(true)
            await reloadTitle()
            await BazarrReload.run(item, emby: emby, deleted: deleted, toast: BazarrReload.message(action, name: item.Name),
                                   onChange: onChange)
        }
    }

    func toggle(_ o: Open, sub: BazarrSubtitle) {
        let was = open
        if coveSync?.isSaving == true { return }
        coveSync?.cancel()   // closes its panel, so what was open is read first
        open = was == o ? nil : o
        rowError[sub.id] = nil
        if case .sync = o, open == o { loadReferences(sub); startCoveSync(sub) }
        if case .translate = o, open == o, translateTo.isEmpty {
            translateTo = languages.first { $0.code2 != sub.code2 }?.code2 ?? ""
        }
    }

    private func loadReferences(_ sub: BazarrSubtitle) {
        references = []; syncRef = ""
        guard let t = target, let p = sub.path else { return }
        Task { @MainActor in
            let (c, d) = await conn.send(BazarrAPI.syncReferences(t, path: p))
            guard (200..<300).contains(c) else { return }
            // Other subtitle files only from the title's own folder (never another film's file); Bazarr gives
            // their paths under another mount, so the folder is compared by name (BazarrSyncRefs)
            references = BazarrSyncRefs.usable(BazarrDecode.syncReferences(d), syncing: p, mediaPath: mediaPath)
            // Start on an existing subtitle when the title has one (owner); still changeable
            syncRef = BazarrSyncRefs.defaultChoice(references, language: sub.name)
        }
    }

    func sync(_ s: BazarrSubtitle) {
        guard let t = target else { return }
        var o = syncOptions
        o.reference = syncRef.isEmpty ? nil : syncRef
        let key = s.id
        guard let req = BazarrAPI.sync(t, s, o) else { rowError[key] = "This subtitle can't be changed from Cove."; return }
        busy.insert(key); rowError[key] = nil
        actionTasks[key] = Task { @MainActor in
            // Bazarr changes the file in place: the original is kept first
            guard case .success(let read) = await SubtitleRepairModel.text(of: s, item: item, emby: emby) else {
                busy.remove(key); rowError[key] = "Couldn't read the original to keep it, so nothing was changed."; return
            }
            if Task.isCancelled { busy.remove(key); return }
            let kept = keepOriginal(s, text: read.text)
            guard kept.kept else {
                busy.remove(key); rowError[key] = "The original couldn't be kept on this Mac, so nothing was changed."; return
            }
            perform(s.id, .sync, req, job: (s.path, nil, nil)) { [self] changed in
                if changed { RepairBackupStore.shared.setMethod(backupKey(s), .synced) }
                else if kept.created { RepairBackupStore.shared.delete(backupKey(s)) }
                repair.loadBackups()
            }
        }
    }

    /// "Romanian" for the toast while Bazarr translates.
    var translateName: String { languages.first { $0.code2 == translateTo }?.name ?? translateTo }

    /// Translate runs in TranslateQueue (outlives the window): progress under the row, result when Bazarr is done.
    func translate(_ s: BazarrSubtitle) {
        guard let t = target else { return }
        guard let req = BazarrAPI.translate(t, s, to: translateTo) else {
            rowError[s.id] = "This subtitle can't be changed from Cove."; return
        }
        let lang = translateTo, name = translateName
        busy.insert(s.id); rowError[s.id] = nil; notice = nil
        Task { @MainActor in
            let err = await TranslateQueue.shared.start(item: item, emby: emby, sub: s, req: req, language: lang,
                                                        languageName: name, onChange: onChange)
            busy.remove(s.id)
            if let err { rowError[s.id] = err } else { open = nil }
        }
    }

    /// Only after the confirmation; the request is nil (nothing sent) for a file outside the title's folder.
    func delete(_ s: BazarrSubtitle) {
        guard let t = target else { return }
        perform(s.id, .delete, BazarrAPI.delete(t, s, mediaPath: mediaPath), deleted: s)
    }

    /// "Add .ro": the same text saved again through Bazarr, which puts the language in the file name; the old file goes
    /// only when the new one is listed and complete (SubtitleLanguageCode.swift).
    func addLanguage(_ s: BazarrSubtitle) {
        guard let t = target, SubtitleLanguageCode.canAdd(s, in: subs, mediaPath: mediaPath), repair.job(for: s) == nil,
              let delete = BazarrAPI.delete(t, s, mediaPath: mediaPath) else { return }
        let key = s.id
        busy.insert(key); rowError[key] = nil; open = nil
        actionTasks[key] = Task { @MainActor in
            defer { busy.remove(key); actionTasks[key] = nil }
            guard case .success(let read) = await SubtitleRepairModel.text(of: s, item: item, emby: emby) else {
                rowError[key] = "Couldn't read the subtitle from the media server."; return
            }
            if case .stop(let m) = RepairGuard.afterRead(read.text) { rowError[key] = m; return }
            guard RepairSRT.parse(read.text) != nil else { rowError[key] = "This doesn't look like an SRT subtitle."; return }
            if Task.isCancelled { return }
            if let err = await SubtitleRepairModel.upload(t, code2: s.code2, forced: s.forced, hi: s.hi, text: read.text) {
                rowError[key] = err; return
            }
            if Task.isCancelled { return }
            await reloadTitle()
            guard let new = SubtitleLanguageCode.namedSibling(s, in: subs, mediaPath: mediaPath) else {
                DebugLog.write("subs: language code not added, Bazarr lists no named file")
                rowError[key] = "Bazarr saved the subtitle without a language in its name. Nothing was deleted."; return
            }
            _ = await ItemAdminService.scanSubtitles(item, emby: emby)
            var check: SubtitleLanguageCode.Check?
            for n in 0..<6 {
                if n > 0 { try? await Task.sleep(for: .seconds(4)) }
                if Task.isCancelled { return }
                guard case .success(let saved) = await SubtitleRepairModel.text(of: new, item: item, emby: emby) else { continue }
                check = SubtitleLanguageCode.check(old: read.text, new: saved.text)
                break
            }
            guard let check, check != .damaged else {
                DebugLog.write("subs: language code added, new file \(check == nil ? "not readable yet" : "not complete"): old file kept")
                rowError[key] = check == nil ? "The new file is saved, but the media server doesn't list it yet. The old file was kept."
                                             : "The new file isn't complete. The old file was kept."
                return
            }
            // Bazarr's own default fixes changed something: the original stays on this Mac
            if check == .changed {
                let b = RepairBackup(server: emby.server, itemId: item.id, itemName: item.Name, code2: s.code2, forced: s.forced,
                                     hi: s.hi, fileName: s.fileName, created: Date(), text: read.text, method: .languageAdded)
                RepairBackupStore.shared.saveIfNew(b)
            }
            if let err = await conn.run(delete, .delete) { rowError[key] = "The new file is saved, but the old one couldn't be deleted. " + err; return }
            DebugLog.write("subs: language code \(s.code2) added (\(check == .same ? "same text" : "Bazarr's fixes applied")), old file deleted")
            await reloadTitle()
            await BazarrReload.run(item, emby: emby, deleted: s,
                                   toast: "Language added to the subtitle for \u{201C}\(item.Name)\u{201D}", onChange: onChange)
            await serverFiles.load()
            await repair.detectAll()
        }
    }

    func titleAction(_ a: BazarrAPI.TitleAction) {
        guard let t = target else { return }
        perform(a.rawValue, a == .scanDisk ? .scanDisk : .searchMissing, BazarrAPI.titleAction(t, a))
    }

    func download(_ c: BazarrCandidate) {
        guard let t = target else { return }
        perform(c.id, .download, BazarrAPI.download(t, c))
    }

    func searchProviders() {
        guard let t = target, !searching else { return }
        searching = true; searchError = nil; candidates = nil
        searchTask = Task { @MainActor in
            let (c, d) = await conn.send(BazarrAPI.manualSearch(t))
            if Task.isCancelled { return }
            searching = false
            if let m = BazarrAPI.message(status: c, action: .search, body: BazarrDecode.errorText(d)) { searchError = m; return }
            candidates = BazarrDecode.candidates(d)
        }
    }

    /// The window closed: stop waiting for Bazarr's jobs (Bazarr itself carries on).
    /// Not in Bazarr → "Sync Bazarr now": Bazarr re-reads its source (Radarr / Sonarr, fed by nexcrate), then the
    /// title is matched again every 5 s for up to 60 s. Found → the normal window; else the "still not" line.
    func syncBazarrNow() {
        guard resyncing != true else { return }
        resyncing = true
        let series = isSeriesTitle
        resyncTask = Task { @MainActor in
            if let err = await conn.run(BazarrAPI.runSyncTask(series: series), .load) {
                DebugLog.write("bazarr: sync now failed to start")
                notice = err; resyncing = false; return
            }
            let start = Date()
            for _ in 0..<BazarrWindowText.resyncAttempts() {
                try? await Task.sleep(nanoseconds: UInt64(BazarrWindowText.resyncInterval * 1_000_000_000))
                if Task.isCancelled { return }
                BazarrStore.shared.forgetTitles(series: series)
                let m = await BazarrStore.shared.match(item, emby: emby)
                if m.target != nil {
                    DebugLog.write(BazarrWindowText.resyncLog(series: series, found: true, seconds: Int(Date().timeIntervalSince(start))))
                    resyncing = nil
                    await load()   // the normal ready window
                    return
                }
            }
            DebugLog.write(BazarrWindowText.resyncLog(series: series, found: false, seconds: Int(Date().timeIntervalSince(start))))
            resyncing = false
        }
    }

    func cancelActions() {
        resyncTask?.cancel()
        for t in actionTasks.values { t.cancel() }
        coveSync?.cancel(); serverFiles.coveSync?.cancel()   // a running save goes on
        actionTasks = [:]
    }

    func cancelSearch() {
        searchTask?.cancel(); searchTask = nil
        searching = false
    }

    var isSeriesTitle: Bool { item.isEpisode || item.isSeries }

    /// "Aliens (1986)" / "Show · S1:E2 · Pilot" under the window's title.
    var subtitleLine: String {
        BazarrWindowText.subtitle(item)
    }

    /// The Not in Bazarr card's line (nexcrate named when it's connected in cove, else Radarr / Sonarr).
    func notFoundText(_ why: String) -> String {
        BazarrWindowText.notFoundMessage(why: why, title: item.isEpisode ? (item.SeriesName ?? item.Name) : item.Name,
                                         series: isSeriesTitle, nexcrate: NexcrateConnection.shared.configured)
    }

    func languageName(_ code2: String) -> String {
        languages.first { $0.code2 == code2 }?.name ?? subs.first { $0.code2 == code2 }?.name ?? code2.uppercased()
    }
}

// MARK: - Views

struct BazarrWindowView: View {
    @ObservedObject var model: BazarrWindowModel

    var body: some View {
        let windowId = BazarrWindow.id(model.item)
        return ScrollView {
            VStack(alignment: .leading, spacing: Glass3DTokens.Space.l) {
                ItemAdminHeader(title: "Subtitles", subtitle: model.subtitleLine)
                switch model.phase {
                case .loading: SkeletonShimmer().frame(height: 120).skeletonCrossfade()
                case .notFound(let why):
                    // One left-aligned card instead of the big centred icon + repeated heading (owner, beta 6)
                    SubtitleMessageCard(symbol: "exclamationmark", title: "Not in Bazarr",
                                        text: model.resyncing == false ? BazarrWindowText.stillMissing : model.notFoundText(why))
                    BazarrResyncRow(model: model)
                    ServerSubtitleRepairBackupsSection(files: model.serverFiles)
                    ServerSubtitleFilesSection(files: model.serverFiles, bazarrPaths: [])
                case .ready:
                    SubtitleRepairBackupsSection(model: model, repair: model.repair)
                    BazarrFilesSection(model: model)
                    ServerSubtitleFilesSection(files: model.serverFiles, bazarrPaths: model.subs.compactMap(\.path))
                    BazarrTitleActions(model: model)
                        .onReceive(NotificationCenter.default.publisher(for: .coveBazarrScanned)) { n in
                            if n.object as? String == model.item.id { Task { await model.reloadTitle() } }
                        }
                    BazarrManualSearchSection(model: model)
                }
            }
            .padding(.horizontal, Glass3DTokens.Space.xxl).padding(.bottom, Glass3DTokens.Space.xxl)
            // The real content height: the window grows and shrinks with it (backup card, repair panel, lists)
            .background(GeometryReader { g in Color.clear.preference(key: BazarrContentHeightKey.self, value: g.size.height) })
        }
        .modifier(BazarrTranslateReload(model: model))
        .onPreferenceChange(BazarrContentHeightKey.self) { h in
            Task { @MainActor in ItemAdminWindows.fit(windowId, contentHeight: h) }
        }
        .scrollIndicators(.automatic)
        .foregroundColor(.white)
        .dropdownLayer()
        .keepsWindowOpen(model.anyBusy || model.open != nil || !model.serverFiles.busy.isEmpty || model.serverFiles.confirm != nil
                         || model.serverFiles.repairOpen != nil || model.serverFiles.busyBackup != nil
                         || model.serverFiles.savingTrack != nil || model.serverFiles.confirmTrack != nil)
        .modifier(BazarrWindowLifecycle(model: model))
    }
}

/// "Sync Bazarr now" under the Not in Bazarr card (beta 13).
private struct BazarrResyncRow: View {
    @ObservedObject var model: BazarrWindowModel
    var body: some View {
        HStack(spacing: Glass3DTokens.Space.s) {
            Button("Sync Bazarr now") { model.syncBazarrNow() }
                .buttonStyle(GlassButtonStyle(.secondary))
                .disabled(model.resyncing == true)
                .help("Ask Bazarr to read its \(model.isSeriesTitle ? "shows" : "films") again, then look for this title")
            if model.resyncing == true {
                Spinner().controlSize(.small)
                Text(BazarrWindowText.syncing).cvFont(12).foregroundColor(Glass3DTokens.Grey.secondary)
            }
            if let n = model.notice, model.resyncing == false {
                Text(n).cvFont(11).foregroundColor(Glass3DTokens.Status.warning).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .keepsWindowOpen(model.resyncing == true)
    }
}

private struct BazarrContentHeightKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

/// Counts the window as open (live fallback checks) and reloads the list when Bazarr announces a change.
private struct BazarrWindowLifecycle: ViewModifier {
    @ObservedObject var model: BazarrWindowModel
    func body(content: Content) -> some View {
        content
            .onAppear { BazarrPages.shared.windowsOpen += 1 }
            .onDisappear { BazarrPages.shared.windowsOpen = max(0, BazarrPages.shared.windowsOpen - 1); model.cancelSearch(); model.cancelActions(); model.repair.cancelAll() }
            .task { await model.repair.detectAll() }
            .onReceive(NotificationCenter.default.publisher(for: BazarrLive.changed)) { _ in
                Task { @MainActor in await model.reloadTitle() }
            }
    }
}

/// The subtitle files in the title's folder.
private struct BazarrFilesSection: View {
    @ObservedObject var model: BazarrWindowModel
    @ObservedObject var translations = TranslateQueue.shared
    var body: some View {
        VStack(alignment: .leading, spacing: Glass3DTokens.Space.s) {
            BazarrSectionTitle(text: "Subtitle files")
            if model.subs.isEmpty {
                Text("No subtitle files next to this video.").cvFont(12).foregroundColor(Glass3DTokens.Grey.secondary)
            }
            ForEach(model.subs) { s in BazarrSubtitleRow(model: model, sub: s) }
            let lines = TranslateProgress.missingLines(model.missing,
                                                       translating: translations.translatingLanguages(itemId: model.item.id))
            if let line = lines.missing {
                Text(line).cvFont(12).foregroundColor(Glass3DTokens.Status.warning)
            }
            if let line = lines.translating {
                Text(line).cvFont(12).foregroundColor(Glass3DTokens.Grey.secondary)
            }
            if model.foreign > 0 {
                Text("\(model.foreign) more file\(model.foreign == 1 ? "" : "s") that Bazarr lists here sit\(model.foreign == 1 ? "s" : "") in another folder. Cove hides them and never changes them.")
                    .cvFont(11).foregroundColor(Glass3DTokens.Grey.tertiary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

private struct BazarrSectionTitle: View {
    let text: String
    var body: some View {
        Text(text.uppercased()).cvFont(11, weight: .semibold).foregroundColor(Glass3DTokens.Grey.secondary)
    }
}

/// HI / forced marks.
private struct BazarrMarks: View {
    let hi: Bool
    let forced: Bool
    var body: some View {
        HStack(spacing: Glass3DTokens.Space.xs) {
            if hi { tag("HI") }
            if forced { tag("Forced") }
        }
    }
    private func tag(_ t: String) -> some View {
        Text(t).cvFont(10, weight: .semibold)
            .padding(.horizontal, Glass3DTokens.Space.s).padding(.vertical, 1)
            .background(Capsule().fill(Color.white.opacity(Glass3DTokens.Fill.strong)))
    }
}

/// One subtitle file: language, marks, file name; Sync… · Translate… · 🗑, and the open panel under it.
private struct BazarrSubtitleRow: View {
    @ObservedObject var model: BazarrWindowModel
    @ObservedObject var translations = TranslateQueue.shared
    let sub: BazarrSubtitle

    var body: some View {
        VStack(alignment: .leading, spacing: Glass3DTokens.Space.s) {
            HStack(spacing: Glass3DTokens.Space.m) {
                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: Glass3DTokens.Space.s) {
                        Text(sub.name.isEmpty ? sub.code2.uppercased() : sub.name).cvFont(13, weight: .semibold)
                        BazarrMarks(hi: sub.hi, forced: sub.forced)
                    }
                    Text(sub.fileName).cvFont(11).foregroundColor(Glass3DTokens.Grey.secondary).lineLimit(1).truncationMode(.middle)
                        .help(sub.fileName)
                    SubtitleRepairRowBadges(repair: model.repair, sub: sub)
                }
                Spacer(minLength: Glass3DTokens.Space.s)
                if model.busy.contains(sub.id) { Spinner().controlSize(.small) }
                Button("Sync\u{2026}") { model.toggle(.sync(sub.id), sub: sub) }
                Button("Translate\u{2026}") { model.toggle(.translate(sub.id), sub: sub) }.disabled(model.languages.isEmpty)
                if SubtitleRepairModel.canRepair(sub) { Button("Repair\u{2026}") { model.toggle(.repair(sub.id), sub: sub) } }
                if BazarrMatcher.canDelete(sub, mediaPath: model.mediaPath) {
                    Button { model.toggle(.delete(sub.id), sub: sub) } label: { Image(systemName: "trash") }
                        .help("Delete this subtitle file")
                }
            }
            .buttonStyle(GlassButtonStyle(.secondary))
            .disabled(model.busy.contains(sub.id))
            if SubtitleLanguageCode.canAdd(sub, in: model.subs, mediaPath: model.mediaPath) {
                BazarrAddLanguageRow(model: model, repair: model.repair, sub: sub)
            }
            BazarrRowPanel(model: model, sub: sub)
            ForEach(translations.runs(itemId: model.item.id).filter { $0.sourceId == sub.id }, id: \.key) { r in
                BazarrTranslateProgressView(run: r)
            }
            if let e = model.rowError[sub.id] {
                Text(e).cvFont(11).foregroundColor(Glass3DTokens.Status.warning).fixedSize(horizontal: false, vertical: true)
            }
        }
        .itemAdminCard()
        .focusEffectDisabled()
    }
}

/// "No language in the file name" with Add .ro.
private struct BazarrAddLanguageRow: View {
    @ObservedObject var model: BazarrWindowModel
    @ObservedObject var repair: SubtitleRepairModel
    let sub: BazarrSubtitle
    var body: some View {
        HStack(spacing: Glass3DTokens.Space.s) {
            Text("\u{26A0} No language in the file name").cvFont(10, weight: .semibold).foregroundColor(Glass3DTokens.Status.warning)
                .help("The media server doesn't know the language, so the player shows a name like Track 2.")
            Button("Add .\(sub.code2)") { model.addLanguage(sub) }
                .buttonStyle(GlassButtonStyle(.secondary))
                .disabled(model.busy.contains(sub.id) || repair.job(for: sub) != nil)
                .help("Save the same subtitle with .\(sub.code2) in its name, then delete the old file")
            Spacer(minLength: 0)
        }
    }
}

/// The panel open under a row: Sync options, Translate target, or the delete confirmation.
private struct BazarrRowPanel: View {
    @ObservedObject var model: BazarrWindowModel
    let sub: BazarrSubtitle
    var body: some View {
        switch model.open {
        case .sync(let id)? where id == sub.id:
            VStack(alignment: .leading, spacing: Glass3DTokens.Space.s) {
                HStack(spacing: Glass3DTokens.Space.s) {
                    Text("Sync with").cvFont(12).foregroundColor(Glass3DTokens.Grey.secondary)
                    GlassPicker(selection: $model.syncWithCove, options: [(true, "Cove"), (false, "Bazarr")])
                }
                .disabled(model.coveSync.map { $0.phase != .choose } ?? false)
                if model.syncWithCove, let s = model.coveSync { CoveSyncPanel(sync: s) } else { BazarrSyncPanel(model: model, sub: sub) }
            }
        case .translate(let id)? where id == sub.id: BazarrTranslatePanel(model: model, sub: sub)
        case .delete(let id)? where id == sub.id: BazarrDeleteConfirm(model: model, sub: sub)
        case .repair(let id)? where id == sub.id: SubtitleRepairPanel(model: model, repair: model.repair, sub: sub)
        default: EmptyView()
        }
    }
}

private struct BazarrSyncPanel: View {
    @ObservedObject var model: BazarrWindowModel
    let sub: BazarrSubtitle
    var body: some View {
        VStack(alignment: .leading, spacing: Glass3DTokens.Space.s) {
            HStack(spacing: Glass3DTokens.Space.s) {
                Text("Reference").cvFont(12).foregroundColor(Glass3DTokens.Grey.secondary)
                GlassPicker(selection: $model.syncRef,
                            options: [("", "Automatic (the video's audio)")] + model.references.map { ($0.value, $0.label) },
                            maxWidth: 360)
            }
            HStack(spacing: Glass3DTokens.Space.s) {
                Text("Max offset (seconds)").cvFont(12).foregroundColor(Glass3DTokens.Grey.secondary)
                TextField("", value: $model.syncOptions.maxOffsetSeconds, format: .number)
                    .textFieldStyle(.roundedBorder).frame(width: 60)
            }
            Toggle(isOn: $model.syncOptions.noFixFramerate) { Text("Don't fix framerate").cvFont(12) }.toggleStyle(.checkbox)
            Toggle(isOn: $model.syncOptions.gss) { Text("Golden-section search").cvFont(12) }.toggleStyle(.checkbox)
            Text("Bazarr saves right away, without a preview. The original stays on this Mac for Undo.")
                .cvFont(11).foregroundColor(Glass3DTokens.Grey.tertiary)
            HStack {
                Spacer()
                Button("Cancel") { model.open = nil }.buttonStyle(GlassButtonStyle(.secondary))
                Button("Sync") { model.sync(sub) }.buttonStyle(GlassButtonStyle(.primary))
            }
        }
    }
}

private struct BazarrTranslatePanel: View {
    @ObservedObject var model: BazarrWindowModel
    let sub: BazarrSubtitle
    var body: some View {
        VStack(alignment: .leading, spacing: Glass3DTokens.Space.s) {
            HStack(spacing: Glass3DTokens.Space.s) {
                Text("Translate to").cvFont(12).foregroundColor(Glass3DTokens.Grey.secondary)
                GlassPicker(selection: $model.translateTo, options: model.languages.map { ($0.code2, $0.name) })
            }
            Text("Bazarr translates with \(BazarrDecode.translatorName(model.defaults.translator)). This can take a few minutes.")
                .cvFont(11).foregroundColor(Glass3DTokens.Grey.tertiary)
            HStack {
                Spacer()
                Button("Cancel") { model.open = nil }.buttonStyle(GlassButtonStyle(.secondary))
                Button("Translate") { model.translate(sub) }.buttonStyle(GlassButtonStyle(.primary))
                    .disabled(model.translateTo.isEmpty)
            }
        }
    }
}

/// "Delete the Romanian subtitle of “X”? The file is removed from the disk." — Cancel / Delete.
private struct BazarrDeleteConfirm: View {
    @ObservedObject var model: BazarrWindowModel
    let sub: BazarrSubtitle
    var body: some View {
        VStack(alignment: .leading, spacing: Glass3DTokens.Space.s) {
            Text(BazarrDeleteText.question(sub, title: model.item.Name)).cvFont(12, weight: .semibold)
                .fixedSize(horizontal: false, vertical: true)
            Text(sub.fileName).cvFont(11).foregroundColor(Glass3DTokens.Grey.secondary).lineLimit(1).truncationMode(.middle)
            HStack {
                Spacer()
                Button("Cancel") { model.open = nil }.buttonStyle(GlassButtonStyle(.secondary)).keyboardShortcut(.cancelAction)
                Button("Delete") { model.delete(sub) }.buttonStyle(GlassButtonStyle(.destructive))
            }
        }
        .padding(Glass3DTokens.Space.m)
        .background(RoundedRectangle(cornerRadius: Glass3DTokens.Radius.field).stroke(Glass3DTokens.Status.danger.opacity(0.6)))
    }
}

enum BazarrDeleteText {
    nonisolated static func question(_ s: BazarrSubtitle, title: String) -> String {
        let lang = (s.name.isEmpty ? s.code2.uppercased() : s.name) + (s.hi ? " HI" : "") + (s.forced ? " forced" : "")
        return "Delete the \(lang) subtitle of \u{201C}\(title)\u{201D}? The file is removed from the disk."
    }
}

/// Search missing + Scan disk.
private struct BazarrTitleActions: View {
    @ObservedObject var model: BazarrWindowModel
    var body: some View {
        let episode: Bool = { if case .episode = model.target { return true }; return false }()
        VStack(alignment: .leading, spacing: Glass3DTokens.Space.xs) {
            HStack(spacing: Glass3DTokens.Space.s) {
                Button(episode ? "Search missing (whole show)" : "Search missing") { model.titleAction(.searchMissing) }
                    .help("Bazarr looks for the missing languages on its providers")
                Button(episode ? "Scan disk (whole show)" : "Scan disk") { model.titleAction(.scanDisk) }
                    .help("Bazarr reads the subtitle files on the disk again")
                if model.busy.contains(BazarrAPI.TitleAction.searchMissing.rawValue)
                    || model.busy.contains(BazarrAPI.TitleAction.scanDisk.rawValue) { Spinner().controlSize(.small) }
            }
            .buttonStyle(GlassButtonStyle(.secondary))
            .disabled(!model.busy.isDisjoint(with: [BazarrAPI.TitleAction.searchMissing.rawValue, BazarrAPI.TitleAction.scanDisk.rawValue]))
            ForEach([BazarrAPI.TitleAction.searchMissing.rawValue, BazarrAPI.TitleAction.scanDisk.rawValue], id: \.self) { k in
                if let e = model.rowError[k] { Text(e).cvFont(11).foregroundColor(Glass3DTokens.Status.warning) }
            }
        }
        .focusEffectDisabled()
    }
}

/// Manual search: every provider's candidates, best score first, Download per row.
private struct BazarrManualSearchSection: View {
    @ObservedObject var model: BazarrWindowModel
    var body: some View {
        VStack(alignment: .leading, spacing: Glass3DTokens.Space.s) {
            HStack(spacing: Glass3DTokens.Space.s) {
                BazarrSectionTitle(text: "Manual search")
                Spacer()
                if model.searching {
                    Spinner().controlSize(.small)
                    Text("Bazarr is asking its providers\u{2026}").cvFont(11).foregroundColor(Glass3DTokens.Grey.secondary)
                    Button("Cancel") { model.cancelSearch() }
                } else {
                    Button(model.candidates == nil ? "Search providers" : "Search again") { model.searchProviders() }
                }
            }
            .buttonStyle(GlassButtonStyle(.secondary))
            if let e = model.searchError {
                SubtitleMessageCard(symbol: "exclamationmark.triangle.fill", title: "Search failed", text: e)
            }
            if let list = model.candidates {
                if list.isEmpty {
                    SubtitleMessageCard(symbol: "magnifyingglass", tint: Glass3DTokens.Grey.secondary, title: "Nothing found",
                                        text: "No provider has a subtitle for this title in Bazarr's languages.")
                }
                ForEach(list) { c in BazarrCandidateRow(model: model, c: c) }
            }
        }
        .focusEffectDisabled()
    }
}

private struct BazarrCandidateRow: View {
    @ObservedObject var model: BazarrWindowModel
    let c: BazarrCandidate
    var body: some View {
        VStack(alignment: .leading, spacing: Glass3DTokens.Space.xs) {
            HStack(spacing: Glass3DTokens.Space.m) {
                Text(model.languageName(c.language)).cvFont(12, weight: .semibold).frame(width: 90, alignment: .leading)
                Text("\(c.score)%").cvFont(12, weight: .semibold) { $0.monospacedDigit() }.frame(width: 44, alignment: .trailing)
                    .help(BazarrCandidateText.matchesLine(c))
                Text(c.provider).cvFont(12).foregroundColor(Glass3DTokens.Grey.secondary).lineLimit(1).frame(width: 110, alignment: .leading)
                BazarrMarks(hi: c.hi, forced: c.forced)
                Spacer(minLength: Glass3DTokens.Space.s)
                if model.busy.contains(c.id) { Spinner().controlSize(.small) }
                Button("Download") { model.download(c) }.buttonStyle(GlassButtonStyle(.secondary))
                    .disabled(model.busy.contains(c.id))
            }
            BazarrReleaseName(release: c.release)
            if let e = model.rowError[c.id] { Text(e).cvFont(11).foregroundColor(Glass3DTokens.Status.warning) }
        }
        .itemAdminCard()
    }
}

/// Release name on one line; a long one gets a smaller second line instead of being cut.
private struct BazarrReleaseName: View {
    let release: String
    var body: some View {
        if !release.isEmpty {
            let long = release.count > BazarrCandidateText.longRelease
            Text(release).cvFont(long ? 10 : 11).foregroundColor(Glass3DTokens.Grey.secondary)
                .lineLimit(long ? 2 : 1).fixedSize(horizontal: false, vertical: true).help(release)
        }
    }
}

enum BazarrCandidateText {
    nonisolated static let longRelease = 70
    nonisolated static func matchesLine(_ c: BazarrCandidate) -> String {
        var parts: [String] = []
        if !c.matches.isEmpty { parts.append("Matches: " + c.matches.joined(separator: ", ")) }
        if !c.dontMatches.isEmpty { parts.append("Doesn't match: " + c.dontMatches.joined(separator: ", ")) }
        if let u = c.uploader { parts.append("Uploader: " + u) }
        return parts.isEmpty ? "Score \(c.score)%" : parts.joined(separator: "\n")
    }
}

/// A translation finished (in this window or an earlier one): reload the file list so the new file appears.
private struct BazarrTranslateReload: ViewModifier {
    @ObservedObject var model: BazarrWindowModel
    @ObservedObject var translations = TranslateQueue.shared
    func body(content: Content) -> some View {
        content.onChange(of: translations.finished) { _, _ in
            Task { @MainActor in await model.reloadTitle() }
        }
    }
}
