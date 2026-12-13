import XCTest
@testable import Cove

/// AirPlay subtitles: TS start PTS → X-TIMESTAMP-MAP, cue source per track, a track switch keeps the AirPlay player.
final class AirPlaySubsTests: XCTestCase {

    // MARK: Synthetic MPEG-TS

    /// One 188-byte TS packet: header + payload, padded with 0xFF.
    private func packet(pid: Int, pusi: Bool, payload: [UInt8]) -> [UInt8] {
        var p: [UInt8] = [0x47, UInt8((pusi ? 0x40 : 0) | ((pid >> 8) & 0x1f)), UInt8(pid & 0xff), 0x10]
        p += payload
        while p.count < 188 { p.append(0xff) }
        return Array(p.prefix(188))
    }

    private func pat(pmtPID: Int) -> [UInt8] {
        // pointer, table_id 0, section_length 13, tsid 1, version, section 0/0, program 1 → PMT PID, CRC (4)
        packet(pid: 0, pusi: true, payload: [0x00, 0x00, 0xB0, 0x0D, 0x00, 0x01, 0xC1, 0x00, 0x00,
                                             0x00, 0x01, UInt8(0xE0 | (pmtPID >> 8)), UInt8(pmtPID & 0xff), 0, 0, 0, 0])
    }

    private func pmt(pmtPID: Int, videoPID: Int, audioPID: Int) -> [UInt8] {
        // section_length 23: header 9 + 2 streams × 5 + CRC 4
        packet(pid: pmtPID, pusi: true, payload: [0x00, 0x02, 0xB0, 0x17, 0x00, 0x01, 0xC1, 0x00, 0x00,
                                                  UInt8(0xE0 | (videoPID >> 8)), UInt8(videoPID & 0xff), 0xF0, 0x00,
                                                  0x1B, UInt8(0xE0 | (videoPID >> 8)), UInt8(videoPID & 0xff), 0xF0, 0x00,
                                                  0x81, UInt8(0xE0 | (audioPID >> 8)), UInt8(audioPID & 0xff), 0xF0, 0x00,
                                                  0, 0, 0, 0])
    }

    private func ptsBytes(_ pts: Int) -> [UInt8] {
        [UInt8(0x21 | ((pts >> 29) & 0x0E)), UInt8((pts >> 22) & 0xff), UInt8(((pts >> 14) & 0xFE) | 1),
         UInt8((pts >> 7) & 0xff), UInt8(((pts << 1) & 0xFE) | 1)]
    }

    private func pes(pid: Int, streamId: UInt8, pts: Int) -> [UInt8] {
        packet(pid: pid, pusi: true, payload: [0x00, 0x00, 0x01, streamId, 0x00, 0x00, 0x80, 0x80, 0x05] + ptsBytes(pts))
    }

    func testFirstVideoPTSFromSyntheticTS() {
        // Jellyfin, video copied: segment 0 of 2 Fast 2 Furious began at PTS 907470 (audio 906990) — measured
        let ts = pat(pmtPID: 0x1000) + pmt(pmtPID: 0x1000, videoPID: 0x100, audioPID: 0x101)
            + pes(pid: 0x101, streamId: 0xC0, pts: 906_990) + pes(pid: 0x100, streamId: 0xE0, pts: 907_470)
        XCTAssertEqual(AirPlayHLS.firstVideoPTS(Data(ts)), 907_470, "the video PID's PTS, not the audio one before it")
        // Large PTS (33-bit range) round-trips
        let big = pat(pmtPID: 0x1000) + pmt(pmtPID: 0x1000, videoPID: 0x100, audioPID: 0x101)
            + pes(pid: 0x100, streamId: 0xE0, pts: 8_000_000_000)
        XCTAssertEqual(AirPlayHLS.firstVideoPTS(Data(big)), 8_000_000_000)
    }

