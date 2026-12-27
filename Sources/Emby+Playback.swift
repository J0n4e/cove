import Foundation
import os

extension Emby {
    // MARK: Playback

    private func absolute(_ path: String, noCopy: Bool = false) -> URL? {
        var s = path.hasPrefix("http") ? path : server + (path.hasPrefix("/") ? path : "/" + path)
        // The token goes only to the server we signed in to, never to another host named in a server reply
        let ours = URL(string: s).flatMap { u in URL(string: server).map { Net.sameOrigin(u, $0) } } ?? false
        if ours, !s.contains("api_key=") && !s.contains("ApiKey=") { s += (s.contains("?") ? "&" : "?") + keyName + "=" + token }
        if noCopy { s = Self.withoutVideoCopy(s) }
        return URL(string: s)
    }

    /// Without a quality chosen by the user, a converted video is limited to this. A 4K source would otherwise
    /// be converted at up to ~100 Mbit/s, more than most networks carry and far more than the picture needs.
    nonisolated static let defaultConversionBitrate = 40_000_000

    /// Whether a stream URL gets the width/bitrate caps. Servers refuse to copy the video when the requested
    /// VideoBitrate is below the source's or MaxWidth below its width, so the caps go on only when converting is
    /// wanted anyway: a quality chosen by the user (1080p/720p/480p), or a conversion that is forced (burned-in
    /// subtitle, HDR tone mapping, retry after an error). With "Original"
    /// (nil/0) nothing is added and the server may copy the video.
    static func shouldCap(maxBitrate: Int?, forcedConversion: Bool) -> Bool {
        (maxBitrate ?? 0) > 0 || forcedConversion
    }

    /// A converted video in a Watch together group: 12 Mbps up to 1080p. That is about 0.24 bits per pixel at 24 frames
    /// a second, enough for H.264 to look clean, while 40 Mbps next to the other Mac's original 4K (64 Mbps) is more than
    /// the server's line was seen carrying (73 Mbps). Larger pictures get more, less than in proportion to their
    /// pixels (they compress better): 18 Mbps at 1440p, 33 at 4K, never above the usual limit.
    nonisolated static func groupConversionBitrate(width: Int?) -> Int {
        let w = Double(max(1920, width ?? 1920))
        return min(defaultConversionBitrate, Int(12 * pow(w / 1920, 1.5)) * 1_000_000)
    }

    /// The limit for this start; nil: as without a group. Only when the video is converted anyway (`converts`) and
    /// the user hasn't chosen a quality.
    nonisolated static func groupConversionLimit(inGroup: Bool, converts: Bool, userQuality: Int, width: Int?) -> Int? {
        inGroup && converts && userQuality <= 0 ? groupConversionBitrate(width: width) : nil
    }

    /// The video bitrate a stream URL asks the server for (nil: none named)
    nonisolated static func videoBitrate(_ url: String) -> Int? {
        URLComponents(string: url)?.queryItems?.first { $0.name.lowercased() == "videobitrate" }.flatMap { Int($0.value ?? "") }
    }

    /// Applies the caps when `shouldCap` says so: the user's bitrate, else `defaultConversionBitrate`.
    /// `groupLimit`: see groupConversionLimit.
    static func capIfWanted(_ url: String, maxWidth: Int?, maxBitrate: Int?, forcedConversion: Bool, groupLimit: Int? = nil) -> String {
        guard shouldCap(maxBitrate: maxBitrate, forcedConversion: forcedConversion) else { return url }
        let usual = (maxBitrate ?? 0) > 0 ? maxBitrate! : defaultConversionBitrate
        let b = forcedConversion ? min(usual, groupLimit ?? usual) : usual
        return capConversion(url, maxWidth: maxWidth, maxBitrate: b)
    }

