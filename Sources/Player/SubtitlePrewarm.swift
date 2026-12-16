@preconcurrency import AVFoundation
import Foundation
import SwiftUI

// Fresh-start freeze with an embedded text subtitle (owner: Harry Potter films, Jellyfin Direct Stream, Romanian
// SUBRIP track inside the MKV). On the FIRST request for an embedded track Jellyfin extracts it by reading the
// whole file (~50 s on a big film); AVPlayer, with the subtitle rendition selected, waits for its segments and
// stalls the video ("first caption after 46-52 s", "pause at 35.94s ... stalls=1"). Afterwards Jellyfin's cache
// answers at once, which is why a restart worked.
//
// Two parts (Jellyfin only; Emby and Cove-drawn subtitles keep their behaviour):
// 1. Prewarm: the detail page of a film whose subtitle choice is an embedded text track, and the NEXT film of a
//    collection / next episode while the current one plays, ask the server for that track once in the background
//    (the same Stream.srt URL Cove's own extraction path downloads), so the extraction is done before Play.
// 2. The rendition never holds the video: before selecting it the player checks the track is ready (prewarm
//    finished, or Stream.srt answers within 1.5 s). If not, the video runs without it, a "Subtitle loading…"
//    toast shows, and Cove checks again every 3 s (up to 2 min). A stall while the rendition is selected but no
//    caption has arrived deselects it and waits again.
//
// Pure rules below are tested in Tests/SubtitlePrewarmTests.swift.

enum SubtitlePrewarmRules {
    /// The key for "once per item per session": item + source + track.
    nonisolated static func key(itemId: String, sourceId: String?, index: Int) -> String {
        "\(itemId)|\(sourceId ?? "-")|\(index)"
    }

    /// Prewarm only once per key per session (a running or finished prewarm counts).
    nonisolated static func shouldPrewarm(_ key: String, done: Set<String>) -> Bool { !done.contains(key) }

    /// Whether a track is one the server extracts from the file (an embedded text subtitle) — the only kind that
    /// can hold the start. External files, picture subtitles and missing tracks: no.
    nonisolated static func needsPrewarm(_ st: MStream?) -> Bool {
        guard let st, st.`Type` == "Subtitle" else { return false }
        return PlayerModel.subPath(st, burnIn: false, directPlay: false) == .inStream
    }

    /// The subtitle track the next item will most likely start with: the language playing now, else the
    /// preferred language from Settings ("Always load"). Same per-language pick as playback (preferredSub).
    nonisolated static func track(streams: [MStream], currentLang: String?, alwaysLang: String?) -> Int? {
        for l in [currentLang, alwaysLang].compactMap({ $0 }) where !l.isEmpty {
            if let i = preferredSub(streams, lang: l) { return i }
        }
        return nil
    }

    /// The item after `current` in the player's list (collection films or the series' episodes).
    nonisolated static func next(after current: Item, in list: [Item]) -> Item? {
        guard let i = list.firstIndex(where: { $0.Id == current.Id }), i + 1 < list.count else { return nil }
        return list[i + 1]
    }

    // MARK: Readiness before selecting the in-stream rendition

    nonisolated static let probeTimeout: TimeInterval = 1.5
    nonisolated static let pollEvery: Double = 3
    nonisolated static let pollMax: Double = 120
    /// After a stall deselected it: wait at least this long before selecting again.
    nonisolated static let retryAfterStall: Double = 15
    /// At most this many stall deselects per start (then it stays selected, as before).
    nonisolated static let maxStallDeselects = 2

    enum Readiness: Equatable { case selectNow, deferWithToast, keepWaiting, giveUp }

    /// ready → select now; not ready the first time → start without it and show the toast; later checks keep
    /// waiting quietly until 2 min, then select anyway (the video runs by then).
    nonisolated static func readiness(ready: Bool, waited: Double, toastShown: Bool) -> Readiness {
        if ready { return .selectNow }
        if waited >= pollMax { return .giveUp }
        return toastShown ? .keepWaiting : .deferWithToast
    }

