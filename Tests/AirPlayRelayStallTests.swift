import XCTest
@testable import Cove

/// AirPlay relay with the playlist shapes a real Jellyfin (12.x) serves: the master with one variant, the media
/// playlist with relative `hls1/main/N.ts?…` segment links carrying the session's query, Cove's local master with
/// its own WebVTT rendition. Covers the rewrite, the nested-master guard, what may be answered from memory, the
/// registration-before-advertise check and the upstream request keeping every non-key parameter.
final class AirPlayRelayStallTests: XCTestCase {
    let server = URL(string: "https://jf.example")!
    let base = "http://192.168.1.61:57957"
    let code = "0123456789abcdef0123456789abcdef"
    let q = "MediaSourceId=e43a&DeviceId=dev1&PlaySessionId=ps1&VideoCodec=h264&AudioCodec=aac"
    var masterURL: URL { URL(string: "https://jf.example/Videos/e43a/master.m3u8?\(q)&ApiKey=SECRETKEY")! }

    /// Jellyfin's master.m3u8 (as served, key in the variant link)
    var jfMaster: String {
        "#EXTM3U\n#EXT-X-STREAM-INF:BANDWIDTH=640000,AVERAGE-BANDWIDTH=640000,VIDEO-RANGE=SDR,CODECS=\"avc1.640029,mp4a.40.2\",RESOLUTION=1280x544,FRAME-RATE=23.976\nmain.m3u8?\(q)&ApiKey=SECRETKEY\n\n"
    }

    /// Jellyfin's main.m3u8 (first and last segments)
    var jfMain: String {
        """
        #EXTM3U
        #EXT-X-PLAYLIST-TYPE:VOD
        #EXT-X-VERSION:3
        #EXT-X-TARGETDURATION:16
        #EXT-X-MEDIA-SEQUENCE:0
        #EXTINF:10.427000, nodesc
        hls1/main/0.ts?\(q)&runtimeTicks=0&actualSegmentLengthTicks=104270000
        #EXTINF:10.427000, nodesc
        hls1/main/1.ts?\(q)&runtimeTicks=104270000&actualSegmentLengthTicks=104270000
        #EXTINF:1.174000, nodesc
        hls1/main/1048.ts?\(q)&runtimeTicks=64546980000&actualSegmentLengthTicks=11740000
        #EXT-X-ENDLIST

        """
    }

    private func assertNoToken(_ s: String, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertFalse(s.contains("SECRETKEY"), "token leaked", file: file, line: line)
        XCTAssertFalse(AirPlayRelay.carriesKey(s), "key name leaked", file: file, line: line)
        XCTAssertFalse(s.contains("jf.example"), "server host leaked", file: file, line: line)
    }

    /// Cove's local master: Cove's subtitle rendition stays local, the variant goes through the relay and points at
    /// the server's MEDIA playlist (main.m3u8), never at master.m3u8 again.
    func testLocalMasterKeepsSubsLocalAndRelaysTheMediaPlaylist() throws {
        var t = AirPlayRelay.Table(code: code)
        let subs = base + "/hls/\(code)/subs.m3u8"
        let m = try XCTUnwrap(AirPlayHLS.master(jfMaster, serverURL: masterURL, subsURI: subs, name: "Romanian",
                                                lang: "ro", link: { t.link($0, base: self.base) }))
        assertNoToken(m)
        XCTAssertTrue(m.contains("URI=\"\(subs)\""), "Cove's subtitle rendition is served by Cove itself")
        XCTAssertTrue(m.contains("SUBTITLES=\"subs\""))
        let ids = AirPlayRelay.relayIds(in: m, base: base, code: code, playlistsOnly: true)
        XCTAssertEqual(ids.count, 1)
        let variant = try XCTUnwrap(t.url(for: ids[0]))
        XCTAssertEqual(variant.lastPathComponent, "main.m3u8", "the variant is the media playlist, not a nested master")
        XCTAssertTrue(ids[0].hasSuffix(".m3u8"))
        XCTAssertTrue(AirPlayRelay.unresolved(m, table: t, base: base).isEmpty, "every link registered before the TV sees it")
        // the local /hls/ subtitle link is not a relay id
        XCTAssertFalse(AirPlayRelay.relayIds(in: m, base: base, code: code).contains { $0.contains("subs") })
    }

    func testJellyfinMediaPlaylistRewritesRelativeSegmentsWithQueries() throws {
        var t = AirPlayRelay.Table(code: code)
        let mainURL = URL(string: "https://jf.example/Videos/e43a/main.m3u8?\(q)&ApiKey=SECRETKEY")!
        let out = AirPlayRelay.rewrite(jfMain, base: mainURL, keep: { $0.hasPrefix(self.base + "/") },
                                       link: { t.link($0, base: self.base) })
        assertNoToken(out)
        XCTAssertTrue(out.contains("#EXT-X-PLAYLIST-TYPE:VOD") && out.contains("#EXTINF:10.427000, nodesc")
                      && out.contains("#EXT-X-ENDLIST") && out.contains("#EXT-X-TARGETDURATION:16"))
        let links = AirPlayRelay.uris(out)
        XCTAssertEqual(links.count, 3)
        XCTAssertTrue(links.allSatisfy { $0.hasPrefix(base + "/\(code)/r/") && $0.hasSuffix(".ts") })
        let real = try links.map { try XCTUnwrap(AirPlayRelay.lookup(String($0.dropFirst(base.count)), table: t)) }
        XCTAssertEqual(real.map(\.path), ["/Videos/e43a/hls1/main/0.ts", "/Videos/e43a/hls1/main/1.ts",
                                          "/Videos/e43a/hls1/main/1048.ts"])
        // the segment's own query (session, runtimeTicks) is kept for the server
        let c0 = try XCTUnwrap(URLComponents(url: real[0], resolvingAgainstBaseURL: false))
        let names = Set((c0.queryItems ?? []).map(\.name))
        XCTAssertTrue(names.isSuperset(of: ["MediaSourceId", "DeviceId", "PlaySessionId", "VideoCodec", "AudioCodec",
                                            "runtimeTicks", "actualSegmentLengthTicks"]))
        XCTAssertTrue(AirPlayRelay.unresolved(out, table: t, base: base).isEmpty)
        XCTAssertEqual(AirPlayRelay.requestKind(real[0]), "segment")
        XCTAssertEqual(AirPlayRelay.requestKind(mainURL), "playlist")
    }

