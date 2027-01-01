import AVFoundation
import Foundation
import Speech

// The sound of a title → words with times, with macOS's own speech recognition (macOS 26). It runs on this Mac; no
// sound leaves it. The server sends only the sound track (mono, 16 kHz, FLAC), never the film.

enum SoundFile {
    /// Jellyfin's audio stream of a video. FLAC starts at 0.0; MP3 and AAC start a few hundredths of a second late.
    nonisolated static func address(server: String, itemId: String, sourceId: String, track: Int?, play: String) -> URL? {
        var c = URLComponents(string: "\(server)/Audio/\(itemId)/stream.flac")
        c?.queryItems = [URLQueryItem(name: "static", value: "false"), URLQueryItem(name: "audioCodec", value: "flac"),
                         URLQueryItem(name: "audioChannels", value: "1"), URLQueryItem(name: "audioSampleRate", value: "16000"),
                         URLQueryItem(name: "mediaSourceId", value: sourceId), URLQueryItem(name: "deviceId", value: "cove-subtitles"),
                         URLQueryItem(name: "playSessionId", value: play)]
            + (track.map { [URLQueryItem(name: "audioStreamIndex", value: String($0))] } ?? [])
        return c?.url
    }

    nonisolated static var supported: Bool { if #available(macOS 26, *) { return true } else { return false } }
}

enum ListenError: Error { case message(String) }

@available(macOS 26, *)
enum SoundListener {
    /// macOS's language for a two-letter code; nil = it can't listen to that language (or not on this Mac).
    nonisolated static func locale(_ code: String) async -> Locale? {
        guard SpeechTranscriber.isAvailable else { return nil }
        return await SpeechTranscriber.supportedLocale(equivalentTo: Locale(identifier: code == "en" ? "en-US" : code))
    }

    nonisolated private static func transcriber(_ l: Locale) -> SpeechTranscriber {
        SpeechTranscriber(locale: l, transcriptionOptions: [], reportingOptions: [], attributeOptions: [.audioTimeRange, .transcriptionConfidence])
    }

    /// Fetches the language once (macOS keeps it, shared by all apps).
    nonisolated static func install(_ l: Locale) async throws {
        if let r = try await AssetInventory.assetInstallationRequest(supporting: [transcriber(l)]) { try await r.downloadAndInstall() }
    }

    nonisolated static func allowed() async -> Bool {
        if SFSpeechRecognizer.authorizationStatus() == .authorized { return true }
        return await withCheckedContinuation { (c: CheckedContinuation<Bool, Never>) in
            SFSpeechRecognizer.requestAuthorization { c.resume(returning: $0 == .authorized) }
        }
    }

    /// One file; `offset` is where it starts in the film. `heard` gets the time reached.
    nonisolated static func words(_ url: URL, locale: Locale, names: [String], offset: Double = 0,
                                  heard: @escaping @Sendable (Double) -> Void = { _ in }) async throws -> [HeardWord] {
        let t = transcriber(locale)
        let analyzer = SpeechAnalyzer(modules: [t])
        if !names.isEmpty {
            let context = AnalysisContext()
            context.contextualStrings[.general] = names
            try? await analyzer.setContext(context)
        }
        let collect = Task { () async throws -> [HeardWord] in
            var out: [HeardWord] = []
            for try await r in t.results {
                for run in r.text.runs {
                    guard let time = run.audioTimeRange else { continue }
                    let s = String(r.text[run.range].characters).trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !s.isEmpty else { continue }
                    out.append(HeardWord(start: offset + time.start.seconds, end: offset + time.end.seconds, text: s,
                                         sure: run.transcriptionConfidence.map { Double($0) }))
                }
                heard(offset + r.range.end.seconds)
            }
            return out
        }
        do {
            try await withTaskCancellationHandler {
                let file = try AVAudioFile(forReading: url)
                if let last = try await analyzer.analyzeSequence(from: file) {
                    try await analyzer.finalizeAndFinish(through: last)
                } else {
                    await analyzer.cancelAndFinishNow()
                }
            } onCancel: {
                Task { await analyzer.cancelAndFinishNow() }
            }
        } catch {
            collect.cancel()
            await analyzer.cancelAndFinishNow()
            throw error
        }
        return try await collect.value
    }

    nonisolated static func length(_ url: URL) throws -> Double {
        let f = try AVAudioFile(forReading: url)
        return Double(f.length) / f.fileFormat.sampleRate
    }

    /// A stretch of the sound as its own small file.
    nonisolated static func cut(_ url: URL, _ w: CreatedSubtitle.Window, to out: URL) throws {
        let f = try AVAudioFile(forReading: url)
        let rate = f.processingFormat.sampleRate
        f.framePosition = min(f.length, AVAudioFramePosition(w.start * rate))
        let want = AVAudioFrameCount(max(0, min(Double(f.length - f.framePosition), (w.end - w.start) * rate)))
        guard want > 0, let buf = AVAudioPCMBuffer(pcmFormat: f.processingFormat, frameCapacity: want) else { throw ListenError.message("The sound ends early.") }
        try f.read(into: buf, frameCount: want)
        let o = try AVAudioFile(forWriting: out, settings: f.processingFormat.settings, commonFormat: f.processingFormat.commonFormat,
                                interleaved: f.processingFormat.isInterleaved)
        try o.write(from: buf)
    }

    /// The whole film, then once more in short pieces where nothing was heard.
    nonisolated static func all(_ url: URL, locale: Locale, names: [String], progress: @escaping @Sendable (String) -> Void) async throws -> [HeardWord] {
        let length = try length(url)
        let minutes = max(1, Int((length / 60).rounded(.up)))
        let first = try await words(url, locale: locale, names: names) { t in
            progress("Listening: minute \(min(minutes, Int(t / 60) + 1)) of \(minutes)\u{2026}")
        }
        let windows = CreatedSubtitle.quietWindows(first, duration: length)
        var again: [HeardWord] = []
        for (i, w) in windows.enumerated() {
            try Task.checkCancellation()
            progress("Listening again to quiet parts: part \(i + 1) of \(windows.count)\u{2026}")
            let piece = url.deletingPathExtension().appendingPathExtension("part\(i).caf")
            defer { try? FileManager.default.removeItem(at: piece) }
            do {
                try cut(url, w, to: piece)
                again += try await words(piece, locale: locale, names: names, offset: w.start)
            } catch is CancellationError { throw CancellationError() } catch {
                DebugLog.write("create subtitles: part \(i + 1) not heard (\((error as NSError).domain) \((error as NSError).code))")
            }
        }
        let all = CreatedSubtitle.merged(first, again: again)
        DebugLog.write("create subtitles: heard \(first.count) words, \(all.count - first.count) more in \(windows.count) quiet parts, \(Int(length)) s of sound")
        return all
    }
}