    enum StallAction: Equatable { case deselect, ignore }

    /// The player stalled: with the rendition selected and no caption yet, the subtitle is what it waits for.
    nonisolated static func onStall(selected: Bool, captionSeen: Bool, deselects: Int) -> StallAction {
        selected && !captionSeen && deselects < maxStallDeselects ? .deselect : .ignore
    }
}

/// Background subtitle requests that make the server extract an embedded track before it's needed.
@MainActor
final class SubtitlePrewarm {
    static let shared = SubtitlePrewarm()

    enum State: Equatable { case running, finished(Int) }
    private(set) var states: [String: State] = [:]
    private var tasks: [String: Task<Void, Never>] = [:]

    private func log(_ m: String) { DebugLog.write(m) }

    /// The server's subtitle stream for the track, with Cove's sign-in.
    private func request(_ emby: Emby, _ itemId: String, _ sourceId: String, _ index: Int, timeout: TimeInterval) -> URLRequest? {
        guard let u = URL(string: Emby.subtitleStreamPath(server: emby.server, itemId: itemId, sourceId: sourceId,
                                                          index: index, upTo: nil)) else { return nil }
        var r = URLRequest(url: u)
        emby.authorize(&r)
        r.timeoutInterval = timeout
        return r
    }

    private func sourceId(_ emby: Emby, _ itemId: String, _ sourceId: String?) async -> String? {
        if let sourceId { return sourceId }
        return await emby.full(itemId)?.MediaSources?.first?.Id
    }

    /// Starts the prewarm for a track (once per item per session; Jellyfin only). The result is ignored.
    /// Returns the key so a caller can cancel it when leaving.
    @discardableResult
    func start(_ emby: Emby, itemId: String, sourceId: String?, index: Int) -> String? {
        guard emby.isJellyfin else { return nil }
        let k = SubtitlePrewarmRules.key(itemId: itemId, sourceId: sourceId, index: index)
        guard SubtitlePrewarmRules.shouldPrewarm(k, done: Set(states.keys)) else { return k }
        states[k] = .running
        tasks[k] = Task { @MainActor [weak self] in
            let t0 = Date()
            guard let sid = await self?.sourceId(emby, itemId, sourceId),
                  let r = self?.request(emby, itemId, sid, index, timeout: 600) else { self?.states[k] = nil; return }
            var status = 0
            do {
                let (_, resp) = try await Net.session.data(for: r)
                status = (resp as? HTTPURLResponse)?.statusCode ?? 0
            } catch {
                guard let self else { return }
                if Task.isCancelled || (error as? URLError)?.code == .cancelled {
                    self.log("subs: prewarm track \(index) for \(itemId): cancelled after \(String(format: "%.1f", Date().timeIntervalSince(t0))) s")
                    self.states[k] = nil; self.tasks[k] = nil; return
                }
            }
            guard let self else { return }
            self.states[k] = .finished(status)
            self.tasks[k] = nil
            self.log("subs: prewarm track \(index) for \(itemId): HTTP \(status) in \(String(format: "%.1f", Date().timeIntervalSince(t0))) s")
        }
        return k
    }

    /// Leaving the page / player before it finished: stop it (it may run again next time).
    func cancel(_ key: String?) {
        guard let key, states[key] == .running else { return }
        tasks[key]?.cancel()
    }