    /// Limits what the server encodes when it converts the video: no wider than the screen, no more than
    /// `maxBitrate`. Only used through `capIfWanted` (the caps can stop the server from copying the video).
    static func capConversion(_ url: String, maxWidth: Int?, maxBitrate: Int) -> String {
        guard var c = URLComponents(string: url) else { return url }
        var q = c.queryItems ?? []
        if let w = maxWidth, w > 0 {
            let cur = q.first { $0.name.lowercased() == "maxwidth" }.flatMap { Int($0.value ?? "") }
            q.removeAll { $0.name.lowercased() == "maxwidth" }
            q.append(URLQueryItem(name: "MaxWidth", value: String(min(w, cur ?? w))))
        }
        let vb = q.first { $0.name.lowercased() == "videobitrate" }.flatMap { Int($0.value ?? "") }
        q.removeAll { $0.name.lowercased() == "videobitrate" }
        q.append(URLQueryItem(name: "VideoBitrate", value: String(min(maxBitrate, vb ?? maxBitrate))))
        c.queryItems = q
        return encodePlus(c) ?? url
    }

    /// URLComponents.queryItems leaves '+' as is, which servers read as a space; a value the server sent
    /// as %2B would come back changed. Re-encode it, the same way `get()` does.
    static func encodePlus(_ c: URLComponents) -> String? {
        var c = c
        c.percentEncodedQuery = c.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        return c.string
    }

    /// Asks the server to re-encode the video instead of copying it. Only for the retry after a playback error;
    /// a resume keeps the copy (see ResumeStrategy).
    static func withoutVideoCopy(_ url: String) -> String {
        guard var c = URLComponents(string: url) else { return url }
        var q = (c.queryItems ?? []).filter { $0.name.lowercased() != "allowvideostreamcopy" }
        q.append(URLQueryItem(name: "AllowVideoStreamCopy", value: "false"))
        c.queryItems = q
        return encodePlus(c) ?? url
    }

    /// A burned-in subtitle needs the video re-encoded: with stream copy allowed, Emby copies an h264 source and
    /// silently drops SubtitleMethod=Encode (owner: Cast/AirPlay burn-in played with no subtitles). Emby and
    /// Jellyfin (DynamicHls) both read AllowVideoStreamCopy / EnableAutoStreamCopy on master.m3u8.
    nonisolated static func forBurnIn(_ url: String) -> String {
        guard var c = URLComponents(string: url) else { return url }
        let drop: Set<String> = ["allowvideostreamcopy", "enableautostreamcopy"]
        var q = (c.queryItems ?? []).filter { !drop.contains($0.name.lowercased()) }
        q.append(URLQueryItem(name: "AllowVideoStreamCopy", value: "false"))
        q.append(URLQueryItem(name: "EnableAutoStreamCopy", value: "false"))
        if !q.contains(where: { $0.name.lowercased() == "videocodec" }) { q.append(URLQueryItem(name: "VideoCodec", value: "h264")) }
        c.queryItems = q
        c.percentEncodedQuery = c.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        return c.string ?? url
    }

    /// The subtitle/copy parameters of a stream URL, for the log (never the token).
    nonisolated static func burnInLog(_ url: String) -> String {
        let keep: Set<String> = ["subtitlestreamindex", "subtitlemethod", "allowvideostreamcopy", "enableautostreamcopy", "videocodec"]
        let q = URLComponents(string: url)?.queryItems ?? []
        return q.filter { keep.contains($0.name.lowercased()) }.map { "\($0.name)=\($0.value ?? "")" }.joined(separator: "&")
    }

    /// The server ignores the requested subtitle and burns in the user's default track,
    /// so force the chosen track into the transcode URL (or strip subtitles when "Off").
    /// `method`: "Encode" burns the track in; "Hls" adds it to the master playlist as WebVTT segments.
    static func fixSubtitle(_ url: String, _ sub: Int?, method: String = "Encode") -> String {
        guard var c = URLComponents(string: url) else { return url }
        var q = (c.queryItems ?? []).filter { $0.name != "SubtitleStreamIndex" && $0.name != "SubtitleMethod" }
        if let sub {
            q.append(URLQueryItem(name: "SubtitleStreamIndex", value: String(sub)))
            q.append(URLQueryItem(name: "SubtitleMethod", value: method))
        }
        c.queryItems = q
        return encodePlus(c) ?? url
    }

