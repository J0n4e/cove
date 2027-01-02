import AppKit
import SwiftUI

// "Create subtitles…" in the Subtitles window (admins, Jellyfin): a new subtitle in the language you pick, out of a
// text subtitle in another language or out of the sound. One RepairQueue job, so it goes on when the window closes and
// nothing is saved before Save. Pure parts: Integrations/Create/*; upload: ServerSubtitleFilesModel.uploadReplacing.

/// Where the words come from.
enum CreateSource: Hashable, Sendable {
    case file(String)        // path on the server
    case inside(Int)         // place among the tracks inside the video
    case sound

    /// English text subtitles first (a file, then inside the video), then the sound.
    nonisolated static func options(files: [ServerSubtitleFile], embedded: [EmbeddedSubtitle]) -> [(CreateSource, String)] {
        func usable(_ f: ServerSubtitleFile) -> Bool {
            !f.forced && ServerRepairAPI.language2(f.language) == "en" && ServerRepairAPI.isText(codec: f.codec, path: f.path)
        }
        let a = files.filter(usable).sorted { !$0.hi && $1.hi }
            .map { (CreateSource.file($0.path), $0.hi ? "English subtitle file (HI)" : "English subtitle file") }
        let b = embedded.filter { usable($0.track) }.sorted { !$0.track.hi && $1.track.hi }
            .map { (CreateSource.inside($0.place), $0.track.hi ? "English subtitle in the video (HI)" : "English subtitle in the video") }
        return a + b + [(.sound, "The sound")]
    }
}

/// "Also save the English subtitle" in the preview of a subtitle made from the sound. On until he unticks it.
enum CreateKeepHeard {
    nonisolated static let name = "createKeepHeard"
    nonisolated static func isOn(_ d: UserDefaults = .standard) -> Bool { d.object(forKey: name) as? Bool ?? true }
}

enum CreateLanguage {
    static let key = "createSubtitleLanguage"
    /// Two-letter code and English name
    nonisolated static let all: [(String, String)] = [("ro", "Romanian"), ("en", "English"), ("de", "German"), ("fr", "French"),
                                                      ("es", "Spanish"), ("it", "Italian"), ("pt", "Portuguese"), ("nl", "Dutch"),
                                                      ("hu", "Hungarian"), ("pl", "Polish")]
    nonisolated static func name(_ code: String) -> String { all.first { $0.0 == code }?.1 ?? SubtitleFilesAPI.languageName(code) ?? code }
    /// The last choice, else the subtitle language from Settings.
    nonisolated static func start(saved: String, subLang: String) -> String {
        if all.contains(where: { $0.0 == saved }) { return saved }
        return all.first { $0.1.lowercased() == subLang.lowercased() }?.0 ?? "en"
    }
}

extension ServerSubtitleFilesModel {
    nonisolated static let createId = "create"
    var createJob: RepairJob? { RepairQueue.shared.job(key: RepairJob.key(server: emby.server, itemId: item.id, subtitleId: Self.createId)) }

    var createKey: String { RepairJob.key(server: emby.server, itemId: item.id, subtitleId: Self.createId) }

    func startCreate(from source: CreateSource, to language: String, smallest: Bool = false) {
        RepairQueue.shared.enqueue(server: emby.server, itemId: item.id, itemName: item.Name, subtitleId: Self.createId,
                                   work: CreateSubtitlesWork(files: self, source: source, language: language, smallest: smallest))
    }

    /// The same title, source and language once more; what is done stays done.
    func createAgain(_ t: CreateAgain.Try) {
        closeCreate()
        startCreate(from: t.source, to: t.language, smallest: t.smallest)
    }

    func closeCreate() {
        guard let j = createJob else { return }
        if j.isRunning || j.isReady { RepairQueue.shared.cancel(j.id) } else { RepairQueue.shared.dismiss(j.id) }
    }
}

extension Notification.Name {
    /// Bazarr read a title's folder again after Create subtitles; object = the item's id
    static let coveBazarrScanned = Notification.Name("coveBazarrScanned")
}

