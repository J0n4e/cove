import AVFoundation
import Foundation

// The player side of AirPlay's local HLS (Player/AirPlayLocalHLS.swift): decide it in start(), build and serve the
// local master around the server's stream, select its WebVTT rendition, fall back to the server's burn-in once.

/// Cues that may arrive after the local HLS already started (a slow embedded-track extraction).
@MainActor
private final class LateCues { var cues: [Cue]?; var done = false; var late = false }

extension PlayerModel {
    /// Half-second ticks the local HLS waits for a track's cues before starting without them (6 s).
    nonisolated static let airPlayCueWaitTicks = 12

    /// "embedded SubRip" / "external SubRip": what a track is, for the log and toasts.
    nonisolated static func subSourceLabel(_ st: MStream) -> String {
        "\(st.IsExternal == true ? "external" : "embedded") \(st.Codec ?? "?") #\(st.Index)"
    }

    /// Films whose local master didn't load once: burn-in from then on.
    static var airPlayLocalFailedItems: Set<String> = []

    /// The text track start() serves through the local HLS (nil: not this path).
    func airPlayLocalChoice(_ req: PlayRequest) -> Int? {
        guard let s = req.sub, !req.burnIn else { return nil }
        let c = AirPlayHLS.choice(airPlay: airPlayActive, hasSub: true, image: isImageSub(s), directPlay: false,
                                  failedBefore: Self.airPlayLocalFailedItems.contains(req.item.id))
        return c == .localHLS ? s : nil
    }

    /// Builds Cove's local master around the server stream `u` (fetched without subtitles) and serves it with the
    /// WebVTT rendition of track `s`. nil: couldn't (the caller burns it in instead).
    func airPlayLocalURL(_ emby: Emby, server u: URL, track s: Int, req: PlayRequest, gen: Int, start startAt: Double = 0) async -> URL? {
        var r = URLRequest(url: u)
        r.timeoutInterval = 30
        guard let (d, resp) = try? await Net.session.data(for: r), (resp as? HTTPURLResponse)?.statusCode == 200,
              let served = String(data: d, encoding: .utf8) else {
            dlog("airplay: local HLS: the server's master playlist didn't load"); return nil
        }
        guard gen == startGen else { return nil }
        // HDR: only the original, not the conversion Jellyfin offers next to it with a label no 4K video can have
        // (always for a device: `usable` is about this Mac's own player)
        let only = OriginalVariant.filter(served, base: u) ?? served
        let text = airPlayBareNow > 0 ? AirPlayFailure.bareMaster(only, keepRange: airPlayBareNow == 1) : only
        dlog("airplay: offered to the TV: \(AirPlayFailure.offered(text))")
        var dur = Double(req.item.RunTimeTicks ?? 0) / 10_000_000
        if dur <= 0, let v = AirPlayHLS.firstVariant(text), let vu = URL(string: AirPlayHLS.absolute(v, base: u)),
           let (vd, _) = try? await Net.session.data(from: vu), let vt = String(data: vd, encoding: .utf8) {
            dur = AirPlayHLS.totalDuration(vt)
        }
        if dur <= 0 { dur = 4 * 3600 }
        let st = streams.first { $0.Index == s }
        let cues = await airPlayCues(emby, req, s, gen: gen)
        guard gen == startGen else { return nil }
        let name = st.map(subLangName) ?? "Subtitles"
        let lang = Self.normLang(st?.Language)
        let ts = AirPlayHLS.mpegts   // fallback; serveHLS measures the server's real start PTS
        guard let url = await CastSubtitleServer.shared.serveHLS(
            master: { AirPlayHLS.master(text, serverURL: u, subsURI: $0, name: name, lang: lang, link: $1) },
            cues: cues ?? [], duration: dur, offsetMs: subOffset, mpegts: ts, start: startAt,
            server: URL(string: emby.server), auth: Self.airPlayRelayAuth(emby), warm: airPlayBareNow > 0) else {
            dlog("airplay: local HLS couldn't be served (no server, LAN address or master)"); return nil
        }
        guard gen == startGen else { return nil }
        airPlayLocalSub = s; airPlayLocalName = name; airPlayLocalAt = Date()
        dlog("airplay: local HLS with subtitle \(s) (\(cues?.count ?? 0) cues) at \(url.host ?? "?"):\(url.port ?? 0), \(AirPlayHLS.segmentCount(duration: dur)) segments of \(Int(AirPlayHLS.segmentLength)) s, X-TIMESTAMP-MAP MPEGTS:\(CastSubtitleServer.shared.hlsTimestampMpegts) (start \(String(format: "%.2f", startAt)) s, \(st.map { Self.subSourceLabel($0) } ?? "unknown track"))")
        return url
    }

    /// The track's cues: cached, else downloaded (waiting a few seconds at most; later ones are served when they
    /// come). The wait is short: while it runs the AirPlaying AVPlayer sits in the hand-off, and a long embedded
    /// extraction (owner log: 22 s for track 4) used to outlast it and drop the route.
    private func airPlayCues(_ emby: Emby, _ req: PlayRequest, _ s: Int, gen: Int) async -> [Cue]? {
        let st = streams.first { $0.Index == s }
        dlog("airplay: cues for subtitle \(s) (\(st.map { Self.subSourceLabel($0) } ?? "unknown track")) from \(Emby.subtitleSourceKey(req.item.id, req.sourceId ?? "?", s))")
        if let c = emby.cachedCues(req.item.id, req.sourceId, s) { return c }
        let box = LateCues()
        Task { @MainActor [weak self] in
            box.cues = await emby.subtitleCues(req.item.id, req.sourceId, s)
            box.done = true
            guard box.late, let self, gen == self.startGen, self.airPlayLocalSub == s, let c = box.cues else { return }
            CastSubtitleServer.shared.updateHLSCues(c, offsetMs: self.subOffset)
            self.dlog("airplay: subtitle \(s) cues arrived late (\(c.count) cues), served now")
        }
        for _ in 0..<Self.airPlayCueWaitTicks where !box.done { try? await Task.sleep(for: .milliseconds(500)) }
        if !box.done { box.late = true; dlog("airplay: subtitle \(s) still downloading: starting, cues follow") }
        return box.cues
    }

