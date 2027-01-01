import XCTest
@testable import Cove

/// Create subtitles…: heard words → lines, the second listening, the translator's rules and checks.
final class CreateSubtitlesTests: XCTestCase {
    private func w(_ a: Double, _ b: Double, _ t: String, _ sure: Double? = nil) -> HeardWord { HeardWord(start: a, end: b, text: t, sure: sure) }

    func testLinesBreakAtPausesAndSentences() {
        let l = CreatedSubtitle.lines([w(1, 1.3, "Stupid"), w(1.3, 1.7, "dog!"), w(1.8, 2.0, "Where's"), w(2.0, 2.4, "my"), w(2.4, 2.8, "flan"), w(5, 5.4, "Flan")])
        XCTAssertEqual(l.map(\.text), ["Stupid dog!", "Where's my flan", "Flan"])
        XCTAssertEqual(l[0].start, 1)
        XCTAssertLessThan(l[0].end, l[1].start)
        XCTAssertGreaterThanOrEqual(l[2].end - l[2].start, 1)
    }

    func testLongSpeechIsSplit() {
        let words = (0..<60).map { w(Double($0) * 0.3, Double($0) * 0.3 + 0.25, "word\($0)") }
        let l = CreatedSubtitle.lines(words)
        XCTAssertTrue(l.allSatisfy { $0.text.count <= CreatedSubtitle.maxLetters })
        XCTAssertEqual(l.map(\.text).joined(separator: " ").components(separatedBy: " ").count, 60)
    }

    func testRepeatsAndNoiseGo() {
        let l = CreatedSubtitle.lines((0..<9).map { w(Double($0) * 0.4, Double($0) * 0.4 + 0.3, "Oh") } + [w(20, 20.5, "...")])
        XCTAssertEqual(l.map(\.text), ["Oh Oh Oh"])
    }

    func testQuietPartsAreCutIntoOverlappingPieces() {
        let q = CreatedSubtitle.quietWindows([w(0, 1, "a"), w(2, 3, "b"), w(63, 64, "c")], duration: 66)
        XCTAssertEqual(q.first?.start, 2.5)
        XCTAssertEqual(q.last?.end, 63.5)
        XCTAssertEqual(q.count, 3)
        XCTAssertTrue(zip(q, q.dropFirst()).allSatisfy { $1.start < $0.end })
        XCTAssertEqual(CreatedSubtitle.quietWindows([], duration: 20).count, 1)
        XCTAssertTrue(CreatedSubtitle.quietWindows([w(0, 4, "a")], duration: 6).isEmpty)
    }

    func testSecondListeningOnlyFillsGaps() {
        let m = CreatedSubtitle.merged([w(1, 2, "flan"), w(10, 11, "dog")], again: [w(1.2, 1.8, "plan"), w(5, 6, "Muriel", 0.9), w(7, 8, "noise", 0.1)])
        XCTAssertEqual(m.map(\.text), ["flan", "Muriel", "dog"])
    }

    func testCues() {
        XCTAssertEqual(CreatedSubtitle.timestamp(3725.5), "01:02:05,500")
        XCTAssertEqual(CreatedSubtitle.seconds("01:02:05,500"), 3725.5)
        XCTAssertEqual(CreatedSubtitle.rows("Scurt."), ["Scurt."])
        let two = CreatedSubtitle.rows("The Flantasy hypnomercial is a big success in all of Nowhere")
        XCTAssertEqual(two.count, 2)
        XCTAssertLessThan(abs(two[0].count - two[1].count), 12)
        XCTAssertEqual(CreatedSubtitle.rows("- Flan?<br>- Nu."), ["- Flan?", "- Nu."])
        XCTAssertEqual(CreatedSubtitle.rows("Unde e<br>flanul?"), ["Unde e flanul?"])
    }

