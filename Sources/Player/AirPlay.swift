import AVFoundation
import CoreAudio
import Foundation
import IOKit.pwr_mgt

// AirPlay video from the player: AVPlayer's external playback (the route picker sits in the Glass3D bar).
// Cove keeps playing the item (server reports, resume, next episode, SyncPlay unchanged); the TV shows it.
// Subtitles Cove draws over the video (external SRT, extracted SUBRIP) don't reach the TV, so while AirPlay is on a
// text subtitle comes inside the HLS stream (AVPlayer renders it, on the TV) or, when the server leaves it out of
// the stream (Emby, see hlsSubsMissing), is burned in by the server. When AirPlay ends, Cove draws it again.

/// What to do with the current subtitle when AirPlay starts or ends (or the track changes during AirPlay).
enum AirPlaySubAction: Equatable {
    case keep        // nothing to change (no track, image/burned track, or already in the stream)
    case inStream    // restart with the track inside the HLS stream (SubtitleMethod=Hls), rendered by AVPlayer
    case burnIn      // restart with the track burned in by the server (SubtitleMethod=Encode)
    case coveDrawn   // AirPlay ended on a track burned in only for it: restart with Cove drawing it again
}

extension PlayerModel {
    /// The subtitle path while on AirPlay (pure, tested). `path`: how the track is shown now (SubPath with the
    /// request's burnIn). `playingInStream`: its text comes from the stream already. `burnedForAirPlay`: it was
    /// burned in only because of AirPlay. `hls`: the stream is HLS (not Direct Play). `textCodec`: the server can put
    /// the track into the HLS stream as WebVTT.
    nonisolated static func airPlaySubAction(path: SubPath, airPlay: Bool, playingInStream: Bool, burnedForAirPlay: Bool,
                                             hls: Bool, inStreamUnsupported: Bool, textCodec: Bool) -> AirPlaySubAction {
        guard airPlay else { return burnedForAirPlay ? .coveDrawn : .keep }
        switch path {
        case .none, .burnIn: return .keep
        case .inStream, .file, .extraction:
            if playingInStream { return .keep }
            return hls && !inStreamUnsupported && textCodec ? .inStream : .burnIn
        }
    }

    nonisolated static func isTextCodec(_ st: MStream?) -> Bool {
        inStreamTextCodecs.contains((st?.Codec ?? "").lowercased())
    }

    /// The decision for track `idx` in the current state.
    func airPlaySubAction(for idx: Int) -> AirPlaySubAction {
        let st = streams.first { $0.Index == idx }
        return Self.airPlaySubAction(path: Self.subPath(st, burnIn: currentRequest?.burnIn ?? false, directPlay: directPlaySession),
                                     airPlay: airPlayActive, playingInStream: inStreamSub != nil,
                                     burnedForAirPlay: airPlayBurned, hls: !directPlaySession,
                                     inStreamUnsupported: Self.airPlayNoHlsSubs(isJellyfin: embyRef?.isJellyfin ?? false,
                                                                                 known: inStreamUnsupported),
                                     textCodec: Self.isTextCodec(st))
    }

    /// Emby's HLS stream has no rendition for the chosen text track (only "CC"/"Transcribed"), so on AirPlay it goes
    /// straight to burn-in instead of an in-stream try first (pure, tested).
    nonisolated static func airPlayNoHlsSubs(isJellyfin: Bool, known: Bool) -> Bool { known || !isJellyfin }

    /// Seconds isExternalPlaybackActive must stay false before AirPlay counts as ended.
    nonisolated static let airPlayEndDebounce: TimeInterval = 4

    /// AirPlay ended for real (pure, tested): off for the whole debounce and no Cove restart running.
    nonisolated static func airPlayEnded(activeNow: Bool, offFor: TimeInterval, restartInProgress: Bool) -> Bool {
        !activeNow && !restartInProgress && offFor >= airPlayEndDebounce
    }

    // MARK: Route

    /// Watches the player's external playback (AirPlay video).
    func observeAirPlay(_ p: AVPlayer, gen: Int) {
        Self.airPlayMenuModel = self
        p.allowsExternalPlayback = true
        // (usesExternalPlaybackWhileExternalScreenIsActive is iOS/tvOS only)
        airPlayObs = p.observe(\.isExternalPlaybackActive, options: [.initial, .new]) { [weak self] p, _ in
            let on = p.isExternalPlaybackActive
            Task { @MainActor in self?.airPlayChanged(on, gen: gen) }
        }
    }