/// Misspelled words by the Mac's own dictionary. Without one for the language, nothing is checked.
@MainActor
enum CreateSpelling {
    static func wrong(_ line: String, language: String, names: [String]) -> [String] {
        let c = NSSpellChecker.shared
        guard let l = c.availableLanguages.first(where: { $0 == language || $0.hasPrefix(language + "_") || $0.hasPrefix(language + "-") }) else { return [] }
        let s = line.replacingOccurrences(of: "<[^>]*>", with: " ", options: .regularExpression) as NSString
        let skip = Set(names.flatMap(GeminiTranslate.words))
        var out: [String] = [], at = 0
        while at < s.length {
            let r = c.checkSpelling(of: s as String, startingAt: at, language: l, wrap: false, inSpellDocumentWithTag: 0, wordCount: nil)
            guard r.length > 0, r.location >= at, r.location != NSNotFound else { break }
            let w = s.substring(with: r)
            if !GeminiTranslate.words(w).contains(where: skip.contains) { out.append(w) }
            at = r.location + r.length
        }
        return out
    }
}

/// How a stopped try can go on, for the button next to its message (by job key).
@MainActor
enum CreateAgain {
    struct Try { var source: CreateSource; var language: String; var smallest: Bool }
    static var all: [String: Try] = [:]
}

/// What a stopped try already has, so the next one goes on from there (until Cove quits).
@MainActor
enum CreateDrafts {
    struct Draft {
        var cues: [RepairCue]
        var from: String
        /// Translated lines, corrected lines (both by number) and the names found in them
        var done: [Int: String] = [:]
        var fixed: [Int: String] = [:]
        var names: [String] = []
        /// A smaller Gemini model did some of it
        var backup = false
    }
    static var all: [String: Draft] = [:]
}

@MainActor
final class CreateSubtitlesWork: RepairWork {
    let files: ServerSubtitleFilesModel
    let source: CreateSource
    let language: String
    /// Only the smallest Gemini model is left today, and he wants it anyway
    let smallest: Bool

    init(files: ServerSubtitleFilesModel, source: CreateSource, language: String, smallest: Bool = false) {
        self.files = files; self.source = source; self.language = language; self.smallest = smallest
        RepairAnnouncer.shared.emby = files.emby
    }

    private struct Stop: Error {
        let text: String
        /// Offer to go on: true = with the smallest model
        var again: Bool?
    }
    private var draftKey: String { "\(files.emby.server)|\(files.item.id)|\(source)|\(language)" }

    func run(progress: @escaping @MainActor (String) -> Void) async -> RepairOutcome {
        CreateAgain.all[files.createKey] = nil
        do {
            return .ready(try await make(progress: progress))
        } catch let s as Stop {
            if let small = s.again { CreateAgain.all[files.createKey] = .init(source: source, language: language, smallest: small || smallest) }
            return .failed(s.text)
        } catch ListenError.message(let m) {
            return .failed(m)
        } catch is CancellationError {
            return .finished(nil)
        } catch {
            let e = error as NSError
            DebugLog.write("create subtitles: failed \(e.domain) \(e.code)")
            return .failed("macOS couldn't listen to the sound (\(e.localizedDescription)).")
        }
    }

