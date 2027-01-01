import AppKit
import SwiftUI

// "Other subtitle files" (admins, movies and episodes): the external subtitle files the MEDIA SERVER lists for the
// title, each with 🗑 → one confirmation → the server deletes it (SubtitleFilesAPI.swift). Shown in ⋯ → Subtitles
// (Bazarr)… under Bazarr's own list (only the files Bazarr doesn't show), and alone in ⋯ → Subtitles… when Bazarr
// isn't connected. After a delete: a player showing that track switches subtitles off, then the usual reload
// (ItemAdminService.scanSubtitles: server rescan, Cove's saved cues forgotten, page + player reloaded) and a toast.

@MainActor
final class ServerSubtitleFilesModel: ObservableObject {
    let item: Item
    let emby: Emby
    let onChange: () -> Void

    @Published var files: [ServerSubtitleFile] = []
    /// The tracks inside the video (Glass3DEmbeddedSubtitles.swift)
    @Published var embedded: [EmbeddedSubtitle] = []
    /// Bazarr's languages, shown first after the one from Settings
    @Published var languages: [String] = []
    @Published var savingTrack: Int?
    /// Sync… (Glass3DCoveSync.swift)
    @Published var syncOpen: Int?
    @Published var coveSync: CoveSyncModel?
    @Published var confirmTrack: Int?
    @Published var trackError: [Int: String] = [:]
    @Published var loaded = false
    @Published var loadError: String?
    @Published var confirm: Int?
    @Published var busy: Set<Int> = []
    @Published var rowError: [Int: String] = [:]
    /// Server Repair (Glass3DServerSubtitleRepair.swift): the account is an administrator (nil = unknown yet)
    @Published var isAdmin: Bool?
    /// The file whose Repair panel is open
    @Published var repairOpen: Int?
    @Published var backups: [RepairBackup] = []
    @Published var busyBackup: String?
    @Published var backupError: [String: String] = [:]

    init(item: Item, emby: Emby, onChange: @escaping () -> Void) {
        self.item = item; self.emby = emby; self.onChange = onChange
    }

    /// Reads the item's streams from the server.
    func load() async {
        var rec: [String: Any]?
        let err = await ItemAdminService.send(.init(method: "GET", path: SubtitleFilesAPI.itemPath(itemId: item.id, userId: emby.userId)),
                                              emby: emby, action: "read the subtitles", timeout: 20) { d in
            rec = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any]
        }
        if let rec { files = SubtitleFilesAPI.externalFiles(rec); embedded = SubtitleFilesAPI.embedded(rec); loadError = nil } else { loadError = err }
        loaded = true
        await loadServerRepairState()
        DebugLog.write("subs: server lists \(files.count) external subtitle file(s) and \(embedded.count) inside the video for \(item.id)")
    }

    func delete(_ f: ServerSubtitleFile) {
        confirm = nil
        busy.insert(f.index); rowError[f.index] = nil
        Task { @MainActor in
            defer { busy.remove(f.index) }
            if let err = await ItemAdminService.send(SubtitleFilesAPI.delete(itemId: item.id, index: f.index),
                                                     emby: emby, action: "delete the subtitle") {
                rowError[f.index] = err
                return
            }
            DebugLog.write("subs: deleted subtitle file index \(f.index) of \(item.id) on the server")
            files.removeAll { $0.index == f.index }
            // A player showing this track: subtitles off first (its file is gone)
            for p in PlayerModel.live.allObjects
            where SubtitleFilesAPI.mustSwitchOff(playingItem: p.currentRequest?.item.id, playingSub: p.sub,
                                                 itemId: item.id, index: f.index) {
                await p.setSub(emby, nil)
            }
            emby.toast = Emby.Toast(text: SubtitleFilesAPI.deletedToast(item.Name), icon: "trash")
            // The usual subtitle reload: server rescan, cached cues forgotten, page and player reloaded
            _ = await ItemAdminService.scanSubtitles(item, emby: emby, quietSeconds: 6)
            onChange()
            await load()
        }
    }
}

