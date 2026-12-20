import Foundation

// Live progress of a Bazarr Translate (Subtitles window). Bazarr runs Translate as a job in its queue
// (bazarr/subtitles/tools/translate/main.py → app/jobs_queue.py) and GET /api/system/jobs returns, per job,
// status (pending / running / completed / failed / canceled) plus progress_value / progress_max /
// progress_message. The Google, Gemini and OpenAI-compatible translators set progress_max to the line count and
// raise progress_value as batches finish; Lingarr only goes 0 → 1. A failed job keeps its reason in
// progress_message ("Google translation failed: …"). The pure parts below are tested in
// Tests/BazarrTranslateProgressTests.swift; the store keeps each run per title + target language, so closing
// and reopening the window shows the same progress.

/// What the window shows for one Translate.
enum TranslatePhase: Equatable, Sendable {
    case running
    case done
    case failed(String)
    /// Past the time limit: Bazarr may still finish it.
    case stillRunning
}

/// One Translate run (title + target language).
struct TranslateRun: Equatable, Sendable {
    var itemId: String
    /// The source subtitle row (BazarrSubtitle.id) the progress shows under.
    var sourceId: String
    var languageCode: String
    var languageName: String
    var started: Date
    var jobId: Int?
    var value: Int?
    var max: Int?
    var phase: TranslatePhase = .running
    /// When the latest progress value arrived (the bar creeps from there).
    var valueSince: Date?
    /// Seconds per line, from the lines done so far (nil until two updates).
    var secondsPerLine: Double?

    var key: String { TranslateProgress.key(itemId: itemId, language: languageCode) }
}

enum TranslateProgress {
    /// Poll every 2 s; give up waiting after 30 min (Bazarr may still finish).
    nonisolated static let pollInterval: TimeInterval = 2
    nonisolated static let limit: TimeInterval = 30 * 60
    /// No job of ours after this long = Bazarr ran it inline (an older Bazarr) → done.
    nonisolated static let noJobGrace: TimeInterval = 20
    /// Log a progress line at most this often.
    nonisolated static let logEvery: TimeInterval = 15

    nonisolated static func key(itemId: String, language: String) -> String { itemId + "|" + language.lowercased() }

    /// 0…1 when Bazarr reports a usable max, else nil (indeterminate bar).
    nonisolated static func fraction(value: Int?, max: Int?) -> Double? {
        guard let m = max, m > 0 else { return nil }
        return Swift.min(1, Swift.max(0, Double(value ?? 0) / Double(m)))
    }

    /// The bar between updates: from the last reported value, ease toward the next ~10 % of the remaining lines
    /// (never past the next real update), so it keeps moving without lying.
    nonisolated static func smoothed(value: Int?, max: Int?, since: TimeInterval, secondsPerLine: Double?) -> Double? {
        guard let base = fraction(value: value, max: max), let m = max, m > 0 else { return nil }
        if base >= 1 { return 1 }
        let step = Swift.max(1, Double(m) * 0.05)                     // about one batch
        let expected = Swift.max(1, (secondsPerLine ?? 0.5) * step)
        let creep = RepairProgressTracker.creepCap * (1 - exp(-Swift.max(0, since) / expected)) * step / Double(m)
        return Swift.min(0.99, base + creep)
    }

    /// "running for 45 s" / "running for 2 min".
    nonisolated static func elapsedText(_ seconds: TimeInterval) -> String {
        let s = Int(Swift.max(0, seconds))
        return s < 60 ? "running for \(s) s" : "running for \(s / 60) min"
    }

    /// The line next to the bar: "Translating to Romanian… 120 of 840 lines" or "… running for 2 min".
    nonisolated static func statusText(language: String, value: Int?, max: Int?, elapsed: TimeInterval) -> String {
        let head = "Translating to \(language)\u{2026}"
        if let m = max, m > 1, fraction(value: value, max: max) != nil {
            return head + " \(Swift.min(value ?? 0, m)) of \(m) lines"
        }
        return head + " " + elapsedText(elapsed)
    }

    nonisolated static func doneText(language: String) -> String { "\(language) ready" }

    nonisolated static func timeoutText() -> String { "Still running in Bazarr \u{2014} check later" }

    /// Bazarr's reason in plain words (its progress_message), else a general line.
    nonisolated static func failureText(_ job: BazarrJob?) -> String {
        let fallback = "Bazarr couldn't translate this subtitle. Its log (System \u{2192} Logs) says why."
        guard let job else { return fallback }
        if job.status == "canceled" { return "The translation was cancelled in Bazarr." }
        var m = job.progressMessage.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !m.isEmpty, m.lowercased().contains("fail") || m.lowercased().contains("error") else { return fallback }
        if m.count > 300 { m = String(m.prefix(300)) + "\u{2026}" }
        return m
    }