    /// Downloads a subtitle track as SRT (the server converts embedded text subs too).
    /// Returns nil for image subtitles (PGS etc.) that can't be converted.
    /// `upTo`: only the cues up to this many seconds. The server reads an embedded track from the start of the
    /// file up to there and stops (about a second per minute of film), so the first minutes come back quickly; the
    /// start position it takes is ignored. Whole tracks are kept on disk, so a film opened again has them at once.
    /// The subtitle a stream URL asks for: a burned-in track (`sub`) wins, else an in-stream one (`hlsSub`).
    static func streamSubtitle(_ req: PlayRequest) -> (index: Int?, method: String) {
        if let s = req.sub { return (s, "Encode") }
        if let s = req.hlsSub { return (s, "Hls") }
        return (nil, "Encode")
    }

    /// A request whose subtitle is burned in (`sub`) gets the forced video conversion; logged without the token.
    static func burnInIfNeeded(_ url: String, _ req: PlayRequest) -> String {
        guard req.sub != nil else { return url }
        let u = forBurnIn(url)
        DebugLog.write("subs: burn-in params \(burnInLog(u))")
        return u
    }

    /// Applies `streamSubtitle` to a stream URL the server gave.
    static func subtitleURL(_ url: String, _ req: PlayRequest) -> String {
        let s = streamSubtitle(req)
        return fixSubtitle(url, s.index, method: s.method)
    }

    /// The HLS profile for the server. HEVC (4K, HDR) must come in fMP4 segments: AVPlayer rejects HEVC inside
    /// MPEG-TS (CoreMedia -12927 on the first segment). With fMP4 the server can pass a 4K HDR video through
    /// unchanged, and Apple Silicon decodes it in hardware. Everything else keeps the proven TS + H.264 profile.
    /// The codec order matters: the server copies the video when its codec is listed, and when it has to convert
    /// it uses the first one (H.264, which every server can encode quickly).
    ///
    /// Audio: every codec AVPlayer plays in that container is copied unchanged (surround and Atmos kept). AC3/EAC3
    /// play in TS and fMP4; FLAC/ALAC only in fMP4. DTS and TrueHD aren't listed, so only they are converted, to
    /// the first codec listed (EAC3, up to 5.1). `safeAudio` (the retry after AVPlayer failed) goes back to the
    /// old, proven stereo AAC.
    static let fmp4AudioCodecs = "eac3,ac3,aac,flac,alac,mp3"
    static let tsAudioCodecs = "eac3,ac3,aac,mp3"
    static let maxAudioChannels = "8"

    /// `everyKeyframe` (Jellyfin, HEVC passed through): a segment per keyframe. With the default 6 s the server's
    /// playlist and its remux cut the film at different places (up to 5 s apart); with 1 s they matched in every
    /// segment measured (170 in 5 films), and the first one after a jump is smaller.
    static func transcodingProfile(hevc: Bool, safeAudio: Bool = false, everyKeyframe: Bool = false) -> [String: Any] {
        var p: [String: Any] = [
            "Container": hevc ? "mp4" : "ts", "Type": "Video",
            "AudioCodec": safeAudio ? "aac" : (hevc ? fmp4AudioCodecs : tsAudioCodecs),
            "VideoCodec": hevc ? "h264,hevc" : "h264",
            "Context": "Streaming", "Protocol": "hls", "MaxAudioChannels": safeAudio ? "2" : maxAudioChannels,
            "MinSegments": "1", "BreakOnNonKeyFrames": true,
        ]
        if hevc, everyKeyframe { p["SegmentLength"] = 1 }
        return p
    }

