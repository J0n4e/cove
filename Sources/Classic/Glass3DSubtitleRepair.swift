import SwiftUI
import Combine

// Subtitles (Bazarr)… → Repair… on a subtitle file (admins). Bazarr's own fixes (PATCH, in place) and, for
// Romanian, Cove's diacritics repair (broken characters, ş ţ → ș ț, missing diacritics with Gemini or the
// built-in word list), previewed and saved back through Bazarr's manual upload. The ORIGINAL text is kept on
// this Mac before anything changes (RepairBackupStore): Undo puts it back, "Repair looks good — delete backup"
// forgets it. The text is read from the media server's subtitle stream (Bazarr has no download call).
// Pure parts: Integrations/Repair/*; Bazarr requests: BazarrClient.swift (BazarrAPI.mod / upload).

/// What Repair works out before saving.
struct RepairPlan: Equatable, Sendable {
    var text: String
    var summary: String
    var preview: [RepairPreviewLine]
    var method: String
    /// The text the diacritics step started from (after broken characters were fixed): Save refuses a result
    /// with fewer letters than this, or with any U+FFFD.
    var baseline: String = ""
    /// Set when the file wasn't UTF-8: saving converts it ("Windows-1250").
    var convertedFrom: String?
}

struct RepairPreviewLine: Equatable, Sendable, Identifiable {
    var id: Int
    var before: String
    var after: String
}

enum RepairPipeline {
    /// The first `limit` cues whose text changed.
    nonisolated static func preview(_ a: [RepairCue], _ b: [RepairCue], limit: Int = 5) -> [RepairPreviewLine] {
        var out: [RepairPreviewLine] = []
        for (i, (x, y)) in zip(a, b).enumerated() where x.lines != y.lines {
            out.append(RepairPreviewLine(id: i, before: x.lines.joined(separator: " / "), after: y.lines.joined(separator: " / ")))
            if out.count == limit { break }
        }
        return out
    }

    nonisolated static func summary(encoding: RepairEncoding.Result, words: Int, unclear: Int?, kept: Int, ai: Bool) -> String {
        var parts: [String] = []
        if encoding.brokenLines > 0 { parts.append("\(encoding.brokenLines) broken line\(encoding.brokenLines == 1 ? "" : "s") fixed") }
        if encoding.cedillas > 0 { parts.append("\(encoding.cedillas) ş/ţ changed to ș/ț") }
        parts.append(words == 0 ? "No missing diacritics found" : "\(words) word\(words == 1 ? "" : "s") fixed")
        if let unclear { parts.append("\(unclear) unclear left") }
        if ai && kept > 0 { parts.append("\(kept) line\(kept == 1 ? "" : "s") kept as they were") }
        return parts.joined(separator: ", ")
    }

    /// "Saved as UTF-8 (the file was Windows-1250)" leads the summary when the file was 8-bit.
    nonisolated static func encodingNote(_ legacy: String?) -> String? {
        legacy.map { "The file was \($0); it will be saved as UTF-8" }
    }

    nonisolated static let methodAI = "Using AI (Gemini)"
    nonisolated static let methodList = "Using the built-in word list"
}

@MainActor
final class SubtitleRepairModel: ObservableObject {
    /// What the panel under a file shows: the window's own choices, or the queued repair's state.
    enum Stage: Equatable {
        case idle
        case working(String)
        case preview(RepairPlan)
        case done(String)
        case failed(String)
    }

    weak var host: BazarrWindowModel?
    @Published var detections: [String: RepairDetection] = [:]
    @Published var backups: [RepairBackup] = []
    @Published var mods: Set<BazarrAPI.Mod> = [.common]
    @Published var diacritics = true
    @Published var confirmDelete: String?
    @Published var busyBackup: String?
    @Published var error: [String: String] = [:]
    private var watch: AnyCancellable?

    /// Detection results per title + file (a reopened window doesn't read the files again).
    static var detectCache: [String: RepairDetection] = [:]

