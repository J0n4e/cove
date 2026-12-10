import XCTest
@testable import Cove

/// AirPlay relay: links handed to the TV carry only a random session code and an opaque id, never the token or the
/// server's address; the relay fetches with the token in headers and passes Range through.
final class AirPlayRelayTests: XCTestCase {
    let server = URL(string: "https://media.example:8920")!
    let masterURL = URL(string: "https://media.example:8920/emby/videos/42/master.m3u8?MediaSourceId=abc&api_key=SECRETKEY")!
    let base = "http://192.168.1.5:50000"

    let master = """
    #EXTM3U
    #EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID="aud",NAME="English",URI="audio/eng.m3u8?api_key=SECRETKEY"
    #EXT-X-MEDIA:TYPE=SUBTITLES,GROUP-ID="old",NAME="CC",URI="subs_old.m3u8?ApiKey=SECRETKEY"
    #EXT-X-STREAM-INF:BANDWIDTH=5000000,CODECS="avc1.640028,mp4a.40.2",RESOLUTION=1920x1080,AUDIO="aud"
    main.m3u8?MediaSourceId=abc&PlaySessionId=p1&api_key=SECRETKEY
    #EXT-X-STREAM-INF:BANDWIDTH=2000000,RESOLUTION=1280x720
    https://media.example:8920/emby/videos/42/low.m3u8?api_key=SECRETKEY
    #EXT-X-I-FRAME-STREAM-INF:BANDWIDTH=90000,URI="iframes.m3u8?api_key=SECRETKEY"
    """

    let media = """
    #EXTM3U
    #EXT-X-VERSION:7
    #EXT-X-TARGETDURATION:6
    #EXT-X-MAP:URI="init.mp4?api_key=SECRETKEY"
    #EXTINF:6.0,
    hls1/main/0.mp4?api_key=SECRETKEY&runtimeTicks=0
    #EXTINF:6.0,
    /emby/videos/42/hls1/main/1.mp4?api_key=SECRETKEY
    #EXTINF:6.0,
    https://media.example:8920/emby/videos/42/hls1/main/2.mp4?ApiKey=SECRETKEY
    #EXT-X-ENDLIST
    """

    private func assertClean(_ text: String, file: StaticString = #filePath, line: UInt = #line) {
        let l = text.lowercased()
        XCTAssertFalse(l.contains("secretkey"), "token leaked", file: file, line: line)
        XCTAssertFalse(l.contains("api_key") || l.contains("apikey"), "key name leaked", file: file, line: line)
        XCTAssertFalse(l.contains("media.example"), "server host leaked", file: file, line: line)
    }

    private func uris(_ text: String) -> [String] {
        text.components(separatedBy: "\n").flatMap { l -> [String] in
            if l.isEmpty { return [] }
            if l.hasPrefix("#") { return AirPlayHLS.attr(l, "URI").map { [$0] } ?? [] }
            return [l]
        }
    }

    func testMasterThroughRelayHasNoTokenOrHost() throws {
        var t = AirPlayRelay.Table(code: "c0de")
        let m = try XCTUnwrap(AirPlayHLS.master(master, serverURL: masterURL, subsURI: base + "/hls/c0de/subs.m3u8",
                                                name: "English", lang: "en", link: { t.link($0, base: self.base) }))
        assertClean(m)
        let all = uris(m)
        XCTAssertEqual(all.count, 5)   // audio, Cove's subs, 2 variants, i-frames (server's own subs dropped)
        XCTAssertTrue(all.allSatisfy { $0.hasPrefix(base + "/c0de/r/") || $0 == base + "/hls/c0de/subs.m3u8" })
        XCTAssertEqual(t.count, 4)
        // every id maps back to the real link, token included (kept in memory only)
        for u in all where u.contains("/r/") {
            let real = try XCTUnwrap(AirPlayRelay.lookup(String(u.dropFirst(base.count)), table: t))
            XCTAssertEqual(real.host, "media.example")
        }
    }