    /// Whether the track can be read without waiting: a finished prewarm, or the server answers within 1.5 s.
    /// While a prewarm is still running the answer is no (the server is extracting).
    func isReady(_ emby: Emby, itemId: String, sourceId: String?, index: Int) async -> Bool {
        let k = SubtitlePrewarmRules.key(itemId: itemId, sourceId: sourceId, index: index)
        switch states[k] {
        case .finished(let s) where s == 200: return true
        case .running: return false
        default: break   // not asked yet, or it failed: ask the server directly
        }
        guard let sid = await self.sourceId(emby, itemId, sourceId),
              let r = request(emby, itemId, sid, index, timeout: SubtitlePrewarmRules.probeTimeout),
              let (_, resp) = try? await Net.session.data(for: r) else { return false }
        return (resp as? HTTPURLResponse)?.statusCode == 200
    }

    // MARK: Entry points

    /// Detail page: the film's own subtitle choice (Play's track), when it's an embedded text track.
    func prewarmDetail(_ emby: Emby, item: Item, source: MSource?, subIdx: Int) async {
        // A saved copy of the chosen track is checked against the server's (a repair on another Mac)
        if subIdx >= 0 { _ = await emby.checkCachedSubtitle(item.Id, source?.Id, subIdx) }
        guard emby.isJellyfin, subIdx >= 0, let source,
              SubtitlePrewarmRules.needsPrewarm(source.MediaStreams?.first(where: { $0.Index == subIdx })) else { return }
        let k = start(emby, itemId: item.Id, sourceId: source.Id, index: subIdx)
        await holdUntilCancelled(k)
    }

    /// While a film / episode plays: the next one in the player's list, with the language playing now.
    func prewarmNext(_ emby: Emby, after item: Item, list: [Item], currentLang: String?) async {
        guard emby.isJellyfin, let next = SubtitlePrewarmRules.next(after: item, in: list) else { return }
        let d = UserDefaults.standard
        let always = d.bool(forKey: "subAlways") ? d.string(forKey: "subLang") : nil
        guard let f = await emby.full(next.Id), !Task.isCancelled, let src = f.MediaSources?.first,
              let idx = SubtitlePrewarmRules.track(streams: src.MediaStreams ?? [], currentLang: currentLang, alwaysLang: always),
              SubtitlePrewarmRules.needsPrewarm(src.MediaStreams?.first(where: { $0.Index == idx })) else { return }
        log("subs: prewarm next item \(next.Id) (track \(idx))")
        let k = start(emby, itemId: next.Id, sourceId: src.Id, index: idx)
        await holdUntilCancelled(k)
    }

    /// Keeps the caller's task alive while the prewarm runs, and cancels it when the caller is cancelled.
    private func holdUntilCancelled(_ k: String?) async {
        guard let k else { return }
        while states[k] == .running {
            if Task.isCancelled { cancel(k); return }
            try? await Task.sleep(for: .milliseconds(500))
        }
    }
}

extension PlayerModel {
    /// Jellyfin: selects the in-stream rendition only when the track is ready, so the video never waits for it.
    /// Emby: as before.
    func selectWhenSubtitleReady(_ item: AVPlayerItem, _ option: AVMediaSelectionOption, in g: AVMediaSelectionGroup,
                                 idx: Int, gen: Int) {
        guard let emby = embyRef, emby.isJellyfin, !airPlayActive, let r = currentRequest else {
            selectLegibleWhenStarted(item, option, in: g, idx: idx, gen: gen); return
        }
        let itemId = r.item.Id, sourceId = r.sourceId
        let t0 = Date()
        Task { @MainActor [weak self] in
            var toastShown = false
            while true {
                guard let self, gen == self.startGen, self.inStreamSub == idx else { return }
                let ready = await SubtitlePrewarm.shared.isReady(emby, itemId: itemId, sourceId: sourceId, index: idx)
                guard gen == self.startGen, self.inStreamSub == idx else { return }
                let waited = Date().timeIntervalSince(t0)
                switch SubtitlePrewarmRules.readiness(ready: ready, waited: waited, toastShown: toastShown) {
                case .selectNow:
                    if waited > 1 { self.dlog("subs: in-stream track \(idx) ready after \(String(format: "%.1f", waited)) s, selecting") }
                    self.selectLegibleWhenStarted(item, option, in: g, idx: idx, gen: gen)
                    self.watchSubtitleStall(item, option, in: g, idx: idx, gen: gen)
                    return
                case .deferWithToast:
                    toastShown = true
                    self.dlog("subs: in-stream track \(idx) not ready (server still extracting) → video starts without it, checking every \(Int(SubtitlePrewarmRules.pollEvery)) s")
                    SubtitlePrewarm.shared.start(emby, itemId: itemId, sourceId: sourceId, index: idx)
                    self.showInsightToast("Subtitle loading…")
                case .keepWaiting: break
                case .giveUp:
                    self.dlog("subs: in-stream track \(idx) still not ready after \(Int(SubtitlePrewarmRules.pollMax)) s, selecting anyway")
                    self.selectLegibleWhenStarted(item, option, in: g, idx: idx, gen: gen)
                    self.watchSubtitleStall(item, option, in: g, idx: idx, gen: gen)
                    return
                }
                try? await Task.sleep(for: .seconds(SubtitlePrewarmRules.pollEvery))
            }
        }
    }