    init(host: BazarrWindowModel) {
        self.host = host
        // The repair runs in RepairQueue: follow it (also after the window was closed and opened again)
        watch = RepairQueue.shared.objectWillChange.sink { [weak self] _ in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.queueChanged() } }
        }
    }

    private var lastKeys: Set<String> = []
    private func queueChanged() {
        objectWillChange.send()
        guard let h = host else { return }
        let keys = Set(RepairQueue.shared.jobs(server: server, itemId: h.item.id).map(\.key))
        if keys != lastKeys { lastKeys = keys; loadBackups() }
    }

    var busy: Bool { busyBackup != nil }
    var methodLine: String { GeminiKey.isSet ? RepairPipeline.methodAI : RepairPipeline.methodList }

    private var server: String { host?.emby.server ?? "" }

    nonisolated static func canRepair(_ s: BazarrSubtitle) -> Bool {
        s.isExternal && (s.path ?? "").lowercased().hasSuffix(".srt")
    }
    nonisolated static func isRomanian(_ s: BazarrSubtitle) -> Bool { Romanian.isRomanian(code2: s.code2, code3: s.code3) }

    func job(for s: BazarrSubtitle) -> RepairJob? {
        guard let h = host else { return nil }
        return RepairQueue.shared.job(key: RepairJob.key(server: server, itemId: h.item.id, subtitleId: s.id))
    }

    func stage(for s: BazarrSubtitle) -> Stage {
        guard let j = job(for: s) else { return .idle }
        switch j.state {
        case .waiting: return .working("Waiting for the other repairs to finish\u{2026}")
        case .working(let line): return .working(line)
        case .saving: return .working("Saving through Bazarr\u{2026}")
        case .ready(let p): return .preview(p)
        case .finished(let line): return .done(line)
        case .failed(let m): return .failed(m)
        }
    }

    /// A reopened window jumps to the repair it has for this title (running or ready).
    func openRunningRepair() {
        guard let h = host else { return }
        let js = RepairQueue.shared.jobs(server: server, itemId: h.item.id)
        if let j = js.first(where: { $0.isReady }) ?? js.first(where: { $0.isRunning }) ?? js.first,
           h.subs.contains(where: { $0.id == j.subtitleId }) {
            h.open = .repair(j.subtitleId)
        }
    }

    func backup(for s: BazarrSubtitle) -> RepairBackup? {
        guard let h = host else { return nil }
        let k = RepairBackupStore.key(server: server, itemId: h.item.id, code2: s.code2, forced: s.forced, hi: s.hi)
        return backups.first { $0.key == k }
    }

    func loadBackups() {
        guard let h = host else { return }
        backups = RepairBackupStore.shared.forItem(server: server, itemId: h.item.id)
    }

    // MARK: Reading the file (the media server's copy of the external subtitle)

    enum RepairFailure: Error { case message(String) }

    /// The server's track for this Bazarr file: external, same language and marks; exactly one, or nil.
    static func text(of s: BazarrSubtitle, item: Item, emby: Emby) async -> Result<RepairEncoding.Decoded, RepairFailure> {
        guard let src = await emby.full(item.id)?.MediaSources?.first else { return .failure(.message("The media server didn't answer.")) }
        let tracks = (src.MediaStreams ?? []).filter {
            $0.`Type` == "Subtitle" && BazarrMatcher.isShowing(s, streamLanguage: $0.Language, external: $0.IsExternal,
                                                             forced: $0.IsForced, hi: $0.IsHearingImpaired)
        }
        guard tracks.count == 1, let track = tracks.first else {
            return .failure(.message(tracks.isEmpty ? "The media server doesn't list this subtitle file yet. Try again in a minute."
                                                    : "The media server lists several files of this language, so Cove can't tell which one to read."))
        }
        guard let u = URL(string: Emby.subtitleStreamPath(server: emby.server, itemId: item.id, sourceId: src.Id,
                                                          index: track.Index, upTo: nil)) else { return .failure(.message("Bad address.")) }
        var r = URLRequest(url: u, timeoutInterval: 120)
        emby.authorize(&r)
        r.cachePolicy = .reloadIgnoringLocalCacheData
        do {
            let (d, resp) = try await Net.session.data(for: r)
            guard (resp as? HTTPURLResponse)?.statusCode == 200 else { return .failure(.message("The media server couldn't send the subtitle.")) }
            // Never a lossy UTF-8 read: an 8-bit (Windows-1250) file would lose every ă ș ț to U+FFFD.
            let decoded = RepairEncoding.decode(d)
            if let e = decoded.legacyEncoding { DebugLog.write("repair: file is \(e), not UTF-8") }
            return .success(decoded)
        } catch {
            return .failure(.message("Couldn't read the subtitle from the media server."))
        }
    }

    /// Badges: reads each Romanian .srt once per window (cached per title + file).
    func detectAll() async {
        loadBackups()
        guard let h = host else { return }
        for s in h.subs where Self.canRepair(s) && Self.isRomanian(s) {
            let k = h.item.id + "|" + s.id
            if let d = Self.detectCache[k] { detections[s.id] = d; continue }
            if Task.isCancelled { return }
            if case .success(let t) = await Self.text(of: s, item: h.item, emby: h.emby) {
                let d = RepairDetect.analyze(t)   // Decoded: an 8-bit file counts as broken characters
                Self.detectCache[k] = d
                detections[s.id] = d
            }
        }
    }

    // MARK: Repair (queued: keeps running when the window closes)

    func start(_ s: BazarrSubtitle) {
        guard let h = host, let t = h.target else { return }
        error[s.id] = nil
        let chosenMods = BazarrAPI.Mod.allCases.filter { mods.contains($0) && !(s.hi && $0 == .removeHI) }
        let fixDiacritics = diacritics && Self.isRomanian(s)
        guard !chosenMods.isEmpty || fixDiacritics else { return }
        let w = SubtitleRepairWork(host: h, sub: s, target: t, mods: chosenMods, diacritics: fixDiacritics)
        RepairQueue.shared.enqueue(server: server, itemId: h.item.id, itemName: h.item.Name, subtitleId: s.id, work: w)
    }

    /// Levels 1–3 on a text (off the main thread where it counts). Gemini batches that fail are done by the
    /// word list; only when every batch fails does the method line say Gemini didn't work.
    static func plan(_ text: String, convertedFrom: String? = nil,
                     progress: @escaping @MainActor (String) -> Void = { _ in }) async -> RepairPlan? {
        guard let cues = RepairSRT.parse(text) else { return nil }
        let enc = RepairEncoding.repair(cues)
        var p: RepairPlan
        if let key = GeminiKey.value {
            let ai = await GeminiClient.restore(enc.cues, key: key, progress: progress)
            if ai.error == nil {
                var merged = ai.cues, words = ai.fixed, unclear: Int?
                if !ai.failed.isEmpty {
                    let idx = ai.failed.flatMap { Array($0) }
                    let part = await wordList(idx.map { enc.cues[$0] })
                    for (k, i) in idx.enumerated() { merged[i] = part.cues[k] }
                    words += part.fixed; unclear = part.unclear
                }
                p = RepairPlan(text: RepairSRT.serialize(merged),
                               summary: RepairPipeline.summary(encoding: enc, words: words, unclear: unclear, kept: ai.keptLines, ai: true),
                               preview: RepairPipeline.preview(cues, merged), method: RepairPipeline.methodAI)
                if !ai.failed.isEmpty {
                    p.method += " \u{00B7} \(ai.failed.count) of \(ai.batchCount) parts with the built-in word list (\(ai.lastError ?? "no answer"))"
                }
            } else {
                p = await listPlan(cues, enc)
                p.method = "Gemini didn't work (\(ai.error ?? "no answer")). " + RepairPipeline.methodList + " instead."
            }
        } else {
            p = await listPlan(cues, enc)
        }
        p.baseline = RepairSRT.serialize(enc.cues)
        p.convertedFrom = convertedFrom
        if let note = RepairPipeline.encodingNote(convertedFrom) { p.summary = note + ". " + p.summary }
        return p
    }

    private static func wordList(_ cues: [RepairCue]) async -> RoWordList.Result {
        await Task.detached(priority: .userInitiated) {
            let wanted = RoWordList.wanted(cues)
            let list = RoWordList.bundledData().flatMap { RoWordList.load($0, wanted: wanted) } ?? RoWordList()
            return RoWordList.restore(cues, list: list)
        }.value
    }

    private static func listPlan(_ cues: [RepairCue], _ enc: RepairEncoding.Result) async -> RepairPlan {
        let r = await wordList(enc.cues)
        return RepairPlan(text: RepairSRT.serialize(r.cues),
                          summary: RepairPipeline.summary(encoding: enc, words: r.fixed, unclear: r.unclear, kept: 0, ai: false),
                          preview: RepairPipeline.preview(cues, r.cues), method: RepairPipeline.methodList)
    }

    func save(_ s: BazarrSubtitle) { if let j = job(for: s) { RepairQueue.shared.save(j.id) } }

    func cancel(_ s: BazarrSubtitle) {
        if let j = job(for: s) {
            if j.isRunning || j.isReady { RepairQueue.shared.cancel(j.id) } else { RepairQueue.shared.dismiss(j.id) }
        }
        if host?.open == .repair(s.id) { host?.open = nil }
    }

    /// Upload + wait for Bazarr's upload job. nil = done.
    static func upload(_ t: BazarrAPI.Target, code2: String, forced: Bool, hi: Bool, text: String) async -> String? {
        let conn = BazarrConnection.shared
        let last = await conn.lastJobId()
        let up = BazarrAPI.upload(t, code2: code2, forced: forced, hi: hi, text: text)
        let (c, d) = await conn.send(up)
        DebugLog.write("repair: upload HTTP \(c)")
        if let err = BazarrAPI.message(status: c, action: .upload, body: BazarrDecode.errorText(d)) { return err }
        return await conn.waitForJobs(after: last, action: .upload, subtitlePath: up.fileName, limit: 5 * 60)
    }

    // MARK: Backups

    func undo(_ b: RepairBackup) {
        guard let h = host, let t = h.target, busyBackup == nil else { return }
        busyBackup = b.key
        error[b.key] = nil
        Task { @MainActor in
            defer { busyBackup = nil }
            if let err = await Self.upload(t, code2: b.code2, forced: b.forced, hi: b.hi, text: b.text) { error[b.key] = err; return }
            RepairBackupStore.shared.delete(b.key)
            loadBackups()
            await h.reloadTitle()
            await BazarrReload.run(h.item, emby: h.emby, toast: "Original subtitle restored for \u{201C}\(h.item.Name)\u{201D}",
                                   onChange: h.onChange)
        }
    }

    func deleteBackup(_ b: RepairBackup) {
        RepairBackupStore.shared.delete(b.key)
        confirmDelete = nil
        loadBackups()
    }

    /// Window closed: nothing to stop here — repairs run on in RepairQueue (only Cancel stops them).
    func cancelAll() {}
}