    /// The AirPlay menu opens for `p` (AirPlayMenu.opened): the ordinary stream replaces the original-only one in the same
    /// AVPlayer, which the picker routes, at the same position (AirPlayFailure.needsStandIn).
    static func airPlayMenuOpened(for p: AVPlayer?) {
        guard let m = airPlayMenuModel, let p, m.player === p else { return }
        if m.airPlayStandIn { m.watchStandIn(); return }
        m.standInForAirPlay(p)
    }

    private func standInForAirPlay(_ p: AVPlayer) {
        guard AirPlayFailure.needsStandIn(originalOnly: playsOriginalOnly, airPlayActive: airPlayActive,
                                          inGroup: embyRef?.syncPlay.group.isInGroup ?? false),
              let u = streamURL else { return }
        let at = StartWaits.currentPosition(playerNow: now, lastGood: lastGoodTime)
        dlog("airplay: menu opened on the original-only playlist: the server's ordinary stream takes its place at \(String(format: "%.2f", at)) s")
        let it = AVPlayerItem(url: u)
        if at > 0 { it.seek(to: CMTime(seconds: at, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero) { _ in } }
        beginStandIn()
        p.replaceCurrentItem(with: it)
        watchStandIn()
    }

    /// Waits for a device to come up; when the menu closes without one the original-only stream returns.
    func watchStandIn() {
        airPlayStandInRun += 1
        let run = airPlayStandInRun, gen = startGen
        Task { @MainActor [weak self] in
            var closedAt: Date?
            while true {
                try? await Task.sleep(for: .milliseconds(500))
                guard let self, run == self.airPlayStandInRun, gen == self.startGen, self.airPlayStandIn, !self.airPlayActive else { return }
                if AirPlayPicker.picking { closedAt = nil; continue }
                if closedAt == nil { closedAt = Date() }
                if AirPlayFailure.standInOver(menuClosedFor: closedAt.map { Date().timeIntervalSince($0) }, airPlayActive: self.airPlayActive) {
                    self.endStandIn("no device picked")
                    return
                }
            }
        }
    }

    func endStandIn(_ why: String) {
        guard airPlayStandIn else { return }
        dlog("airplay: \(why): back to the original-only stream")
        airPlayStandIn = false; airPlayStandInRun += 1
        reopenStream(at: StartWaits.currentPosition(playerNow: now, lastGood: lastGoodTime), solo: true)
    }

    private func airPlayChanged(_ on: Bool, gen: Int) {
        guard gen == startGen else { return }
        if !on, airPlayActive {
            // A brief false (new item on the same player, Cove's own restart) must not end AirPlay: check again later
            airPlayOffSince = airPlayOffSince ?? Date()
            dlog("airplay: external playback active=false\(airPlayRestartInProgress ? " during Cove's restart" : ""): waiting \(Int(Self.airPlayEndDebounce)) s before ending")
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(Self.airPlayEndDebounce + 0.1))
                self?.recheckAirPlayEnd()
            }
            return
        }
        if on {
            airPlayOffSince = nil
            if airPlayAdoptedAt != nil {
                airPlayAdoptedAt = nil
                if let n = AirPlayRoute.deviceName() { airPlayDevice = n }
                dlog("airplay: the route is up on '\(airPlayDevice)' (\(streamKind))")
            }
        }
        applyAirPlayRoute(on)
    }

    /// Ends AirPlay once the route has really stayed off (see airPlayEnded).
    func recheckAirPlayEnd() {
        guard airPlayActive, let since = airPlayOffSince else { return }
        let activeNow = player?.isExternalPlaybackActive ?? false
        if activeNow { airPlayOffSince = nil; dlog("airplay: route still active, not ended"); return }
        if let at = airPlayAdoptedAt {
            // Opened for AirPlay after a failure: the route may come up only once the stream has loaded
            if AirPlayFailure.waitForRoute(waited: Date().timeIntervalSince(at), ready: isReady), error.isEmpty { recheckLater(2); return }
            airPlayAdoptedAt = nil; airPlayOffSince = Date()
            recheckLater(Self.airPlayEndDebounce + 0.1)
            return
        }
        guard Self.airPlayEnded(activeNow: activeNow, offFor: Date().timeIntervalSince(since),
                                restartInProgress: airPlayRestartInProgress) else { return }
        airPlayOffSince = nil
        applyAirPlayRoute(false)
    }

