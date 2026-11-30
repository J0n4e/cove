import XCTest
@testable import Cove

/// Cove Helper 0.3.0-beta.8 Playback Insight: decoding and the pure decisions (fallback = today's behaviour).
final class PlaybackInsightTests: XCTestCase {
    static let full = #"""
    {"Server":{"ActiveTranscodes":2,"ActiveStreams":3,"HardwareAcceleration":"None","HardwareDecodeCodecs":[],"HardwareEncode":false,
               "ToneMapping":false,"Busy":true,"BusyReason":"2 transcodes running without hardware encoding"},
     "User":{"CanTranscode":true,"CanRemux":true,"RemoteBitrateLimit":8000000,"IsRemote":true},
     "Source":{"Container":"mkv","Bitrate":24500000,
       "Video":{"Codec":"hevc","Profile":"Main 10","Level":153,"BitDepth":10,"Width":3840,"Height":2160,"Hdr":"HDR 10","DolbyVision":false},
       "Audio":[{"Index":1,"Codec":"truehd","Channels":8,"Language":"eng","IsDefault":true}],
       "Subtitles":[{"Index":2,"Codec":"PGSSUB","Language":"eng","IsExternal":false,"IsTextBased":false,"NeedsBurnIn":true,"ExtractionNeeded":false},
                    {"Index":3,"Codec":"subrip","Language":"ger","Title":"Forced","IsExternal":true,"IsTextBased":true,"NeedsBurnIn":false,"ExtractionNeeded":false},
                    {"Index":4,"Codec":"subrip","Language":"eng","IsExternal":false,"IsTextBased":true,"NeedsBurnIn":false,"ExtractionNeeded":true}]},
     "Advice":[{"Code":"remoteBitrateLimit","Text":"a"},{"Code":"serverBusy","Text":"b"},{"Code":"imageSubtitleBurnIn","Text":"c"},
               {"Code":"textSubtitleClientDraw","Text":"d"},{"Code":"hdrNoToneMapping","Text":"e"}]}
    """#
    func ins(_ s: String) -> PlaybackInsight? { PlaybackInsight.decode(Data(s.utf8)) }

    // MARK: Decoding

    func testDecodesFullAnswer() throws {
        let i = try XCTUnwrap(ins(Self.full))
        XCTAssertEqual(i.server?.activeTranscodes, 2)
        XCTAssertEqual(i.server?.hardwareAcceleration, "None")
        XCTAssertEqual(i.server?.busy, true)
        XCTAssertEqual(i.user?.remoteBitrateLimit, 8_000_000)
        XCTAssertEqual(i.source?.video?.hdr, "HDR 10")
        XCTAssertEqual(i.source?.video?.level, 153)
        XCTAssertEqual(i.source?.audio?.first?.channels, 8)
        XCTAssertEqual(i.source?.subtitles?.count, 3)
        XCTAssertEqual(i.subtitle(2)?.needsBurnIn, true)
        XCTAssertEqual(i.codes, ["remoteBitrateLimit", "serverBusy", "imageSubtitleBurnIn", "textSubtitleClientDraw", "hdrNoToneMapping"])
        XCTAssertEqual(i.serverLine, "Software only · 2 transcodes running")
        XCTAssertEqual(i.logLine, "insight: remoteBitrateLimit,serverBusy,imageSubtitleBurnIn,textSubtitleClientDraw,hdrNoToneMapping (server: None, 2 transcodes)")
    }

    func testDecodesPartialAndNullOmittedAnswers() throws {
        let p = try XCTUnwrap(ins(#"{"Server":{"ActiveTranscodes":1,"HardwareAcceleration":"VAAPI"},"Source":{"Video":{"Codec":"h264"}}}"#))
        XCTAssertNil(p.user); XCTAssertNil(p.advice); XCTAssertNil(p.source?.video?.hdr)
        XCTAssertEqual(p.serverLine, "VAAPI · 1 transcode running")
        XCTAssertTrue(p.canTranscode, "missing User = allowed (as without the plugin)")
        let n = try XCTUnwrap(ins(#"{"Server":{"HardwareAcceleration":null,"BusyReason":null},"User":{"RemoteBitrateLimit":null},"Advice":[]}"#))
        XCTAssertNil(n.server?.hardwareAcceleration)
        XCTAssertEqual(n.hardwareLabel, "unknown")
        XCTAssertEqual(n.serverLine, "Hardware unknown · nothing converting")
        XCTAssertNotNil(ins("{}"))
        XCTAssertNil(ins("<html>not found</html>"))
    }

    func testInfoAndStatusBlocks() throws {
        let i = try XCTUnwrap(CoveHelperInfo.decode(Data(#"{"Capabilities":["manage","playbackInsight"],"SettingsSchema":4,"PlaybackInsight":{"Enabled":true,"Requests":7}}"#.utf8)))
        XCTAssertTrue(i.playbackInsightOn)
        XCTAssertEqual(i.playbackInsight?.requests, 7)
        XCTAssertFalse(i.hasNewerSettings, "schema 4 is known")
        XCTAssertEqual(i.playbackInsightLine(hardware: "VAAPI"), "Playback Insight: on · VAAPI")
        XCTAssertEqual(i.playbackInsightLine(hardware: nil), "Playback Insight: on · 7 requests")
        let off = try XCTUnwrap(CoveHelperInfo.decode(Data(#"{"Capabilities":["manage"],"PlaybackInsight":{"Enabled":false,"Requests":0}}"#.utf8)))
        XCTAssertFalse(off.playbackInsightOn)
        XCTAssertEqual(off.playbackInsightLine(hardware: nil), "Playback Insight: off")
        let old = try XCTUnwrap(CoveHelperInfo.decode(Data(#"{"Capabilities":["manage"],"SettingsSchema":3}"#.utf8)))
        XCTAssertNil(old.playbackInsightLine(hardware: nil))
        XCTAssertFalse(old.playbackInsightOn)
        XCTAssertGreaterThanOrEqual(CoveHelperInfo.knownSettingsSchema, 4)

        let st = try XCTUnwrap(CoveHelperStatus.decode(Data(#"{"PlaybackInsight":{"Enabled":true,"Requests":12,"LastRequestUtc":"2026-11-30T10:00:00Z","ActiveTranscodes":1,"HardwareAcceleration":"QSV"}}"#.utf8)))
        XCTAssertEqual(st.playbackInsight?.line(), "12 requests · hardware: QSV · 1 transcode now")
        let e = PlaybackInsightStatus(enabled: true, requests: 1, error: "boom")
        XCTAssertEqual(e.line(), "boom")
        XCTAssertEqual(PlaybackInsightStatus(requests: 1).line(), "1 request · hardware: unknown · 0 transcodes now")
    }

    func testConfigKeyOnlyWrittenWhenPresent() throws {
        let with = try XCTUnwrap(CoveHelperConfig.decode(Data(#"{"Enabled":true,"PlaybackInsight":true}"#.utf8)))
        XCTAssertTrue(with.hasPlaybackInsight)
        var s = with.settings; s.playbackInsight = false
        XCTAssertEqual(with.applying(s)["PlaybackInsight"] as? Bool, false)
        let without = try XCTUnwrap(CoveHelperConfig.decode(Data(#"{"Enabled":true}"#.utf8)))
        XCTAssertFalse(without.hasPlaybackInsight)
        XCTAssertNil(without.applying(without.settings)["PlaybackInsight"])
    }

    // MARK: Fallback selection

    func testFallbackSelection() throws {
        let i = try XCTUnwrap(ins(Self.full))
        typealias P = InsightPlan
        XCTAssertEqual(P.select(isJellyfin: true, capability: true, timedOut: false, status: 200, decoded: i), .unavailable("Jellyfin"))
        XCTAssertEqual(P.select(isJellyfin: false, capability: false, timedOut: false, status: 200, decoded: i), .unavailable("no capability"))
        XCTAssertEqual(P.select(isJellyfin: false, capability: true, timedOut: true, status: nil, decoded: nil), .unavailable("timeout"))
        XCTAssertEqual(P.select(isJellyfin: false, capability: true, timedOut: false, status: 404, decoded: nil), .unavailable("HTTP 404"))
        XCTAssertEqual(P.select(isJellyfin: false, capability: true, timedOut: false, status: nil, decoded: nil), .unavailable("no answer"))
        XCTAssertEqual(P.select(isJellyfin: false, capability: true, timedOut: false, status: 200, decoded: nil), .unavailable("unreadable answer"))
        XCTAssertEqual(P.select(isJellyfin: false, capability: true, timedOut: false, status: 200, decoded: i), .use(i))
        XCTAssertEqual(InsightPlan.Fetch.unavailable("timeout").logLine, "insight: not available (timeout)")
        XCTAssertEqual(InsightPlan.timeout, 1.5)
        XCTAssertEqual(InsightPlan.cacheSeconds, 60)
    }

    /// No Insight: every decision is "as today".
    func testNoInsightChangesNothing() {
        XCTAssertNil(InsightPlan.bitrateCap(userQuality: 0, insight: nil))
        XCTAssertNil(InsightPlan.busyFallback(userQuality: 0, insight: nil, expectedMethod: PlayMethod.transcode))
        XCTAssertFalse(InsightPlan.permissionBlocked(insight: nil, expectedMethod: PlayMethod.transcode))
        XCTAssertFalse(InsightPlan.hdrToast(insight: nil, screenIsHDR: false, expectedMethod: PlayMethod.transcode, alreadyShown: false))
        XCTAssertNil(InsightPlan.subPrompt(selected: 2, insight: nil, warn: true))
        XCTAssertNil(InsightPlan.switchToast(2, insight: nil, warn: true))
    }

    // MARK: Decisions

    func testBitrateCap() throws {
        let i = try XCTUnwrap(ins(Self.full))
        XCTAssertEqual(InsightPlan.bitrateCap(userQuality: 0, insight: i), 7_600_000, "Auto: 95 % of the limit")
        XCTAssertEqual(InsightPlan.bitrateCap(userQuality: 20_000_000, insight: i), 7_600_000, "above the limit: capped")
        XCTAssertNil(InsightPlan.bitrateCap(userQuality: 4_000_000, insight: i), "a lower quality the user chose stays")
        let local = try XCTUnwrap(ins(#"{"User":{"RemoteBitrateLimit":8000000,"IsRemote":false}}"#))
        XCTAssertNil(InsightPlan.bitrateCap(userQuality: 0, insight: local))
        let small = try XCTUnwrap(ins(#"{"User":{"RemoteBitrateLimit":8000000,"IsRemote":true},"Source":{"Bitrate":3000000}}"#))
        XCTAssertNil(InsightPlan.bitrateCap(userQuality: 0, insight: small), "file below the limit plays as today")
        let none = try XCTUnwrap(ins(#"{"User":{"IsRemote":true}}"#))
        XCTAssertNil(InsightPlan.bitrateCap(userQuality: 0, insight: none))
    }

    func testBusyFallback() throws {
        let i = try XCTUnwrap(ins(Self.full))
        XCTAssertEqual(InsightPlan.busyFallback(userQuality: 0, insight: i, expectedMethod: PlayMethod.transcode), 10_000_000)
        XCTAssertNil(InsightPlan.busyFallback(userQuality: 0, insight: i, expectedMethod: PlayMethod.directStream))
        XCTAssertNil(InsightPlan.busyFallback(userQuality: 0, insight: i, expectedMethod: PlayMethod.directPlay))
        XCTAssertNil(InsightPlan.busyFallback(userQuality: 4_000_000, insight: i, expectedMethod: PlayMethod.transcode), "user quality wins")
        let idle = try XCTUnwrap(ins(#"{"Server":{"Busy":false}}"#))
        XCTAssertNil(InsightPlan.busyFallback(userQuality: 0, insight: idle, expectedMethod: PlayMethod.transcode))
    }

    func testBurnInPromptOptions() throws {
        let i = try XCTUnwrap(ins(Self.full))
        let p = try XCTUnwrap(InsightPlan.subPrompt(selected: 2, insight: i, warn: true))
        XCTAssertEqual(p.textAlternative, 4, "same language (eng) first")
        XCTAssertFalse(p.noPermission)
        XCTAssertEqual(p.choices.map { $0.0 }, [.useText(4), .withoutSubtitles, .playAnyway])
        XCTAssertEqual(p.title, "This subtitle makes the server convert the video")
        XCTAssertNil(InsightPlan.subPrompt(selected: 3, insight: i, warn: true), "text subtitle: no question")
        XCTAssertNil(InsightPlan.subPrompt(selected: nil, insight: i, warn: true))
        XCTAssertNil(InsightPlan.subPrompt(selected: 2, insight: i, warn: false), "Don't ask again")

        // Only a picture subtitle and another language's text: falls back to any text track; none → two buttons
        let other = try XCTUnwrap(ins(#"{"Source":{"Subtitles":[{"Index":2,"Language":"eng","NeedsBurnIn":true},{"Index":5,"Codec":"subrip","Language":"fre","IsTextBased":true}]}}"#))
        XCTAssertEqual(InsightPlan.subPrompt(selected: 2, insight: other, warn: true)?.textAlternative, 5)
        let only = try XCTUnwrap(ins(#"{"Source":{"Subtitles":[{"Index":2,"NeedsBurnIn":true}]}}"#))
        XCTAssertEqual(InsightPlan.subPrompt(selected: 2, insight: only, warn: true)?.choices.map { $0.0 }, [.withoutSubtitles, .playAnyway])
    }

    func testBurnInPromptWithoutTranscodePermission() throws {
        let i = try XCTUnwrap(ins(#"{"User":{"CanTranscode":false,"CanRemux":true},"Advice":[{"Code":"noTranscodePermission","Text":"x"}],"Source":{"Subtitles":[{"Index":2,"Language":"eng","NeedsBurnIn":true},{"Index":3,"Codec":"subrip","Language":"eng","IsTextBased":true}]}}"#))
        let p = try XCTUnwrap(InsightPlan.subPrompt(selected: 2, insight: i, warn: false), "always said, even with the warning off")
        XCTAssertTrue(p.noPermission)
        XCTAssertEqual(p.choices.map { $0.0 }, [.useText(3), .withoutSubtitles], "no Play anyway")
        XCTAssertEqual(p.title, "This subtitle can't be shown on this account")
        let t = try XCTUnwrap(InsightPlan.switchToast(2, insight: i, warn: true))
        XCTAssertFalse(t.allowed)
        XCTAssertEqual(InsightPlan.switchToast(2, insight: try XCTUnwrap(ins(Self.full)), warn: true)?.text, "This subtitle makes the server convert the video")
        XCTAssertNil(InsightPlan.switchToast(2, insight: try XCTUnwrap(ins(Self.full)), warn: false))
    }

    func testPermissionBlocked() throws {
        let no = try XCTUnwrap(ins(#"{"User":{"CanTranscode":false,"CanRemux":true}}"#))
        XCTAssertTrue(InsightPlan.permissionBlocked(insight: no, expectedMethod: PlayMethod.transcode))
        XCTAssertFalse(InsightPlan.permissionBlocked(insight: no, expectedMethod: PlayMethod.directStream))
        XCTAssertFalse(InsightPlan.permissionBlocked(insight: no, expectedMethod: PlayMethod.directPlay))
        let noRemux = try XCTUnwrap(ins(#"{"User":{"CanTranscode":false,"CanRemux":false}}"#))
        XCTAssertTrue(InsightPlan.permissionBlocked(insight: noRemux, expectedMethod: PlayMethod.directStream))
        XCTAssertFalse(InsightPlan.permissionBlocked(insight: try XCTUnwrap(ins(Self.full)), expectedMethod: PlayMethod.transcode))
    }

    func testHdrToastCondition() throws {
        let i = try XCTUnwrap(ins(Self.full))
        XCTAssertTrue(InsightPlan.hdrToast(insight: i, screenIsHDR: false, expectedMethod: PlayMethod.transcode, alreadyShown: false))
        XCTAssertFalse(InsightPlan.hdrToast(insight: i, screenIsHDR: true, expectedMethod: PlayMethod.transcode, alreadyShown: false))
        XCTAssertFalse(InsightPlan.hdrToast(insight: i, screenIsHDR: false, expectedMethod: PlayMethod.directStream, alreadyShown: false))
        XCTAssertFalse(InsightPlan.hdrToast(insight: i, screenIsHDR: false, expectedMethod: PlayMethod.transcode, alreadyShown: true), "once per item")
        let tm = try XCTUnwrap(ins(#"{"Server":{"ToneMapping":true},"Source":{"Video":{"Hdr":"HDR 10"}}}"#))
        XCTAssertFalse(InsightPlan.hdrToast(insight: tm, screenIsHDR: false, expectedMethod: PlayMethod.transcode, alreadyShown: false))
    }

    func testInfoPanelLines() throws {
        let i = try XCTUnwrap(ins(Self.full))
        XCTAssertEqual(i.adviceTexts(selectedSub: nil), ["a", "b", "e"], "subtitle advice only for the subtitle played; text drawn by Cove: nothing")
        XCTAssertEqual(i.adviceTexts(selectedSub: 2), ["a", "b", "c", "e"])
        XCTAssertEqual(InsightPlan.expected(method: PlayMethod.directPlay, capped: nil), "Direct play")
        XCTAssertEqual(InsightPlan.expected(method: PlayMethod.transcode, capped: 7_600_000), "Transcode · capped at 7.6 Mbps")
    }

    @MainActor func testCacheKeepsSixtySeconds() throws {
        let i = try XCTUnwrap(ins(Self.full))
        let k = InsightCache.key("https://S", "item", "src")
        InsightCache.put(k, i, server: "https://S")
        XCTAssertEqual(InsightCache.get(k), i)
        XCTAssertNil(InsightCache.get(k, now: Date().addingTimeInterval(61)))
        XCTAssertEqual(InsightCache.lastByServer["https://s"]?.hardwareLabel, "Software only")
    }
}