    func testPlaylistKindsAndNestedMasterGuard() {
        XCTAssertEqual(AirPlayRelay.kind(of: jfMaster), .master)
        XCTAssertEqual(AirPlayRelay.kind(of: jfMain), .media)
        XCTAssertNil(AirPlayRelay.kind(of: "<html>502</html>"))
        XCTAssertTrue(AirPlayRelay.isNestedMaster(variant: jfMaster), "a master where a media playlist belongs")
        XCTAssertFalse(AirPlayRelay.isNestedMaster(variant: jfMain))
        // answered from memory only when it can't change while playing
        XCTAssertTrue(AirPlayRelay.cacheable(jfMaster))
        XCTAssertTrue(AirPlayRelay.cacheable(jfMain))
        XCTAssertFalse(AirPlayRelay.cacheable(jfMain.replacingOccurrences(of: "#EXT-X-ENDLIST", with: "")), "live/EVENT")
        XCTAssertFalse(AirPlayRelay.cacheable("not hls"))
    }

    func testRegistrationBeforeAdvertise() {
        var t = AirPlayRelay.Table(code: code)
        let known = t.link(URL(string: "https://jf.example/Videos/e43a/main.m3u8?\(q)")!, base: base)
        let playlist = "#EXTM3U\n#EXT-X-STREAM-INF:BANDWIDTH=1\n\(known)\n#EXT-X-STREAM-INF:BANDWIDTH=2\n\(base)/\(code)/r/deadbeefdeadbeef.m3u8\n"
        XCTAssertEqual(AirPlayRelay.unresolved(playlist, table: t, base: base), ["\(base)/\(code)/r/deadbeefdeadbeef.m3u8"])
        XCTAssertEqual(AirPlayRelay.relayIds(in: known, base: base, code: code).count, 1, "a single link is a seed too")
        // a different session's code is never resolved
        XCTAssertEqual(AirPlayRelay.relayIds(in: "\(base)/othercode/r/abc.m3u8", base: base, code: code), [])
    }

    func testUpstreamRequestKeepsEveryNonKeyParameter() throws {
        let auth = ["Authorization": "MediaBrowser Client=\"Cove\", Token=\"SECRETKEY\""]
        let u = URL(string: "https://jf.example/Videos/e43a/main.m3u8?\(q)&ApiKey=SECRETKEY&api_key=SECRETKEY&SubtitleMethod=Encode")!
        let r = AirPlayRelay.upstreamRequest(u, server: server, authHeaders: auth, range: nil)
        let c = try XCTUnwrap(URLComponents(url: try XCTUnwrap(r.url), resolvingAgainstBaseURL: false))
        XCTAssertEqual((c.queryItems ?? []).map(\.name),
                       ["MediaSourceId", "DeviceId", "PlaySessionId", "VideoCodec", "AudioCodec", "SubtitleMethod"])
        XCTAssertEqual(c.path, "/Videos/e43a/main.m3u8")
        XCTAssertEqual(r.value(forHTTPHeaderField: "Authorization"), auth["Authorization"])
    }

    func testPlaylistsNeverAskARange() {
        let pl = URL(string: "https://jf.example/Videos/e43a/main.m3u8?a=1")!
        let seg = URL(string: "https://jf.example/Videos/e43a/hls1/main/0.ts?a=1")!
        XCTAssertNil(AirPlayRelay.upstreamRange("bytes=0-1", url: pl))
        XCTAssertEqual(AirPlayRelay.upstreamRange("bytes=0-1", url: seg), "bytes=0-1")
    }

    func testUnresolvableLinkWithKeyIsDropped() {
        var t = AirPlayRelay.Table(code: code)
        let out = AirPlayRelay.rewrite("#EXTM3U\n#EXTINF:1,\nht tp://bad host/x.ts?api_key=SECRETKEY\n", base: masterURL,
                                       link: { t.link($0, base: self.base) })
        XCTAssertFalse(out.contains("SECRETKEY"))
    }

    func testLogLineHasNoHostOrToken() {
        let l = AirPlayRelay.logLine(kind: "segment #3", from: "the TV", status: 200, bytes: 5_552_580, seconds: 1.2,
                                     error: AirPlayRelay.errorCode(URLError(.timedOut)), note: nil)
        XCTAssertTrue(l.hasPrefix("airplay relay: segment #3 for the TV: HTTP 200, 5552580 bytes, 1.20 s"))
        XCTAssertTrue(l.contains("NSURLErrorDomain -1001"))
        XCTAssertFalse(l.contains("http"))
        XCTAssertTrue(AirPlayRelay.shouldLog(kind: "playlist", count: 99, failed: false))
        XCTAssertTrue(AirPlayRelay.shouldLog(kind: "segment", count: 3, failed: false))
        XCTAssertFalse(AirPlayRelay.shouldLog(kind: "segment", count: 7, failed: false))
        XCTAssertTrue(AirPlayRelay.shouldLog(kind: "segment", count: 7, failed: true))
    }
}
