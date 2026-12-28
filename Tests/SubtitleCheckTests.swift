import XCTest
@testable import Cove

/// Manage server → Subtitles: which files are read, and what counts as a problem.
final class SubtitleCheckTests: XCTestCase {
    private func srt(_ line: String, count: Int = 300, every: Double = 5) -> String {
        RepairSRT.serialize((0..<count).map { i in
            RepairCue(number: "\(i + 1)", timing: SubtitleTiming.stamp(Double(i) * every) + " --> " + SubtitleTiming.stamp(Double(i) * every + 2), lines: [line])
        })
    }
    private func judge(_ t: String, legacy: String? = nil, runtime: Double = 6000, other: String? = nil) -> SubtitleProblem? {
        SubtitleCheck.problem(.init(text: t, legacyEncoding: legacy), runtime: runtime, other: other)
    }

    func testProblems() {
        let good = "Nu știu ce să fac, dar este bine că sunt aici."
        XCTAssertNil(judge(srt(good)))
        XCTAssertEqual(judge(srt(good), legacy: "Windows-1250"), .oldEncoding)
        XCTAssertEqual(judge(srt("Nu ºtiu ce sã fac, dar este bine cã sunt aici.")), .broken)
        XCTAssertEqual(judge(srt("Nu stiu ce sa fac, dar este bine ca sunt aici.")), .noDiacritics)
        XCTAssertEqual(judge(srt("I don't know what to do, everything went wrong today.")), .otherLanguage)
        XCTAssertEqual(judge(srt(good), runtime: 1000), .otherFilm)
        XCTAssertNil(judge("not a subtitle"))
    }

    /// Uneven starts, the same for one seed; `names` turn up inside the lines.
    private func film(_ seed: UInt64, names: [String], text: String) -> String {
        var x = seed, t = 60.0
        return RepairSRT.serialize((0..<700).map { i in
            x = x &* 6364136223846793005 &+ 1442695040888963407
            t += 1.5 + Double((x >> 33) % 1000) / 200
            return RepairCue(number: "\(i + 1)", timing: SubtitleTiming.stamp(t) + " --> " + SubtitleTiming.stamp(t + 1), lines: [text + " " + names[i % names.count]])
        })
    }

    func testAnotherFilmNeedsBothSigns() {
        let ro = "Nu știu ce este cu", en = "I don't know what happened to"
        let a = ["Watson", "Kitty", "Sherlock", "Gregson", "Marcus"], b = ["Charles", "Emily", "Oliver", "Harriet", "Dexter"]
        let mine = film(1, names: a, text: ro)
        XCTAssertEqual(judge(mine, other: film(99, names: b, text: en)), .otherFilm)
        XCTAssertNil(judge(mine, other: film(99, names: a, text: en)), "same names: the same film, timed differently")
        XCTAssertNil(judge(mine, other: film(1, names: b, text: en)), "same timing")
    }

    func testWhichFilesAreRead() throws {
        let json = """
        {"TotalRecordCount": 2, "Items": [
         {"Id": "m1", "Name": "Film", "ProductionYear": 2013, "RunTimeTicks": 60000000000, "MediaSources": [{"Id": "m1", "MediaStreams": [
          {"Type": "Subtitle", "Index": 0, "IsExternal": true, "Path": "/m/F.en.srt", "Language": "eng", "Codec": "subrip"},
          {"Type": "Subtitle", "Index": 1, "IsExternal": true, "Path": "/m/F.ro.srt", "Language": "ron", "Codec": "subrip"},
          {"Type": "Subtitle", "Index": 2, "IsExternal": true, "Path": "/m/F.ro.forced.srt", "Language": "ron", "Codec": "subrip", "IsForced": true},
          {"Type": "Subtitle", "Index": 5, "IsExternal": false, "Language": "ron", "Codec": "subrip"}]}]},
         {"Id": "e1", "Name": "Pilot", "SeriesName": "Show", "ParentIndexNumber": 2, "IndexNumber": 7, "MediaSources": [{"Id": "e1", "MediaStreams": [
          {"Type": "Subtitle", "Index": 0, "IsExternal": true, "Path": "/m/E.rum.srt", "Language": "rum", "Codec": "subrip"}]}]}]}
        """
        let p = try XCTUnwrap(SubtitleCheck.decode(Data(json.utf8)))
        XCTAssertEqual(p.items, 2)
        XCTAssertEqual(p.files.map(\.index), [1, 0])
        XCTAssertEqual(p.files.map(\.otherIndex), [0, nil])
        XCTAssertEqual(p.files.map(\.title), ["Film (2013)", "Show S02E07 \u{00B7} Pilot"])
        XCTAssertEqual(p.files[0].runtime, 6000)
        XCTAssertNil(SubtitleCheck.decode(Data("x".utf8)))
    }

    func testMyLanguagesComeFirst() {
        func t(_ place: Int, _ lang: String) -> EmbeddedSubtitle {
            EmbeddedSubtitle(place: place, track: ServerSubtitleFile(index: place, path: "", language: lang, title: "", forced: false, hi: false))
        }
        let all = [t(0, "ara"), t(1, "eng"), t(2, "cze"), t(3, "ron")]
        XCTAssertEqual(SubtitleFilesAPI.mineFirst(all, languages: ["romanian", "English"]).map(\.id), [3, 1, 0, 2])
        XCTAssertEqual(SubtitleFilesAPI.mineFirst(all, languages: []).map(\.id), [0, 1, 2, 3])
    }

    func testPreviewShowsNoTags() {
        XCTAssertEqual(SubtitleTimingText.plain("<i>Te iubesc, Lisa.</i>"), "Te iubesc, Lisa.")
        XCTAssertEqual(SubtitleTimingText.plain("{\\an8}Sus"), "Sus")
    }
}