/// One queued repair of one file (RepairQueue). Holds the window's model strongly, so the work goes on after
/// the window closes; a reopened window reads the state from the queue.
@MainActor
final class SubtitleRepairWork: RepairWork {
    let host: BazarrWindowModel
    let sub: BazarrSubtitle
    let target: BazarrAPI.Target
    let mods: [BazarrAPI.Mod]
    let diacritics: Bool
    private var createdBackup: String?
    private var modsRan = false

    init(host: BazarrWindowModel, sub: BazarrSubtitle, target: BazarrAPI.Target, mods: [BazarrAPI.Mod], diacritics: Bool) {
        self.host = host; self.sub = sub; self.target = target; self.mods = mods; self.diacritics = diacritics
        RepairAnnouncer.shared.emby = host.emby
    }

    private var item: Item { host.item }
    private var emby: Emby { host.emby }
    private var repairedToast: String { "Subtitle repaired for \u{201C}\(item.Name)\u{201D}" }

    func run(progress: @escaping @MainActor (String) -> Void) async -> RepairOutcome {
        let s = sub
        // 1. The original, kept BEFORE anything changes
        progress("Reading the subtitle\u{2026}")
        let read = await SubtitleRepairModel.text(of: s, item: item, emby: emby)
        guard case .success(let decoded) = read else {
            if case .failure(.message(let m)) = read { return .failed(m) }
            return .failed("Couldn't read the subtitle.")
        }
        let original = decoded.text
        // Letters already lost (U+FFFD) can't be brought back: stop before anything changes or is backed up.
        if case .stop(let m) = RepairGuard.afterRead(original) { return .failed(m) }
        guard RepairSRT.parse(original) != nil else { return .failed("This doesn't look like an SRT subtitle.") }
        let b = RepairBackup(server: emby.server, itemId: item.id, itemName: item.Name, code2: s.code2, forced: s.forced,
                             hi: s.hi, fileName: s.fileName, created: Date(), text: original)
        if RepairBackupStore.shared.saveIfNew(b) { createdBackup = b.key }
        host.repair.loadBackups()
        // 2. Bazarr's fixes, one after the other (in place)
        for m in mods {
            progress("Bazarr: \(m.label)\u{2026}")
            guard let req = BazarrAPI.mod(target, s, m) else { return .failed("Bazarr can only fix .srt subtitle files.") }
            if let err = await BazarrConnection.shared.run(req, .repair) { return .failed(err) }
            modsRan = true
        }
        if Task.isCancelled { return .finished(nil) }
        guard diacritics else { await reload(toast: repairedToast, progress: progress); return .finished(nil) }
        // 3. Diacritics on the text as it is now
        var current = decoded
        if !mods.isEmpty {
            progress("Reading the fixed subtitle\u{2026}")
            _ = await ItemAdminService.scanSubtitles(item, emby: emby)
            guard case .success(let fresh) = await SubtitleRepairModel.text(of: s, item: item, emby: emby) else {
                return .failed("Couldn't read the subtitle after Bazarr's fixes.")
            }
            if case .stop(let m) = RepairGuard.afterRead(fresh.text) { return .failed(m) }
            current = fresh
        }
        progress(GeminiKey.isSet ? "Gemini is adding diacritics\u{2026}" : "Adding diacritics\u{2026}")
        guard let plan = await SubtitleRepairModel.plan(current.text, convertedFrom: current.legacyEncoding, progress: progress) else {
            return .failed("This doesn't look like an SRT subtitle.")
        }
        if Task.isCancelled { return .finished(nil) }
        if plan.preview.isEmpty && plan.convertedFrom == nil {
            if modsRan { await reload(toast: repairedToast, progress: progress); return .finished(nil) }
            dropOwnBackup()
            return .finished("Nothing to fix: " + plan.summary + ".")
        }
        return .ready(plan)
    }

