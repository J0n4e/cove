import XCTest
@testable import Cove

/// Cast relay (audit B8): the Chromecast gets only this Mac's relay link (random session code, opaque id), never the
/// token; subtitles go as WebVTT; the relay stops when the cast ends; the server link is only the fallback.
final class CastRelayTests: XCTestCase {
    let token = "SECRETTOKEN123"
    let server = "https://media.example:8920"

    private func serverStream() throws -> URL {
        let r = CastStream.url(server: server, token: token, keyName: "api_key", deviceId: "dev", playSessionId: "ps42",
                               req: CastRequest(itemId: "item1", sourceId: "src1"), profile: .basic)
        return try r.get()
    }

    func testServerLinkCarriesTokenButRelayLinkDoesNot() throws {
        let up = try serverStream()
        XCTAssertTrue(CastRelay.leaksToken(up, token: token), "the raw server link holds the token")
        var t = AirPlayRelay.Table(code: AirPlayRelay.newCode())
        let relayed = try XCTUnwrap(URL(string: t.link(up, base: "http://192.168.1.5:50000")))
        let load = CastRelay.loadLink(relayed, playSessionId: "ps42")
        XCTAssertFalse(CastRelay.leaksToken(load, token: token))
        XCTAssertFalse(load.absoluteString.contains("media.example"))
        XCTAssertTrue(load.absoluteString.hasPrefix("http://192.168.1.5:50000/\(t.code)/r/"))
        // a re-attach still recognises our media by the PlaySessionId, and the server path still resolves
        XCTAssertTrue(CastReconnect.mediaAlive(CastMediaStatus(mediaSessionId: 1, playerState: "PLAYING", currentTime: 5,
                                                               contentId: load.absoluteString), playSessionId: "ps42"))
        XCTAssertEqual(AirPlayRelay.lookup(load.path, table: t), up)
    }

    func testUpstreamRequestMovesTokenToHeaders() throws {
        let up = try serverStream()
        let r = AirPlayRelay.upstreamRequest(up, server: URL(string: server), authHeaders: ["X-Emby-Token": token], range: nil)
        XCTAssertFalse(r.url!.absoluteString.contains(token))
        XCTAssertEqual(r.value(forHTTPHeaderField: "X-Emby-Token"), token)
        XCTAssertTrue(r.url!.absoluteString.contains("PlaySessionId=ps42"))
    }

    func testSessionCodeIsRandom() {
        let codes = (0..<50).map { _ in AirPlayRelay.newCode() }
        XCTAssertEqual(Set(codes).count, 50)
        for c in codes {
            XCTAssertEqual(c.count, 32)
            XCTAssertTrue(c.allSatisfy { $0.isHexDigit })
        }
        XCTAssertNil(AirPlayRelay.relayId("/\(codes[1])/r/abc.m3u8", code: codes[0]), "another session's code is a 404")
    }

    func testSubtitleBecomesWebVTT() {
        let cues = [Cue(start: 1.5, end: 3, text: "<i>Bună</i> ziua"), Cue(start: 3661, end: 3662.25, text: "a\\Nb")]
        let v = CastVTT.make(cues)
        XCTAssertTrue(v.hasPrefix("WEBVTT\n\n"))
        XCTAssertTrue(v.contains("00:00:01.500 --> 00:00:03.000\nBună ziua\n"))
        XCTAssertTrue(v.contains("01:01:01.000 --> 01:01:02.250\na\nb\n"))
        // the offset moves the cues (positive = later)
        XCTAssertTrue(CastVTT.make(cues, offsetMs: 500).contains("00:00:02.000 --> 00:00:03.500"))
    }

    func testFallbackPlan() throws {
        let up = try serverStream()
        let local = URL(string: "http://192.168.1.5:50000/c/r/x.m3u8")!
        XCTAssertEqual(CastRelay.plan(relayed: local, direct: up, server: server), .relay(local))
        XCTAssertEqual(CastRelay.plan(relayed: nil, direct: up, server: server), .direct(up))
        XCTAssertEqual(CastRelay.plan(relayed: nil, direct: up, server: "http://localhost:8096"), .fail(.localServer))
        // a localhost server can be cast now (the Mac relays it)
        XCTAssertEqual(CastRelay.plan(relayed: local, direct: up, server: "http://127.0.0.1:8096"), .relay(local))
        XCTAssertNoThrow(try CastStream.url(server: "http://localhost:8096", token: token, keyName: "api_key", deviceId: "d",
                                            playSessionId: "p", req: CastRequest(itemId: "i"), profile: .basic,
                                            allowLocal: true).get())
    }

    func testRelayedCastIsNotRestoredAfterRelaunch() {
        var s = SavedCast(server: server, deviceId: "d", deviceName: "TV", itemId: "i", sourceId: nil, receiverSession: nil,
                          playSessionId: "p", audio: nil, sub: nil, position: 10, collectionId: nil, collectionName: nil,
                          collectionIds: nil)
        XCTAssertFalse(CastRelay.skipRestore(s), "older saved casts have no flag")
        s.relayed = true
        XCTAssertTrue(CastRelay.skipRestore(s))
    }

    #if canImport(Network)
    func testRelayServesWithoutTokenAndStopsOnCastEnd() async throws {
        let srv = CastSubtitleServer.shared
        let up = URL(string: "\(server)/Items/item1/Images/Primary?maxWidth=800&api_key=\(token)")!
        let got = await srv.serveCastRelay(up, server: URL(string: server), auth: ["X-Emby-Token": token], host: "127.0.0.1")
        let relayed = try XCTUnwrap(got)
        XCTAssertFalse(CastRelay.leaksToken(relayed, token: token))
        XCTAssertEqual(relayed.host, "127.0.0.1")
        XCTAssertTrue(srv.castRelayActive)
        XCTAssertTrue(srv.relayResolves(relayed.path))
        let poster = try XCTUnwrap(srv.castRelayLink(URL(string: "\(server)/Items/b/Images/Backdrop?api_key=\(token)")!))
        XCTAssertFalse(CastRelay.leaksToken(poster, token: token))
        // AirPlay's stop doesn't end the Cast relay
        srv.stopHLS()
        XCTAssertTrue(srv.castRelayActive)
        srv.stopCastRelay()
        XCTAssertFalse(srv.castRelayActive)
        XCTAssertFalse(srv.relayResolves(relayed.path))
        XCTAssertNil(srv.castRelayLink(up), "no relay after the cast ended")
    }
    #endif
}
