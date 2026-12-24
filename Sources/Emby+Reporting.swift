import Foundation
import os

extension Emby {
    // MARK: Playback progress (lets the server remember where you stopped)

    /// `on`: a playback's own server and token (see PlaySession); otherwise the current ones.
    private func postJSON(_ path: String, _ body: [String: Any], on s: PlaySession? = nil) async {
        guard let url = URL(string: (s?.server ?? server) + path) else { return }
        var r = URLRequest(url: url)
        r.httpMethod = "POST"
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        authorize(&r, token: s?.token)
        r.httpBody = try? JSONSerialization.data(withJSONObject: body)
        _ = try? await Net.session.data(for: r)
    }

    /// One playback as the server tracks it. Emby rejects reports without a PlaySessionId (HTTP 400).
    struct PlaySession {
        let itemId: String
        let sourceId: String?
        /// DirectPlay | DirectStream | Transcode. Starts as a guess from the URL (PlayMethod.guess) and is
        /// corrected from the server's TranscodingInfo a few seconds after the start (PlayMethod.classify).
        var method: String
        /// Served through the server's HLS pipeline (anything but a static file): the server runs ffmpeg even for a
        /// pure remux (Direct Stream), so its job must be stopped whatever the label says.
        let hls: Bool
        /// The stream URL (holds the token: never logged)
        let url: URL
        /// Must be the server's PlaySessionId (from the stream URL), or the server can't
        /// match our stop report to its transcode and leaves the ffmpeg job + temp files running.
        var id: String = UUID().uuidString.replacingOccurrences(of: "-", with: "")
        /// The server and sign-in this playback runs on. Reports and transcode kills go there, even when the
        /// user has switched to another server since (they used to go to whichever server was current).
        let server: String
        let token: String

        init(itemId: String, sourceId: String?, method: String, url: URL, server: String, token: String) {
            self.itemId = itemId; self.sourceId = sourceId; self.method = method
            self.url = url
            self.hls = method != "DirectPlay"   // fixed at the start: only the label is corrected later
            self.server = server; self.token = token
            let q = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            if let v = q.first(where: { $0.name.lowercased() == "playsessionid" })?.value, !v.isEmpty { id = v }
        }
    }

    /// Kills the server-side transcode (ffmpeg) and its temp segments for this playback.
    /// Best effort (5 s timeout, never throws); only for HLS playbacks (Transcode / Direct Stream): a Direct Play
    /// file has no ffmpeg job. Always the session it is given, so a switch kills the OLD item's encode, not the new one.
    /// Returns the logged line (nil for Direct Play) so tests can check a failure is reported, not thrown.
    @discardableResult
    func stopEncoding(_ s: PlaySession) async -> String? {
        guard s.hls else { return nil }
        let path = "/Videos/ActiveEncodings?DeviceId=\(deviceId)&PlaySessionId=\(s.id)"
        var status = "failed"
        if let url = URL(string: s.server + path) {
            var r = URLRequest(url: url, timeoutInterval: 5)
            r.httpMethod = "DELETE"
            authorize(&r, token: s.token)
            if let res = try? await Net.session.data(for: r) {
                status = "\((res.1 as? HTTPURLResponse)?.statusCode ?? 0)"
            }
        }
        let line = Self.transcodeStopLog(s.id, status: status)
        DebugLog.write(line)
        return line
    }
    static func transcodeStopLog(_ playSessionId: String, status: String) -> String {
        "transcode: stopped encode for \(playSessionId): HTTP \(status)"
    }

    /// Why a progress report is sent (Emby's EventName: Pause, Unpause, TimeUpdate), so the server sees a paused
    /// player as still there and doesn't end the session as idle (owner: "finished playing" on every pause)
    enum ProgressEvent: String { case timeUpdate = "TimeUpdate", pause = "Pause", unpause = "Unpause" }

