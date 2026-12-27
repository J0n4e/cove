import XCTest
@testable import Cove

/// "Sync… with Cove": finding the shift and the speed from the start times, and rewriting only the times.
final class SubtitleTimingTests: XCTestCase {
    private struct RNG: RandomNumberGenerator {
        var x: UInt64
        mutating func next() -> UInt64 {
            x &+= 0x9E3779B97F4A7C15
            var z = x
            z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
            z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
            return z ^ (z >> 31)
        }
    }

    private func film(_ seed: UInt64, lines: Int = 900) -> [Double] {
        var g = RNG(x: seed), t = 60.0
        return (0..<lines).map { _ in
            t += Double.random(in: 1.2...3.5, using: &g)
            if Double.random(in: 0...1, using: &g) < 0.12 { t += Double.random(in: 8...50, using: &g) }
            return t
        }
    }

    /// Another translation: some lines missing, starts a little off
    private func other(_ s: [Double], _ seed: UInt64) -> [Double] {
        var g = RNG(x: seed)
        return s.filter { _ in Double.random(in: 0...1, using: &g) > 0.2 }.map { $0 + Double.random(in: -0.2...0.2, using: &g) }
    }

    private func cues(_ s: [Double]) -> [RepairCue] {
        s.enumerated().map { RepairCue(number: "\($0.offset + 1)", timing: SubtitleTiming.stamp($0.element) + " --> " + SubtitleTiming.stamp($0.element + 1.5),
                                       lines: ["line \($0.offset)"]) }
    }

    func testFindsShiftAndSpeed() {
        let f = film(1)
        for (rate, shift) in [(1.0, 2.4), (1.0, -37.5), (25 / 23.976, 1.0), (23.976 / 25, -4.0), (1.0, 150.0)] {
            let sub = other(f, 7).map { ($0 - shift) / rate }.filter { $0 > 0 }
            guard case .fit(let x) = SubtitleTiming.compare(cues(sub), with: cues(other(f, 8))) else { XCTFail("no fit \(rate) \(shift)"); continue }
            for t in [sub[5], sub[sub.count - 1]] {
                XCTAssertEqual(t * x.rate + x.shift, t * rate + shift, accuracy: 0.15)
            }
            XCTAssertFalse(x.otherCut)
            XCTAssertGreaterThan(x.after, x.before)
        }
    }

    func testInSyncUnrelatedAndTooShort() {
        let f = film(2)
        if case .alreadyInSync = SubtitleTiming.compare(cues(other(f, 3)), with: cues(f)) {} else { XCTFail("should be in sync") }
        XCTAssertEqual(SubtitleTiming.compare(cues(film(77)), with: cues(f)), .noMatch)
        XCTAssertEqual(SubtitleTiming.compare(cues(Array(f.prefix(10))), with: cues(f)), .noMatch)
    }

    func testAnotherCutIsNoticed() {
        let f = film(4)
        let cut = other(f, 5).enumerated().map { $0.offset > 400 ? $0.element + 22 : $0.element }
        guard case .fit(let x) = SubtitleTiming.compare(cues(cut), with: cues(f)) else { return XCTFail("no result") }
        XCTAssertTrue(x.otherCut)
    }

    func testOnlyTheTimesChange() {
        let c = [RepairCue(number: "7", timing: "00:00:01,000 --> 00:00:02,500 X1:10 Y1:20", lines: ["Bună", "ziua"]),
                 RepairCue(number: "8", timing: "broken --> line", lines: ["x"])]
        let fit = SubtitleTiming.Fit(rate: 1, shift: 1.25, before: 0, after: 1, otherCut: false, largestMove: 1.25)
        let n = SubtitleTiming.apply(fit, to: c)
        XCTAssertEqual(n[0].timing, "00:00:02,250 --> 00:00:03,750 X1:10 Y1:20")
        XCTAssertEqual(n[0].lines, c[0].lines)
        XCTAssertEqual(n[1], c[1])
        let back = SubtitleTiming.Fit(rate: 1, shift: -5, before: 0, after: 1, otherCut: false, largestMove: 5)
        XCTAssertEqual(SubtitleTiming.apply(back, to: c)[0].timing, "00:00:00,000 --> 00:00:00,100 X1:10 Y1:20")
    }

    func testTimesAndTexts() {
        XCTAssertEqual(SubtitleTiming.seconds("01:02:03,500"), 3723.5)
        XCTAssertEqual(SubtitleTiming.seconds("02:03.5"), 123.5)
        XCTAssertNil(SubtitleTiming.seconds("x"))
        XCTAssertEqual(SubtitleTiming.stamp(3723.5), "01:02:03,500")
        XCTAssertEqual(SubtitleTimingText.move(2.4), "2.4 s later")
        XCTAssertEqual(SubtitleTimingText.move(-0.8), "0.8 s earlier")
        let fit = SubtitleTiming.Fit(rate: 1, shift: 2.4, before: 0.1, after: 0.9, otherCut: false, largestMove: 2.4)
        XCTAssertEqual(SubtitleTimingText.summary(fit, first: 60, last: 6000), "Every line: 2.4 s later.")
        XCTAssertEqual(RepairMethod.badge(.synced), "Synced \u{00B7} backup kept")
    }

    func testReferencesLeaveOutOwnForcedAndPictures() throws {
        let json = """
        [{"Index":0,"Type":"Subtitle","Codec":"subrip","IsExternal":true,"Path":"/m/F.ro.srt"},
         {"Index":1,"Type":"Subtitle","Codec":"subrip","IsExternal":true,"Path":"/m/F.en.srt"},
         {"Index":2,"Type":"Video"},
         {"Index":4,"Type":"Subtitle","Codec":"PGSSUB","IsExternal":false},
         {"Index":5,"Type":"Subtitle","Codec":"subrip","IsExternal":false,"IsForced":true},
         {"Index":6,"Type":"Subtitle","Codec":"ass","IsExternal":false}]
        """
        let s = try JSONDecoder().decode([MStream].self, from: Data(json.utf8))
        XCTAssertEqual(SubtitleTimingText.references(s, own: 0).map(\.Index), [6, 1])
    }
}