    private func make(progress: @escaping @MainActor (String) -> Void) async throws -> RepairPlan {
        let item = files.item
        let full = await files.emby.full(item.id)
        let roles = (full?.People ?? []).compactMap(\.Role)
        let names = GeminiTranslate.names(series: item.SeriesName, roles: roles)
        let draft: CreateDrafts.Draft
        if let d = CreateDrafts.all[draftKey] {
            draft = d
        } else if source == .sound {
            draft = try await listen(full, names: names + [item.Name], progress: progress)
        } else {
            draft = try await read(progress: progress)
        }
        try Task.checkCancellation()
        CreateDrafts.all[draftKey] = draft
        var before = draft.cues
        var after = before, left = 0, checked = false, backup = draft.backup
        let heard = source == .sound, translating = draft.from != language
        if translating, !GeminiKey.isSet { throw Stop(text: "Translating needs a Gemini key (Settings \u{2192} Subtitles \u{2192} Repair).") }
        if translating || heard, let key = GeminiKey.value {
            let title = item.SeriesName.map { "\($0), episode \u{201C}\(item.Name)\u{201D}" } ?? item.Name
            let context = TranslateContext(title: title, plot: item.Overview ?? "", names: names, from: CreateLanguage.name(draft.from),
                                           to: CreateLanguage.name(language), heard: heard, ownTitle: item.Name)
            let k = draftKey
            let gemini = GeminiTranslator(context: context, key: key, names: draft.names, allowSmallest: smallest, progress: progress)
            if heard {
                let r = await gemini.correct(before.map(GeminiAPI.cueText), done: draft.fixed, keep: {
                    CreateDrafts.all[k]?.fixed = $0
                    CreateDrafts.all[k]?.names = $1
                })
                try Task.checkCancellation()
                if let e = r.error, translating { throw Stop(text: e, again: gemini.limited) }   // without a translation the heard lines are still good
                checked = r.error == nil
                for i in before.indices {
                    if let t = r.lines[i + 1] { before[i].lines = CreatedSubtitle.rows(GeminiTranslate.correction(t, of: GeminiAPI.cueText(before[i]))) }
                }
                after = before
            }
            if translating {
                let to = language, known = gemini.names
                gemini.misspelled = { CreateSpelling.wrong($0, language: to, names: known) }
                let r = await gemini.translate(before.map(GeminiAPI.cueText), done: draft.done, keep: { CreateDrafts.all[k]?.done = $0 })
                try Task.checkCancellation()
                if gemini.usedBackup { CreateDrafts.all[k]?.backup = true }
                if let e = r.error { throw Stop(text: e, again: gemini.limited) }
                for i in after.indices {
                    if let t = r.lines[i + 1] { after[i].lines = CreatedSubtitle.rows(t) } else { left += 1 }
                }
                if GeminiTranslate.unfinished(left: left, of: after.count) {
                    DebugLog.write("create subtitles: \(left) of \(after.count) lines not translated, not offered")
                    throw Stop(text: "Not finished: \(left) of \(after.count) lines are still in \(CreateLanguage.name(draft.from)), because Gemini's answers didn't fit. "
                               + "Try again asks only for those, as long as Cove stays open.", again: false)
                }
            }
            backup = backup || gemini.usedBackup
        }
        var songs = 0
        if heard {
            let p = CreatedSubtitle.polished(before, after)
            (before, after, songs) = (p.before, p.after, p.songs)
            DebugLog.write("create subtitles: \(p.songs) sung lines and \(p.echoes) repeated endings left out, \(after.count) lines")
            guard !after.isEmpty else { throw Stop(text: "No speech was found in the sound.") }
        }
        (before, after) = CreatedSubtitle.unhurried(before, after)
        var plan = Self.plan(before: before, after: after, left: left, source: source, from: draft.from, to: language, checked: checked)
        if songs > 0 { plan.summary += ", \(songs) sung \(songs == 1 ? "line" : "lines") left out" }
        if backup { plan.method += " \u{00B7} partly by another Gemini model, the best one was busy" }
        return plan
    }

    nonisolated static func plan(before: [RepairCue], after: [RepairCue], left: Int, source: CreateSource, from: String, to: String, checked: Bool = true) -> RepairPlan {
        var s = "\(after.count) lines in \(CreateLanguage.name(to))"
        if left > 0 { s += ", \(left) left in \(CreateLanguage.name(from)) (Gemini gave no answer)" }
        var how = source == .sound ? "Heard by this Mac" : "From the \(CreateLanguage.name(from)) subtitle"
        if from != to { how += " \u{00B7} translated by Gemini" } else if source == .sound { how += checked ? " \u{00B7} checked by Gemini" : " \u{00B7} not checked by Gemini" }
        let rows = zip(before, after).enumerated().map { i, c in
            RepairPreviewLine(id: i, before: from == to ? "" : c.0.lines.joined(separator: " "), after: c.1.lines.joined(separator: " "),
                              number: String(i + 1), time: RepairReview.shortTime(c.1.timing))
        }
        var plan = RepairPlan(text: RepairSRT.serialize(CreatedSubtitle.labelled(after, language: to)), summary: s, preview: rows, method: how)
        if source == .sound, from != to {
            plan.heardText = RepairSRT.serialize(CreatedSubtitle.labelled(before, language: from))
            plan.heardLanguage = from
        }
        return plan
    }

    /// The subtitle the words are taken from: found again by its path or place, since the server's numbers move.
    private func read(progress: @MainActor (String) -> Void) async throws -> CreateDrafts.Draft {
        progress("Reading the English subtitle from the server\u{2026}")
        await files.load()
        let track: ServerSubtitleFile?
        switch source {
        case .file(let p): track = files.files.first { $0.path == p }
        case .inside(let n): track = files.embedded.first { $0.place == n }?.track
        case .sound: track = nil
        }
        guard let track else { throw Stop(text: "The server doesn't list that subtitle any more.") }
        switch await files.serverText(index: track.index, timeout: 900) {
        case .failure(.message(let m)): throw Stop(text: m)
        case .success(let d):
            if case .stop(let m) = RepairGuard.afterRead(d.text) { throw Stop(text: m) }
            let cues = (RepairSRT.parse(d.text) ?? []).filter { !$0.lines.joined().trimmingCharacters(in: .whitespaces).isEmpty && !CreatedSubtitle.isLabel($0) }
            guard !cues.isEmpty else { throw Stop(text: "The server sent no text for this subtitle.") }
            return .init(cues: cues, from: "en")
        }
    }

