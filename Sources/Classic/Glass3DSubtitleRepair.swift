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
    /// The cues after the automatic fixes (broken characters, ş ţ → ș ț): what an UNTICKED line keeps.
    var base: [RepairCue] = []
    /// The cues with every word change: what a TICKED line gets.
    var fixed: [RepairCue] = []
    /// Broken lines + ş/ţ changes: applied on Save whatever is ticked (they never change a word).
    var autoFixes = 0
    /// Gemini / Gemini + word list / word list: kept with the backup after Save ("Repaired with Gemini").
    var kind: RepairMethod = .wordList
    /// Create subtitles…: what was heard, in its own language, to save as a second file
    var heardText: String?
    var heardLanguage = ""

    /// The text Save uploads: every change, except the cues in `unticked`, which keep their auto-fixed text.
    /// The encoding (UTF-8) and the automatic fixes always apply.
    func text(unticked: Set<Int>) -> String {
        guard !unticked.isEmpty, base.count == fixed.count, !fixed.isEmpty else { return text }
        var cues = fixed
        for i in unticked where i >= 0 && i < cues.count { cues[i] = base[i] }
        return RepairSRT.serialize(cues)
    }
}

/// One changed cue in the review: its number and time, the lines before (auto-fixed) and after.
struct RepairPreviewLine: Equatable, Sendable, Identifiable {
    var id: Int
    var before: String
    var after: String
    var number: String = ""
    var time: String = ""
}

/// The review list (pure, tested in Tests/RepairReviewTests.swift): which words changed, and the count line.
enum RepairReview {
    /// A piece of a line; `changed` = this word differs from the other side.
    struct Piece: Equatable, Sendable {
        var text: String
        var changed: Bool
    }

    /// Before and after split into pieces, only the changed WORDS marked. Lines whose words don't line up
    /// (never the case for a diacritics change) are marked as a whole.
    nonisolated static func pieces(before: String, after: String) -> (before: [Piece], after: [Piece]) {
        let bw = Romanian.words(before), aw = Romanian.words(after)
        guard bw.count == aw.count else {
            return ([Piece(text: before, changed: before != after)], [Piece(text: after, changed: before != after)])
        }
        let differs = zip(bw, aw).map { String(before[$0.0]) != String(after[$0.1]) }
        func split(_ s: String, _ ws: [Range<String.Index>]) -> [Piece] {
            var out: [Piece] = [], last = s.startIndex, gap = ""
            for (i, r) in ws.enumerated() {
                gap += s[last..<r.lowerBound]
                if differs[i] {
                    if !gap.isEmpty { out.append(Piece(text: gap, changed: false)); gap = "" }
                    out.append(Piece(text: String(s[r]), changed: true))
                } else {
                    gap += s[r]
                }
                last = r.upperBound
            }
            gap += s[last...]
            if !gap.isEmpty { out.append(Piece(text: gap, changed: false)) }
            return out
        }
        return (split(before, bw), split(after, aw))
    }

    /// "5 changes" / "1 change" / "3 of 5 changes ticked".
    nonisolated static func countLine(total: Int, unticked: Int) -> String {
        let all = "\(total) change\(total == 1 ? "" : "s")"
        let on = max(0, total - unticked)
        return on == total ? all : "\(on) of \(all) ticked"
    }

    /// "00:01:02,500 --> …" → "00:01:02".
    nonisolated static func shortTime(_ timing: String) -> String {
        let start = timing.components(separatedBy: "-->").first?.trimmingCharacters(in: .whitespaces) ?? ""
        return String(start.prefix { $0 != "," && $0 != "." })
    }
}

enum RepairPipeline {
    /// The cues whose text changed (the first `limit`; the review shows them all).
    nonisolated static func preview(_ a: [RepairCue], _ b: [RepairCue], limit: Int = 5) -> [RepairPreviewLine] {
        var out: [RepairPreviewLine] = []
        for (i, (x, y)) in zip(a, b).enumerated() where x.lines != y.lines {
            out.append(RepairPreviewLine(id: i, before: x.lines.joined(separator: " / "), after: y.lines.joined(separator: " / "),
                                         number: y.number, time: RepairReview.shortTime(y.timing)))
            if out.count == limit { break }
        }
        return out
    }

