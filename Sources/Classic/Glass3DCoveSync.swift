import SwiftUI

// Sync… with Cove: compares the subtitle's times with another text subtitle of the same video (SubtitleTiming.swift),
// shows the result, and saves only on Save. Used by Bazarr's files (saved through Bazarr) and by the server's own files
// (Jellyfin). The original stays on this Mac for Undo (RepairBackupStore).

@MainActor
final class CoveSyncModel: ObservableObject {
    struct Plan: Equatable, Sendable {
        var text: String
        var original: String
        var summary: String
        var match: String
        var otherCut: Bool
        var lines: [SubtitleTimingText.Line]
    }
    enum Phase: Equatable, Sendable { case choose, working(String), ready(Plan), message(String), saving }

    typealias Read = @MainActor () async -> Result<RepairEncoding.Decoded, SubtitleRepairModel.RepairFailure>

    @Published var phase: Phase = .choose
    @Published var references: [MStream] = []
    @Published var reference = -1
    @Published var loaded = false
    @Published var error: String?

    let files: ServerSubtitleFilesModel
    /// The server's track of the subtitle being synced
    private let own: @MainActor ([MStream]) -> Int?
    private let read: Read
    private let store: @MainActor (Plan) async -> String?
    private let close: @MainActor () -> Void
    private var task: Task<Void, Never>?

    init(files: ServerSubtitleFilesModel, own: @escaping @MainActor ([MStream]) -> Int?, read: @escaping Read,
         store: @escaping @MainActor (Plan) async -> String?, close: @escaping @MainActor () -> Void) {
        self.files = files; self.own = own; self.read = read; self.store = store; self.close = close
    }

    var isSaving: Bool { phase == .saving }

    func loadReferences() async {
        let sources = await files.emby.full(files.item.id)?.MediaSources ?? []
        let streams = (sources.first { $0.Id == files.item.id } ?? sources.first)?.MediaStreams ?? []
        references = SubtitleTimingText.references(streams, own: own(streams))
        reference = references.first?.Index ?? -1
        loaded = true
    }

    func compare() {
        guard let ref = references.first(where: { $0.Index == reference }) else { return }
        error = nil
        phase = .working("Reading the subtitle\u{2026}")
        task = Task { @MainActor in
            let mine = await read()
            if Task.isCancelled { return }
            guard case .success(let a) = mine else { phase = .message(Self.reason(mine)); return }
            if case .stop(let m) = RepairGuard.afterRead(a.text) { phase = .message(m); return }
            phase = .working(ref.IsExternal == true ? "Reading the reference\u{2026}"
                : "The server is reading the reference out of the video. The first time this can take a few minutes for a big film.")
            let other = await files.serverText(index: ref.Index, timeout: 900)
            if Task.isCancelled { return }
            guard case .success(let b) = other else { phase = .message(Self.reason(other)); return }
            phase = .working("Comparing the times\u{2026}")
            let (mineText, refText) = (a.text, b.text)
            let result = await Task.detached(priority: .userInitiated) { Self.plan(mineText, reference: refText) }.value
            if Task.isCancelled { return }
            phase = result
        }
    }

    func save() {
        guard case .ready(let plan) = phase else { return }
        phase = .saving; error = nil
        // Not cancelled when the window closes: the upload is finished
        Task { @MainActor in
            if let err = await store(plan) { error = err; phase = .ready(plan) } else { close() }
        }
    }

    func cancel() {
        guard !isSaving else { return }
        task?.cancel(); close()
    }

    private static func reason(_ r: Result<RepairEncoding.Decoded, SubtitleRepairModel.RepairFailure>) -> String {
        if case .failure(.message(let m)) = r { return m }
        return "Couldn't read the subtitle."
    }

