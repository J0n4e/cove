import XCTest
@testable import Cove

/// AirPlay refusing a stream (AVFoundation -11870): the normal AirPlay path first, then converted, then the error.
final class AirPlayFailureTests: XCTestCase {
    private typealias F = AirPlayFailure
    private let refused = PlaybackFailure(domain: "AVFoundationErrorDomain", code: -11870)

    func testRefusalIsRecognised() {
        XCTAssertTrue(refused.refusedByAirPlay)
        XCTAssertTrue(PlaybackFailure(domain: "AVFoundationErrorDomain", code: -11800,
                                      underlying: ["AVFoundationErrorDomain -11870"]).refusedByAirPlay)
        XCTAssertFalse(PlaybackFailure(domain: "CoreMediaErrorDomain", code: -12927).refusedByAirPlay)
        XCTAssertFalse(PlaybackFailure.unknown.refusedByAirPlay)
    }

    func testFailureKeepsDomainsAndCodesOnly() {
        let inner = NSError(domain: "NSOSStatusErrorDomain", code: -16845, userInfo: [NSLocalizedDescriptionKey: "https://s/x?api_key=secret"])
        let e = NSError(domain: "AVFoundationErrorDomain", code: -11870,
                        userInfo: [NSUnderlyingErrorKey: inner, NSLocalizedDescriptionKey: "https://s/x?api_key=secret"])
        let f = PlaybackFailure.from(e)
        XCTAssertEqual(f.text, "AVFoundationErrorDomain -11870")
        XCTAssertEqual(f.detail, "AVFoundationErrorDomain -11870; underlying: NSOSStatusErrorDomain -16845")
        XCTAssertFalse(f.detail.contains("secret"))
        XCTAssertEqual(PlaybackFailure.from(nil).text, "unknown error")
        XCTAssertEqual(F.safeComment("Segment exceeds bandwidth"), "Segment exceeds bandwidth")
        XCTAssertEqual(F.safeComment("failed https://s/x?ApiKey=secret"), "")
        XCTAssertEqual(F.safeComment(nil), "")
    }

    func testWithoutAirPlayNothingChanges() {
        for tried in [false, true] {
            for converted in [false, true] {
                XCTAssertEqual(F.step(refused: false, airPlayActive: false, relayed: false, triedNormal: tried, converted: converted), .notAirPlay)
            }
        }
    }

    /// Picked while the original-only playlist plays, before AVPlayer reports the route: not a reason to convert
    func testRefusalFirstTakesTheNormalPathInOriginalQuality() {
        XCTAssertEqual(F.step(refused: true, airPlayActive: false, relayed: false, triedNormal: false, converted: false), .normalPath)
        XCTAssertEqual(F.step(refused: true, airPlayActive: true, relayed: false, triedNormal: false, converted: false), .normalPath)
        // a converted stream that isn't relayed: the path is what is wrong, not the video
        XCTAssertEqual(F.step(refused: true, airPlayActive: false, relayed: false, triedNormal: false, converted: true), .normalPath)
    }

    func testThenConvertedOnceThenTheError() {
        XCTAssertEqual(F.step(refused: true, airPlayActive: true, relayed: true, triedNormal: true, converted: false), .convert)
        XCTAssertEqual(F.step(refused: true, airPlayActive: true, relayed: true, triedNormal: true, converted: true), .showError)
        // another failure on the TV (a format it can't decode)
        XCTAssertEqual(F.step(refused: false, airPlayActive: true, relayed: true, triedNormal: true, converted: false), .convert)
        XCTAssertEqual(F.step(refused: false, airPlayActive: true, relayed: true, triedNormal: true, converted: true), .showError)
    }

    /// Whatever the route does in between, it ends after one normal and one converted try
    func testNoEndlessLoop() {
        for routes in 0..<16 {
            var tried = false, converted = false, relayed = false, steps: [F.Step] = []
            for n in 0..<4 {
                let s = F.step(refused: true, airPlayActive: routes & (1 << n) != 0, relayed: relayed, triedNormal: tried, converted: converted)
                steps.append(s)
                if s == .showError { break }
                if s == .normalPath { tried = true }
                if s == .convert { converted = true }
                relayed = routes & (1 << n) != 0   // or back on the Mac's own stream
            }
            XCTAssertEqual(steps, [.normalPath, .convert, .showError], "\(routes)")
        }
    }