    func testMediaPlaylistRewriteRelativeAbsoluteAndMap() throws {
        var t = AirPlayRelay.Table(code: "abc123")
        let u = URL(string: "https://media.example:8920/emby/videos/42/main.m3u8?api_key=SECRETKEY")!
        let out = AirPlayRelay.rewrite(media, base: u, link: { t.link($0, base: self.base) })
        assertClean(out)
        XCTAssertTrue(out.contains("#EXTINF:6.0,") && out.contains("#EXT-X-ENDLIST") && out.contains("#EXT-X-TARGETDURATION:6"))
        let links = uris(out)
        XCTAssertEqual(links.count, 4)
        XCTAssertTrue(links.allSatisfy { $0.hasPrefix(base + "/abc123/r/") })
        let real = links.compactMap { AirPlayRelay.lookup(String($0.dropFirst(base.count)), table: t)?.path }
        XCTAssertEqual(real, ["/emby/videos/42/init.mp4", "/emby/videos/42/hls1/main/0.mp4",
                              "/emby/videos/42/hls1/main/1.mp4", "/emby/videos/42/hls1/main/2.mp4"])
        XCTAssertTrue(links[1].hasSuffix(".mp4"), "the id keeps the extension")
    }

    func testNestedRewriteKeepsLocalLinksAndSubtitles() {
        var t = AirPlayRelay.Table(code: "k")
        let once = AirPlayRelay.rewrite(media, base: masterURL, link: { t.link($0, base: self.base) })
        let twice = AirPlayRelay.rewrite(once, base: masterURL, keep: { $0.hasPrefix(self.base + "/") },
                                         link: { t.link($0, base: self.base) })
        XCTAssertEqual(once, twice)
        let subs = "#EXTM3U\n#EXT-X-MEDIA:TYPE=SUBTITLES,GROUP-ID=\"s\",NAME=\"Ro\",URI=\"subs/ro.m3u8?api_key=SECRETKEY\"\n#EXTINF:60,\nsub_0.vtt?api_key=SECRETKEY\n"
        let out = AirPlayRelay.rewrite(subs, base: masterURL, link: { t.link($0, base: self.base) })
        assertClean(out)
        XCTAssertTrue(out.contains("NAME=\"Ro\"") && out.contains("/k/r/"))
        XCTAssertTrue(AirPlayRelay.isPlaylist(contentType: "application/vnd.apple.mpegurl", url: URL(string: "http://x/a")!))
        XCTAssertTrue(AirPlayRelay.isPlaylist(contentType: nil, url: URL(string: "http://x/a.m3u8?b=1")!))
        XCTAssertFalse(AirPlayRelay.isPlaylist(contentType: "video/mp4", url: URL(string: "http://x/a.mp4")!))
    }

    func testOpaqueIdRoundTripAndStability() {
        var t = AirPlayRelay.Table(code: AirPlayRelay.newCode())
        XCTAssertEqual(t.code.count, 32)
        XCTAssertTrue(t.code.allSatisfy { $0.isHexDigit })
        let a = URL(string: "https://media.example:8920/v/1.ts?api_key=SECRETKEY")!
        let b = URL(string: "https://media.example:8920/v/2.ts?api_key=SECRETKEY")!
        let ia = t.id(for: a), ib = t.id(for: b)
        XCTAssertNotEqual(ia, ib)
        XCTAssertEqual(t.id(for: a), ia, "same link, same id")
        XCTAssertEqual(t.url(for: ia), a)
        XCTAssertEqual(t.url(for: ib), b)
        XCTAssertFalse(ia.contains("SECRETKEY") || ia.contains("media"))
        XCTAssertEqual(AirPlayRelay.lookup("/\(t.code)/r/\(ia)", table: t), a)
        XCTAssertNotEqual(AirPlayRelay.newCode(), AirPlayRelay.newCode())
    }

    func testUnknownCodeOrIdIs404() {
        var t = AirPlayRelay.Table(code: "good")
        let id = t.id(for: URL(string: "https://media.example/x.mp4")!)
        XCTAssertNil(AirPlayRelay.lookup("/bad/r/\(id)", table: t))
        XCTAssertNil(AirPlayRelay.lookup("/good/r/nope", table: t))
        XCTAssertNil(AirPlayRelay.lookup("/good/r/", table: t))
        XCTAssertNil(AirPlayRelay.lookup("/good/r/\(id)/x", table: t))
        XCTAssertNil(AirPlayRelay.lookup("/good/r/\(id)", table: nil), "stopped session")
        XCTAssertNil(AirPlayRelay.relayId("/r/x", code: ""))
        // what the server answers for an unknown path
        let r = CastHTTP.respond(CastHTTP.Request(method: "GET", path: "/bad/r/\(id)"), token: "", vtt: Data())
        XCTAssertEqual(r.status, 404)
    }