    func save(_ plan: RepairPlan) async -> String? {
        // Hard guard: never write damaged text (U+FFFD, or fewer letters than before the diacritics step).
        if let problem = RepairGuard.saveProblem(original: plan.baseline, new: plan.text) {
            DebugLog.write("repair: save refused (damaged text)")
            return problem
        }
        if let err = await SubtitleRepairModel.upload(target, code2: sub.code2, forced: sub.forced, hi: sub.hi, text: plan.text) { return err }
        await reload(toast: repairedToast, progress: { _ in })
        return nil
    }

    func cancelled() async {
        if modsRan { await reload(toast: nil, progress: { _ in }) }   // Bazarr's fixes changed the file: the backup stays
        else { dropOwnBackup() }
    }

    func discard() { if !modsRan { dropOwnBackup() } }

    func openReview() {
        let (i, e, c) = (item, emby, host.onChange)
        BazarrWindow.open(i, emby: e, onChange: c)
    }

    private func dropOwnBackup() {
        guard let k = createdBackup else { return }
        RepairBackupStore.shared.delete(k)
        createdBackup = nil
        host.repair.loadBackups()
    }

    /// The reload pipeline (rescan, page + player) and the toast; the row then shows its backup.
    private func reload(toast: String?, progress: @MainActor (String) -> Void) async {
        progress("Reloading\u{2026}")
        SubtitleRepairModel.detectCache[item.id + "|" + sub.id] = nil
        host.repair.detections[sub.id] = nil
        await host.reloadTitle()
        await BazarrReload.run(item, emby: emby, toast: toast ?? "Subtitles reloaded for \u{201C}\(item.Name)\u{201D}",
                               onChange: host.onChange)
        createdBackup = nil
        host.repair.loadBackups()
    }
}