    nonisolated static func plan(_ text: String, reference: String) -> Phase {
        guard let cues = RepairSRT.parse(text) else { return .message("This doesn't look like a text subtitle.") }
        guard let ref = RepairSRT.parse(reference) else { return .message("The server sent no text for the reference.") }
        switch SubtitleTiming.compare(cues, with: ref) {
        case .alreadyInSync(let share):
            DebugLog.write("sync: in sync already, \(Int(share * 100)) % together")
            return .message("Nothing to do: the times already match this reference.")
        case .noMatch:
            DebugLog.write("sync: no match, \(cues.count) against \(ref.count) lines")
            return .message("The two subtitles don't fit together. Try another reference, or let Bazarr compare with the sound.")
        case .fit(let f):
            DebugLog.write(String(format: "sync: rate %.5f shift %.2f s, together %.0f -> %.0f %%, other cut %@",
                                  f.rate, f.shift, f.before * 100, f.after * 100, f.otherCut ? "yes" : "no"))
            let new = SubtitleTiming.apply(f, to: cues), s = SubtitleTiming.starts(cues)
            return .ready(Plan(text: RepairSRT.serialize(new), original: text,
                               summary: SubtitleTimingText.summary(f, first: s.first ?? 0, last: s.last ?? 0),
                               match: SubtitleTimingText.match(f), otherCut: f.otherCut,
                               lines: SubtitleTimingText.samples(old: cues, new: new, reference: ref)))
        }
    }
}

struct CoveSyncPanel: View {
    @ObservedObject var sync: CoveSyncModel

    var body: some View {
        VStack(alignment: .leading, spacing: Glass3DTokens.Space.s) {
            switch sync.phase {
            case .choose: choose
            case .working(let line): progress(line, cancel: true)
            case .saving: progress("Saving\u{2026}", cancel: false)
            case .message(let m):
                Text(m).cvFont(12).foregroundColor(Glass3DTokens.Grey.secondary).fixedSize(horizontal: false, vertical: true)
                HStack {
                    Spacer()
                    Button("Back") { sync.phase = .choose }.buttonStyle(GlassButtonStyle(.secondary))
                    Button("Close") { sync.cancel() }.buttonStyle(GlassButtonStyle(.secondary))
                }
            case .ready(let plan): review(plan)
            }
        }
        .focusEffectDisabled()
        .keepsWindowOpen(sync.phase != .choose)
    }

    @ViewBuilder private var choose: some View {
        if !sync.loaded {
            Spinner().controlSize(.small)
        } else if sync.references.isEmpty {
            Text("This video has no other text subtitle to compare with. Bazarr can compare with the sound instead.")
                .cvFont(12).foregroundColor(Glass3DTokens.Grey.secondary).fixedSize(horizontal: false, vertical: true)
        } else {
            HStack(spacing: Glass3DTokens.Space.s) {
                Text("Compare with").cvFont(12).foregroundColor(Glass3DTokens.Grey.secondary)
                GlassPicker(selection: $sync.reference, options: sync.references.map { ($0.Index, SubtitleTimingText.label($0)) }, maxWidth: 360)
            }
            Text("Pick a subtitle that is timed right; the language doesn't matter. You see the result before anything is saved.")
                .cvFont(11).foregroundColor(Glass3DTokens.Grey.tertiary).fixedSize(horizontal: false, vertical: true)
        }
        HStack {
            Spacer()
            Button("Cancel") { sync.cancel() }.buttonStyle(GlassButtonStyle(.secondary))
            Button("Compare") { sync.compare() }.buttonStyle(GlassButtonStyle(.primary)).disabled(sync.references.isEmpty)
        }
    }

    private func progress(_ line: String, cancel: Bool) -> some View {
        HStack(spacing: Glass3DTokens.Space.s) {
            Spinner().controlSize(.small)
            Text(line).cvFont(12).foregroundColor(Glass3DTokens.Grey.secondary).fixedSize(horizontal: false, vertical: true)
            Spacer()
            if cancel { Button("Cancel") { sync.cancel() }.buttonStyle(GlassButtonStyle(.secondary)) }
        }
    }