    private func listen(_ full: Full?, names: [String], progress: @escaping @MainActor (String) -> Void) async throws -> CreateDrafts.Draft {
        guard #available(macOS 26, *) else { throw Stop(text: "Listening to the sound needs macOS 26 or newer.") }
        let sources = full?.MediaSources ?? []
        guard let src = sources.first(where: { $0.Id == files.item.id }) ?? sources.first else { throw Stop(text: "The media server didn't answer.") }
        let tracks = (src.MediaStreams ?? []).filter { $0.Type == "Audio" }
        guard let audio = tracks.first(where: { $0.IsDefault == true }) ?? tracks.first else { throw Stop(text: "This video has no sound.") }
        let code = ServerRepairAPI.language2(audio.Language), from = code == "und" ? "en" : code
        guard let locale = await SoundListener.locale(from) else {
            throw Stop(text: "macOS can't listen to \(CreateLanguage.name(from)) on this Mac.")
        }
        guard await SoundListener.allowed() else {
            throw Stop(text: "Cove may not use speech recognition. Allow it in System Settings \u{2192} Privacy & Security \u{2192} Speech Recognition.")
        }
        progress("Getting macOS ready to listen (the first time it downloads the language)\u{2026}")
        try await SoundListener.install(locale)
        progress("Loading the sound from the server\u{2026}")
        let file = try await download(source: src.Id, track: audio.Index, runtime: Double(full?.RunTimeTicks ?? 0) / 10_000_000, progress: progress)
        defer { try? FileManager.default.removeItem(at: file) }
        guard let data = try? Data(contentsOf: file, options: .mappedIfSafe), let sound = WaveSound(data), sound.seconds > 1 else {
            throw Stop(text: "The media server sent no usable sound.")
        }
        let words = try await SoundListener.all(sound, locale: locale, names: names) { line in Task { @MainActor in progress(line) } }
        try Task.checkCancellation()
        let cues = CreatedSubtitle.cues(CreatedSubtitle.lines(words))
        guard !cues.isEmpty else { throw Stop(text: "No speech was found in the sound.") }
        return .init(cues: cues, from: from)
    }

    /// Only the sound, into a temporary file (removed after listening).
    private func download(source: String, track: Int, runtime: Double, progress: @escaping @MainActor (String) -> Void) async throws -> URL {
        guard let u = SoundFile.address(server: files.emby.server, itemId: files.item.id, sourceId: source, track: track, play: UUID().uuidString)
        else { throw Stop(text: "Bad address.") }
        SoundFile.removeLeftovers()
        var r = URLRequest(url: u, timeoutInterval: 180)   // no byte for 3 minutes: give up
        files.emby.authorize(&r)
        let t0 = Date(), out = SoundFile.newFile()
        do {
            let status = try await SoundFile.load(r, to: out, session: Net.session) { n in
                Task { @MainActor in progress(SoundFile.loading(n, runtime: runtime)) }
            }
            DebugLog.write("create subtitles: sound HTTP \(status) in \(Int(Date().timeIntervalSince(t0))) s")
            guard status == 200 else { throw Stop(text: "The media server couldn't send the sound.") }
            return out
        } catch let s as Stop { throw s } catch {
            if Task.isCancelled { throw CancellationError() }
            DebugLog.write("create subtitles: sound not loaded (\((error as NSError).code))")
            throw Stop(text: "Couldn't load the sound from the media server.")
        }
    }

    /// Bazarr looks at the folder again, or it goes on calling the new languages missing. Runs on its own after Save.
    private func tellBazarr() {
        guard BazarrConnection.shared.configured else { return }
        let (item, emby) = (files.item, files.emby)
        Task { @MainActor in
            guard let t = await BazarrStore.shared.match(item, emby: emby).target else { return }
            let err = await BazarrConnection.shared.run(BazarrAPI.titleAction(t, .scanDisk), .scanDisk)
            DebugLog.write("create subtitles: Bazarr scanned, \(err == nil ? "ok" : "failed")")
            if err == nil { NotificationCenter.default.post(name: .coveBazarrScanned, object: item.id) }
        }
    }

