import Combine
import Foundation

// Subtitle Repair in the background: the Subtitles window only starts a repair and shows its state; the work
// itself runs here, one repair after the other, and keeps running when the window closes (only Cancel stops
// it). A finished repair waits as "ready" with its preview until the admin clicks Save (never saved on its own).
// Ready / failed: a macOS notification and a popup (over the player while a film plays, else a small glass
// window) — RepairAnnouncer (Glass3DSubtitleRepair.swift). Quitting with repairs open asks first (App.swift).

/// What one queued repair does. The real one is SubtitleRepairWork (Glass3DSubtitleRepair.swift); tests use fakes.
@MainActor protocol RepairWork: AnyObject {
    /// Reading, Bazarr's fixes, Gemini / word list. `progress` updates the line the window shows.
    func run(progress: @escaping @MainActor (String) -> Void) async -> RepairOutcome
    /// Uploads the previewed text. nil = saved.
    func save(_ plan: RepairPlan) async -> String?
    /// After Cancel (or a dropped job): reloads when Bazarr's fixes already changed the file, else drops the backup.
    func cancelled() async
    /// Synchronous part of dropping on quit: forget a backup this repair made of a file it never changed.
    func discard()
    /// Opens the Subtitles window for the title, at this repair.
    func openReview()
}

enum RepairOutcome: Equatable, Sendable {
    case ready(RepairPlan)
    /// Done without a review (only Bazarr's fixes, or nothing to fix). nil = nothing to show.
    case finished(String?)
    case failed(String)
}

struct RepairJob: Identifiable, Equatable, Sendable {
    enum State: Equatable, Sendable {
        case waiting
        case working(String)
        case ready(RepairPlan)
        case saving
        case failed(String)
        case finished(String)
    }
    let id: UUID
    /// server | item | subtitle file
    let key: String
    let server: String
    let itemId: String
    let itemName: String
    let subtitleId: String
    var state: State

    /// Reading / fixing / saving, or waiting for its turn.
    var isRunning: Bool {
        switch state { case .waiting, .working, .saving: return true; default: return false }
    }
    var isReady: Bool { if case .ready = state { return true }; return false }

    nonisolated static func key(server: String, itemId: String, subtitleId: String) -> String {
        server.lowercased() + "|" + itemId + "|" + subtitleId
    }
}

/// How a ready / failed repair is announced (besides the macOS notification).
enum RepairAlert: Equatable, Sendable {
    /// A film plays in Cove: the popup sits over the player (its own overlay layer; playback keeps going).
    case overPlayer
    /// Nothing plays: a small glass window.
    case window
}

enum RepairDecision {
    nonisolated static func alert(playing: Bool) -> RepairAlert { playing ? .overPlayer : .window }

    /// Quitting asks first while a repair runs, waits or is ready but not saved.
    nonisolated static func mustAskBeforeQuit(_ jobs: [RepairJob]) -> Bool {
        jobs.contains { $0.isRunning || $0.isReady }
    }

    /// The list in the quit question: "“Film” — ready to review" per open repair.
    nonisolated static func quitList(_ jobs: [RepairJob]) -> String {
        jobs.filter { $0.isRunning || $0.isReady }
            .map { "\u{201C}\($0.itemName)\u{201D} \u{2014} " + ($0.isReady ? "ready to review" : "still running") }
            .joined(separator: "\n")
    }
}

@MainActor
final class RepairQueue: ObservableObject {
    static let shared = RepairQueue()

    @Published private(set) var jobs: [RepairJob] = []
    /// Per ready repair: the changed cues the admin UNticked in the review (they keep their original words).
    /// Kept here, not in the window, so closing and reopening the window keeps the ticks.
    @Published private(set) var unticked: [UUID: Set<Int>] = [:]
    /// Per running repair: the progress bar under its line (RepairProgress.swift); kept here so a reopened
    /// window continues where the bar was.
    @Published private(set) var progress: [UUID: RepairProgressTracker] = [:]
    private var work: [UUID: RepairWork] = [:]
    private var runner: Task<Void, Never>?
    private var current: UUID?
    /// Ready / failed: notification + popup. Tests replace it.
    var onEvent: @MainActor (RepairJob) -> Void = { RepairAnnouncer.shared.announce($0) }

    /// The key of a repair that is done and saved (never a cancelled or failed one): its options close.
    let saved = PassthroughSubject<String, Never>()

    init() {}

    func job(_ id: UUID) -> RepairJob? { jobs.first { $0.id == id } }
    func job(key: String) -> RepairJob? { jobs.last { $0.key == key } }
    /// A repair of this title is running or waits for Save.
    func unsaved(server: String, itemId: String) -> Bool { jobs(server: server, itemId: itemId).contains { $0.isRunning || $0.isReady } }
    func jobs(server: String, itemId: String) -> [RepairJob] {
        jobs.filter { $0.server.lowercased() == server.lowercased() && $0.itemId == itemId }
    }