    private func recheckLater(_ seconds: Double) {
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            self?.recheckAirPlayEnd()
        }
    }

    /// "Stop AirPlay": the film goes on on this Mac at the same position. No waiting for the route to stay off, since this
    /// is no brief drop; the new stream gets an AVPlayer of its own, without the route.
    func stopAirPlay() {
        guard airPlayActive, let p = player else { return }
        dlog("airplay: stopped by the user")
        airPlayRestartInProgress = false; airPlayRestartToken += 1
        airPlayOffSince = nil
        p.allowsExternalPlayback = false
        applyAirPlayRoute(false)
    }

    private func applyAirPlayRoute(_ on: Bool) {
        legible?.setNative(on)
        AirPlaySleep.set(on)
        guard on != airPlayActive else { return }
        let before = startGen
        dlog("airplay: route \(on ? "picked" : "gone") while playing: \(streamKind)")
        setAirPlayRoute(on)
        // The running stream isn't one for the TV: it is replaced below, and may fail until then
        if on, !airPlayRelayed { airPlayTriedAt = Date(); airPlayMoveGen = before }
        // Converted only for the AirPlay device: the Mac gets its normal stream back
        let restore = !on && (forcedForAirPlay || airPlayDownsized)
        if !on, forcedForAirPlay { forceTranscode = false; forcedForAirPlay = false }
        Task {
            if !on, !error.isEmpty { dlog("airplay: ended with an error on screen: nothing is started"); return }
            await applyAirPlaySubs()
            // A restart for the subtitle has chosen the stream too: never a second one for the relay
            guard startGen == before else { return }
            await applyAirPlayRelay(force: restore)
            if startGen == before { airPlayMoveGen = nil }
        }
    }

    /// After a failure: opens the film again at the same position on the normal AirPlay path (one restart, the same
    /// AVPlayer). AVPlayer may not have reported the route yet: it is taken as picked, and given up in
    /// recheckAirPlayEnd when it doesn't come (the Mac then plays its normal stream).
    func moveToAirPlay(gen: Int, why: String) {
        airPlayTriedAt = Date(); airPlayMoveGen = gen
        dlog("airplay: opening the film again: \(why)")
        if !airPlayActive {
            airPlayAdoptedAt = Date()
            AirPlaySleep.set(true)
            setAirPlayRoute(true)
        } else if airPlayAdoptedAt != nil {
            airPlayAdoptedAt = Date()   // still waiting for the route: the new stream gets its own time to load
        }
        Task { @MainActor [weak self] in
            guard let self, gen == self.startGen else { return }   // something else started a stream meanwhile
            await self.restartKeepingPosition { _ in }
        }
    }

    private func setAirPlayRoute(_ on: Bool) {
        airPlayActive = on
        if !on { airPlayAdoptedAt = nil; airPlayBare = 0; airPlayBareAt = nil }
        if on { airPlayDevice = AirPlayRoute.deviceName() ?? "AirPlay device" }
        dlog("airplay: \(on ? "route picked, external playback active=\(player?.isExternalPlaybackActive ?? false) on '\(airPlayDevice)'" : "ended, back on the Mac (external playback active=false)")")
        if on { AirPlayMenu.closed("menu closed (route active)") }
        else {
            // Session over: no reuse of this AVPlayer for a later item, and a fresh picker for the next connect
            let s = AirPlayReconnect.ended(AirPlayReconnect.State(handoffPresent: Self.airPlayHandoff != nil, pickerNeedsRebuild: false))
            if !s.handoffPresent, let h = Self.airPlayHandoff { Self.airPlayHandoff = nil; Self.releaseAirPlayPlayer(h.player, why: "session ended") }
            if s.pickerNeedsRebuild { AirPlayPicker.markForRebuild() }
        }
    }

    /// Brings the current subtitle onto the right path for AirPlay on/off (one restart at the position at most).
    func applyAirPlaySubs() async {
        guard let idx = sub, !isImageSub(idx) else { airPlayBurned = airPlayActive && airPlayBurned; return }
        // Text subtitle: Cove's local HLS with a WebVTT rendition while AirPlay runs (AirPlayLocalHLS.swift)
        if !airPlayActive, airPlayLocalSub != nil {
            if airPlayRestartInProgress { dlog("airplay: restart in progress, local HLS kept"); return }
            dlog("airplay: ended: local HLS stopped, Cove draws subtitle track \(idx) again")
            endAirPlayLocal()
            await restartKeepingPosition { $0.sub = idx; $0.burnIn = false }
            return
        }
        if airPlayActive, !directPlaySession, let r = currentRequest, airPlayLocalChoice(r) != nil {
            if airPlayLocalSub == idx { legible?.setNative(true); return }
            dlog("airplay: subtitle track \(idx) → local HLS")
            await restartKeepingPosition { $0.sub = idx; $0.burnIn = false }
            return
        }
        let action = airPlaySubAction(for: idx)
        dlog("airplay: subtitle track \(idx) → \(action)")
        if action == .coveDrawn, airPlayRestartInProgress {   // no flip back during Cove's own AirPlay restart
            dlog("airplay: restart in progress, not switching back to Cove-drawn subtitles"); return
        }
        switch action {
        case .keep: legible?.setNative(airPlayActive)
        case .inStream: await restartKeepingPosition { $0.sub = idx; $0.burnIn = false }
        case .burnIn:
            if let e = embyRef, !e.isJellyfin { Self.hlsSubsMissing.insert(e.server) }
            airPlayBurnPending = true
            await restartKeepingPosition { $0.sub = idx; $0.burnIn = true }
        case .coveDrawn:
            airPlayBurned = false
            await restartKeepingPosition { $0.sub = idx; $0.burnIn = false }
        }
    }

    // MARK: Next episode keeps the route

    /// The AirPlaying AVPlayer, handed from a player that stopped to the next start (next episode, a restart):
    /// the route belongs to the AVPlayer, so a new one would drop back to the Mac.
    static var airPlayHandoff: (player: AVPlayer, at: Date)?

    /// Cove restarts (subtitle changes) preparing the next item for the stashed player: while > 0 the hand-off
    /// is kept even past its 8 s (an embedded track's download can take longer), up to a minute.
    static var airPlayHandoffHeld = 0

    /// What a subtitle change during AirPlay does (pure, tested): never the close path.
    enum AirPlayTrackSwitch: Equatable { case switchedInStream, restartKeepingPlayer, normal }

    nonisolated static func airPlayTrackSwitch(airPlay: Bool, switchedInStream: Bool) -> AirPlayTrackSwitch {
        guard airPlay else { return .normal }
        return switchedInStream ? .switchedInStream : .restartKeepingPlayer
    }

    /// Whether the hand-off timer closes the stashed AirPlay player (pure, tested): only when nobody took it, no
    /// Cove restart holds it, or a held one is a minute old.
    nonisolated static func airPlayHandoffRelease(taken: Bool, held: Bool, age: TimeInterval) -> Bool {
        if taken { return false }
        return !held || age >= 60
    }

    static func stashAirPlay(_ p: AVPlayer) {
        let at = Date()
        airPlayHandoff = (p, at)
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(8))
            while let h = airPlayHandoff, h.at == at,
                  !airPlayHandoffRelease(taken: false, held: airPlayHandoffHeld > 0, age: Date().timeIntervalSince(at)) {
                DebugLog.write("airplay: hand-off kept: a subtitle restart is still preparing (\(Int(Date().timeIntervalSince(at))) s)")
                try? await Task.sleep(for: .seconds(2))
            }
            guard let h = airPlayHandoff, h.at == at else { return }
            // Nobody took it: the player was closed. Stop the TV and let the Mac sleep again.
            airPlayHandoff = nil
            releaseAirPlayPlayer(h.player, why: "hand-off not taken")
            AirPlayPicker.markForRebuild()
            AirPlaySleep.set(false)
            DebugLog.write("airplay: player closed, route released")
        }
    }

    /// Fully lets go of an AVPlayer that had the AirPlay route (no item, no external playback, no references).
    static func releaseAirPlayPlayer(_ p: AVPlayer, why: String) {
        p.pause()
        p.replaceCurrentItem(with: nil)
        p.allowsExternalPlayback = false
        DebugLog.write("airplay: player \(AirPlayPicker.shortId(p)) released (\(why))")
    }

    static var airPlayHandoffFresh: Bool {
        airPlayHandoff.map { Date().timeIntervalSince($0.at) < 8 || airPlayHandoffHeld > 0 } ?? false
    }

    static func takeAirPlayHandoff() -> AVPlayer? {
        guard airPlayHandoffFresh, let h = airPlayHandoff else { airPlayHandoff = nil; return nil }
        airPlayHandoff = nil
        return h.player
    }
}