    @ViewBuilder private func review(_ plan: CoveSyncModel.Plan) -> some View {
        Text(plan.summary).cvFont(13, weight: .semibold).fixedSize(horizontal: false, vertical: true)
        Text(plan.match).cvFont(12).foregroundColor(Glass3DTokens.Grey.secondary).fixedSize(horizontal: false, vertical: true)
        if plan.otherCut {
            Text("\u{26A0} Parts of the film don't fit. This subtitle is probably for another cut, so some scenes will still be off.")
                .cvFont(12, weight: .semibold).foregroundColor(Glass3DTokens.Status.warning).fixedSize(horizontal: false, vertical: true)
        }
        ForEach(plan.lines) { l in
            VStack(alignment: .leading, spacing: 1) {
                Text("\(l.old) \u{2192} \(l.new)").cvFont(11, weight: .semibold).monospacedDigit()
                Text(l.text).cvFont(12).lineLimit(1).truncationMode(.tail).help(l.text)
                Text(l.reference).cvFont(11).foregroundColor(Glass3DTokens.Grey.tertiary).lineLimit(1).truncationMode(.tail).help(l.reference)
            }
        }
        if let e = sync.error {
            Text(e).cvFont(11).foregroundColor(Glass3DTokens.Status.warning).fixedSize(horizontal: false, vertical: true)
        }
        HStack {
            Text("The original stays on this Mac for Undo.").cvFont(11).foregroundColor(Glass3DTokens.Grey.tertiary)
            Spacer()
            Button("Cancel") { sync.cancel() }.buttonStyle(GlassButtonStyle(.secondary))
            Button(plan.otherCut ? "Save anyway" : "Save") { sync.save() }.buttonStyle(GlassButtonStyle(.primary))
        }
    }
}

// MARK: - The server's own files (Jellyfin)

extension ServerSubtitleFilesModel {
    func toggleSync(_ f: ServerSubtitleFile) {
        if syncOpen == f.index { if coveSync?.isSaving != true { coveSync?.cancel() }; return }
        guard coveSync?.isSaving != true, repairBlock(f) == nil else { return }
        coveSync?.cancel()
        rowError[f.index] = nil
        coveSync = CoveSyncModel(files: self, own: { _ in f.index }, read: { [self] in await self.serverText(index: f.index) },
                                 store: { [self] in await self.saveSynced(f, $0) },
                                 close: { [weak self] in self?.syncOpen = nil; self?.coveSync = nil })
        syncOpen = f.index
        Task { [coveSync] in await coveSync?.loadReferences() }
    }

    private func saveSynced(_ f: ServerSubtitleFile, _ plan: CoveSyncModel.Plan) async -> String? {
        if repairJob(f) != nil { return "A repair of this file isn't finished yet." }
        if let problem = RepairGuard.saveProblem(original: plan.original, new: plan.text) { return problem }
        let lang = ServerRepairAPI.language3(f.language), store = RepairBackupStore.shared
        let b = RepairBackup(server: emby.server, itemId: item.id, itemName: item.Name, code2: lang, forced: f.forced, hi: f.hi,
                             fileName: f.fileName, created: Date(), text: plan.original, method: nil, viaServer: true, serverPath: f.path)
        let created = store.saveIfNew(b)
        guard let kept = store.load(b.key) else { return "The original couldn't be kept on this Mac, so nothing was changed." }
        if kept.serverPath?.lowercased() != f.path.lowercased() {
            return "There is still a backup of another file in this language. Undo or delete that one first."
        }
        let (err, fresh) = await uploadReplacing(oldPath: f.path, language: f.language, forced: f.forced, hi: f.hi, text: plan.text) { new in
            store.setServerResult(b.key, path: new?.path, method: .synced)
        }
        if let err, fresh == nil {
            if created { store.delete(b.key) }
            loadServerBackups()
            return err
        }
        loadServerBackups()
        emby.toast = Emby.Toast(text: err ?? "Subtitle synced for \u{201C}\(item.Name)\u{201D}", icon: "checkmark.circle.fill")
        return nil
    }
}