    /// Codec conditions. macOS can't decode 10-bit H.264 (Hi10P): the server converts it. AC3/EAC3 carry at most
    /// 5.1 (the ffmpeg encoders can't write more), so a converted 7.1 DTS/TrueHD track comes out as 5.1 EAC3.
    static func codecProfiles() -> [[String: Any]] {
        [["Type": "Video", "Codec": "h264", "Conditions": [
            ["Condition": "LessThanEqual", "Property": "VideoBitDepth", "Value": "8", "IsRequired": false]]],
         ["Type": "VideoAudio", "Codec": "ac3,eac3", "Conditions": [
            ["Condition": "LessThanEqual", "Property": "AudioChannels", "Value": "6", "IsRequired": false]]]]
    }

    /// Asks the server how to play the item for AVPlayer: direct play for MP4/MOV, otherwise HLS transcode
    /// (also used whenever a subtitle, a different audio track or a lower quality is chosen).
    /// `hevc`: the source video is HEVC, so ask for fMP4 segments that may carry it unchanged.
    /// `maxWidth`: the screen's width in pixels; a video the server converts is scaled down to it.
    enum PlaybackInfoStatus: Equatable { case ok, sessionEnded, serverError(Int) }

    /// How to treat the PlaybackInfo reply's HTTP status. No status (network error): carry on with the fallback.
    nonisolated static func playbackInfoStatus(_ code: Int?) -> PlaybackInfoStatus {
        guard let code, !(200..<300).contains(code) else { return .ok }
        return code == 401 ? .sessionEnded : .serverError(code)
    }