/// AirPlay session start/end bookkeeping (pure, tested): what must be cleared when a session ends so the next
/// connect in the same launch gets a clean AVPlayer and a fresh route picker.
enum AirPlayReconnect {
    struct State: Equatable {
        var handoffPresent: Bool        // an AVPlayer stashed for reuse ("reusing the AirPlay player")
        var pickerNeedsRebuild: Bool
    }
    /// Session ended: drop the reusable player, rebuild the picker.
    nonisolated static func ended(_ s: State) -> State { State(handoffPresent: false, pickerNeedsRebuild: true) }
    /// Session started: the picker in use is the good one.
    nonisolated static func started(_ s: State) -> State { State(handoffPresent: s.handoffPresent, pickerNeedsRebuild: false) }
    /// Rebuild the picker now? Only when marked and never while it routes a player to the TV.
    nonisolated static func rebuildPicker(needsRebuild: Bool, externalActive: Bool) -> Bool { needsRebuild && !externalActive }
    /// Whether a new item may reuse the stashed player (only while that session is still on).
    nonisolated static func reuseHandoff(handoffPresent: Bool, fresh: Bool, sessionActive: Bool) -> Bool {
        handoffPresent && fresh && sessionActive
    }
    /// A dropped player (not kept for an AirPlay restart, not stashed) that was AirPlay-capable is released fully.
    nonisolated static func releaseOnStop(stashed: Bool, keptForRestart: Bool) -> Bool { !stashed && !keptForRestart }
}