// MARK: - Announcing a ready / failed repair

/// Ready: a macOS notification and the review popup — over the player while a film plays (the player's own
/// overlay layer, so it shows in full screen and playback keeps going), else a small glass window.
/// Failed: the notification and a toast with the plain error.
@MainActor
final class RepairAnnouncer: ObservableObject {
    static let shared = RepairAnnouncer()
    /// The ready repairs waiting for their popup over the player (first = shown).
    @Published private(set) var overPlayer: [RepairJob] = []
    private var windowQueue: [UUID] = []
    private var windowShowing = false

    var isPlaying: @MainActor () -> Bool = { PlayerModel.active != nil }
    /// For the failed toast outside the player (set by each queued repair).
    weak var emby: Emby?

    /// The film stopped with a popup still unanswered: it moves to the small glass window.
    func playbackStopped() {
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(1))   // the next episode starting isn't a stop
            guard PlayerModel.active == nil, !overPlayer.isEmpty else { return }
            let left = overPlayer
            overPlayer = []
            for j in left { showPopup(j) }
        }
    }

    nonisolated static func readyTitle(_ name: String) -> String { "Subtitle repair ready for \u{201C}\(name)\u{201D}" }
    nonisolated static func failedTitle(_ name: String) -> String { "Subtitle repair failed for \u{201C}\(name)\u{201D}" }
    nonisolated static func popupText(_ j: RepairJob) -> String {
        if case .ready(let p) = j.state { return p.summary + ". Nothing is saved until you click Save." }
        return ""
    }

    func announce(_ j: RepairJob) {
        switch j.state {
        case .ready:
            Task { await SystemNotifier.shared.postRepair(title: Self.readyTitle(j.itemName), body: Self.popupText(j), jobId: j.id) }
            showPopup(j)
        case .failed(let m):
            Task { await SystemNotifier.shared.postRepair(title: Self.failedTitle(j.itemName), body: m, jobId: j.id) }
            let line = Self.failedTitle(j.itemName) + ": " + m
            if let p = PlayerModel.active { p.showInsightToast(line) }
            else { emby?.toast = Emby.Toast(text: line, icon: "exclamationmark.triangle") }
        default: break
        }
    }

    func showPopup(_ j: RepairJob) {
        switch RepairDecision.alert(playing: isPlaying()) {
        case .overPlayer:
            if !overPlayer.contains(where: { $0.id == j.id }) { overPlayer.append(j) }
        case .window:
            if !windowQueue.contains(j.id) { windowQueue.append(j.id) }
            nextWindow()
        }
    }

    /// The popup over the player: Review & Save opens the Subtitles window (playback keeps going); Later hides it.
    func answerOverPlayer(_ id: UUID, review: Bool) {
        overPlayer.removeAll { $0.id == id }
        if review { RepairQueue.shared.openReview(id) }
    }

    private func nextWindow() {
        guard !windowShowing, !windowQueue.isEmpty else { return }
        let id = windowQueue.removeFirst()
        guard let j = RepairQueue.shared.job(id), j.isReady else { nextWindow(); return }
        windowShowing = true
        Task { @MainActor in
            let (i, _) = await GlassMessage.choose(Self.readyTitle(j.itemName), Self.popupText(j),
                                                   choices: ["Review & Save", "Later"], offerDontAsk: false)
            windowShowing = false
            if i == 0 { RepairQueue.shared.openReview(id) }
            nextWindow()
        }
    }
}