    private func progressBody(_ s: PlaySession, _ sec: Double, paused: Bool = false, event: ProgressEvent? = nil) -> [String: Any] {
        var b: [String: Any] = ["ItemId": s.itemId, "PositionTicks": Int64(max(0, sec) * 10_000_000),
                                "IsPaused": paused, "CanSeek": true,
                                "PlaySessionId": s.id, "PlayMethod": s.method]
        if let event { b["EventName"] = event.rawValue }
        if let sourceId = s.sourceId { b["MediaSourceId"] = sourceId }
        return b
    }

    func reportStart(_ s: PlaySession, _ sec: Double) async {
        await postJSON("/Sessions/Playing", progressBody(s, sec), on: s)
        if s.server == server { await Trakt.shared.scrobble("start", itemId: s.itemId, session: s.id, at: sec, emby: self) }
    }

    func reportProgress(_ s: PlaySession, _ sec: Double, paused: Bool, event: ProgressEvent = .timeUpdate) async {
        await postJSON("/Sessions/Playing/Progress", progressBody(s, sec, paused: paused, event: event), on: s)
        if s.server == server {
            await Trakt.shared.scrobble(paused ? "pause" : "start", itemId: s.itemId, session: s.id, at: sec, emby: self)
        }
    }

    /// Tells the server this playback is still alive (used while paused, so it keeps the transcode running).
    func ping(_ s: PlaySession) async {
        await send("POST", "/Sessions/Playing/Ping?PlaySessionId=\(s.id)", on: s)
    }

    /// `quick`: the app is quitting, so skip the delayed second and third kill (they would never run).
    func reportStopped(_ s: PlaySession, _ sec: Double, duration: Double, quick: Bool = false) async {
        let finished = duration > 0 && sec / duration > 0.9
        if s.server == server {                     // not after a switch: item ids belong to that server
            positions[s.itemId] = finished ? 0 : sec
            if finished { played[s.itemId] = true }
            LocalResume.record(server: server, user: userId, id: s.itemId, seconds: finished ? 0 : sec)
            DebugLog.write("resume: saved \(s.itemId) at \(Int(sec)) s (finished: \(finished))")
            // Detail pages, Home's Continue Watching / Next Up and series pages refresh what they show
            NotificationCenter.default.post(name: .covePlaybackStopped, object: nil,
                                            userInfo: ["id": s.itemId, "finished": finished])
        }
        recentStopped.append(s)
        if recentStopped.count > 6 { recentStopped.removeFirst() }
        await postJSON("/Sessions/Playing/Stopped", progressBody(s, sec), on: s)
        if s.server == server && !quick {
            await Trakt.shared.scrobble("stop", itemId: s.itemId, session: s.id, at: sec, duration: duration, emby: self)
        } else {
            Trakt.shared.endScrobble(session: s.id)
        }
        await stopEncoding(s)
        if quick { return }
        // A segment request that was still in flight when playback stopped can make the server start a NEW
        // transcode right after we killed the old one. That leftover job has a shifted timeline and gets
        // reused the next time the same title is played, which puts the subtitles out of sync (this only
        // happened when you left while the video was playing, not after pausing first). Kill again shortly after.
        for delay in [2.0, 6.0] {
            try? await Task.sleep(for: .seconds(delay))
            await stopEncoding(s)
        }
    }

    /// A jump opened the stream again: end the old conversion without reporting a stop. Again shortly after, for the
    /// same reason as in `reportStopped`.
    func stopEncodingQuietly(_ s: PlaySession) async {
        await stopEncoding(s)
        for delay in [2.0, 6.0] {
            try? await Task.sleep(for: .seconds(delay))
            await stopEncoding(s)
        }
    }

    /// Called before a new playback asks for its stream: make sure nothing left over from earlier playbacks is running.
    func killStaleEncodings() async {
        let list = recentStopped
        recentStopped = []
        for s in list { await stopEncoding(s) }
    }
}
