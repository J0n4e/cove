import XCTest
@testable import Cove

final class AirPlayServerJobsTests: XCTestCase {
    private func jobs(_ start: Int) -> AirPlayServerJobs {
        var n = 0
        return AirPlayServerJobs(start: start, newId: { n += 1; return "x\(n)" })
    }

    func testTheBeginningDoesNotTouchTheResumePosition() {
        var j = jobs(313)
        XCTAssertNil(j.job(for: 313).session)
        XCTAssertEqual(j.job(for: 0).session, "x1")
        XCTAssertEqual(j.job(for: 1).session, "x1")
        for i in 313..<400 { XCTAssertNil(j.job(for: i).session) }
        XCTAssertEqual(j.extra, ["x1"])
    }

    func testPlayingFromTheStartNeedsOnlyOne() {
        var j = jobs(0)
        for i in 0..<50 { XCTAssertNil(j.job(for: i).session) }
        XCTAssertEqual(j.extra, [])
    }

    func testAJumpAndAStuckSegmentGetTheirOwn() {
        var j = jobs(10)
        XCTAssertEqual(j.job(for: 500).session, "x1")
        XCTAssertEqual(j.replace("x1", for: 501).session, "x2")
        // The next stuck one goes to the encode just started, not to a third
        XCTAssertEqual(j.replace("x1", for: 502).session, "x2")
        XCTAssertEqual(j.job(for: 503).session, "x2")
    }

    func testOnlyThePlaySessionChangesInTheLink() throws {
        let u = try XCTUnwrap(URL(string: "https://jf.example/videos/a/hls1/main/5.mp4?DeviceId=d&PlaySessionId=old&Tag=a%2Bb&runtimeTicks=7"))
        XCTAssertTrue(AirPlayServerJobs.applies(to: u))
        XCTAssertEqual(AirPlayServerJobs.link(u, session: "new").absoluteString,
                       "https://jf.example/videos/a/hls1/main/5.mp4?DeviceId=d&PlaySessionId=new&Tag=a%2Bb&runtimeTicks=7")
        XCTAssertEqual(AirPlayServerJobs.link(u, session: nil), u)
        XCTAssertFalse(AirPlayServerJobs.applies(to: try XCTUnwrap(URL(string: "https://e/videos/a/hls/x/5.ts?PlaySessionId=o"))))
    }

    func testTheInitFileLoadsNothingAfterIt() {
        var p = AirPlayReadAheadPlan()
        p.add(["i.mp4", "s0.mp4", "s1.mp4", "s2.mp4"], initFile: "i.mp4")
        XCTAssertEqual(p.window(from: "i.mp4"), ["i.mp4"])
        XCTAssertEqual(p.index(of: "s0.mp4"), 0)
        XCTAssertEqual(p.window(from: "s1.mp4"), ["s1.mp4", "s2.mp4"])
    }
}