    /// Adds a repair; it starts when the ones before it are done. A file already queued isn't queued twice.
    @discardableResult
    func enqueue(server: String, itemId: String, itemName: String, subtitleId: String, work w: RepairWork) -> UUID {
        let key = RepairJob.key(server: server, itemId: itemId, subtitleId: subtitleId)
        if let old = jobs.first(where: { $0.key == key && ($0.isRunning || $0.isReady) }) { return old.id }
        jobs.removeAll { $0.key == key }   // an old failed / finished line for the same file
        let j = RepairJob(id: UUID(), key: key, server: server, itemId: itemId, itemName: itemName,
                          subtitleId: subtitleId, state: .waiting)
        jobs.append(j)
        work[j.id] = w
        pump()
        return j.id
    }

    private func set(_ id: UUID, _ s: RepairJob.State) {
        guard let i = jobs.firstIndex(where: { $0.id == id }) else { return }
        jobs[i].state = s
    }

    /// Starts the next waiting repair when none runs.
    private func pump() {
        guard runner == nil, let next = jobs.first(where: { $0.state == .waiting }), let w = work[next.id] else { return }
        let id = next.id
        current = id
        set(id, .working("Starting\u{2026}"))
        runner = Task { @MainActor [weak self] in
            let out = await w.run(progress: { [weak self] line in
                guard let self, self.current == id else { return }
                var t = self.progress[id] ?? RepairProgressTracker()
                t.update(line)
                self.progress[id] = t.step == nil ? nil : t
                self.set(id, .working(line))
            })
            guard let self, self.current == id else { return }   // cancelled meanwhile: Cancel already moved on
            self.runner = nil
            self.current = nil
            self.finish(id, out)
            self.pump()
        }
    }

    private func finish(_ id: UUID, _ out: RepairOutcome) {
        progress[id] = nil
        switch out {
        case .ready(let p):
            set(id, .ready(p))
            if let j = job(id) { onEvent(j) }
        case .failed(let m):
            set(id, .failed(m))
            work[id] = nil
            if let j = job(id) { onEvent(j) }
        case .finished(let line?):
            set(id, .finished(line))
            work[id] = nil
        case .finished(nil):
            done(id)
        }
    }

    /// Saved: the job goes. (Cancelled meanwhile: it is gone already, and nothing is announced.)
    private func done(_ id: UUID) {
        guard let key = job(id)?.key else { return }
        remove(id)
        saved.send(key)
    }

    private func remove(_ id: UUID) {
        jobs.removeAll { $0.id == id }
        work[id] = nil
        unticked[id] = nil
        progress[id] = nil
    }

    // MARK: Review ticks (every changed cue starts ticked)

    func isTicked(_ id: UUID, cue: Int) -> Bool { !(unticked[id]?.contains(cue) ?? false) }

    func setTicked(_ id: UUID, cue: Int, _ on: Bool) {
        var s = unticked[id] ?? []
        if on { s.remove(cue) } else { s.insert(cue) }
        unticked[id] = s.isEmpty ? nil : s
    }

    /// Select all / Select none.
    func setAll(_ id: UUID, cues: [Int], _ on: Bool) { unticked[id] = on || cues.isEmpty ? nil : Set(cues) }

    /// The plan Save uploads: only the ticked changes (unticked cues keep their auto-fixed original text).
    func planToSave(_ id: UUID) -> RepairPlan? {
        guard let j = job(id), case .ready(var plan) = j.state else { return nil }
        plan.text = plan.text(unticked: unticked[id] ?? [])
        return plan
    }

    /// Save on a ready repair: uploads the ticked changes, then the job is gone (the window shows the backup).
    func save(_ id: UUID) {
        guard let plan = planToSave(id), let w = work[id] else { return }
        set(id, .saving)
        Task { @MainActor in
            if let err = await w.save(plan) {
                self.set(id, .failed(err))
                self.work[id] = nil
            } else {
                self.done(id)
            }
        }
    }

    /// The window's Cancel: the only thing that stops a repair. Closing the window doesn't.
    func cancel(_ id: UUID) {
        guard let j = job(id) else { return }
        let w = work[id]
        if current == id {
            runner?.cancel()
            runner = nil
            current = nil
        }
        remove(id)
        if j.state != .saving, w != nil, !isDone(j.state) { Task { @MainActor in await w?.cancelled() } }
        pump()
    }

    private func isDone(_ s: RepairJob.State) -> Bool {
        switch s { case .failed, .finished: return true; default: return false }
    }

    /// Close on a failed / finished line.
    func dismiss(_ id: UUID) {
        guard let j = job(id), isDone(j.state) else { return }
        remove(id)
    }

    func openReview(_ id: UUID) { work[id]?.openReview() }

    /// "Quit anyway": nothing was saved on the server; the repairs are dropped.
    func dropAll() {
        runner?.cancel()
        runner = nil
        current = nil
        for j in jobs where j.isRunning || j.isReady { work[j.id]?.discard() }
        jobs = []
        work = [:]
        unticked = [:]
        progress = [:]
    }
}