struct ServerSyncButton: View {
    @ObservedObject var files: ServerSubtitleFilesModel
    let file: ServerSubtitleFile
    var body: some View {
        if files.repairBlock(file) == nil {
            Button("Sync\u{2026}") { files.toggleSync(file) }
                .buttonStyle(GlassButtonStyle(.secondary))
                .disabled(files.busy.contains(file.index))
                .help("Correct the times of this subtitle with another subtitle of the same video")
        }
    }
}

// MARK: - Bazarr's files

extension BazarrWindowModel {
    func startCoveSync(_ s: BazarrSubtitle) {
        coveSync?.cancel()
        syncWithCove = true
        let m = CoveSyncModel(
            files: serverFiles,
            own: { streams in BazarrMatcher.tracks(of: s, in: streams).first?.Index },
            read: { [self] in await SubtitleRepairModel.text(of: s, item: self.item, emby: self.emby) },
            store: { [self] in await self.saveSynced(s, $0) },
            close: { [weak self] in
                self?.coveSync = nil
                if self?.open == .sync(s.id) { self?.open = nil }
            })
        coveSync = m
        Task { @MainActor in
            await m.loadReferences()
            // Nothing to compare with: Bazarr can use the sound
            if m.references.isEmpty, coveSync === m { syncWithCove = false }
        }
    }

    /// The original on this Mac before a sync changes the file. Returns (kept, created now).
    func keepOriginal(_ s: BazarrSubtitle, text: String) -> (kept: Bool, created: Bool) {
        let b = RepairBackup(server: emby.server, itemId: item.id, itemName: item.Name, code2: s.code2, forced: s.forced, hi: s.hi,
                             fileName: s.fileName, created: Date(), text: text)
        let created = RepairBackupStore.shared.saveIfNew(b)
        return (RepairBackupStore.shared.load(b.key) != nil, created)
    }

    func backupKey(_ s: BazarrSubtitle) -> String {
        RepairBackupStore.key(server: emby.server, itemId: item.id, code2: s.code2, forced: s.forced, hi: s.hi)
    }

    private func saveSynced(_ s: BazarrSubtitle, _ plan: CoveSyncModel.Plan) async -> String? {
        guard let t = target else { return "Bazarr doesn't know this title." }
        if repair.job(for: s) != nil { return "A repair of this file isn't finished yet." }
        // The upload would write a second file next to this one
        if !SubtitleLanguageCode.named(s, mediaPath: mediaPath) {
            return "This file has no language in its name. Click Add .\(s.code2) first, then sync the new file."
        }
        if let problem = RepairGuard.saveProblem(original: plan.original, new: plan.text) { return problem }
        let o = keepOriginal(s, text: plan.original)
        guard o.kept else { return "The original couldn't be kept on this Mac, so nothing was changed." }
        busy.insert(s.id)
        defer { busy.remove(s.id) }
        if let err = await SubtitleRepairModel.upload(t, code2: s.code2, forced: s.forced, hi: s.hi, text: plan.text) {
            // Bazarr may still have written it when only the wait ran out: keep the backup then
            if o.created, case .success(let now) = await SubtitleRepairModel.text(of: s, item: item, emby: emby), now.text == plan.original {
                RepairBackupStore.shared.delete(backupKey(s))
            }
            repair.loadBackups()
            return err
        }
        RepairBackupStore.shared.setMethod(backupKey(s), .synced)
        await reloadTitle()
        await BazarrReload.run(item, emby: emby, toast: BazarrReload.message(.sync, name: item.Name), onChange: onChange)
        repair.loadBackups()
        return nil
    }
}
