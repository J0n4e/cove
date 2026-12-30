import AppKit
import Combine
import SwiftUI

// Server Repair (beta 13): Repair… on a server file in "Other files on the server" / "Subtitle files", for films
// Bazarr doesn't know. Same pipeline as Bazarr's Repair (Gemini / word list, preview with ticks, progress bar,
// method label, local backup + Undo) — the text comes from the server's subtitle stream and Save uploads to
// JELLYFIN (POST /Videos/{id}/Subtitles), then deletes the old file only after the new one is listed. Requests and
// rules: Admin/ServerSubtitleRepairAPI.swift. Emby: no upload endpoint → hidden with "Needs Jellyfin".

@MainActor
extension ServerSubtitleFilesModel {
    nonisolated static func jobSubtitleId(_ f: ServerSubtitleFile) -> String { "server|" + f.path }

    func repairBlock(_ f: ServerSubtitleFile) -> ServerRepairAPI.Block? {
        ServerRepairAPI.block(isJellyfin: emby.isJellyfin, isAdmin: isAdmin, codec: f.codec, path: f.path, external: f.external)
    }

    func repairJob(_ f: ServerSubtitleFile) -> RepairJob? {
        RepairQueue.shared.job(key: RepairJob.key(server: emby.server, itemId: item.id, subtitleId: Self.jobSubtitleId(f)))
    }

    /// Admin flag, backups, and a running / ready server repair opened again.
    func loadServerRepairState() async {
        if isAdmin == nil {
            if let a = ProfileModel.shared.admin { isAdmin = a } else {
                let (d, st) = await emby.adminCall("GET", "/Users/\(emby.userId)")
                isAdmin = st == 200 && d.flatMap(StatsDecode.isAdministrator) == true
            }
        }
        loadServerBackups()
        if repairOpen == nil, let f = files.first(where: { repairJob($0) != nil }) { repairOpen = f.index }
    }

    func loadServerBackups() {
        backups = RepairBackupStore.shared.forItem(server: emby.server, itemId: item.id).filter { $0.viaServer == true }
    }

    func startServerRepair(_ f: ServerSubtitleFile) {
        guard repairBlock(f) == nil else { return }
        rowError[f.index] = nil
        let w = ServerSubtitleRepairWork(files: self, file: f)
        RepairQueue.shared.enqueue(server: emby.server, itemId: item.id, itemName: item.Name,
                                   subtitleId: Self.jobSubtitleId(f), work: w)
    }

    func cancelServerRepair(_ f: ServerSubtitleFile) {
        if let j = repairJob(f) {
            if j.isRunning || j.isReady { RepairQueue.shared.cancel(j.id) } else { RepairQueue.shared.dismiss(j.id) }
        }
        if repairOpen == f.index { repairOpen = nil }
    }

    /// The text of a server subtitle as SRT (the server converts ASS / SSA / VTT), never a lossy UTF-8 read.
    func serverText(index: Int, timeout: TimeInterval = 120) async -> Result<RepairEncoding.Decoded, SubtitleRepairModel.RepairFailure> {
        // The item's own version, as the list was read from (SubtitleFilesAPI.ownStreams)
        let sources = await emby.full(item.id)?.MediaSources ?? []
        guard let src = sources.first(where: { $0.Id == item.id }) ?? sources.first else { return .failure(.message("The media server didn't answer.")) }
        guard let u = URL(string: Emby.subtitleStreamPath(server: emby.server, itemId: item.id, sourceId: src.Id, index: index, upTo: nil))
        else { return .failure(.message("Bad address.")) }
        var r = URLRequest(url: u, timeoutInterval: timeout)
        emby.authorize(&r)
        r.cachePolicy = .reloadIgnoringLocalCacheData
        do {
            let (d, resp) = try await Net.session.data(for: r)
            guard (resp as? HTTPURLResponse)?.statusCode == 200 else { return .failure(.message("The media server couldn't send the subtitle.")) }
            return .success(RepairEncoding.decode(d))
        } catch {
            return .failure(.message("Couldn't read the subtitle from the media server."))
        }
    }