    func testANewPickStartsAfresh() {
        let t = Date(timeIntervalSince1970: 1000)
        XCTAssertFalse(F.triedSincePick(at: nil, lastPick: t))
        XCTAssertTrue(F.triedSincePick(at: t, lastPick: nil))
        XCTAssertTrue(F.triedSincePick(at: t, lastPick: t.addingTimeInterval(-3)))
        XCTAssertFalse(F.triedSincePick(at: t, lastPick: t.addingTimeInterval(60)))
    }

    func testWaitsForTheRouteOnlyWhileLoading() {
        XCTAssertTrue(F.waitForRoute(waited: 5, ready: false))
        XCTAssertFalse(F.waitForRoute(waited: 5, ready: true))
        XCTAssertFalse(F.waitForRoute(waited: F.routeWait, ready: false))
    }

    func testMessages() {
        let a = F.message(code: refused.text, refused: true, hdr: true, film: true)
        XCTAssertEqual(a, "Cove couldn't send this film to the AirPlay device.\n(AVFoundationErrorDomain -11870)")
        XCTAssertTrue(F.message(code: refused.text, refused: true, hdr: true, film: false).contains("this video"))
        XCTAssertFalse(a.contains("tone mapping"))
        let b = F.message(code: "CoreMediaErrorDomain -12927", refused: false, hdr: true, film: true)
        XCTAssertTrue(b.hasPrefix("Cove couldn't play this video, even converted by the server.\n(CoreMediaErrorDomain -12927)"))
        XCTAssertTrue(b.contains("tone mapping"))
        XCTAssertFalse(F.message(code: "x", refused: false, hdr: false, film: true).contains("tone mapping"))
    }

    func testStreamKind() {
        XCTAssertEqual(F.streamKind(originalOnly: true, relayed: false, directPlay: false, converted: false),
                       "original-only playlist (opens on this Mac only), copied video")
        XCTAssertEqual(F.streamKind(originalOnly: false, relayed: true, directPlay: false, converted: true),
                       "stream relayed through this Mac, converted video")
        XCTAssertEqual(F.streamKind(originalOnly: false, relayed: false, directPlay: true, converted: false), "server stream, the file itself")
    }

    /// Nothing is drawn under the error card
    func testErrorStandsAlone() {
        XCTAssertEqual(PlayerStateOverlay.pick(error: "x", pip: false, airPlay: true), .none)
        XCTAssertEqual(PlayerStateOverlay.pick(error: "x", pip: true, airPlay: false), .none)
        XCTAssertEqual(PlayerStateOverlay.pick(error: "", pip: true, airPlay: true), .pictureInPicture)
        XCTAssertEqual(PlayerStateOverlay.pick(error: "", pip: false, airPlay: true), .airPlay)
        XCTAssertEqual(PlayerStateOverlay.pick(error: "", pip: false, airPlay: false), .none)
    }

    /// The original-only playlist goes before a device is picked, not after
    func testStandInOnlyForTheOriginalOnlyStreamOutsideAGroup() {
        XCTAssertTrue(F.needsStandIn(originalOnly: true, airPlayActive: false, inGroup: false))
        XCTAssertFalse(F.needsStandIn(originalOnly: false, airPlayActive: false, inGroup: false))
        XCTAssertFalse(F.needsStandIn(originalOnly: true, airPlayActive: true, inGroup: false))
        XCTAssertFalse(F.needsStandIn(originalOnly: true, airPlayActive: false, inGroup: true))
    }

    func testStandInEndsOnlyAfterTheMenuClosedWithoutADevice() {
        XCTAssertFalse(F.standInOver(menuClosedFor: nil, airPlayActive: false))
        XCTAssertFalse(F.standInOver(menuClosedFor: 2, airPlayActive: false))
        XCTAssertTrue(F.standInOver(menuClosedFor: 5, airPlayActive: false))
        XCTAssertFalse(F.standInOver(menuClosedFor: 60, airPlayActive: true))
    }

    func testTimeoutBlamesTheRightSide() {
        XCTAssertTrue(F.timeoutMessage(airPlay: true).contains("AirPlay device"))
        XCTAssertTrue(F.timeoutMessage(airPlay: false).contains("server"))
    }