/// The files themselves. `bazarrPaths`: Bazarr's files already listed above (left out here); nil = no Bazarr.
struct ServerSubtitleFilesSection: View {
    @ObservedObject var files: ServerSubtitleFilesModel
    var bazarrPaths: [String]? = nil

    var body: some View {
        let shown = SubtitleFilesAPI.others(files.files, bazarrPaths: bazarrPaths ?? [])
        VStack(alignment: .leading, spacing: Glass3DTokens.Space.s) {
            // Small caps section heading, as Bazarr's own sections (owner, beta 6)
            Text((bazarrPaths == nil ? "Subtitle files" : "Other files on the server").uppercased())
                .cvFont(11, weight: .semibold).kerning(Glass3DTokens.DetailText.chipKerning * 2)
                .foregroundColor(Glass3DTokens.Grey.secondary)
            if !files.loaded {
                SkeletonShimmer().frame(height: 44).skeletonCrossfade()
            } else if let e = files.loadError {
                SubtitleMessageCard(symbol: "exclamationmark.triangle.fill", tint: Glass3DTokens.Status.warning,
                                    title: "Couldn't read the server's list", text: e)
            } else if shown.isEmpty {
                Text(bazarrPaths == nil ? "The server lists no subtitle files next to this video."
                                        : "None: the server lists no other subtitle files for this video.")
                    .cvFont(12).foregroundColor(Glass3DTokens.Grey.secondary)
            }
            ForEach(shown) { f in
                ServerSubtitleFileRow(files: files, file: f)
            }
        }
        EmbeddedSubtitlesSection(files: files)
        CreateSubtitlesSection(files: files)
    }
}

private struct ServerSubtitleFileRow: View {
    @ObservedObject var files: ServerSubtitleFilesModel
    let file: ServerSubtitleFile

    var body: some View {
        VStack(alignment: .leading, spacing: Glass3DTokens.Space.s) {
            HStack(spacing: Glass3DTokens.Space.m) {
                VStack(alignment: .leading, spacing: Glass3DTokens.Space.xs) {
                    Text(file.fileName).cvFont(13, weight: .semibold).lineLimit(1).truncationMode(.middle).help(file.path)
                    if let b = RepairBackupStore.serverBackup(for: file.path, in: files.backups) {
                        Text(RepairMethod.badge(b.method, unsaved: RepairQueue.shared.unsaved(server: files.emby.server, itemId: files.item.id))).cvFont(10, weight: .semibold).foregroundColor(Glass3DTokens.Grey.secondary)
                    }
                    // LANGUAGE · FORMAT · EXTERNAL (+ HI / FORCED) as chips (owner, beta 6)
                    HStack(spacing: Glass3DTokens.Space.xs) {
                        ForEach(SubtitleFilesAPI.chips(file), id: \.self) { DetailFactChip(text: $0) }
                    }.help(file.title)
                }
                Spacer(minLength: Glass3DTokens.Space.s)
                if files.busy.contains(file.index) { Spinner().controlSize(.small) }
                ServerSyncButton(files: files, file: file)
                ServerRepairButton(files: files, file: file)   // Repair… or the one-line reason it's not offered
                Button { files.confirm = files.confirm == file.index ? nil : file.index } label: { Image(systemName: "trash") }
                    .buttonStyle(GlassButtonStyle(.secondary))
                    .help("Delete this subtitle file on the server")
                    .disabled(files.busy.contains(file.index))
            }
            if files.confirm == file.index { ServerSubtitleDeleteConfirm(files: files, file: file) }
            if files.syncOpen == file.index, let s = files.coveSync { CoveSyncPanel(sync: s) }
            if files.repairOpen == file.index { ServerSubtitleRepairPanel(files: files, file: file) }
            if let e = files.rowError[file.index] {
                Text(e).cvFont(11).foregroundColor(Glass3DTokens.Status.warning).fixedSize(horizontal: false, vertical: true)
            }
        }
        .itemAdminCard()
        .focusEffectDisabled()
    }
}