    /// The "Missing:" line while some of the missing languages are translating: "Romanian: translating…" in place
    /// of those, the rest stays "Missing: …". nil = nothing to show.
    nonisolated static func missingLines(_ missing: [BazarrLanguage], translating: Set<String>) -> (missing: String?, translating: String?) {
        let t = Set(translating.map { $0.lowercased() })
        let busy = missing.filter { t.contains($0.code2.lowercased()) }
        let rest = missing.filter { !t.contains($0.code2.lowercased()) }
        let busyNames = busy.map(\.label).filter { !$0.isEmpty }
        return (BazarrMatcher.missingLine(rest).map { "Missing: " + $0 },
                busyNames.isEmpty ? nil : busyNames.joined(separator: ", ") + ": translating\u{2026}")
    }

    nonisolated static func logLine(jobId: Int, value: Int?, max: Int?) -> String {
        "translate: job \(jobId) progress \(value ?? 0)/\(max ?? 0)"
    }
}

/// Every Translate started from a Subtitles window; outlives the window (like RepairQueue).
@MainActor
final class TranslateQueue: ObservableObject {
    static let shared = TranslateQueue()
    @Published private(set) var runs: [String: TranslateRun] = [:]
    /// Bumped when a translation finished: open windows reload their file list.
    @Published private(set) var finished = 0
    private var tasks: [String: Task<Void, Never>] = [:]

    func run(itemId: String, language: String) -> TranslateRun? { runs[TranslateProgress.key(itemId: itemId, language: language)] }
    func runs(itemId: String) -> [TranslateRun] { runs.values.filter { $0.itemId == itemId }.sorted { $0.started < $1.started } }
    func translatingLanguages(itemId: String) -> Set<String> {
        Set(runs.values.filter { $0.itemId == itemId && $0.phase == .running }.map(\.languageCode))
    }
    func isRunning(itemId: String, language: String) -> Bool { run(itemId: itemId, language: language)?.phase == .running }
    func dismiss(_ key: String) { if runs[key]?.phase != .running { runs[key] = nil } }

    /// Starts Bazarr's Translate and follows its job. Returns an error to show at once (the request failed).
    func start(item: Item, emby: Emby, sub: BazarrSubtitle, req: BazarrAPI.Request, language: String, languageName: String,
               onChange: @escaping () -> Void) async -> String? {
        let key = TranslateProgress.key(itemId: item.id, language: language)
        guard runs[key]?.phase != .running else { return nil }
        let conn = BazarrConnection.shared
        let lastJob = await conn.lastJobId()
        if let err = await conn.run(req, .translate) { return err }
        runs[key] = TranslateRun(itemId: item.id, sourceId: sub.id, languageCode: language, languageName: languageName,
                                 started: Date())
        DebugLog.write("translate: started to \(language)")
        tasks[key] = Task { @MainActor [weak self] in
            await self?.follow(key: key, lastJob: lastJob, from: sub.code2, to: language, path: sub.path)
            guard let self, let r = self.runs[key] else { return }
            self.tasks[key] = nil
            if r.phase == .done {
                self.finished += 1
                await BazarrReload.run(item, emby: emby, toast: BazarrReload.message(.translate, name: item.Name), onChange: onChange)
            }
        }
        return nil
    }

    private func follow(key: String, lastJob: Int, from: String, to: String, path: String?) async {
        let conn = BazarrConnection.shared
        let start = Date()
        var lastLog = Date.distantPast
        var lastLogged: Int?
        while Date().timeIntervalSince(start) < TranslateProgress.limit {
            try? await Task.sleep(for: .seconds(TranslateProgress.pollInterval))
            if Task.isCancelled { return }
            let (c, d) = await conn.send(BazarrAPI.jobs())
            guard (200..<300).contains(c) else { continue }
            let mine = BazarrJobs.mine(BazarrDecode.jobs(d), after: lastJob, action: .translate, subtitlePath: path, from: from, to: to)
            guard var r = runs[key] else { return }
            guard let job = mine.max(by: { $0.id < $1.id }) else {
                if r.jobId == nil && Date().timeIntervalSince(start) > TranslateProgress.noJobGrace {
                    r.phase = .done; runs[key] = r
                    DebugLog.write("translate: no job seen, finished inline")
                    return
                }
                continue
            }
            let now = Date()
            if job.progressValue != r.value {
                if let v = job.progressValue, let old = r.value, v > old, let since = r.valueSince {
                    r.secondsPerLine = now.timeIntervalSince(since) / Double(v - old)
                }
                r.valueSince = now
            }
            r.jobId = job.id; r.value = job.progressValue; r.max = job.progressMax
            if r.value != lastLogged && now.timeIntervalSince(lastLog) >= TranslateProgress.logEvery {
                DebugLog.write(TranslateProgress.logLine(jobId: job.id, value: r.value, max: r.max))
                lastLog = now; lastLogged = r.value
            }
            switch BazarrJobs.state([job]) {
            case .running: runs[key] = r; continue
            case .done:
                r.phase = .done; runs[key] = r
                DebugLog.write("translate: job \(job.id) completed in \(Int(now.timeIntervalSince(start))) s")
                return
            case .failed:
                r.phase = .failed(TranslateProgress.failureText(job)); runs[key] = r
                DebugLog.write("translate: job \(job.id) \(job.status)")
                return
            }
        }
        if var r = runs[key] { r.phase = .stillRunning; runs[key] = r }
        DebugLog.write("translate: still running after \(Int(TranslateProgress.limit)) s")
    }
}