/// The ready popup over the player (ClassicPlayer's overlay layer): the shared glass panel, centred low, taking
/// its own clicks (never pausing the film) and never waking the controls.
struct RepairReadyPlayerCard: View {
    @ObservedObject var announcer = RepairAnnouncer.shared
    var body: some View {
        VStack {
            Spacer()
            if let j = announcer.overPlayer.first {
                VStack(alignment: .leading, spacing: Glass3DTokens.Space.s) {
                    Label(RepairAnnouncer.readyTitle(j.itemName), systemImage: "wand.and.stars").cvFont(14, weight: .semibold)
                    Text(RepairAnnouncer.popupText(j)).cvFont(12).foregroundColor(Glass3DTokens.Grey.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    HStack {
                        Spacer()
                        Button("Later") { announcer.answerOverPlayer(j.id, review: false) }.buttonStyle(GlassButtonStyle(.secondary))
                        Button("Review & Save") { announcer.answerOverPlayer(j.id, review: true) }.buttonStyle(GlassButtonStyle(.primary))
                    }
                    .focusEffectDisabled()
                }
                .frame(maxWidth: 420)
                .padding(Glass3DTokens.Space.m)
                .glassPanel()
                .environment(\.colorScheme, .dark)
                .contentShape(Rectangle())
                .onTapGesture {}   // a click on the card never reaches click-to-pause
                .transition(.toast(from: .bottom))
            }
        }
        .padding(.bottom, Glass3DTokens.Space.xxl * 4)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .animation(Glass3DTokens.Toast.animation, value: announcer.overPlayer.map(\.id))
    }
}

// MARK: - Views

/// Badges + Repair… in a subtitle row (hook in Glass3DBazarrWindow's BazarrSubtitleRow).
struct SubtitleRepairRowBadges: View {
    @ObservedObject var repair: SubtitleRepairModel
    let sub: BazarrSubtitle
    var body: some View {
        HStack(spacing: Glass3DTokens.Space.xs) {
            if let badge = repair.detections[sub.id]?.badge {
                Text(badge).cvFont(10, weight: .semibold).foregroundColor(Glass3DTokens.Status.warning)
                    .help(repair.detections[sub.id]?.broken == true
                          ? (repair.detections[sub.id]?.legacyEncoding.map { "The file is \($0), not UTF-8. Repair saves it as UTF-8." }
                             ?? "Letters like Ã¢ º þ: the file was saved or read with the wrong encoding. Repair can fix it.")
                          : "Almost no ă â î ș ț in this Romanian subtitle. Repair can add them.")
            }
            if repair.backup(for: sub) != nil {
                Text("Repaired \u{00B7} backup kept").cvFont(10, weight: .semibold).foregroundColor(Glass3DTokens.Grey.secondary)
            }
        }
    }
}

/// The panel under the row: ticks → Repair → (preview) → Save.
struct SubtitleRepairPanel: View {
    @ObservedObject var model: BazarrWindowModel
    @ObservedObject var repair: SubtitleRepairModel
    let sub: BazarrSubtitle