private struct ServerSubtitleDeleteConfirm: View {
    @ObservedObject var files: ServerSubtitleFilesModel
    let file: ServerSubtitleFile
    var body: some View {
        VStack(alignment: .leading, spacing: Glass3DTokens.Space.s) {
            Text(SubtitleFilesAPI.question(file, title: files.item.Name)).cvFont(12, weight: .semibold)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("Cancel") { files.confirm = nil }.buttonStyle(GlassButtonStyle(.secondary)).keyboardShortcut(.cancelAction)
                Button("Delete") { files.delete(file) }.buttonStyle(GlassButtonStyle(.destructive))
            }
        }
        .padding(Glass3DTokens.Space.m)
        .background(RoundedRectangle(cornerRadius: Glass3DTokens.Radius.field).stroke(Glass3DTokens.Status.danger.opacity(0.6)))
    }
}

/// ⋯ → Subtitles… without Bazarr: only the server's files, plus how to get the rest.
@MainActor
enum SubtitleFilesWindow {
    static func open(_ item: Item, emby: Emby, onChange: @escaping () -> Void) {
        let files = ServerSubtitleFilesModel(item: item, emby: emby, onChange: onChange)
        // Opens at once; the list fills in when the server answers
        ItemAdminWindows.show("subtitles-" + item.id, title: "Subtitles \u{2014} \(item.Name)",
                              size: NSSize(width: 560, height: 420), emby: emby, SubtitleFilesWindowView(files: files))
        Task { @MainActor in await files.load() }
    }
}

struct SubtitleFilesWindowView: View {
    @ObservedObject var files: ServerSubtitleFilesModel
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Glass3DTokens.Space.l) {
                ItemAdminHeader(title: "Subtitles", subtitle: BazarrWindowText.subtitle(files.item))
                ServerSubtitleRepairBackupsSection(files: files)
                ServerSubtitleFilesSection(files: files)
                HStack(spacing: Glass3DTokens.Space.s) {
                    Text(SubtitleFilesAPI.connectNote(jellyfin: files.emby.isJellyfin)).cvFont(11).foregroundColor(Glass3DTokens.Grey.tertiary)
                        .fixedSize(horizontal: false, vertical: true)
                    Button("Open Settings") { SettingsLink.open("bazarr") }.buttonStyle(GlassButtonStyle(.secondary))
                }
            }
            .padding(.horizontal, Glass3DTokens.Space.xxl).padding(.bottom, Glass3DTokens.Space.xxl)
        }
        .scrollIndicators(.automatic)
        .foregroundColor(.white)
        .dropdownLayer()
        .keepsWindowOpen(!files.busy.isEmpty || files.confirm != nil || files.repairOpen != nil || files.busyBackup != nil
                         || files.savingTrack != nil || files.confirmTrack != nil)
        .onDisappear { files.coveSync?.cancel() }
    }
}

/// One message in the subtitle windows (owner, beta 6): a small tinted icon tile, a bold title and a grey line,
/// left-aligned in a card. Used for "Not in Bazarr", "Nothing found" and load/search errors.
struct SubtitleMessageCard: View {
    let symbol: String
    var tint: Color = Glass3DTokens.Status.warning
    let title: String
    let text: String

    var body: some View {
        HStack(alignment: .top, spacing: Glass3DTokens.Space.m) {
            Image(systemName: symbol).cvFont(15, weight: .bold).foregroundColor(tint)
                .frame(width: 34, height: 34)
                .background(RoundedRectangle(cornerRadius: Glass3DTokens.Radius.row, style: .continuous).fill(tint.opacity(0.2)))
            VStack(alignment: .leading, spacing: Glass3DTokens.Space.xs) {
                Text(title).cvFont(14, weight: .bold)
                Text(text).cvFont(12).foregroundColor(Glass3DTokens.Grey.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .itemAdminCard()
    }
}
