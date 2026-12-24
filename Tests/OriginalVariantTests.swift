import AVFoundation
import XCTest
@testable import Cove

/// 4K HDR on Jellyfin: AVPlayer may only see the original stream, never the converted one offered next to it.
final class OriginalVariantTests: XCTestCase {
    private let base = URL(string: "https://jf.test/videos/abc/master.m3u8?ApiKey=k")!
    private let master = """
    #EXTM3U
    #EXT-X-MEDIA:TYPE=SUBTITLES,GROUP-ID="subs",NAME="Romanian",DEFAULT=YES,FORCED=NO,AUTOSELECT=YES,URI="abc/Subtitles/0/subtitles.m3u8?SegmentLength=30&ApiKey=k",LANGUAGE="ron"
    #EXT-X-STREAM-INF:BANDWIDTH=61055772,AVERAGE-BANDWIDTH=61055772,VIDEO-RANGE=PQ,CODECS="hvc1.2.4.L153.B0,ac-3",SUPPLEMENTAL-CODECS="dvh1.08.06/db1p",RESOLUTION=3840x1604,FRAME-RATE=23.976,SUBTITLES="subs"
    main.m3u8?VideoCodec=h264,hevc&ApiKey=k
    #EXT-X-STREAM-INF:BANDWIDTH=61055772,AVERAGE-BANDWIDTH=61055772,VIDEO-RANGE=SDR,CODECS="avc1.424029,ac-3",RESOLUTION=3840x1604,FRAME-RATE=23.976,SUBTITLES="subs"
    main.m3u8?VideoCodec=h264&AllowVideoStreamCopy=false&ApiKey=k

    """

    func testOnlyTheOriginalStays() throws {
        let m = try XCTUnwrap(OriginalVariant.filter(master, base: base))
        XCTAssertEqual(m.components(separatedBy: "#EXT-X-STREAM-INF").count - 1, 1)
        XCTAssertTrue(m.contains("VIDEO-RANGE=PQ"))
        XCTAssertTrue(m.contains("dvh1.08.06/db1p"))
        XCTAssertFalse(m.contains("AllowVideoStreamCopy=false"))
        XCTAssertTrue(m.contains("https://jf.test/videos/abc/main.m3u8?VideoCodec=h264,hevc&ApiKey=k"))
        XCTAssertTrue(m.contains("URI=\"https://jf.test/videos/abc/abc/Subtitles/0/subtitles.m3u8?SegmentLength=30&ApiKey=k\",LANGUAGE"))
    }

    func testOtherPlaylistsAreLeftAlone() {
        let sdr = master.replacingOccurrences(of: "VIDEO-RANGE=PQ", with: "VIDEO-RANGE=SDR")
        XCTAssertNil(OriginalVariant.filter(sdr, base: base))
        XCTAssertNil(OriginalVariant.filter("", base: base))
    }

    /// The real AVFoundation reads the playlist through the loader and finds one stream
    func testAVFoundationSeesOneStream() async throws {
        guard #available(macOS 26, *) else { throw XCTSkip("Cove only uses it on macOS 26 and later") }
        let m = try XCTUnwrap(OriginalVariant.filter(master, base: base))
        let a = try XCTUnwrap(OriginalVariant.asset(m))
        let v = try await a.load(.variants)
        XCTAssertEqual(v.count, 1)
        XCTAssertEqual(v.first?.videoAttributes?.videoRange, .pq)
    }

    @MainActor func testAKeyframePerSegmentOnlyForHEVC() {
        XCTAssertEqual(Emby.transcodingProfile(hevc: true, everyKeyframe: true)["SegmentLength"] as? Int, 1)
        XCTAssertNil(Emby.transcodingProfile(hevc: true)["SegmentLength"])
        XCTAssertNil(Emby.transcodingProfile(hevc: false, everyKeyframe: true)["SegmentLength"])
    }
}