    /// `convert`: the server has to convert the video anyway (HDR tone mapping, retry after an error), so the
    /// width/bitrate caps apply (see `shouldCap`). `safeAudio`: stereo AAC only (retry after AVPlayer failed).
    func resolveStream(_ req: PlayRequest, direct: Bool = true, reencode: Bool = false, hevc: Bool = false,
                       maxWidth: Int? = nil, convert: Bool = false, safeAudio: Bool = false, groupLimit: Int? = nil) async -> URL? {
        let id = req.item.id
        let canDirect = direct && !req.transcode
        // A burned-in subtitle (`sub`): Encode-only subtitle profiles and no direct play/stream, or Emby copies
        // the video and drops the subtitle (see BurnInPlaybackInfo.swift).
        let burning = req.sub != nil
        var profile: [String: Any] = [
            "Name": "Cove Mac",
            "MaxStreamingBitrate": req.maxBitrate ?? 120_000_000,
            "DirectPlayProfiles": canDirect
                ? [["Container": "mp4,m4v,mov", "Type": "Video", "VideoCodec": "h264,hevc", "AudioCodec": "aac,ac3,eac3,mp3"]]
                : [[String: Any]](),
            "TranscodingProfiles": [Self.transcodingProfile(hevc: hevc, safeAudio: safeAudio,
                                                              everyKeyframe: isJellyfin && !convert && !reencode && !burning && req.maxBitrate == nil)],
            "CodecProfiles": Self.codecProfiles(),
            // vtt/Hls: embedded text tracks can come inside the HLS stream (see PlayRequest.hlsSub)
            "SubtitleProfiles": [["Format": "vtt", "Method": "Hls"]]
                + ["srt", "subrip", "ass", "ssa", "vtt", "pgs", "pgssub", "dvdsub"].map { ["Format": $0, "Method": "Encode"] }
        ]
        var qi = [URLQueryItem(name: "UserId", value: userId),
                  URLQueryItem(name: "IsPlayback", value: "true"),
                  URLQueryItem(name: "AutoOpenLiveStream", value: "true")]
        if let v = req.sourceId { qi.append(URLQueryItem(name: "MediaSourceId", value: v)) }
        if let v = req.audio { qi.append(URLQueryItem(name: "AudioStreamIndex", value: String(v))) }
        if let s = req.sub {
            profile["DirectPlayProfiles"] = [[String: Any]]()
            profile["SubtitleProfiles"] = Self.burnInSubtitleProfiles()
            let b = Self.burnInQuery(userId: userId, sourceId: nil, sub: s, audio: nil, start: nil,
                                     maxBitrate: req.maxBitrate ?? 120_000_000)
            qi += b.filter { !["UserId", "IsPlayback", "AutoOpenLiveStream"].contains($0.name) }
        } else if let v = req.maxBitrate { qi.append(URLQueryItem(name: "MaxStreamingBitrate", value: String(v))) }
        guard var c = URLComponents(string: "\(server)/Items/\(id)/PlaybackInfo") else { return nil }
        c.queryItems = qi
        guard let pu = c.url else { return nil }
        var r = URLRequest(url: pu)
        r.httpMethod = "POST"
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        authorize(&r)
        r.httpBody = try? JSONSerialization.data(withJSONObject: ["DeviceProfile": profile])
        lastStreamError = nil
        lastStreamContainer = nil
        let got = try? await Net.session.data(for: r)
        switch Self.playbackInfoStatus((got?.1 as? HTTPURLResponse)?.statusCode) {
        case .ok: break
        case .sessionEnded:
            checkSession()
            lastStreamError = "Your session on the server has ended. Sign in again."
            return nil
        case .serverError(let code):
            lastStreamError = "The server couldn't prepare this video (HTTP \(code))."
            return nil
        }
        if let (data, _) = got,
           let j = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let list = j["MediaSources"] as? [[String: Any]],
           let src = list.first(where: { ($0["Id"] as? String) == req.sourceId }) ?? list.first {
            let sid = src["Id"] as? String ?? id
            lastStreamContainer = src["Container"] as? String
            let cont = (src["Container"] as? String ?? "").lowercased().split(separator: ",").map(String.init)
            if canDirect, src["SupportsDirectPlay"] as? Bool == true,
               cont.contains(where: { ["mp4", "m4v", "mov"].contains($0) }) {
                return URL(string: "\(server)/Videos/\(id)/stream.mp4?Static=true&MediaSourceId=\(sid)&\(keyName)=\(token)")
            }
            if let t = src["TranscodingUrl"] as? String {
                if burning { DebugLog.write(Self.burnInInfoLog(t)) }
                // Caps only when converting is wanted (a lower quality, burn-in, forced conversion), never
                // with "Original": they would stop the server from copying the video. No width cap when a 4K HEVC
                // video may pass through unchanged.
                let forced = convert || reencode || req.sub != nil || req.burnIn
                let capped = Self.capIfWanted(Self.subtitleURL(t, req), maxWidth: hevc ? nil : maxWidth,
                                              maxBitrate: req.maxBitrate, forcedConversion: forced, groupLimit: groupLimit)
                // "Start MKV files as a stream" off: a full conversion for MKV/WebM/AVI (PlaybackOptions.swift)
                let mkv = MKVStream.apply(Self.burnInIfNeeded(capped, req), containers: cont, asStream: MKVStream.asStream)
                return absolute(mkv, noCopy: reencode)
            }
            if let t = src["DirectStreamUrl"] as? String {
                let withSub = req.hlsSub != nil || req.sub != nil ? Self.subtitleURL(t, req) : t
                return absolute(Self.burnInIfNeeded(withSub, req), noCopy: reencode)
            }
        }
        let fallback0 = "\(server)/Videos/\(id)/master.m3u8?MediaSourceId=\(req.sourceId ?? id)&DeviceId=\(deviceId)&PlaySessionId=\(UUID().uuidString.replacingOccurrences(of: "-", with: ""))&VideoCodec=h264&AudioCodec=aac&\(keyName)=\(token)"
        let fallback = Self.burnInIfNeeded(req.hlsSub != nil || req.sub != nil ? Self.subtitleURL(fallback0, req) : fallback0, req)
        return URL(string: reencode ? Self.withoutVideoCopy(fallback) : fallback)
    }
}
