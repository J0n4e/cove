import AVFoundation
import Foundation
import Speech

// The sound of a title → words with times, with macOS's own speech recognition (macOS 26). It runs on this Mac; no
// sound leaves it. The server sends only the sound track (mono, 16 kHz, WAV), never the film.

enum SoundFile {
    /// Jellyfin's audio stream of a video. WAV starts at 0.0 (MP3 and AAC a few hundredths of a second late) and needs no decoder.
    nonisolated static func address(server: String, itemId: String, sourceId: String, track: Int?, play: String) -> URL? {
        var c = URLComponents(string: "\(server)/Audio/\(itemId)/stream.wav")
        c?.queryItems = [URLQueryItem(name: "static", value: "false"), URLQueryItem(name: "audioCodec", value: "pcm_s16le"),
                         URLQueryItem(name: "audioChannels", value: "1"), URLQueryItem(name: "audioSampleRate", value: "16000"),
                         URLQueryItem(name: "mediaSourceId", value: sourceId), URLQueryItem(name: "deviceId", value: "cove-subtitles"),
                         URLQueryItem(name: "playSessionId", value: play)]
            + (track.map { [URLQueryItem(name: "audioStreamIndex", value: String($0))] } ?? [])
        return c?.url
    }

    nonisolated static let prefix = "CoveSound-"
    nonisolated static func newFile() -> URL { FileManager.default.temporaryDirectory.appendingPathComponent(prefix + UUID().uuidString + ".wav") }

    /// Sound files of a run that Cove didn't finish (it was quit). Only one title is made at a time.
    nonisolated static func removeLeftovers(in dir: URL = FileManager.default.temporaryDirectory) {
        let fm = FileManager.default
        for n in (try? fm.contentsOfDirectory(atPath: dir.path)) ?? [] where n.hasPrefix(prefix) { try? fm.removeItem(at: dir.appendingPathComponent(n)) }
    }

    /// "Loading the sound: 45 of 200 MB…"
    nonisolated static func loading(_ bytes: Int64, runtime: Double) -> String {
        let mb = Int(bytes / 1_000_000), all = Int(runtime * 32_000 / 1_000_000)
        return all >= mb && all > 0 ? "Loading the sound: \(mb) of \(all) MB\u{2026}" : "Loading the sound: \(mb) MB\u{2026}"
    }

    /// Downloads into `file`, telling once a second how much is here. Returns the HTTP status.
    nonisolated static func load(_ r: URLRequest, to file: URL, session: URLSession, received: @escaping @Sendable (Int64) -> Void) async throws -> Int {
        let held = Held()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (c: CheckedContinuation<Int, Error>) in
                let task = session.downloadTask(with: r) { tmp, resp, error in
                    held.stop()
                    guard let tmp, let http = resp as? HTTPURLResponse else { c.resume(throwing: error ?? URLError(.badServerResponse)); return }
                    do {
                        if http.statusCode == 200 { try FileManager.default.moveItem(at: tmp, to: file) }
                        c.resume(returning: http.statusCode)
                    } catch { c.resume(throwing: error) }
                }
                held.start(task, received: received)
            }
        } onCancel: { held.cancel() }
    }

    private final class Held: @unchecked Sendable {
        private let lock = NSLock()
        private var task: URLSessionDownloadTask?
        private var clock: Task<Void, Never>?
        private var cancelled = false
        func start(_ t: URLSessionDownloadTask, received: @escaping @Sendable (Int64) -> Void) {
            lock.withLock {
                task = t
                clock = Task.detached {
                    while true {
                        try? await Task.sleep(for: .seconds(1))
                        if Task.isCancelled { return }
                        received(t.countOfBytesReceived)
                    }
                }
                t.resume()
                if cancelled { t.cancel() }
            }
        }
        func stop() { lock.withLock { clock?.cancel() } }
        func cancel() { lock.withLock { cancelled = true; task?.cancel(); clock?.cancel() } }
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

    /// A piece of 8 minutes takes well under a minute; a quiet piece a few seconds
    nonisolated static let pieceLimit = 300.0
    nonisolated static let quietLimit = 60.0

    /// One stretch of the sound, as its own small file, with a time limit.
    nonisolated private static func words(_ sound: WaveSound, _ w: CreatedSubtitle.Window, locale: Locale, names: [String], limit: Double,
                                          heard: @escaping @Sendable (Double) -> Void = { _ in }) async throws -> [HeardWord] {
        let file = SoundFile.newFile()
        defer { try? FileManager.default.removeItem(at: file) }
        try sound.file(w).write(to: file)
        return try await TimeLimit.run(limit) { try await words(file, locale: locale, names: names, offset: w.start, heard: heard) }
    }

    /// The whole film piece by piece, then once more in short pieces where nothing was heard.
    nonisolated static func all(_ sound: WaveSound, locale: Locale, names: [String], progress: @escaping @Sendable (String) -> Void) async throws -> [HeardWord] {
        let minutes = max(1, Int((sound.seconds / 60).rounded(.up))), t0 = Date()
        let minute: @Sendable (Double) -> Void = { t in progress("Listening: minute \(min(minutes, Int(t / 60) + 1)) of \(minutes)\u{2026}") }
        var first: [HeardWord] = [], stuck = 0
        for (i, w) in sound.pieces().enumerated() {
            try Task.checkCancellation()
            minute(w.start)
            do {
                first += try await words(sound, w, locale: locale, names: names, limit: pieceLimit, heard: { minute(min($0, w.end - 1)) })
                stuck = 0
            } catch is TimeLimit.Reached {   // the second listening goes over it in short pieces
                stuck += 1
                DebugLog.write("create subtitles: piece \(i + 1) took longer than \(Int(pieceLimit)) s, given up")
                if stuck == 2 { throw ListenError.message("macOS stopped listening at minute \(Int(w.start / 60) + 1). Restart the Mac and try again.") }
            }
        }
        let windows = CreatedSubtitle.quietWindows(first, duration: sound.seconds)
        DebugLog.write("create subtitles: heard \(first.count) words in \(Int(Date().timeIntervalSince(t0))) s, \(windows.count) quiet parts")
        var again: [HeardWord] = []
        stuck = 0
        for (i, w) in windows.enumerated() {
            try Task.checkCancellation()
            progress("Listening again to quiet parts: part \(i + 1) of \(windows.count)\u{2026}")
            do {
                again += try await words(sound, w, locale: locale, names: names, limit: quietLimit)
                stuck = 0
            } catch is CancellationError { throw CancellationError() } catch {
                DebugLog.write("create subtitles: part \(i + 1) not heard (\((error as NSError).domain) \((error as NSError).code))")
                if error is TimeLimit.Reached { stuck += 1 }
                if stuck == 3 { break }   // what was heard so far is still good
            }
        }
        let all = CreatedSubtitle.merged(first, again: again)
        DebugLog.write("create subtitles: \(all.count - first.count) more words in the quiet parts, \(Int(sound.seconds)) s of sound in \(Int(Date().timeIntervalSince(t0))) s")
        return all
    }
}