    func testFirstVideoPTSNeedsTS() {
        XCTAssertNil(AirPlayHLS.firstVideoPTS(Data()), "empty")
        XCTAssertNil(AirPlayHLS.firstVideoPTS(Data(repeating: 0, count: 2000)), "fMP4 / garbage: no sync byte")
        // A video PES before the PMT told which PID is video: not trusted
        let early = pes(pid: 0x100, streamId: 0xE0, pts: 1234) + pat(pmtPID: 0x1000)
        XCTAssertNil(AirPlayHLS.firstVideoPTS(Data(early)))
    }

    // MARK: X-TIMESTAMP-MAP

    func testTimestampMapLineAndOffset() {
        XCTAssertEqual(AirPlayHLS.timestampMap(mpegts: 907_470), "X-TIMESTAMP-MAP=MPEGTS:907470,LOCAL:00:00:00.000")
        XCTAssertEqual(AirPlayHLS.timestampMap(mpegts: -5), "X-TIMESTAMP-MAP=MPEGTS:0,LOCAL:00:00:00.000")
        // segment 0 starts at 0: the PTS itself
        XCTAssertEqual(AirPlayHLS.timestampOffset(pts: 907_470, segmentStart: 0), 907_470)
        // segment 50 after a seek restart (measured): PTS 28463760 at playlist time 306.264 s → 10 s
        XCTAssertEqual(AirPlayHLS.timestampOffset(pts: 28_463_760, segmentStart: 306.264), 900_000)
        let vtt = AirPlayHLS.segment([Cue(start: 50.969, end: 53, text: "Salut")], index: 0, mpegts: 900_000)
        XCTAssertTrue(vtt.hasPrefix("WEBVTT\nX-TIMESTAMP-MAP=MPEGTS:900000,LOCAL:00:00:00.000\n\n"))
        XCTAssertTrue(vtt.contains("Salut"), "cue times stay film times (LOCAL 0 = the film's start)")
    }

    func testSegmentAtForResumeSeek() throws {
        let media = """
        #EXTM3U
        #EXT-X-TARGETDURATION:16
        #EXTINF:10.427000, nodesc
        hls1/main/0.ts?x=1
        #EXTINF:10.427000, nodesc
        hls1/main/1.ts?x=1
        #EXTINF:5.000,
        hls1/main/2.ts?x=1
        #EXT-X-ENDLIST
        """
        let s0 = try XCTUnwrap(AirPlayHLS.segmentAt(media, time: 0))
        XCTAssertEqual(s0.index, 0); XCTAssertEqual(s0.start, 0); XCTAssertEqual(s0.uri, "hls1/main/0.ts?x=1")
        let s1 = try XCTUnwrap(AirPlayHLS.segmentAt(media, time: 12))
        XCTAssertEqual(s1.index, 1); XCTAssertEqual(s1.start, 10.427, accuracy: 0.0001)
        let past = try XCTUnwrap(AirPlayHLS.segmentAt(media, time: 999))
        XCTAssertEqual(past.index, 2)
        XCTAssertNil(AirPlayHLS.segmentAt("#EXTM3U\n", time: 0))
    }

    // MARK: Cue source per track

    private func sub(_ i: Int, ext: Bool) -> MStream {
        var s = MStream(Index: i, Type: "Subtitle", DisplayTitle: ext ? "Romanian - SUBRIP - External" : "Romanian - Default - SUBRIP",
                        IsDefault: !ext, Language: "ron", Codec: "subrip", VideoRange: nil, Width: nil, Height: nil, BitRate: nil)
        s.IsExternal = ext
        return s
    }

