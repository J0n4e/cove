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
        XCTAssertTrue(l.isEmpty)
        for s in ["Huh?", "Ooh!", "Hmmm...", "Oh, oh!", "M.", "?!"] { XCTAssertTrue(CreatedSubtitle.isNoise(s), s) }
        for s in ["No!", "Oh, Muriel!", "Hey!", "Flan?", "4"] { XCTAssertTrue(!CreatedSubtitle.isNoise(s), s) }
        XCTAssertEqual(CreatedSubtitle.withoutRepeats((0..<9).map { w(Double($0), Double($0) + 0.5, "Flan") }).count, 3)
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

    private let flan = TranslateContext(title: "King of Flan", plot: "A man sells flan.", names: ["Courage", "Muriel"], from: "English", to: "Romanian",
                                        heard: true, ownTitle: "King of Flan")

    func testPromptKeepsNamesAndContext() {
        let p = GeminiTranslate.prompt(flan, names: ["Courage", "Muriel"], earlier: ["Lovely. => Minunat."], batch: [(7, "Where's my flan?")])
        for s in ["NEVER translate names", "called \u{201C}King of Flan\u{201D}", "Courage, Muriel", "7\tWhere's my flan?", "Lovely. => Minunat."] {
            XCTAssertTrue(p.contains(s), s)
        }
        let c = GeminiTranslate.correctPrompt(flan, names: ["Courage"], earlier: ["Before"], later: ["Later"], batch: [(1, "One four plant")])
        for s in ["speech recognition", "Before", "Later", "1\tOne four plant", GeminiTranslate.namesMark, "Stay in English"] {
            XCTAssertTrue(c.contains(s), s)
        }
    }

    func testGeminiModelsAndThinking() {
        XCTAssertEqual(GeminiAPI.defaultModel, "gemini-3.5-flash-lite")
        XCTAssertEqual(GeminiTranslate.models.first, "gemini-helium")
        XCTAssertEqual(GeminiTranslate.models.map { GeminiAPI.thinkingConfig(model: $0)?["thinkingLevel"] as? String }, ["medium", "minimal", "minimal"])
        XCTAssertEqual(GeminiAPI.thinkingConfig(model: "gemini-3.8-flash")?["thinkingLevel"] as? String, "low")
        for s in [-1, 404, 429, 503, 400] { XCTAssertTrue(GeminiTranslate.nextModel(status: s, body: Data()), "\(s)") }
        for s in [0, 401, 403] { XCTAssertTrue(!GeminiTranslate.nextModel(status: s, body: Data()), "\(s)") }
        XCTAssertTrue(!GeminiTranslate.nextModel(status: 400, body: Data("API_KEY_INVALID".utf8)))
    }

    func testLostNamesAreFound() {
        let names = ["Nowhere", "King of Flan", "Muriel"]
        XCTAssertEqual(GeminiTranslate.lostNames("But creepy stuff happens in Nowhere.", "Dar în pustiu se întâmplă lucruri ciudate.", names: names), ["Nowhere"])
        XCTAssertEqual(GeminiTranslate.lostNames("We've got all of Nowhere.", "Avem tot Nowhere-ul.", names: names), [])
        XCTAssertEqual(GeminiTranslate.lostNames("I will be the King<br>of Flan.", "Voi fi Regele Flanului.", names: names), ["King of Flan"])
        XCTAssertEqual(GeminiTranslate.lostNames("It came out of nowhere.", "A apărut din senin.", names: names), [])
        let p = GeminiTranslate.namesPrompt(flan, lines: [(4, "In Nowhere.", "În pustiu.", ["Nowhere"])])
        XCTAssertTrue(p.contains("4\tIn Nowhere. => În pustiu. [Nowhere]"))
    }

    func testListedNamesMustBeInTheText() {
        let a = "1\tBuy Flantasy Flan.\n2\tIn Nowhere.\nNAMES: Flantasy Flan, Nowhere, Katz, dog."
        XCTAssertEqual(GeminiTranslate.listedNames(a, in: ["Buy Flantasy Flan.", "In Nowhere.", "dog"]), ["Flantasy Flan", "Nowhere"])
        XCTAssertEqual(GeminiTranslate.listedNames("1\tHi", in: ["Hi"]), [])
        XCTAssertEqual(GeminiAPI.parseLines(a).count, 2)
    }

    func testCorrections() {
        XCTAssertEqual(GeminiTranslate.correction("Want more flan.", of: "One four plant"), "Want more flan.")
        XCTAssertEqual(GeminiTranslate.correction(String(repeating: "x", count: 90), of: "Hi"), "Hi")
        XCTAssertTrue(CreatedSubtitle.labelled([], language: "en").allSatisfy { CreatedSubtitle.isLabel($0) })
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
        XCTAssertEqual(RepairProgressStep.parse("Gemini translates: part 2 of 9\u{2026}"), RepairProgressStep(done: 1, total: 9))
        XCTAssertNil(RepairProgressStep.parse("Loading the sound from the server\u{2026}"))
    }

    func testTheHeardTextIsOnlyKeptForATranslatedSound() {
        let a = CreatedSubtitle.cues([TimedLine(start: 1, end: 2, text: "Hi")]), b = CreatedSubtitle.cues([TimedLine(start: 1, end: 2, text: "Salut")])
        let p = CreateSubtitlesWork.plan(before: a, after: b, left: 0, source: .sound, from: "en", to: "ro")
        XCTAssertEqual(p.heardLanguage, "en")
        XCTAssertTrue(p.heardText?.contains("Hi") == true)
        XCTAssertNil(CreateSubtitlesWork.plan(before: a, after: b, left: 0, source: .file("x"), from: "en", to: "ro").heardText)
        XCTAssertNil(CreateSubtitlesWork.plan(before: a, after: a, left: 0, source: .sound, from: "en", to: "en").heardText)
        let d = UserDefaults(suiteName: "CreateKeepHeard-\(UUID().uuidString)")!
        XCTAssertTrue(CreateKeepHeard.isOn(d))
        d.set(false, forKey: CreateKeepHeard.name)
        XCTAssertFalse(CreateKeepHeard.isOn(d))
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