    func testLabelGoesIntoTheFirstFreeMoment() {
        let c = CreatedSubtitle.cues([TimedLine(start: 0.5, end: 2, text: "A"), TimedLine(start: 3, end: 4, text: "B"), TimedLine(start: 9, end: 10, text: "C")])
        let l = CreatedSubtitle.labelled(c, language: "ro")
        XCTAssertEqual(l.map(\.number), ["1", "2", "3", "4"])
        XCTAssertEqual(l[2].lines, [CreatedSubtitle.label("ro")])
        XCTAssertEqual(l[2].timing, "00:00:04,100 --> 00:00:07,100")
    }

    func testPromptKeepsNamesAndContext() {
        let c = TranslateContext(title: "King of Flan", plot: "A man sells flan.", names: ["Courage", "Muriel"], from: "English", to: "Romanian", heard: true)
        let p = GeminiTranslate.prompt(c, earlier: ["Lovely."], batch: [(7, "Where's my flan?")])
        for s in ["NEVER translate names", "King of Flan", "Courage, Muriel", "speech recognition", "7\tWhere's my flan?", "Lovely."] {
            XCTAssertTrue(p.contains(s), s)
        }
    }

    func testGeminiModelAndThinking() {
        XCTAssertEqual(GeminiAPI.defaultModel, "gemini-3.5-flash-lite")
        for m in [GeminiAPI.defaultModel, GeminiAPI.backupModel] {
            XCTAssertEqual(GeminiAPI.thinkingConfig(model: m)?["thinkingLevel"] as? String, "minimal")
            XCTAssertNil(GeminiAPI.thinkingConfig(model: m)?["thinkingBudget"])
        }
        XCTAssertEqual(GeminiAPI.thinkingConfig(model: "gemini-3.8-flash")?["thinkingLevel"] as? String, "low")
        XCTAssertEqual(GeminiAPI.generateRequest(model: "m", key: "k", prompt: "p", timeout: GeminiTranslate.timeout).timeoutInterval, 60)
    }

    func testAnswersAreChecked() {
        let r = GeminiTranslate.accepted([(1, "a"), (2, "b"), (3, "c")], answer: [1: "x", 2: " ", 9: "y"])
        XCTAssertEqual(r.ok, [1: "x"])
        XCTAssertEqual(r.missing, [2, 3])
    }

    func testNames() {
        XCTAssertEqual(GeminiTranslate.names(series: "Courage the Cowardly Dog", roles: ["Muriel Bagge (voice)", "Courage / Katz", "muriel bagge"]),
                       ["Courage the Cowardly Dog", "Muriel Bagge", "Courage", "Katz"])
    }

    func testProgressLines() {
        XCTAssertEqual(RepairProgressStep.parse("Listening: minute 3 of 11\u{2026}"), RepairProgressStep(done: 2, total: 11))
        XCTAssertNil(RepairProgressStep.parse("Loading the sound from the server\u{2026}"))
    }

    func testSourcesAndLanguage() {
        func f(_ i: Int, _ lang: String, codec: String = "subrip", forced: Bool = false, external: Bool = true) -> ServerSubtitleFile {
            ServerSubtitleFile(index: i, path: external ? "/m/f\(i).srt" : "", language: lang, title: "", forced: forced, hi: false, codec: codec, external: external)
        }
        let o = CreateSource.options(files: [f(1, "rum"), f(2, "eng", forced: true), f(3, "eng")],
                                     embedded: [EmbeddedSubtitle(place: 0, track: f(4, "eng", codec: "PGSSUB", external: false)),
                                                EmbeddedSubtitle(place: 1, track: f(5, "eng", external: false))])
        XCTAssertEqual(o.map(\.0), [.file("/m/f3.srt"), .inside(1), .sound])
        XCTAssertEqual(CreateLanguage.start(saved: "", subLang: "romanian"), "ro")
        XCTAssertEqual(CreateLanguage.start(saved: "de", subLang: "romanian"), "de")
    }

    func testAnnouncement() {
        let j = RepairJob(id: UUID(), key: "k", server: "s", itemId: "i", itemName: "King of Flan", subtitleId: ServerSubtitleFilesModel.createId, state: .waiting)
        XCTAssertEqual(RepairAnnouncer.readyTitle(j), "New subtitle ready for \u{201C}King of Flan\u{201D}")
    }
}