    func testConversionForTheDeviceIsAtMost1080p() {
        XCTAssertEqual(F.conversionWidth(airPlay: true, converts: true, sourceWidth: 3840), 1920)
        XCTAssertNil(F.conversionWidth(airPlay: true, converts: false, sourceWidth: 3840))   // the original stays 4K
        XCTAssertNil(F.conversionWidth(airPlay: false, converts: true, sourceWidth: 3840))
        XCTAssertNil(F.conversionWidth(airPlay: true, converts: true, sourceWidth: 1920))
        XCTAssertNil(F.conversionWidth(airPlay: true, converts: true, sourceWidth: nil))
    }

    func testOfferedStreamsAreLoggedWithoutLinks() {
        let m = "#EXTM3U\n#EXT-X-STREAM-INF:BANDWIDTH=1,CODECS=\"hvc1\"\nhttps://s/main.m3u8?ApiKey=secret\n"
        XCTAssertEqual(F.offered(m), "BANDWIDTH=1,CODECS=\"hvc1\"")
    }

    func testTheOriginalIsOfferedOnceMoreWithABareMaster() {
        XCTAssertTrue(F.tryBareMaster(refused: true, relayed: true, converted: false, triedBare: false))
        XCTAssertFalse(F.tryBareMaster(refused: true, relayed: true, converted: false, triedBare: true))
        XCTAssertFalse(F.tryBareMaster(refused: true, relayed: true, converted: true, triedBare: false))
        XCTAssertFalse(F.tryBareMaster(refused: true, relayed: false, converted: false, triedBare: false))
        XCTAssertFalse(F.tryBareMaster(refused: false, relayed: true, converted: false, triedBare: false))
    }

    func testBareMasterKeepsLinksSubtitlesAndHDR() {
        let sdr = "#EXTM3U\n#EXT-X-STREAM-INF:BANDWIDTH=43922152,AVERAGE-BANDWIDTH=43922152,VIDEO-RANGE=SDR,CODECS=\"hvc1.2.4.L150.B0,ac-3\",RESOLUTION=3840x2160,FRAME-RATE=23.976,SUBTITLES=\"subs\"\nmain.m3u8?a=1\n"
        XCTAssertEqual(F.bareMaster(sdr), "#EXTM3U\n#EXT-X-STREAM-INF:BANDWIDTH=15000000,SUBTITLES=\"subs\"\nmain.m3u8?a=1\n")
        let hdr = "#EXT-X-STREAM-INF:BANDWIDTH=1,VIDEO-RANGE=PQ,CODECS=\"hvc1,ac-3\""
        XCTAssertEqual(F.bareMaster(hdr), "#EXT-X-STREAM-INF:BANDWIDTH=15000000,VIDEO-RANGE=PQ")
    }

    func testHDRGetsASecondBareTryWithoutNamingHDR() {
        XCTAssertEqual(F.nextBare(tried: 0, hdr: true), 1)
        XCTAssertEqual(F.nextBare(tried: 1, hdr: true), 2)
        XCTAssertEqual(F.nextBare(tried: 2, hdr: true), 0)
        XCTAssertEqual(F.nextBare(tried: 0, hdr: false), 1)
        XCTAssertEqual(F.nextBare(tried: 1, hdr: false), 0)
        XCTAssertEqual(F.bareMaster("#EXT-X-STREAM-INF:BANDWIDTH=1,VIDEO-RANGE=PQ,SUBTITLES=\"s\"", keepRange: false),
                       "#EXT-X-STREAM-INF:BANDWIDTH=15000000,SUBTITLES=\"s\"")
    }

    func testHDRStaysForAnAirPlayDeviceWhateverTheMacsScreen() {
        XCTAssertTrue(F.keepsHDR(screenIsHDR: false, airPlayActive: true))
        XCTAssertTrue(F.keepsHDR(screenIsHDR: true, airPlayActive: false))
        XCTAssertFalse(F.keepsHDR(screenIsHDR: false, airPlayActive: false))
    }

    func testAMacWithoutHDRStartsWithTheMasterThatDoesNotNameIt() {
        XCTAssertEqual(F.firstBare(worked: nil, hdr: true, screenIsHDR: false, wide: true), 2)
        XCTAssertEqual(F.nextBare(tried: 2, hdr: true), 0)
        XCTAssertEqual(F.firstBare(worked: nil, hdr: true, screenIsHDR: true, wide: true), 0)
        XCTAssertEqual(F.firstBare(worked: 1, hdr: false, screenIsHDR: false, wide: true), 1)
        XCTAssertEqual(F.firstBare(worked: 1, hdr: false, screenIsHDR: false, wide: false), 0)
    }
}