    /// Upload, rescan, wait (≤ 30 s) for the NEW file, then delete `oldPath` — only when the upload succeeded and
    /// the new file is listed. Returns (error, new file).
    /// `uploaded`: runs once the new file is listed (or not), BEFORE the page reload, so the backup already
    /// names the new file and the method when the windows read it again.
    func uploadReplacing(oldPath: String?, language: String?, forced: Bool, hi: Bool, text: String,
                         uploaded: (ServerSubtitleFile?) -> Void = { _ in }) async -> (String?, ServerSubtitleFile?) {
        await load()
        let before = files
        if let err = await ItemAdminService.send(ServerRepairAPI.upload(itemId: item.id, language: language, forced: forced, hi: hi, text: text,
                                                                        existing: before.map(\.path)),
                                                 emby: emby, action: "upload the subtitle", timeout: 120) {
            DebugLog.write(ServerRepairAPI.logLine(ServerRepairAPI.steps(uploadOK: false, oldPath: oldPath ?? "", before: before, after: before)))
            return (err, nil)
        }
        var fresh: ServerSubtitleFile?
        for _ in 0..<5 {
            _ = await ItemAdminService.scanSubtitles(item, emby: emby, quietSeconds: 4, maxSeconds: 20)
            await load()
            fresh = ServerRepairAPI.newFile(before: before, after: files)
            if fresh != nil { break }
        }
        let steps = ServerRepairAPI.steps(uploadOK: true, oldPath: oldPath ?? "", before: before, after: files)
        DebugLog.write(ServerRepairAPI.logLine(steps))
        uploaded(fresh)
        if let old = oldPath, let i = ServerRepairAPI.indexToDelete(uploadOK: true, oldPath: old, before: before, after: files) {
            for p in PlayerModel.live.allObjects
            where SubtitleFilesAPI.mustSwitchOff(playingItem: p.currentRequest?.item.id, playingSub: p.sub, itemId: item.id, index: i) {
                await p.setSub(emby, nil)
            }
            if let err = await ItemAdminService.send(SubtitleFilesAPI.delete(itemId: item.id, index: i), emby: emby, action: "delete the old subtitle") {
                return ("Saved, but the old file couldn't be deleted: " + err, fresh)
            }
            _ = await ItemAdminService.scanSubtitles(item, emby: emby, quietSeconds: 6)
            await load()
        }
        onChange()   // page + player reload; other Macs compare their saved copy (SubtitleFreshness)
        return (nil, fresh)
    }

    /// Undo: the original goes back to the server, then the repaired file is deleted (once the original is listed).
    func undoServer(_ b: RepairBackup) {
        guard busyBackup == nil else { return }
        busyBackup = b.key; backupError[b.key] = nil
        Task { @MainActor in
            defer { busyBackup = nil }
            let (err, _) = await uploadReplacing(oldPath: b.serverPath, language: b.code2, forced: b.forced, hi: b.hi, text: b.text)
            if let err { backupError[b.key] = err; return }
            RepairBackupStore.shared.delete(b.key)
            loadServerBackups()
            emby.toast = Emby.Toast(text: "Original subtitle restored for \u{201C}\(item.Name)\u{201D}", icon: "checkmark.circle.fill")
        }
    }
}

/// One queued server repair (RepairQueue): keeps running when the window closes.
@MainActor
final class ServerSubtitleRepairWork: RepairWork {
    let files: ServerSubtitleFilesModel
    let file: ServerSubtitleFile
    private var createdBackup: String?
    /// The choice when Repair was clicked
    private let useAI = GeminiChoice.active

    init(files: ServerSubtitleFilesModel, file: ServerSubtitleFile) {
        self.files = files; self.file = file
        RepairAnnouncer.shared.emby = files.emby
    }