/// No idle sleep while AirPlay plays (the Mac feeds the TV); the display may sleep.
@MainActor
enum AirPlaySleep {
    private static var id: IOPMAssertionID = 0
    private(set) static var held = false

    static func set(_ on: Bool) {
        TvRouteState.setAirPlay(on)   // Settings locks the TV choice while AirPlay runs (TvTarget.swift)
        if on == held { return }
        if on {
            var a: IOPMAssertionID = 0
            let r = IOPMAssertionCreateWithName(kIOPMAssertionTypeNoIdleSleep as CFString,
                                                IOPMAssertionLevel(kIOPMAssertionLevelOn), "Cove AirPlay" as CFString, &a)
            guard r == kIOReturnSuccess else { DebugLog.write("airplay: sleep assertion failed (\(r))"); return }
            id = a; held = true
            DebugLog.write("airplay: Mac sleep prevented")
        } else {
            IOPMAssertionRelease(id)
            id = 0; held = false
            DebugLog.write("airplay: Mac sleep allowed again")
        }
    }
}

/// The AirPlay device's name. macOS has no AVAudioSession route; while AirPlaying the system audio output is
/// usually the AirPlay device, so its name is read from CoreAudio when its transport type is AirPlay.
enum AirPlayRoute {
    static func deviceName() -> String? {
        var addr = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultOutputDevice,
                                              mScope: kAudioObjectPropertyScopeGlobal,
                                              mElement: kAudioObjectPropertyElementMain)
        var dev = AudioObjectID(0)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &dev) == noErr else { return nil }
        var transport: UInt32 = 0
        size = UInt32(MemoryLayout<UInt32>.size)
        addr.mSelector = kAudioDevicePropertyTransportType
        guard AudioObjectGetPropertyData(dev, &addr, 0, nil, &size, &transport) == noErr,
              transport == kAudioDeviceTransportTypeAirPlay else { return nil }
        var name: CFString? = nil
        size = UInt32(MemoryLayout<CFString?>.size)
        addr.mSelector = kAudioObjectPropertyName
        let r = withUnsafeMutablePointer(to: &name) { AudioObjectGetPropertyData(dev, &addr, 0, nil, &size, $0) }
        guard r == noErr, let n = name.map({ $0 as String }), !n.isEmpty else { return nil }
        return n
    }
}