    /// A stall while the rendition is selected but no caption came yet: deselect it, wait, check again.
    private func watchSubtitleStall(_ item: AVPlayerItem, _ option: AVMediaSelectionOption, in g: AVMediaSelectionGroup,
                                    idx: Int, gen: Int) {
        if let o = subStallObs { NotificationCenter.default.removeObserver(o) }
        subStallObs = NotificationCenter.default.addObserver(forName: .AVPlayerItemPlaybackStalled, object: item,
                                                             queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, gen == self.startGen, self.inStreamSub == idx else { return }
                let action = SubtitlePrewarmRules.onStall(selected: self.inStreamSelected, captionSeen: !self.inStreamFirst,
                                                          deselects: self.subStallDeselects)
                guard action == .deselect else { return }
                self.subStallDeselects += 1
                item.select(nil, in: g)
                self.inStreamSelected = false
                if let o = self.subStallObs { NotificationCenter.default.removeObserver(o); self.subStallObs = nil }
                self.dlog("subs: stall with track \(idx) selected and no caption yet → deselected, retrying in \(Int(SubtitlePrewarmRules.retryAfterStall)) s")
                Task { @MainActor [weak self] in
                    try? await Task.sleep(for: .seconds(SubtitlePrewarmRules.retryAfterStall))
                    guard let self, gen == self.startGen, self.inStreamSub == idx else { return }
                    self.selectWhenSubtitleReady(item, option, in: g, idx: idx, gen: gen)
                }
            }
        }
    }
}

/// Detail page: prewarms the film's subtitle once its choice is known (cancelled when the page closes).
struct SubtitlePrewarmOnDetail: ViewModifier {
    let emby: Emby
    @ObservedObject var model: DetailModel
    func body(content: Content) -> some View {
        content.task(id: model.subIdx) {
            await SubtitlePrewarm.shared.prewarmDetail(emby, item: model.item, source: model.src, subIdx: model.subIdx)
        }
    }
}

/// Player: a minute after the start, prewarms the next film / episode (cancelled when the player closes).
struct SubtitlePrewarmNext: ViewModifier {
    let emby: Emby
    @ObservedObject var ui: PlayerUIModel
    let item: Item
    func body(content: Content) -> some View {
        content.task(id: item.Id + "|" + String(ui.episodes.count)) {
            guard !ui.episodes.isEmpty else { return }
            try? await Task.sleep(for: .seconds(60))   // the current film's own start comes first
            guard !Task.isCancelled else { return }
            let m = ui.player
            let playing = m.inStreamSub ?? m.sub ?? -1
            let cur = m.streams.first(where: { $0.Index == playing })
            await SubtitlePrewarm.shared.prewarmNext(emby, after: item, list: ui.episodes, currentLang: cur.map(subLangName))
        }
    }
}