    private var backupKey: String {
        RepairBackupStore.key(server: files.emby.server, itemId: files.item.id, code2: ServerRepairAPI.language3(file.language),
                              forced: file.forced, hi: file.hi)
    }
    private var romanian: Bool { Romanian.isRomanian(code2: file.language ?? "", code3: ServerRepairAPI.language3(file.language)) }

    func run(progress: @escaping @MainActor (String) -> Void) async -> RepairOutcome {
        progress("Reading the subtitle from the server\u{2026}")
        let read = await files.serverText(index: file.index)
        guard case .success(let decoded) = read else {
            if case .failure(.message(let m)) = read { return .failed(m) }
            return .failed("Couldn't read the subtitle.")
        }
        if case .stop(let m) = RepairGuard.afterRead(decoded.text) { return .failed(m) }
        guard let cues = RepairSRT.parse(decoded.text) else { return .failed("This doesn't look like a text subtitle.") }
        let b = RepairBackup(server: files.emby.server, itemId: files.item.id, itemName: files.item.Name,
                             code2: ServerRepairAPI.language3(file.language), forced: file.forced, hi: file.hi,
                             fileName: file.fileName, created: Date(), text: decoded.text, method: nil, viaServer: true, serverPath: file.path)
        if RepairBackupStore.shared.saveIfNew(b) { createdBackup = b.key }
        files.loadServerBackups()
        let plan: RepairPlan
        if romanian {
            progress(useAI ? "Gemini is adding diacritics\u{2026}" : "Adding diacritics\u{2026}")
            guard let p = await SubtitleRepairModel.plan(decoded.text, convertedFrom: decoded.legacyEncoding, useAI: useAI, progress: progress) else {
                dropOwnBackup(); return .failed("This doesn't look like a text subtitle.")
            }
            plan = p
        } else {
            plan = Self.encodingPlan(cues, convertedFrom: decoded.legacyEncoding)
        }
        if Task.isCancelled { return .finished(nil) }
        if plan.preview.isEmpty && plan.convertedFrom == nil && plan.autoFixes == 0 {
            dropOwnBackup()
            return .finished("Nothing to fix: " + plan.summary + ".")
        }
        return .ready(plan)
    }

    /// Other languages: only the automatic fixes (broken characters, UTF-8); no word changes.
    nonisolated static func encodingPlan(_ cues: [RepairCue], convertedFrom: String?) -> RepairPlan {
        let enc = RepairEncoding.repair(cues)
        var p = RepairPlan(text: RepairSRT.serialize(enc.cues),
                           summary: enc.brokenLines > 0 ? "\(enc.brokenLines) broken line\(enc.brokenLines == 1 ? "" : "s") fixed" : "No broken characters found",
                           preview: RepairPipeline.changes(cues, enc.cues), method: "Automatic fixes (broken characters, UTF-8)",
                           base: enc.cues, fixed: enc.cues)
        p.baseline = RepairSRT.serialize(cues)
        p.convertedFrom = convertedFrom
        p.autoFixes = enc.brokenLines + enc.cedillas
        if let note = RepairPipeline.encodingNote(convertedFrom) { p.summary = note + ". " + p.summary }
        return p
    }

    func save(_ plan: RepairPlan) async -> String? {
        if let problem = RepairGuard.saveProblem(original: plan.baseline, new: plan.text) {
            DebugLog.write("server repair: save refused (damaged text)")
            return problem
        }
        let key = backupKey, method = plan.kind
        // Method + new file noted as soon as the upload is in (before the old file is deleted and the page reloads)
        let (err, fresh) = await files.uploadReplacing(oldPath: file.path, language: file.language, forced: file.forced,
                                                       hi: file.hi, text: plan.text) { new in
            RepairBackupStore.shared.setServerResult(key, path: new?.path, method: method)
            DebugLog.write("server repair: backup notes \(RepairMethod.label(method))")
        }
        if let err, fresh == nil { return err }
        createdBackup = nil
        files.loadServerBackups()
        files.repairOpen = nil
        files.emby.toast = Emby.Toast(text: err ?? "Subtitle repaired for \u{201C}\(files.item.Name)\u{201D}", icon: "checkmark.circle.fill")
        return nil
    }