    var body: some View {
        VStack(alignment: .leading, spacing: Glass3DTokens.Space.s) {
            switch repair.stage(for: sub) {
            case .idle: SubtitleRepairChoices(repair: repair, sub: sub, close: { model.open = nil })
            case .working(let what):
                HStack(spacing: Glass3DTokens.Space.s) {
                    Spinner().controlSize(.small)
                    Text(what).cvFont(12).foregroundColor(Glass3DTokens.Grey.secondary)
                    Spacer()
                    Button("Cancel") { repair.cancel(sub) }.buttonStyle(GlassButtonStyle(.secondary))
                }
                Text("You can close this window: the repair keeps running and Cove tells you when it's ready.")
                    .cvFont(11).foregroundColor(Glass3DTokens.Grey.tertiary).fixedSize(horizontal: false, vertical: true)
            case .preview(let plan): SubtitleRepairPreview(repair: repair, sub: sub, plan: plan)
            case .done(let line):
                Text(line).cvFont(12).foregroundColor(Glass3DTokens.Grey.secondary).fixedSize(horizontal: false, vertical: true)
                HStack { Spacer(); Button("Close") { repair.cancel(sub) }.buttonStyle(GlassButtonStyle(.secondary)) }
            case .failed(let m):
                Text(m).cvFont(12).foregroundColor(Glass3DTokens.Status.warning).fixedSize(horizontal: false, vertical: true)
                HStack { Spacer(); Button("Close") { repair.cancel(sub) }.buttonStyle(GlassButtonStyle(.secondary)) }
            }
        }
        .keepsWindowOpen(repair.busy)
        .focusEffectDisabled()
    }
}

private struct SubtitleRepairChoices: View {
    @ObservedObject var repair: SubtitleRepairModel
    let sub: BazarrSubtitle
    let close: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: Glass3DTokens.Space.xs) {
            Text("Bazarr's fixes").cvFont(11, weight: .semibold).foregroundColor(Glass3DTokens.Grey.secondary)
            ForEach(BazarrAPI.Mod.allCases, id: \.self) { m in modToggle(m) }
            if SubtitleRepairModel.isRomanian(sub) {
                Text("Cove").cvFont(11, weight: .semibold).foregroundColor(Glass3DTokens.Grey.secondary)
                Toggle(isOn: $repair.diacritics) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Fix Romanian diacritics").cvFont(12)
                        Text("Broken characters, ş ţ \u{2192} ș ț, missing ă â î ș ț \u{00B7} " + repair.methodLine)
                            .cvFont(11).foregroundColor(Glass3DTokens.Grey.tertiary)
                    }
                }.toggleStyle(.checkbox)
            }
            Text("The original is kept on this Mac first, so Undo can put it back.")
                .cvFont(11).foregroundColor(Glass3DTokens.Grey.tertiary).fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("Cancel") { close() }.buttonStyle(GlassButtonStyle(.secondary))
                Button("Repair") { repair.start(sub) }.buttonStyle(GlassButtonStyle(.primary))
                    .disabled(repair.mods.isEmpty && !(repair.diacritics && SubtitleRepairModel.isRomanian(sub)))
            }
        }
    }

    @ViewBuilder private func modToggle(_ m: BazarrAPI.Mod) -> some View {
        let blocked = m == .removeHI && sub.hi
        Toggle(isOn: Binding(get: { repair.mods.contains(m) && !blocked },
                             set: { on in if on { repair.mods.insert(m) } else { repair.mods.remove(m) } })) {
            VStack(alignment: .leading, spacing: 1) {
                Text(m.label).cvFont(12)
                Text(blocked ? "Not on an HI file: Bazarr would save it as a second, non-HI file" : m.detail)
                    .cvFont(11).foregroundColor(Glass3DTokens.Grey.tertiary)
            }
        }
        .toggleStyle(.checkbox)
        .disabled(blocked)
    }
}