    /// Every changed cue, for the review list.
    nonisolated static func changes(_ a: [RepairCue], _ b: [RepairCue]) -> [RepairPreviewLine] { preview(a, b, limit: .max) }

    nonisolated static func summary(encoding: RepairEncoding.Result, words: Int, unclear: Int?, kept: Int, ai: Bool) -> String {
        var parts: [String] = []
        if encoding.brokenLines > 0 { parts.append("\(encoding.brokenLines) broken line\(encoding.brokenLines == 1 ? "" : "s") fixed") }
        if encoding.cedillas > 0 { parts.append("\(encoding.cedillas) ş/ţ changed to ș/ț") }
        parts.append(words == 0 ? "No missing diacritics found" : "\(words) word\(words == 1 ? "" : "s") fixed")
        if let unclear, unclear > 0 { parts.append("\(unclear) word\(unclear == 1 ? "" : "s") left as \(unclear == 1 ? "it was" : "they were") (unsure)") }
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
    private var watchSaved: AnyCancellable?

    /// Detection results per title + file (a reopened window doesn't read the files again).
    static var detectCache: [String: RepairDetection] = [:]

    init(host: BazarrWindowModel) {
        self.host = host
        // The repair runs in RepairQueue: follow it (also after the window was closed and opened again)
        watch = RepairQueue.shared.objectWillChange.sink { [weak self] _ in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.queueChanged() } }
        }
        watchSaved = RepairQueue.shared.saved.sink { [weak self] key in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.closeOptions(savedKey: key) } }
        }
    }

    private var lastKeys: Set<String> = []
    private func queueChanged() {
        objectWillChange.send()
        guard let h = host else { return }
        let keys = Set(RepairQueue.shared.jobs(server: server, itemId: h.item.id).map(\.key))
        if keys != lastKeys { lastKeys = keys; loadBackups() }
    }

    /// Repaired and saved: the options under that file close (they stay after a failure or a cancelled review).
    private func closeOptions(savedKey key: String) {
        guard let h = host, case .repair(let id)? = h.open,
              RepairJob.key(server: server, itemId: h.item.id, subtitleId: id) == key else { return }
        h.open = nil
    }

    var busy: Bool { busyBackup != nil }
    var unsaved: Bool { host.map { RepairQueue.shared.unsaved(server: server, itemId: $0.item.id) } ?? false }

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
        // The backup is kept per language: with a "Film.srt" next to the repaired "Film.ro.srt", it's about the second
        if !SubtitleLanguageCode.named(s, mediaPath: h.mediaPath),
           SubtitleLanguageCode.namedSibling(s, in: h.subs, mediaPath: h.mediaPath) != nil { return nil }
        let k = RepairBackupStore.key(server: server, itemId: h.item.id, code2: s.code2, forced: s.forced, hi: s.hi)
        return backups.first { $0.key == k }
    }

    func loadBackups() {
        guard let h = host else { return }
        // Server Repair's backups (Jellyfin, no Bazarr) have their own list and Undo (Glass3DServerSubtitleRepair.swift)
        backups = RepairBackupStore.shared.forItem(server: server, itemId: h.item.id).filter { $0.viaServer != true }
    }

    // MARK: Reading the file (the media server's copy of the external subtitle)

    enum RepairFailure: Error { case message(String) }

    /// The text of the server's track for this Bazarr file (BazarrMatcher.tracks: by file name, else by language).
    static func text(of s: BazarrSubtitle, item: Item, emby: Emby) async -> Result<RepairEncoding.Decoded, RepairFailure> {
        guard let src = await emby.full(item.id)?.MediaSources?.first else { return .failure(.message("The media server didn't answer.")) }
        let tracks = BazarrMatcher.tracks(of: s, in: src.MediaStreams ?? [])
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
        let w = SubtitleRepairWork(host: h, sub: s, target: t, mods: chosenMods, diacritics: fixDiacritics, useAI: GeminiChoice.active)
        RepairQueue.shared.enqueue(server: server, itemId: h.item.id, itemName: h.item.Name, subtitleId: s.id, work: w)
    }

    /// Levels 1–3 on a text (off the main thread where it counts). Gemini batches that fail are done by the
    /// word list; only when every batch fails does the method line say Gemini didn't work.
    /// `useAI` false: the word list only, nothing goes to Google.
    static func plan(_ text: String, convertedFrom: String? = nil, useAI: Bool,
                     progress: @escaping @MainActor (String) -> Void = { _ in }) async -> RepairPlan? {
        guard let cues = RepairSRT.parse(text) else { return nil }
        let enc = RepairEncoding.repair(cues)
        var p: RepairPlan
        if useAI, let key = GeminiKey.value {
            let ai = await GeminiClient.restore(enc.cues, key: key, progress: progress)
            if ai.error == nil {
                var merged = ai.cues, words = ai.fixed, unclear = ai.unsure
                if !ai.failed.isEmpty {
                    let idx = ai.failed.flatMap { Array($0) }
                    let part = await wordList(idx.map { enc.cues[$0] })
                    for (k, i) in idx.enumerated() { merged[i] = part.cues[k] }
                    words += part.fixed; unclear += part.unclear
                }
                p = RepairPlan(text: RepairSRT.serialize(merged),
                               summary: RepairPipeline.summary(encoding: enc, words: words, unclear: unclear, kept: ai.keptLines, ai: true),
                               preview: RepairPipeline.changes(enc.cues, merged), method: RepairPipeline.methodAI,
                               base: enc.cues, fixed: merged)
                p.kind = ai.failed.isEmpty ? .gemini : .geminiAndWordList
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
        p.autoFixes = enc.brokenLines + enc.cedillas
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
                          preview: RepairPipeline.changes(enc.cues, r.cues), method: RepairPipeline.methodList,
                          base: enc.cues, fixed: r.cues)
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
    /// The choice when Repair was clicked (the repair may wait in the queue)
    let useAI: Bool
    private var createdBackup: String?
    private var modsRan = false

    init(host: BazarrWindowModel, sub: BazarrSubtitle, target: BazarrAPI.Target, mods: [BazarrAPI.Mod], diacritics: Bool, useAI: Bool) {
        self.host = host; self.sub = sub; self.target = target; self.mods = mods; self.diacritics = diacritics; self.useAI = useAI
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
        progress(useAI && GeminiKey.isSet ? "Gemini is adding diacritics\u{2026}" : "Adding diacritics\u{2026}")
        guard let plan = await SubtitleRepairModel.plan(current.text, convertedFrom: current.legacyEncoding, useAI: useAI, progress: progress) else {
            return .failed("This doesn't look like an SRT subtitle.")
        }
        if Task.isCancelled { return .finished(nil) }
        if plan.preview.isEmpty && plan.convertedFrom == nil && plan.autoFixes == 0 {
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
        // Upload, then the server rescans THIS title so every Mac sees the new file (the others also check their
        // saved copy against the server's before using it: SubtitleFreshness)
        let (t, s) = (target, sub)
        let backupKey = RepairBackupStore.key(server: emby.server, itemId: item.id, code2: s.code2, forced: s.forced, hi: s.hi)
        return await RepairSync.save(itemId: item.id, title: item.Name,
                                     upload: {
                                         let err = await SubtitleRepairModel.upload(t, code2: s.code2, forced: s.forced, hi: s.hi, text: plan.text)
                                         // The file now says how it was repaired ("Repaired with Gemini · backup kept")
                                         if err == nil { RepairBackupStore.shared.setMethod(backupKey, plan.kind) }
                                         return err
                                     },
                                     rescan: { _ in
                                         await self.reload(toast: self.repairedToast, progress: { _ in })
                                         return ItemAdminService.lastRefreshStatus
                                     })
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
    /// Create subtitles… runs in the same queue, but it isn't a repair.
    nonisolated static func readyTitle(_ j: RepairJob) -> String {
        j.subtitleId == "create" ? "New subtitle ready for \u{201C}\(j.itemName)\u{201D}" : readyTitle(j.itemName)
    }
    nonisolated static func failedTitle(_ j: RepairJob) -> String {
        j.subtitleId == "create" ? "No subtitle created for \u{201C}\(j.itemName)\u{201D}" : failedTitle(j.itemName)
    }
    nonisolated static func popupText(_ j: RepairJob) -> String {
        if case .ready(let p) = j.state { return p.summary + ". Nothing is saved until you click Save." }
        return ""
    }

    func announce(_ j: RepairJob) {
        switch j.state {
        case .ready:
            Task { await SystemNotifier.shared.postRepair(title: Self.readyTitle(j), body: Self.popupText(j), jobId: j.id) }
            showPopup(j)
        case .failed(let m):
            Task { await SystemNotifier.shared.postRepair(title: Self.failedTitle(j), body: m, jobId: j.id) }
            let line = Self.failedTitle(j) + ": " + m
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
            let (i, _) = await GlassMessage.choose(Self.readyTitle(j), Self.popupText(j),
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
                    Label(RepairAnnouncer.readyTitle(j), systemImage: "wand.and.stars").cvFont(14, weight: .semibold)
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
            if let b = repair.backup(for: sub) {
                Text(RepairMethod.badge(b.method, unsaved: repair.unsaved)).cvFont(10, weight: .semibold).foregroundColor(Glass3DTokens.Grey.secondary)
            }
            // A repair runs while its panel is closed: a small ring with its progress
            if let j = repair.job(for: sub), j.isRunning, repair.host?.open != .repair(sub.id) {
                RepairProgressRing(jobId: j.id)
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
                if let id = repair.job(for: sub)?.id { RepairProgressBar(jobId: id) }
                Text("You can close this window: the repair keeps running and Cove tells you when it's ready.")
                    .cvFont(11).foregroundColor(Glass3DTokens.Grey.tertiary).fixedSize(horizontal: false, vertical: true)
            case .preview(let plan):
                RepairPlanPreview(jobId: repair.job(for: sub)?.id, plan: plan, onCancel: { repair.cancel(sub) }, onSave: { repair.save(sub) })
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

/// "Use AI (Gemini)", only with a saved key. Off = the built-in word list.
struct RepairAIToggle: View {
    @AppStorage(GeminiChoice.name) private var useAI = true
    var body: some View {
        if GeminiKey.isSet {
            Toggle(isOn: $useAI) {
                VStack(alignment: .leading, spacing: 1) {
                    Text("Use AI (Gemini)").cvFont(12)
                    Text(useAI ? "Slower, but also fixes words with several spellings (fata, față)"
                               : "Built-in word list: fast, nothing is sent to Google")
                        .cvFont(11).foregroundColor(Glass3DTokens.Grey.tertiary)
                }
            }.toggleStyle(.checkbox)
        }
    }
}

private struct SubtitleRepairChoices: View {
    @ObservedObject var repair: SubtitleRepairModel
    @AppStorage(GeminiChoice.name) private var useAI = true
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
                        Text("Broken characters, ş ţ \u{2192} ș ț, missing ă â î ș ț \u{00B7} "
                             + (useAI && GeminiKey.isSet ? RepairPipeline.methodAI : RepairPipeline.methodList))
                            .cvFont(11).foregroundColor(Glass3DTokens.Grey.tertiary)
                    }
                }.toggleStyle(.checkbox)
                RepairAIToggle().padding(.leading, Glass3DTokens.Space.l).disabled(!repair.diacritics)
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

/// The review: every changed cue with a tick (on by default), the old line struck through and the new one,
/// only the changed words marked. Save uploads the ticked changes; an unticked cue keeps its original words
/// (with the automatic fixes — broken characters, ş ţ → ș ț, UTF-8 — which always apply).
/// The review of a ready repair (Bazarr files and server files alike): method, summary, tick list, Cancel / Save.
struct RepairPlanPreview: View {
    @ObservedObject var queue = RepairQueue.shared
    let jobId: UUID?
    let plan: RepairPlan
    let onCancel: () -> Void
    let onSave: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: Glass3DTokens.Space.s) {
            Text(plan.method).cvFont(11, weight: .semibold).foregroundColor(Glass3DTokens.Grey.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Text(plan.summary).cvFont(12).fixedSize(horizontal: false, vertical: true)
            if plan.preview.isEmpty {
                Text("No words to review \u{2014} Save applies only the automatic fixes above.")
                    .cvFont(11).foregroundColor(Glass3DTokens.Grey.tertiary).fixedSize(horizontal: false, vertical: true)
            } else if let id = jobId {
                RepairReviewList(queue: queue, jobId: id, lines: plan.preview)
            }
            HStack {
                Spacer()
                Button("Cancel") { onCancel() }.buttonStyle(GlassButtonStyle(.secondary))
                Button("Save") { onSave() }.buttonStyle(GlassButtonStyle(.primary))
            }
        }
    }
}

/// The tick list: "N changes" + Select all / none, then a scrolling lazy list (big files stay fast).
private struct RepairReviewList: View {
    @ObservedObject var queue: RepairQueue
    let jobId: UUID
    let lines: [RepairPreviewLine]

    var body: some View {
        VStack(alignment: .leading, spacing: Glass3DTokens.Space.s) {
            HStack(spacing: Glass3DTokens.Space.s) {
                Text(RepairReview.countLine(total: lines.count, unticked: queue.unticked[jobId]?.count ?? 0))
                    .cvFont(12, weight: .semibold)
                Spacer()
                Button("Select all") { queue.setAll(jobId, cues: lines.map(\.id), true) }
                Button("Select none") { queue.setAll(jobId, cues: lines.map(\.id), false) }
            }
            .buttonStyle(GlassButtonStyle(.secondary))
            ScrollView {
                LazyVStack(alignment: .leading, spacing: Glass3DTokens.Space.s) {
                    ForEach(lines) { line in
                        RepairReviewRow(line: line, on: Binding(get: { queue.isTicked(jobId, cue: line.id) },
                                                                set: { queue.setTicked(jobId, cue: line.id, $0) }))
                    }
                }
                .padding(Glass3DTokens.Space.s)
            }
            .frame(minHeight: Glass3DTokens.Space.xxl * 3, maxHeight: Glass3DTokens.Space.xxl * 13)
            .itemAdminCard()
            Text("Unticked lines keep their original words. Fixed characters (ş ţ \u{2192} ș ț, broken letters, UTF-8) are always saved.")
                .cvFont(11).foregroundColor(Glass3DTokens.Grey.tertiary).fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// One changed cue: tick, "#12 · 00:01:02", old line struck through, new line; changed words marked.
private struct RepairReviewRow: View {
    let line: RepairPreviewLine
    @Binding var on: Bool

    var body: some View {
        let p = RepairReview.pieces(before: line.before, after: line.after)
        Toggle(isOn: $on) {
            VStack(alignment: .leading, spacing: 1) {
                Text("#" + line.number + " \u{00B7} " + line.time).cvFont(10).foregroundColor(Glass3DTokens.Grey.tertiary)
                Text(Self.styled(p.before, mark: Glass3DTokens.Status.danger)).cvFont(11)
                    .foregroundColor(Glass3DTokens.Grey.tertiary).strikethrough()
                Text(Self.styled(p.after, mark: Glass3DTokens.Status.success)).cvFont(11)
                    .opacity(on ? 1 : 0.5)
            }
            .fixedSize(horizontal: false, vertical: true)
        }
        .toggleStyle(.checkbox)
    }

    /// The pieces as one text, changed words in `mark` and bold.
    static func styled(_ pieces: [RepairReview.Piece], mark: Color) -> AttributedString {
        var out = AttributedString()
        for piece in pieces {
            var a = AttributedString(piece.text)
            if piece.changed {
                a.foregroundColor = mark
                a.inlinePresentationIntent = .stronglyEmphasized
            }
            out += a
        }
        return out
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
                    Text(RepairMethod.badge(backup.method, unsaved: repair.unsaved) + ": " + backup.label(model.languageName(backup.code2))).cvFont(12)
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

/// The thin bar under the repair's progress line (Gemini batches, or the word list's quick step).
struct RepairProgressBar: View {
    @ObservedObject var queue = RepairQueue.shared
    let jobId: UUID
    var body: some View {
        if let t = queue.progress[jobId] {
            TimelineView(.periodic(from: .now, by: 0.25)) { ctx in
                ProgressView(value: t.value(now: ctx.date) ?? 0)
                    .progressViewStyle(.linear)
                    .controlSize(.small)
            }
            .help("Repair progress")
        }
    }
}

/// The same progress as a small ring next to the file, while its Repair panel is closed.
struct RepairProgressRing: View {
    @ObservedObject var queue = RepairQueue.shared
    let jobId: UUID
    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.5)) { ctx in
            let v = queue.progress[jobId]?.value(now: ctx.date)
            ZStack {
                Circle().stroke(Color.white.opacity(Glass3DTokens.Fill.strong), lineWidth: 2)
                if let v {
                    Circle().trim(from: 0, to: v).rotation(.degrees(-90))
                        .stroke(Color.accentColor, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                } else {
                    Spinner().controlSize(.mini)
                }
            }
            .frame(width: 12, height: 12)
        }
        .help("Repair running")
    }
}