    /// The local item is ready: select its WebVTT rendition, rendered by AVPlayer (on the TV).
    func selectAirPlayLocal(_ item: AVPlayerItem, gen: Int) {
        guard let s = airPlayLocalSub else { return }
        Task { @MainActor [weak self] in
            let g = try? await item.asset.loadMediaSelectionGroup(for: .legible)
            guard let self, gen == self.startGen, self.airPlayLocalSub == s else { return }
            guard let g else { self.dlog("airplay: no legible group in the local HLS"); return }
            let opts = g.options.filter { $0.mediaType != .closedCaption && !$0.displayName.localizedCaseInsensitiveContains("transcribed") }
            guard let o = opts.first(where: { $0.displayName == self.airPlayLocalName }) ?? opts.first else {
                self.dlog("airplay: the local HLS has no subtitle option"); return
            }
            item.select(o, in: g)
            self.legibleGroup = g   // "Off" deselects it (stopInStream)
            self.dlog("airplay: legible option selected ('\(o.displayName)', track \(s))")
        }
    }

    /// The local master failed to load: burn it in by the server instead, once per film. True: handled.
    func airPlayLocalFailed(gen: Int) -> Bool {
        guard let s = airPlayLocalSub, gen == startGen, let r = currentRequest,
              !isReady || Date().timeIntervalSince(airPlayLocalAt) < 10 else { return false }
        airPlayLocalSub = nil
        Self.airPlayLocalFailedItems.insert(r.item.id)
        CastSubtitleServer.shared.stopHLS()
        dlog("airplay: local HLS didn't load: falling back to the server's burn-in for track \(s) (once)")
        airPlayBurnPending = true
        Task { @MainActor [weak self] in await self?.restartKeepingPosition { $0.sub = s; $0.burnIn = true } }
        return true
    }

    /// Stops serving the local HLS / the relay (player closed, another path).
    func endAirPlayLocal() {
        guard airPlayLocalSub != nil || airPlayRelayed else { return }
        airPlayLocalSub = nil; airPlayRelayed = false
        CastSubtitleServer.shared.stopHLS()
    }

    // MARK: Relay (Player/AirPlayRelay.swift): the TV never gets a link with the token

    /// The headers the relay sends to the server instead of the token in the link (both forms Emby and Jellyfin take).
    static func airPlayRelayAuth(_ emby: Emby) -> [String: String] {
        guard !emby.token.isEmpty else { return [:] }
        return ["X-Emby-Token": emby.token, "Authorization": emby.authHeader + ", Token=\"\(emby.token)\""]
    }

    /// The server stream `u` relayed through this Mac (nil: the relay couldn't start).
    func airPlayRelayURL(_ emby: Emby, server u: URL, start startAt: Double = 0) async -> URL? {
        await CastSubtitleServer.shared.serveRelay(u, server: URL(string: emby.server), auth: Self.airPlayRelayAuth(emby),
                                                   originalOnly: true, bare: airPlayBareNow, start: startAt, warm: airPlayBareNow > 0)
    }

    /// The master form (AirPlayFailure.nextBare) the device took for 4K originals, SDR and HDR apart: the next one starts
    /// with it instead of being refused first. Forgotten when a device refuses it, and when Cove quits.
    static var airPlayBareWorked: [String: Int] = [:]
    var airPlayBareKey: String { sourceIsHDR ? "hdr" : "sdr" }
    var airPlayBareNow: Int {
        if airPlayBare > 0 || forceTranscode { return airPlayBare }
        let w = streams.first { $0.`Type` == "Video" }?.Width ?? 0
        return AirPlayFailure.firstBare(worked: Self.airPlayBareWorked[airPlayBareKey], hdr: sourceIsHDR,
                                        screenIsHDR: Self.screenIsHDR, wide: w > 1920)
    }

    func noteAirPlayAccepted() {
        let w = streams.first { $0.`Type` == "Video" }?.Width ?? 0
        guard airPlayActive, airPlayBare > 0, !forceTranscode, !videoConverted, w > 1920 else { return }
        Self.airPlayBareWorked[airPlayBareKey] = airPlayBare
        dlog("airplay: the device took the original (\(airPlayBareKey), master form \(airPlayBare)): used first from now on")
    }

    /// AirPlay started or ended on a stream that isn't on the matching path yet: restart at the position, so the TV
    /// plays through the relay (or the Mac straight from the server again). `force`: even without a relay to leave.
    func applyAirPlayRelay(force: Bool = false) async {
        guard force || airPlayActive != airPlayRelayed, currentRequest != nil, player != nil else { return }
        if !airPlayActive, airPlayRestartInProgress { return }
        dlog(airPlayActive ? "airplay: stream moves to the relay through this Mac" : "airplay: ended: stream straight from the server again")
        await restartKeepingPosition { _ in }
    }
}
