import Foundation

// Subtitle Repair's progress bar (pure, tested in Tests/RepairProgressTests.swift). The bar follows the progress
// line RepairQueue already shows: "Gemini: batch 3 of 9…" = 2 of 9 done, and while a batch runs the bar eases
// toward the next step over about one batch's time without ever reaching it (only the batch's end does).
// "Gemini is busy: batch 3 of 9 again in 6 s…" holds the bar where it is. The word list ("Adding diacritics…")
// is one quick step.

/// One step the progress line names.
struct RepairProgressStep: Equatable, Sendable {
    /// Steps finished before this one.
    var done: Int
    var total: Int
    /// Gemini is busy: waiting before a retry (the bar holds still).
    var waiting = false
    /// The word list: one short step (no batches).
    var quick = false

    /// The step a progress line names, or nil (reading, saving, Bazarr's fixes: no bar).
    nonisolated static func parse(_ line: String) -> RepairProgressStep? {
        if line.hasPrefix("Adding diacritics") { return RepairProgressStep(done: 0, total: 1, quick: true) }
        // Create subtitles… also counts the minutes and parts it listens to
        guard line.hasPrefix("Gemini") || line.hasPrefix("Listening"),
              let r = line.range(of: #"(batch|minute|part) (\d+) of (\d+)"#, options: .regularExpression) else { return nil }
        let nums = line[r].split(separator: " ").compactMap { Int($0) }
        guard nums.count == 2, nums[1] > 0, nums[0] >= 1 else { return nil }
        return RepairProgressStep(done: min(nums[0] - 1, nums[1]), total: nums[1], waiting: line.hasPrefix("Gemini is busy"))
    }
}

/// The bar's position over time for one repair (kept in RepairQueue, so a reopened window continues).
struct RepairProgressTracker: Equatable, Sendable {
    /// A batch's expected time before one has finished (then the average of the finished ones).
    nonisolated static let defaultBatchTime: TimeInterval = 20
    /// The word list's expected time.
    nonisolated static let quickTime: TimeInterval = 1.5
    /// How far into the next step the creep may go (never 1: only the step's end reaches it).
    nonisolated static let creepCap = 0.9

    private(set) var step: RepairProgressStep?
    /// Running time of the current step before the latest wait.
    private var activeBefore: TimeInterval = 0
    /// Since when the current step runs (nil while waiting).
    private var runningSince: Date?
    private var firstStart: Date?
    private var expected: TimeInterval = defaultBatchTime

    nonisolated init() {}

    /// Follows the progress line. Lines without a step (reading, saving) leave the bar out.
    nonisolated mutating func update(_ line: String, now: Date = Date()) { update(RepairProgressStep.parse(line), now: now) }

    nonisolated mutating func update(_ s: RepairProgressStep?, now: Date = Date()) {
        guard let s else { self = RepairProgressTracker(); return }
        let sameStep = step.map { $0.done == s.done && $0.total == s.total && $0.quick == s.quick } ?? false
        if !sameStep {
            if firstStart == nil || step?.total != s.total || step?.quick != s.quick { firstStart = now }
            if s.quick { expected = Self.quickTime }
            else if s.done > 0, let f = firstStart, now.timeIntervalSince(f) > 0, step != nil {
                expected = max(1, now.timeIntervalSince(f) / Double(s.done))
            } else { expected = Self.defaultBatchTime }
            activeBefore = 0
            runningSince = s.waiting ? nil : now
        } else if s.waiting, let r = runningSince {
            activeBefore += now.timeIntervalSince(r)   // busy: hold
            runningSince = nil
        } else if !s.waiting, runningSince == nil {
            runningSince = now                          // the retry runs again
        }
        step = s
    }

    /// 0…1, or nil when there is no bar to show.
    nonisolated func value(now: Date = Date()) -> Double? {
        guard let s = step else { return nil }
        let elapsed = activeBefore + (runningSince.map { max(0, now.timeIntervalSince($0)) } ?? 0)
        return Self.value(done: s.done, total: s.total, elapsed: elapsed, expected: expected)
    }

    /// (done + creep) / total; the creep eases toward `creepCap` of one step over about `expected` seconds.
    nonisolated static func value(done: Int, total: Int, elapsed: TimeInterval, expected: TimeInterval) -> Double {
        guard total > 0 else { return 0 }
        if done >= total { return 1 }
        let creep = creepCap * (1 - exp(-max(0, elapsed) / max(0.1, expected)))
        return min(1, (Double(max(0, done)) + creep) / Double(total))
    }
}

/// How the diacritics were added; kept with the backup so the file says "Repaired with Gemini".
enum RepairMethod: String, Codable, Equatable, Sendable {
    case gemini
    /// Gemini, with some parts done by the word list (Gemini failed on them).
    case geminiAndWordList
    case wordList
    /// Nothing repaired: only the language code was added to the file name ("Add .ro").
    case languageAdded
    /// Only the times were corrected ("Sync…").
    case synced

    /// "Repaired with Gemini" … ; nil (an older backup, or only Bazarr's fixes) = "Repaired".
    nonisolated static func label(_ m: RepairMethod?) -> String {
        switch m {
        case .gemini?: return "Repaired with Gemini"
        case .geminiAndWordList?: return "Repaired with Gemini + word list"
        case .wordList?: return "Repaired with word list"
        case .languageAdded?: return "Language added"
        case .synced?: return "Synced"
        case nil: return "Repaired"
        }
    }

    /// The row badge: "Repaired with Gemini · backup kept".
    /// `unsaved`: the repair still waits for Save, so only the backup exists.
    nonisolated static func badge(_ m: RepairMethod?, unsaved: Bool = false) -> String {
        unsaved && m == nil ? "Backup kept" : label(m) + " \u{00B7} backup kept"
    }
}

/// The Subtitles window's height: the measured content, clamped to the screen's free height (and a minimum).
enum WindowFit {
    nonisolated static let minHeight: CGFloat = 240
    /// Space left free above and below the window on the screen.
    nonisolated static let screenMargin: CGFloat = 60

    nonisolated static func height(content: CGFloat, screenFree: CGFloat, minHeight: CGFloat = minHeight) -> CGFloat {
        let top = max(minHeight, screenFree - screenMargin)
        return min(max(content.rounded(.up), minHeight), top)
    }

    /// The window frame height for a measured SwiftUI content height. The windows use a full-size content view
    /// under a transparent titlebar, so the ScrollView insets its content by the titlebar (`topInset`), which the
    /// measured content height doesn't include (beta 11: the last row was cut off by that much).
    nonisolated static func frameHeight(content: CGFloat, topInset: CGFloat, screenFree: CGFloat,
                                        minHeight: CGFloat = minHeight) -> CGFloat {
        height(content: content + max(0, topInset), screenFree: screenFree, minHeight: minHeight)
    }

    /// Worth resizing (ignores sub-point jitter, so measuring never loops).
    nonisolated static func shouldResize(from old: CGFloat, to new: CGFloat) -> Bool { abs(old - new) >= 2 }
}