private struct SubtitleRepairPreview: View {
    @ObservedObject var repair: SubtitleRepairModel
    let sub: BazarrSubtitle
    let plan: RepairPlan

    var body: some View {
        VStack(alignment: .leading, spacing: Glass3DTokens.Space.s) {
            Text(plan.method).cvFont(11, weight: .semibold).foregroundColor(Glass3DTokens.Grey.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Text(plan.summary).cvFont(12).fixedSize(horizontal: false, vertical: true)
            ForEach(plan.preview) { line in
                VStack(alignment: .leading, spacing: 1) {
                    Text(line.before).cvFont(11).foregroundColor(Glass3DTokens.Grey.tertiary).strikethrough()
                    Text(line.after).cvFont(11)
                }
                .fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Spacer()
                Button("Cancel") { repair.cancel(sub) }.buttonStyle(GlassButtonStyle(.secondary))
                Button("Save") { repair.save(sub) }.buttonStyle(GlassButtonStyle(.primary))
            }
        }
    }
}

/// "1 backup waiting" under the window header, with Undo / Repair looks good — delete backup per backup.
struct SubtitleRepairBackupsSection: View {
    @ObservedObject var model: BazarrWindowModel
    @ObservedObject var repair: SubtitleRepairModel

    var body: some View {
        if !repair.backups.isEmpty {
            VStack(alignment: .leading, spacing: Glass3DTokens.Space.s) {
                Text("\(repair.backups.count) backup\(repair.backups.count == 1 ? "" : "s") waiting")
                    .cvFont(12, weight: .semibold).foregroundColor(Glass3DTokens.Status.warning)
                ForEach(repair.backups, id: \.key) { b in SubtitleRepairBackupRow(model: model, repair: repair, backup: b) }
            }
            .itemAdminCard()
            .focusEffectDisabled()
            .keepsWindowOpen(repair.busyBackup != nil || repair.confirmDelete != nil)
        }
    }
}

private struct SubtitleRepairBackupRow: View {
    @ObservedObject var model: BazarrWindowModel
    @ObservedObject var repair: SubtitleRepairModel
    let backup: RepairBackup

    var body: some View {
        VStack(alignment: .leading, spacing: Glass3DTokens.Space.xs) {
            HStack(spacing: Glass3DTokens.Space.s) {
                VStack(alignment: .leading, spacing: 1) {
                    Text("Repaired \u{00B7} backup kept: " + backup.label(model.languageName(backup.code2))).cvFont(12)
                    Text(backup.fileName + " \u{00B7} " + backup.created.formatted(date: .abbreviated, time: .shortened))
                        .cvFont(11).foregroundColor(Glass3DTokens.Grey.secondary).lineLimit(1).truncationMode(.middle)
                }
                Spacer(minLength: Glass3DTokens.Space.s)
                if repair.busyBackup == backup.key { Spinner().controlSize(.small) }
                Button("Undo") { repair.undo(backup) }
                    .help("Put the original subtitle back (uploaded through Bazarr)")
                Button("Repair looks good \u{2014} delete backup") { repair.confirmDelete = backup.key }
            }
            .buttonStyle(GlassButtonStyle(.secondary))
            .disabled(repair.busyBackup != nil)
            if repair.confirmDelete == backup.key {
                HStack(spacing: Glass3DTokens.Space.s) {
                    Text("Delete the backup? Undo is no longer possible afterwards.").cvFont(12, weight: .semibold)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    Button("Cancel") { repair.confirmDelete = nil }.buttonStyle(GlassButtonStyle(.secondary))
                        .keyboardShortcut(.cancelAction)
                    Button("Delete backup") { repair.deleteBackup(backup) }.buttonStyle(GlassButtonStyle(.destructive))
                }
            }
            if let e = repair.error[backup.key] {
                Text(e).cvFont(11).foregroundColor(Glass3DTokens.Status.warning).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}