    func testCueSourceKeyedByTrack() {
        let ext = sub(0, ext: true), emb = sub(4, ext: false)
        let p0 = Emby.subtitleStreamPath(server: "https://jf", itemId: "i", sourceId: "s", index: ext.Index, upTo: nil)
        let p4 = Emby.subtitleStreamPath(server: "https://jf", itemId: "i", sourceId: "s", index: emb.Index, upTo: nil)
        XCTAssertEqual(p0, "https://jf/Videos/i/s/Subtitles/0/Stream.srt")
        XCTAssertEqual(p4, "https://jf/Videos/i/s/Subtitles/4/Stream.srt", "embedded track 4 reads track 4")
        XCTAssertEqual(Emby.subtitleStreamPath(server: "https://jf", itemId: "i", sourceId: "s", index: 4, upTo: 300),
                       "https://jf/Videos/i/s/Subtitles/4/0/Stream.srt?EndPositionTicks=3000000000")
        let k0 = Emby.cueCacheKey(server: "https://jf", itemId: "i", sourceId: "s", index: 0, fingerprint: Emby.subtitleFingerprint(ext))
        let k4 = Emby.cueCacheKey(server: "https://jf", itemId: "i", sourceId: "s", index: 4, fingerprint: Emby.subtitleFingerprint(emb))
        XCTAssertNotEqual(k0, k4)
        XCTAssertTrue(k0.contains("|ext~") && k4.contains("|emb~"), "external vs embedded is part of the key")
        // Same index, another track identity (renumbered): another key
        let k4b = Emby.cueCacheKey(server: "https://jf", itemId: "i", sourceId: "s", index: 4, fingerprint: Emby.subtitleFingerprint(sub(4, ext: true)))
        XCTAssertNotEqual(k4, k4b)
        XCTAssertEqual(PlayerModel.subSourceLabel(emb), "embedded subrip #4")
        XCTAssertEqual(PlayerModel.subSourceLabel(ext), "external subrip #0")
    }

    func testEmbeddedTextGoesToLocalHLSAndPictureDoesNot() {
        XCTAssertEqual(AirPlayHLS.choice(airPlay: true, hasSub: true, image: false, directPlay: false, failedBefore: false), .localHLS)
        XCTAssertEqual(AirPlayHLS.choice(airPlay: true, hasSub: true, image: true, directPlay: false, failedBefore: false), .burnIn)
        XCTAssertLessThanOrEqual(PlayerModel.airPlayCueWaitTicks, 14, "the cue wait must stay well under the hand-off")
    }

    // MARK: Track switch during AirPlay

    func testTrackSwitchDuringAirPlayKeepsThePlayer() {
        XCTAssertEqual(PlayerModel.airPlayTrackSwitch(airPlay: true, switchedInStream: false), .restartKeepingPlayer)
        XCTAssertEqual(PlayerModel.airPlayTrackSwitch(airPlay: true, switchedInStream: true), .switchedInStream)
        XCTAssertEqual(PlayerModel.airPlayTrackSwitch(airPlay: false, switchedInStream: false), .normal)
    }

    func testHandoffNotReleasedWhileRestartHoldsIt() {
        // owner log: the track-4 restart took 22 s; the old 8 s timer closed the player ("player closed, route released")
        XCTAssertFalse(PlayerModel.airPlayHandoffRelease(taken: false, held: true, age: 22))
        XCTAssertTrue(PlayerModel.airPlayHandoffRelease(taken: false, held: false, age: 8), "really closed: release")
        XCTAssertTrue(PlayerModel.airPlayHandoffRelease(taken: false, held: true, age: 60), "a stuck restart can't hold forever")
        XCTAssertFalse(PlayerModel.airPlayHandoffRelease(taken: true, held: false, age: 30))
    }

    func testSetSubDuringAirPlayUsesTheKeepingPath() throws {
        let src = try String(contentsOfFile: #filePath.replacingOccurrences(of: "Tests/AirPlaySubsTests.swift",
                                                                          with: "Sources/PlayerModel.swift"), encoding: .utf8)
        let start = try XCTUnwrap(src.range(of: "if airPlayActive, let idx, !isImageSub(idx) {")).lowerBound
        let end = try XCTUnwrap(src.range(of: "if airPlayActive, let idx, isImageSub(idx) {")).lowerBound
        let body = String(src[start..<end])
        XCTAssertFalse(body.contains("await restart(emby)"), "no plain restart (it pauses and drops the AirPlay player)")
        XCTAssertTrue(body.contains("restartKeepingPosition"))
    }
}