    func testUpstreamRequestMovesTokenToHeaders() {
        let auth = ["X-Emby-Token": "SECRETKEY", "Authorization": "MediaBrowser Client=\"Cove\", Token=\"SECRETKEY\""]
        let r = AirPlayRelay.upstreamRequest(masterURL, server: server, authHeaders: auth, range: "bytes=100-")
        XCTAssertFalse(r.url!.absoluteString.contains("SECRETKEY"))
        XCTAssertTrue(r.url!.absoluteString.contains("MediaSourceId=abc"))
        XCTAssertEqual(r.value(forHTTPHeaderField: "X-Emby-Token"), "SECRETKEY")
        XCTAssertEqual(r.value(forHTTPHeaderField: "Authorization"), auth["Authorization"])
        XCTAssertEqual(r.value(forHTTPHeaderField: "Range"), "bytes=100-")
        XCTAssertEqual(r.timeoutInterval, 30)
        // another host never gets the token
        let other = AirPlayRelay.upstreamRequest(URL(string: "https://cdn.other/x.ts")!, server: server, authHeaders: auth, range: nil)
        XCTAssertNil(other.value(forHTTPHeaderField: "X-Emby-Token"))
        XCTAssertNil(other.value(forHTTPHeaderField: "Authorization"))
        XCTAssertNil(other.value(forHTTPHeaderField: "Range"))
    }

    func testRangeHeaderPassthrough() {
        let head = Data("GET /c/r/x.mp4 HTTP/1.1\r\nHost: 10.0.0.2:5000\r\nRange: bytes=1000-1999\r\nUser-Agent: AppleCoreMedia\r\n\r\n".utf8)
        XCTAssertEqual(AirPlayRelay.range(head), "bytes=1000-1999")
        XCTAssertEqual(AirPlayRelay.headers(head)["user-agent"], "AppleCoreMedia")
        XCTAssertNil(AirPlayRelay.range(Data("GET / HTTP/1.1\r\nHost: a\r\n\r\n".utf8)))
        XCTAssertNil(AirPlayRelay.range(Data("GET / HTTP/1.1\r\nRange: items=1-2\r\n\r\n".utf8)))
        let up = ["Content-Type": "video/mp4", "content-range": "bytes 1000-1999/50000", "Accept-Ranges": "bytes",
                  "Set-Cookie": "x=1", "Server": "Kestrel"]
        let s = String(data: AirPlayRelay.streamHead(status: 206, upstream: up, length: 1000), encoding: .utf8)!
        XCTAssertTrue(s.hasPrefix("HTTP/1.1 206 Partial Content\r\n"))
        XCTAssertTrue(s.contains("Content-Type: video/mp4\r\n") && s.contains("Content-Range: bytes 1000-1999/50000\r\n"))
        XCTAssertTrue(s.contains("Accept-Ranges: bytes\r\n") && s.contains("Content-Length: 1000\r\n"))
        XCTAssertFalse(s.contains("Cookie") || s.contains("Kestrel"))
        XCTAssertTrue(s.hasSuffix("\r\n\r\n"))
        let noLen = String(data: AirPlayRelay.streamHead(status: 200, upstream: [:], length: nil), encoding: .utf8)!
        XCTAssertFalse(noLen.contains("Content-Length"))
    }

    func testBackpressure() {
        XCTAssertFalse(AirPlayRelay.shouldPause(pending: AirPlayRelay.highWater, paused: false))
        XCTAssertTrue(AirPlayRelay.shouldPause(pending: AirPlayRelay.highWater + 1, paused: false))
        XCTAssertTrue(AirPlayRelay.shouldPause(pending: AirPlayRelay.lowWater + 1, paused: true))
        XCTAssertFalse(AirPlayRelay.shouldPause(pending: AirPlayRelay.lowWater, paused: true))
    }
}
