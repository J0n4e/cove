import SwiftUI

// "Inside the video" in the Subtitles window: the title's embedded subtitle tracks. A text track can be saved as a
// separate file next to the video (Jellyfin, admins): the server reads it out of the video as SRT, Cove uploads it as a
// new file. The video isn't touched, and the new file can be repaired like any other. Rules: SubtitleFilesAPI, ServerRepairAPI.

extension ServerSubtitleFilesModel {
    func saveBlock(_ t: EmbeddedSubtitle) -> ServerRepairAPI.Block? {
        ServerRepairAPI.saveBlock(isJellyfin: emby.isJellyfin, isAdmin: isAdmin, codec: t.track.codec)
    }

    /// Goes on when the window closes (the task keeps the model).
    func saveAsFile(_ t: EmbeddedSubtitle) {
        guard saveBlock(t) == nil, savingTrack == nil else { return }
        savingTrack = t.id; trackError[t.id] = nil; confirmTrack = nil
        Task { @MainActor in
            defer { savingTrack = nil }
            let t0 = Date()
            // The server reads the whole video the first time: minutes for a big film
            let read = await serverText(index: t.track.index, timeout: 900)
            guard case .success(let decoded) = read else {
                if case .failure(.message(let m)) = read { trackError[t.id] = m }
                return
            }
            DebugLog.write("subs: embedded track \(t.track.index) read in \(Int(Date().timeIntervalSince(t0))) s")
            if case .stop(let m) = RepairGuard.afterRead(decoded.text) { trackError[t.id] = m; return }
            guard let cues = RepairSRT.parse(decoded.text), !cues.isEmpty else {
                trackError[t.id] = "The server sent no text for this subtitle."; return
            }
            let (err, fresh) = await uploadReplacing(oldPath: nil, language: t.track.language, forced: t.track.forced,
                                                     hi: t.track.hi, text: decoded.text)
            if let err { trackError[t.id] = err; return }
            DebugLog.write("subs: embedded track saved as a file, \(cues.count) cues, listed \(fresh != nil)")
            guard fresh != nil else {
                trackError[t.id] = "Saved, but the server doesn't list the new file yet. Open this window again in a minute."; return
            }
            emby.toast = Emby.Toast(text: "Subtitle saved as a separate file for \u{201C}\(item.Name)\u{201D}", icon: "checkmark.circle.fill")
        }
    }
}

struct EmbeddedSubtitlesSection: View {
    @ObservedObject var files: ServerSubtitleFilesModel
    @State private var showAll = false
    @AppStorage("subLang") private var subLang = "english"
    /// Some films carry 30 tracks and more
    private static let short = 5

    var body: some View {
        if files.loaded, files.loadError == nil {
            let all = SubtitleFilesAPI.mineFirst(files.embedded, languages: [subLang] + files.languages)
            VStack(alignment: .leading, spacing: Glass3DTokens.Space.s) {
                Text("INSIDE THE VIDEO")
                    .cvFont(11, weight: .semibold).kerning(Glass3DTokens.DetailText.chipKerning * 2)
                    .foregroundColor(Glass3DTokens.Grey.secondary)
                if all.isEmpty {
                    Text("None: this video has no subtitles of its own.").cvFont(12).foregroundColor(Glass3DTokens.Grey.secondary)
                }
                ForEach(showAll ? all : Array(all.prefix(Self.short))) { EmbeddedSubtitleRow(files: files, track: $0) }
                if all.count > Self.short {
                    Button(showAll ? "Show fewer" : "Show all \(all.count)") { showAll.toggle() }
                        .buttonStyle(GlassButtonStyle(.secondary)).focusEffectDisabled()
                }
            }
        }
    }
}

private struct EmbeddedSubtitleRow: View {
    @ObservedObject var files: ServerSubtitleFilesModel
    let track: EmbeddedSubtitle

    var body: some View {
        let saving = files.savingTrack == track.id
        VStack(alignment: .leading, spacing: Glass3DTokens.Space.s) {
            HStack(spacing: Glass3DTokens.Space.m) {
                VStack(alignment: .leading, spacing: Glass3DTokens.Space.xs) {
                    Text(track.track.title.isEmpty ? "Track \(track.track.index)" : track.track.title)
                        .cvFont(13, weight: .semibold).lineLimit(1).truncationMode(.middle).help(track.track.title)
                    HStack(spacing: Glass3DTokens.Space.xs) {
                        ForEach(SubtitleFilesAPI.chips(track.track), id: \.self) { DetailFactChip(text: $0) }
                    }
                }
                Spacer(minLength: Glass3DTokens.Space.s)
                action(saving: saving)
            }
            if saving {
                Text("The server is reading it out of the video. The first time this can take a few minutes for a big film. You can close this window.")
                    .cvFont(11).foregroundColor(Glass3DTokens.Grey.secondary).fixedSize(horizontal: false, vertical: true)
            }
            if files.confirmTrack == track.id {
                HStack(spacing: Glass3DTokens.Space.s) {
                    Text("There is already a file of this language next to the video. It stays; this one is added.")
                        .cvFont(12).fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: Glass3DTokens.Space.s)
                    Button("Cancel") { files.confirmTrack = nil }.buttonStyle(GlassButtonStyle(.secondary))
                    Button("Save anyway") { files.saveAsFile(track) }.buttonStyle(GlassButtonStyle(.primary))
                }
            }
            if let e = files.trackError[track.id] {
                Text(e).cvFont(11).foregroundColor(Glass3DTokens.Status.warning).fixedSize(horizontal: false, vertical: true)
            }
        }
        .itemAdminCard()
        .focusEffectDisabled()
    }

    @ViewBuilder private func action(saving: Bool) -> some View {
        if saving {
            Spinner().controlSize(.small)
        } else if let block = files.saveBlock(track) {
            if files.isAdmin != nil || block == .emby {
                Text(block == .picture ? "Picture subtitle" : block.hint).cvFont(11).foregroundColor(Glass3DTokens.Grey.tertiary).lineLimit(1)
                    .help(block == .picture ? "This subtitle is made of pictures, so there is no text to save"
                          : block == .emby ? "Emby has no way to upload a subtitle" : block.hint)
            }
        } else {
            Button("Save as separate file") {
                if SubtitleFilesAPI.hasSame(track.track, in: files.files) {
                    files.confirmTrack = files.confirmTrack == track.id ? nil : track.id
                } else { files.saveAsFile(track) }
            }
            .buttonStyle(GlassButtonStyle(.secondary))
            .disabled(files.savingTrack != nil)
            .help("Save this subtitle as an .srt file next to the video. The video isn't changed.")
        }
    }
}