    func save(_ plan: RepairPlan) async -> String? {
        let heard = CreateKeepHeard.isOn() ? plan.heardText : nil   // the tick as it was when Save was clicked
        let (err, fresh) = await files.uploadReplacing(oldPath: nil, language: language, forced: false, hi: false, text: plan.text)
        if let err { return err }
        CreateDrafts.all[draftKey] = nil
        defer { tellBazarr() }
        DebugLog.write("create subtitles: saved, listed \(fresh != nil)")
        var what = CreateLanguage.name(language) + " subtitle"
        if let heard {
            let name = CreateLanguage.name(plan.heardLanguage)
            let (e, _) = await files.uploadReplacing(oldPath: nil, language: plan.heardLanguage, forced: false, hi: false, text: heard)
            if let e {   // the first file is safe: a failed job would invite saving it twice
                DebugLog.write("create subtitles: \(name) not saved")
                files.emby.toast = Emby.Toast(text: "\(what) created, but the \(name) one wasn't saved: \(e)", icon: "exclamationmark.triangle.fill")
                return nil
            }
            what = "\(CreateLanguage.name(language)) and \(name) subtitles"
        }
        files.emby.toast = Emby.Toast(text: "\(what) created for \u{201C}\(files.item.Name)\u{201D}", icon: "checkmark.circle.fill")
        return nil
    }

    func cancelled() async {}   // nothing on the server changed before Save
    func discard() {}

    func openReview() {
        let (i, e, c) = (files.item, files.emby, files.onChange)
        if BazarrConnection.shared.configured { BazarrWindow.open(i, emby: e, onChange: c) } else { SubtitleFilesWindow.open(i, emby: e, onChange: c) }
    }
}

// MARK: - Views

struct CreateSubtitlesSection: View {
    @ObservedObject var files: ServerSubtitleFilesModel
    @ObservedObject var queue = RepairQueue.shared

    var body: some View {
        if files.loaded, files.loadError == nil {
            VStack(alignment: .leading, spacing: Glass3DTokens.Space.s) {
                Text("CREATE SUBTITLES")
                    .cvFont(11, weight: .semibold).kerning(Glass3DTokens.DetailText.chipKerning * 2)
                    .foregroundColor(Glass3DTokens.Grey.secondary)
                VStack(alignment: .leading, spacing: Glass3DTokens.Space.s) { content }
                    .itemAdminCard()
                    .focusEffectDisabled()
            }
        }
    }

    @ViewBuilder private var content: some View {
        if let block = ServerRepairAPI.block(isJellyfin: files.emby.isJellyfin, isAdmin: files.isAdmin, codec: "srt", path: "") {
            Text(block.hint).cvFont(12).foregroundColor(Glass3DTokens.Grey.secondary)
        } else {
            switch files.createJob?.state {
            case nil: CreateSubtitlesForm(files: files)
            case .ready(let plan)?: CreateSubtitlesPreview(files: files, plan: plan)
            case .failed(let m)?: ending(m, color: Glass3DTokens.Status.warning, again: CreateAgain.all[files.createKey])
            case .finished(let m)?: ending(m, color: Glass3DTokens.Grey.secondary)
            case let state?: working(state)
            }
        }
    }

    private func ending(_ text: String, color: Color, again: CreateAgain.Try? = nil) -> some View {
        HStack(spacing: Glass3DTokens.Space.s) {
            Text(text).cvFont(12).foregroundColor(color).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: Glass3DTokens.Space.s)
            if let again {
                Button(again.smallest ? "Use the smaller model" : "Try again") { files.createAgain(again) }.buttonStyle(GlassButtonStyle(.secondary))
            }
            Button("Close") { files.closeCreate() }.buttonStyle(GlassButtonStyle(.secondary))
        }
    }

    @ViewBuilder private func working(_ state: RepairJob.State) -> some View {
        HStack(spacing: Glass3DTokens.Space.s) {
            Spinner().controlSize(.small)
            Text(ServerSubtitleRepairPanel.line(state)).cvFont(12).foregroundColor(Glass3DTokens.Grey.secondary)
            Spacer(minLength: Glass3DTokens.Space.s)
            Button("Cancel") { files.closeCreate() }.buttonStyle(GlassButtonStyle(.secondary))
        }
        if let id = files.createJob?.id { RepairProgressBar(jobId: id) }
        Text("You can close this window. Cove tells you when it's ready.").cvFont(11).foregroundColor(Glass3DTokens.Grey.tertiary)
    }
}