    func cancelled() async { dropOwnBackup() }   // nothing on the server changed before Save
    func discard() { dropOwnBackup() }

    func openReview() {
        let (i, e, c) = (files.item, files.emby, files.onChange)
        if BazarrConnection.shared.configured { BazarrWindow.open(i, emby: e, onChange: c) } else { SubtitleFilesWindow.open(i, emby: e, onChange: c) }
    }

    private func dropOwnBackup() {
        guard let k = createdBackup else { return }
        RepairBackupStore.shared.delete(k)
        createdBackup = nil
        files.loadServerBackups()
    }
}

// MARK: - Views

/// Repair… on a server file row, or the one short reason it isn't offered.
struct ServerRepairButton: View {
    @ObservedObject var files: ServerSubtitleFilesModel
    @ObservedObject var queue = RepairQueue.shared
    let file: ServerSubtitleFile

    var body: some View {
        if let block = files.repairBlock(file) {
            if files.isAdmin != nil || block == .emby {
                Text(block.hint).cvFont(11).foregroundColor(Glass3DTokens.Grey.tertiary).lineLimit(1)
                    .help(block == .emby ? "Emby has no way to upload a subtitle: repair it through Bazarr" : block.hint)
            }
        } else {
            HStack(spacing: Glass3DTokens.Space.xs) {
                if let j = files.repairJob(file), j.isRunning, files.repairOpen != file.index { RepairProgressRing(jobId: j.id) }
                Button("Repair\u{2026}") { files.repairOpen = files.repairOpen == file.index ? nil : file.index }
                    .buttonStyle(GlassButtonStyle(.secondary))
                    .help("Repair this subtitle and save it back to the Jellyfin server (a backup stays on this Mac)")
            }
        }
    }
}

/// The panel under a server file: Repair → progress → preview → Save (as Bazarr's Repair panel).
struct ServerSubtitleRepairPanel: View {
    @ObservedObject var files: ServerSubtitleFilesModel
    @ObservedObject var queue = RepairQueue.shared
    @AppStorage(GeminiChoice.name) private var useAI = true
    let file: ServerSubtitleFile

    private var romanian: Bool { Romanian.isRomanian(code2: file.language ?? "", code3: ServerRepairAPI.language3(file.language)) }

