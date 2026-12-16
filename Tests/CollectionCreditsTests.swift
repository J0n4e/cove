import XCTest
@testable import Cove

/// Beta 13: collection Up next timing — credits marker, credits-named chapter, last chapter, clamped fallback.
final class CollectionCreditsTests: XCTestCase {
    private func ch(_ s: Double, _ name: String?, marker: String? = nil) -> Chapter {
        Chapter(StartPositionTicks: Int64(s * 10_000_000), Name: name, MarkerType: marker, ImageTag: nil)
    }
    private let d: Double = 7_200   // 2 h film

    func testMarkerWinsOverEverything() {
        let chapters = [ch(0, "Start"), ch(6_000, "Chapter 9"), ch(6_800, "End Credits")]
        let c = CollectionPlay.credits(marker: 6_700, chapters: chapters, duration: d)
        XCTAssertEqual(c, .init(start: 6_700, source: .marker))
        XCTAssertEqual(CollectionPlay.upNextLogLine(marker: 6_700, chapters: chapters, duration: d),
                       "up next (collection): credits marker at 6700s")
    }

    func testCreditsNamedChapter() {
        for name in ["End Credits", "CREDITS", "Closing credits", "Générique de fin", "Abspann", "Generic"] {
            let chapters = [ch(0, "Start"), ch(3_000, "Middle"), ch(6_500, name), ch(7_000, "Post-credits scene")]
            XCTAssertEqual(CollectionPlay.creditsStart(marker: nil, chapters: chapters, duration: d), 6_500, name)
        }
        let chapters = [ch(0, "Start"), ch(6_500, "End Credits")]
        XCTAssertEqual(CollectionPlay.upNextLogLine(marker: nil, chapters: chapters, duration: d),
                       "up next (collection): chapter \"End Credits\" at 6500s")
    }

    func testCreditsChapterOutsideLastQuarterIgnored() {
        // "Opening credits" at 1 min is not the end credits: falls through to the last-chapter / fallback rules
        let chapters = [ch(0, "Start"), ch(60, "Opening Credits"), ch(4_000, "Act 3")]
        XCTAssertEqual(CollectionPlay.credits(marker: nil, chapters: chapters, duration: d).source, .fallback(576))
    }

    func testLastChapterInFinal15Percent() {
        let chapters = [ch(0, "Chapter 1"), ch(3_000, "Chapter 2"), ch(6_300, "Chapter 3")]   // 85 % = 6120
        XCTAssertEqual(CollectionPlay.credits(marker: nil, chapters: chapters, duration: d), .init(start: 6_300, source: .lastChapter))
        XCTAssertEqual(CollectionPlay.upNextLogLine(marker: nil, chapters: chapters, duration: d),
                       "up next (collection): last chapter at 6300s")
    }

    func testLastChapterTooEarlyOrOnlyOne() {
        let early = [ch(0, "Chapter 1"), ch(5_000, "Chapter 2")]
        XCTAssertEqual(CollectionPlay.creditsStart(marker: nil, chapters: early, duration: d), 6_624)
        let only = [ch(6_500, "Chapter 1")]
        XCTAssertEqual(CollectionPlay.creditsStart(marker: nil, chapters: only, duration: d), 6_624)
        // marker chapters (IntroStart…) don't count as real chapters
        let markers = [ch(0, "Chapter 1"), ch(6_500, nil, marker: "IntroEnd")]
        XCTAssertEqual(CollectionPlay.creditsStart(marker: nil, chapters: markers, duration: d), 6_624)
    }

    func testFallbackClamp() {
        XCTAssertEqual(CollectionPlay.fallbackLead(duration: 7_200), 576)      // 8 %
        XCTAssertEqual(CollectionPlay.fallbackLead(duration: 3_000), 300)      // min 5 min
        XCTAssertEqual(CollectionPlay.fallbackLead(duration: 12_000), 720)     // max 12 min
        XCTAssertEqual(CollectionPlay.creditsStart(marker: nil, duration: 12_000), 11_280)
        XCTAssertEqual(CollectionPlay.creditsStart(marker: nil, duration: 400), 200)   // never before half
        XCTAssertEqual(CollectionPlay.upNextLogLine(marker: nil, duration: d), "up next (collection): fallback 576 s before end")
    }

    func testOwnerCaseCardBeforeFiveMinutesLeft() {
        // 2 h 10 film, no marker, no chapters: the card is up by 10:24 left (was 5:00), so at 5:26 left it shows
        let dur: Double = 7_800
        XCTAssertTrue(CollectionPlay.showUpNext(hasNext: true, cancelled: false, time: dur - 326, duration: dur, marker: nil))
        XCTAssertFalse(CollectionPlay.showUpNext(hasNext: true, cancelled: true, time: dur - 326, duration: dur, marker: nil))
    }

    func testCastUsesTheSameRule() {
        let chapters = [ch(0, "Start"), ch(6_500, "End Credits")]
        XCTAssertEqual(CastContinue.upNextStart(collection: true, marker: nil, duration: d, chapters: chapters), 6_500)
        XCTAssertEqual(CastContinue.upNextStart(collection: true, marker: nil, duration: d),
                       CollectionPlay.creditsStart(marker: nil, duration: d))
    }
}