private struct CreateSubtitlesForm: View {
    @ObservedObject var files: ServerSubtitleFilesModel
    @AppStorage("subLang") private var subLang = "english"
    @AppStorage(CreateLanguage.key) private var saved = ""
    @State private var picked: CreateSource?

    private var options: [(CreateSource, String)] { CreateSource.options(files: files.files, embedded: files.embedded) }
    private var source: CreateSource {
        if let picked, options.contains(where: { $0.0 == picked }) { return picked }
        return options.first?.0 ?? .sound
    }
    private var language: String { CreateLanguage.start(saved: saved, subLang: subLang) }

    /// Why it can't start, and whether Settings helps.
    private var problem: String? {
        if source == .sound, !SoundFile.supported { return "Listening to the sound needs macOS 26 or newer." }
        if source != .sound, language == "en" { return "That subtitle is already English." }
        if language != "en", !GeminiKey.isSet { return "Translating needs a Gemini key." }
        return nil
    }

    var body: some View {
        Text("A new subtitle from an English one, or from the sound when there is none. Gemini translates it; names stay as they are. You see it before it's saved.")
            .cvFont(12).foregroundColor(Glass3DTokens.Grey.secondary).fixedSize(horizontal: false, vertical: true)
        HStack(spacing: Glass3DTokens.Space.s) {
            Text("From").cvFont(12)
            GlassPicker(selection: Binding(get: { source }, set: { picked = $0 }), options: options)
            Text("to").cvFont(12)
            GlassPicker(selection: Binding(get: { language }, set: { saved = $0 }), options: CreateLanguage.all)
            Spacer(minLength: Glass3DTokens.Space.s)
            Button("Create\u{2026}") { files.startCreate(from: source, to: language) }
                .buttonStyle(GlassButtonStyle(.primary)).disabled(problem != nil)
        }
        if let problem {
            HStack(spacing: Glass3DTokens.Space.s) {
                Text(problem).cvFont(11).foregroundColor(Glass3DTokens.Status.warning)
                if problem.contains("Gemini") {
                    Button("Open Settings") { SettingsLink.open("gemini") }.buttonStyle(GlassButtonStyle(.secondary))
                }
            }
        }
    }
}

/// Every line with its time; the original in grey above it. Nothing is on the server yet.
private struct CreateSubtitlesPreview: View {
    @AppStorage(CreateKeepHeard.name) private var keepHeard = true
    @ObservedObject var files: ServerSubtitleFilesModel
    let plan: RepairPlan

    var body: some View {
        Text(plan.method).cvFont(11, weight: .semibold).foregroundColor(Glass3DTokens.Grey.secondary)
        Text(plan.summary).cvFont(12).fixedSize(horizontal: false, vertical: true)
        ScrollView {
            LazyVStack(alignment: .leading, spacing: Glass3DTokens.Space.s) {
                ForEach(plan.preview) { CreatedLineRow(line: $0) }
            }
            .padding(Glass3DTokens.Space.s)
        }
        .frame(minHeight: Glass3DTokens.Space.xxl * 3, maxHeight: Glass3DTokens.Space.xxl * 12)
        if plan.heardText != nil {
            Toggle(isOn: $keepHeard) {
                Text("Also save the \(CreateLanguage.name(plan.heardLanguage)) subtitle").cvFont(12)
            }
            .toggleStyle(.checkbox)
            .help("Saves the grey lines as their own file, so another language doesn't need the sound again")
        }
        HStack(spacing: Glass3DTokens.Space.s) {
            Text("Saved as a new file next to the video, with a first line that says it was made with AI.")
                .cvFont(11).foregroundColor(Glass3DTokens.Grey.tertiary).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: Glass3DTokens.Space.s)
            Button("Cancel") { files.closeCreate() }.buttonStyle(GlassButtonStyle(.secondary))
            Button("Save") { if let j = files.createJob { RepairQueue.shared.save(j.id) } }.buttonStyle(GlassButtonStyle(.primary))
        }
    }
}

private struct CreatedLineRow: View {
    let line: RepairPreviewLine
    var body: some View {
        HStack(alignment: .top, spacing: Glass3DTokens.Space.m) {
            Text(line.time).cvFont(10).foregroundColor(Glass3DTokens.Grey.tertiary).monospacedDigit()
            VStack(alignment: .leading, spacing: 1) {
                if !line.before.isEmpty { Text(line.before).cvFont(11).foregroundColor(Glass3DTokens.Grey.secondary) }
                Text(line.after).cvFont(12)
            }
            .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
    }
}