    var body: some View {
        let job = files.repairJob(file)
        VStack(alignment: .leading, spacing: Glass3DTokens.Space.s) {
            switch job?.state {
            case nil:
                Text(useAI && GeminiKey.isSet ? RepairPipeline.methodAI : RepairPipeline.methodList)
                    .cvFont(11, weight: .semibold).foregroundColor(Glass3DTokens.Grey.secondary)
                Text("Reads this file from the server, fixes broken characters (and Romanian diacritics), then shows the changes. Save uploads the repaired file to Jellyfin as .srt and removes this one; a backup stays on this Mac for Undo.")
                    .cvFont(12).foregroundColor(Glass3DTokens.Grey.secondary).fixedSize(horizontal: false, vertical: true)
                if romanian { RepairAIToggle() }
                HStack {
                    Spacer()
                    Button("Cancel") { files.repairOpen = nil }.buttonStyle(GlassButtonStyle(.secondary))
                    Button("Repair") { files.startServerRepair(file) }.buttonStyle(GlassButtonStyle(.primary))
                }
            case .waiting?, .working?, .saving?:
                HStack(spacing: Glass3DTokens.Space.s) {
                    Spinner().controlSize(.small)
                    Text(Self.line(job?.state)).cvFont(12).foregroundColor(Glass3DTokens.Grey.secondary)
                    Spacer()
                    Button("Cancel") { files.cancelServerRepair(file) }.buttonStyle(GlassButtonStyle(.secondary))
                }
                if let id = job?.id { RepairProgressBar(jobId: id) }
            case .ready(let plan)?:
                RepairPlanPreview(jobId: job?.id, plan: plan, onCancel: { files.cancelServerRepair(file) },
                                  onSave: { if let id = job?.id { RepairQueue.shared.save(id) } })
            case .finished(let line)?:
                Text(line).cvFont(12).foregroundColor(Glass3DTokens.Grey.secondary).fixedSize(horizontal: false, vertical: true)
                HStack { Spacer(); Button("Close") { files.cancelServerRepair(file) }.buttonStyle(GlassButtonStyle(.secondary)) }
            case .failed(let m)?:
                Text(m).cvFont(12).foregroundColor(Glass3DTokens.Status.warning).fixedSize(horizontal: false, vertical: true)
                HStack { Spacer(); Button("Close") { files.cancelServerRepair(file) }.buttonStyle(GlassButtonStyle(.secondary)) }
            }
        }
        .focusEffectDisabled()
        // (a window opened again has its own model: the work closes only the one it started from)
        .onReceive(RepairQueue.shared.saved) { key in
            if key == RepairJob.key(server: files.emby.server, itemId: files.item.id,
                                    subtitleId: ServerSubtitleFilesModel.jobSubtitleId(file)) { files.repairOpen = nil }
        }
    }

    static func line(_ s: RepairJob.State?) -> String {
        switch s {
        case .waiting?: return "Waiting for the other repairs to finish\u{2026}"
        case .working(let l)?: return l
        case .saving?: return "Saving to the server\u{2026}"
        default: return ""
        }
    }
}

/// Server Repair backups for this title: Undo (re-upload the original) / delete the backup.
struct ServerSubtitleRepairBackupsSection: View {
    @ObservedObject var files: ServerSubtitleFilesModel
    @State private var confirmDelete: String?

    var body: some View {
        if !files.backups.isEmpty {
            VStack(alignment: .leading, spacing: Glass3DTokens.Space.s) {
                Text("\(files.backups.count) backup\(files.backups.count == 1 ? "" : "s") waiting (server repair)")
                    .cvFont(12, weight: .semibold).foregroundColor(Glass3DTokens.Status.warning)
                ForEach(files.backups, id: \.key) { b in
                    HStack(spacing: Glass3DTokens.Space.s) {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(RepairMethod.badge(b.method, unsaved: RepairQueue.shared.unsaved(server: files.emby.server, itemId: files.item.id)) + ": " + (SubtitleFilesAPI.languageName(b.code2) ?? b.code2.uppercased())).cvFont(12)
                            Text(b.fileName + " \u{00B7} " + b.created.formatted(date: .abbreviated, time: .shortened))
                                .cvFont(11).foregroundColor(Glass3DTokens.Grey.secondary).lineLimit(1).truncationMode(.middle)
                        }
                        Spacer(minLength: Glass3DTokens.Space.s)
                        if files.busyBackup == b.key { Spinner().controlSize(.small) }
                        Button("Undo") { files.undoServer(b) }.help("Put the original subtitle back on the Jellyfin server")
                        if confirmDelete == b.key {
                            Button("Delete backup") {
                                RepairBackupStore.shared.delete(b.key); confirmDelete = nil; files.loadServerBackups()
                            }.buttonStyle(GlassButtonStyle(.destructive))
                        } else {
                            Button("Repair looks good \u{2014} delete backup") { confirmDelete = b.key }
                        }
                    }
                    .buttonStyle(GlassButtonStyle(.secondary))
                    .disabled(files.busyBackup != nil)
                    if let e = files.backupError[b.key] {
                        Text(e).cvFont(11).foregroundColor(Glass3DTokens.Status.warning).fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            .itemAdminCard()
            .focusEffectDisabled()
        }
    }
}
