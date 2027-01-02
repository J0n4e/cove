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

    func testRepeatedEndingsGo() {
        let first = [w(1, 1.2, "for"), w(1.2, 1.5, "you.")]
        XCTAssertEqual(CreatedSubtitle.merged(first, again: [w(1.6, 1.9, "you."), w(4, 4.5, "Wait!")]).map(\.text), ["for", "you.", "Wait!"])
        XCTAssertEqual(CreatedSubtitle.merged(first, again: [w(1.6, 1.8, "You"), w(1.85, 2.1, "know"), w(2.1, 2.4, "what?")]).count, 5)
        XCTAssertTrue(CreatedSubtitle.isEcho("go now.", of: "Should be good to go now."))
        XCTAssertTrue(!CreatedSubtitle.isEcho("No.", of: "No."))
        XCTAssertTrue(!CreatedSubtitle.isEcho("Just find.", of: "Just find?"))
    }

    func testTitlesDontEndASentence() {
        XCTAssertEqual(CreatedSubtitle.lines([w(0, 0.3, "Thanks,"), w(0.3, 0.6, "Mr."), w(0.6, 1, "Hayes."), w(1.1, 1.5, "Goodbye.")]).map(\.text),
                       ["Thanks, Mr. Hayes.", "Goodbye."])
        XCTAssertTrue(CreatedSubtitle.endsSentence("No."))
    }

    func testAWordDrawnOutDoesntSplitTheRest() {
        let l = CreatedSubtitle.lines([w(0, 9, "Set"), w(9, 9.2, "to"), w(9.2, 9.4, "take"), w(9.4, 9.6, "it"), w(9.6, 9.9, "back")])
        XCTAssertEqual(l.map(\.text), ["Set", "to take it back"])
    }

    func testPolishedLines() {
        func c(_ l: [(Double, Double, String)]) -> [RepairCue] { CreatedSubtitle.cues(l.map { TimedLine(start: $0.0, end: $0.1, text: $0.2) }) }
        let en = c([(1, 3, "I came here for you."), (3.1, 4, "you."), (5, 9, "\u{266A}"), (10, 10.3, "Is that right, really?"), (10.3, 12, "Sure."), (20, 21, "Bye.")])
        let ro = c([(1, 3, "Am venit pentru tine."), (3.1, 4, "tine."), (5, 9, "\u{266A}"), (10, 10.3, "Chiar a\u{0219}a e?"), (10.3, 12, "Sigur."), (20, 21, "Pa.")])
        let p = CreatedSubtitle.polished(en, ro)
        XCTAssertEqual(p.songs, 1)
        XCTAssertEqual(p.echoes, 1)
        XCTAssertEqual(p.after.map(\.lines), [["Am venit pentru tine."], ["Chiar a\u{0219}a e?", "Sigur."], ["Pa."]])
        XCTAssertEqual(p.before.map(\.timing), p.after.map(\.timing))
        XCTAssertEqual(p.before.count, 3)
    }

    func testLinesStayLongEnoughToRead() {
        func c(_ l: [(Double, Double, String)]) -> [RepairCue] { CreatedSubtitle.cues(l.map { TimedLine(start: $0.0, end: $0.1, text: $0.2) }) }
        let t = c([(1, 1.8, "Da."), (10, 11, "Nu e loc de tandre\u{021B}e, nu \u{00EE}n Sparta."), (12, 12.5, "Hai."), (12.6, 14, "Acum."), (20, 29, "Lung.")])
        let r = CreatedSubtitle.unhurried(t, t).after.map { CreatedSubtitle.span($0.timing)! }
        XCTAssertEqual(r.map(\.0), [1, 10, 12, 12.6, 20])              // nothing starts at another time
        XCTAssertEqual(r[0].1, 2.5)
        XCTAssertEqual(r[1].1, 11.92)                                    // as long as the next one allows
        XCTAssertEqual(r[2].1, 12.52)
        XCTAssertEqual(r[3].1, 14.5)
        XCTAssertEqual(r[4].1, 29)
    }

    func testNoLastWordStandsAlone() {
        let words = "Flantasy Flan, Flantasy Flan, and every time you see my face".split(separator: " ").enumerated()
            .map { w(Double($0.offset) * 0.6, Double($0.offset) * 0.6 + 0.5, String($0.element)) }
        let l = CreatedSubtitle.lines(words)
        XCTAssertEqual(l.count, 2)
        XCTAssertTrue(l.allSatisfy { $0.text.split(separator: " ").count > 3 })
    }

    private func wave(_ samples: [Int16], rate: Int = 1000) -> Data {
        var d = Data("RIFF".utf8)
        func add(_ v: Int, _ n: Int) { for k in 0..<n { d.append(UInt8(v >> (8 * k) & 255)) } }
        add(0, 4); d.append(Data("WAVEfmt ".utf8)); add(16, 4); add(1, 2); add(1, 2); add(rate, 4); add(rate * 2, 4); add(2, 2); add(16, 2)
        d.append(Data("LIST".utf8)); add(3, 4); d.append(Data([1, 2, 3, 0]))   // a block of odd length before the sound
        d.append(Data("data".utf8)); add(0, 4)                                  // a streaming server doesn't know the size
        for s in samples { add(Int(UInt16(bitPattern: s)), 2) }
        return d
    }

    func testWaveIsCutAtQuietSpots() throws {
        var s = [Int16](repeating: 9000, count: 30_000)
        for i in 9_200..<9_800 { s[i] = 0 }
        let sound = try XCTUnwrap(WaveSound(wave(s)))
        XCTAssertEqual(sound.seconds, 30)
        let p = sound.pieces(length: 10, search: 2)
        XCTAssertEqual(p.first?.start, 0)
        XCTAssertEqual(p.last?.end, 30)
        XCTAssertTrue(zip(p, p.dropFirst()).allSatisfy { $0.end == $1.start })
        XCTAssertTrue((9.2...9.8).contains(p[0].end))
        XCTAssertTrue(p.allSatisfy { $0.end - $0.start <= 12.5 })
        let one = try XCTUnwrap(WaveSound(sound.file(p[0])))
        XCTAssertEqual(one.samples, Int(p[0].end * 1000))
        XCTAssertNil(WaveSound(Data("fLaC".utf8) + Data(count: 100)))
    }

    func testTimeLimitLetsGoOfHangingWork() async throws {
        let ok = try await TimeLimit.run(5) { 7 }
        XCTAssertEqual(ok, 7)
        let t0 = Date()
        do {
            _ = try await TimeLimit.run(0.2) { () async -> Int in
                await withCheckedContinuation { (c: CheckedContinuation<Int, Never>) in
                    DispatchQueue.global().asyncAfter(deadline: .now() + 3) { c.resume(returning: 1) }   // ignores cancelling
                }
            }
            XCTFail("no limit")
        } catch { XCTAssertTrue(error is TimeLimit.Reached) }
        XCTAssertLessThan(Date().timeIntervalSince(t0), 2)
    }

    func testLoadingLineAndLeftovers() throws {
        XCTAssertEqual(SoundFile.loading(45_000_000, runtime: 6250), "Loading the sound: 45 of 200 MB\u{2026}")
        XCTAssertEqual(SoundFile.loading(45_000_000, runtime: 0), "Loading the sound: 45 MB\u{2026}")
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        for n in ["CoveSound-1.flac", "CoveSound-2.wav", "other.wav"] { try Data([1]).write(to: dir.appendingPathComponent(n)) }
        SoundFile.removeLeftovers(in: dir)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: dir.path), ["other.wav"])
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
        XCTAssertEqual(GeminiTranslate.models.map { GeminiAPI.thinkingConfig(model: $0)?["thinkingLevel"] as? String }, ["medium", "medium", "low", "minimal", "minimal"])
        XCTAssertEqual(GeminiTranslate.models.last, "gemini-3.5-flash-lite")   // the one he has to choose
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
        XCTAssertTrue(p.contains("Names: Nowhere\n"))
        XCTAssertTrue(p.hasSuffix("4\tIn Nowhere. => În pustiu."))
    }

    func testListedNamesMustBeInTheText() {
        let a = "1\tBuy Flantasy Flan.\n2\tIn Nowhere.\nNAMES: Flantasy Flan, Nowhere, Katz, dog."
        XCTAssertEqual(GeminiTranslate.listedNames(a, in: ["Buy Flantasy Flan.", "In Nowhere.", "dog"]), ["Flantasy Flan", "Nowhere"])
        XCTAssertEqual(GeminiTranslate.listedNames("1\tHi", in: ["Hi"]), [])
        XCTAssertEqual(GeminiAPI.parseLines(a).count, 2)
    }

    func testTranslationsMustBelongToTheirLine() {
        let b = [(1, "Is this all of them?"), (2, "As you ordered."), (3, "300."), (4, "All with born sons."), (5, "\u{266A}")]
        let good = GeminiTranslate.aligned(b, answer: [1: "Is this all of them? ||| Ăștia sunt toți?", 2: "As you ordered. ||| Cum ai poruncit.",
                                                       3: "300. ||| 300.", 4: "All with born sons ||| Toți au fii."], names: [])
        XCTAssertEqual(good.ok[1], "Ăștia sunt toți?")
        XCTAssertEqual(good.ok[5], "\u{266A}")
        XCTAssertEqual(good.missing, [])
        // one line early, as on a whole film
        let slipped = GeminiTranslate.aligned(b, answer: [1: "As you ordered. ||| Cum ai poruncit.", 2: "300. ||| 300.", 3: "All with born sons. ||| Toți au fii.", 4: "Toți au fii."], names: [])
        XCTAssertEqual(slipped.missing, [1, 2, 3, 4])
        let joined = GeminiTranslate.aligned([(1, "We will block it by"), (2, "rebuilding the wall.")],
                                             answer: [1: "We will block it by ||| Îl blocăm refăcând zidul.", 2: "rebuilding the wall. ||| Îl blocăm refăcând zidul."], names: [])
        XCTAssertEqual(joined.missing, [1, 2])
        XCTAssertEqual(GeminiTranslate.inPlace([(1, "My father's armor, sir."), (2, "I will kill many of them.")],
                                               answer: [1: "I will kill many of them.", 2: "I will kill many of them."]).missing, [1])
    }

    func testWhyAnAnswerIsRejected() {
        func v(_ a: String?) -> GeminiTranslate.Verdict { GeminiTranslate.verdict("As you ordered.", answer: a, names: []) }
        XCTAssertEqual(v("As you ordered. ||| Cum ai poruncit."), .good("Cum ai poruncit."))
        XCTAssertEqual(v(nil), .noAnswer)
        XCTAssertEqual(v("Cum ai poruncit."), .notRepeated)
        XCTAssertEqual(v("Is this all of them? ||| Ăștia sunt toți?"), .otherLine)
        XCTAssertEqual(v("As you ordered. ||| As you ordered."), .notTranslated)
        XCTAssertEqual(GeminiTranslate.reasons([(1, "As you ordered."), (2, "Who?")], answer: [1: "Cum ai poruncit."], names: []),
                       "1 no answer, 1 original not repeated, 0 other line, 0 not translated")
    }

    func testDailyLimitAndUnfinished() {
        let f = ISO8601DateFormatter()
        XCTAssertEqual(GeminiTranslate.nextReset(after: f.date(from: "2027-01-02T02:08:00Z")!), f.date(from: "2027-01-02T08:00:00Z")!)
        XCTAssertEqual(GeminiTranslate.nextReset(after: f.date(from: "2027-07-02T08:00:00Z")!), f.date(from: "2027-07-03T07:00:00Z")!)
        XCTAssertTrue(GeminiTranslate.limitMessage().contains("starts again at"))
        XCTAssertTrue(GeminiTranslate.unfinished(left: 364, of: 1029))
        XCTAssertTrue(!GeminiTranslate.unfinished(left: 8, of: 1029))
        XCTAssertTrue(!GeminiTranslate.unfinished(left: 3, of: 60))
        XCTAssertEqual([1, 2, 3].map { GeminiTranslate.groupSize(round: $0, first: 100) }, [100, 25, 10])
    }

    func testLeftoversGo() {
        XCTAssertEqual(GeminiTranslate.cleaned("790\tCăpitanul meu...", original: "My Captain..."), "Căpitanul meu...")
        XCTAssertEqual(GeminiTranslate.cleaned("Nemuritori. [Immortals]", original: "Immortals."), "Nemuritori.")
        XCTAssertEqual(GeminiTranslate.cleaned("spre< deosebire <i>de</i><br>el", original: "x"), "spre deosebire <i>de</i><br>el")
        XCTAssertEqual(GeminiTranslate.cleaned("300 de oameni", original: "300 men"), "300 de oameni")
        XCTAssertTrue(GeminiTranslate.untranslated("Spartans never surrender.", "Spartans never surrender.", names: []))
        XCTAssertTrue(GeminiTranslate.untranslated("Go now. Run along and tell your Xerxes.", "Fugi și spune-i. Run along and tell your Xerxes.", names: ["Xerxes"]))
        XCTAssertTrue(!GeminiTranslate.untranslated("Lucas Hayes.", "Lucas Hayes.", names: ["Lucas Hayes"]))
        XCTAssertTrue(!GeminiTranslate.untranslated("No, Captain.", "Nu, căpitane.", names: []))
        XCTAssertTrue(GeminiTranslate.isOrdinary("Persians") && GeminiTranslate.isOrdinary("Spartans") && GeminiTranslate.isOrdinary("Captain"))
        XCTAssertTrue(!GeminiTranslate.isOrdinary("Leonidas") && !GeminiTranslate.isOrdinary("Sparta") && !GeminiTranslate.isOrdinary("King of Flan"))
        XCTAssertNil(GeminiTranslate.renamed("Fugi. Run along and tell your Xerxes.", was: "Fugi.", original: "Run along and tell your Xerxes.", names: ["Xerxes"]))
        XCTAssertEqual(GeminiTranslate.renamed("Sunt în Nowhere.", was: "Sunt în pustiu.", original: "I'm in Nowhere.", names: ["Nowhere"]), "Sunt în Nowhere.")
    }

    func testTheBestModelGetsPatience() {
        XCTAssertEqual(GeminiTranslate.waits(best: true, tired: false).reduce(0, +), 110)
        XCTAssertEqual(GeminiTranslate.waits(best: true, tired: true), [10])
        XCTAssertTrue(GeminiTranslate.finished(status: 429, body: Data("GenerateRequestsPerDayPerProject".utf8)))
        XCTAssertTrue(!GeminiTranslate.finished(status: 429, body: Data("PerMinute".utf8)))
        XCTAssertTrue(!GeminiTranslate.finished(status: 503, body: Data()))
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

    func testRolesThatAreNoNames() {
        XCTAssertEqual(GeminiTranslate.names(series: nil, roles: ["King Leonidas", "Queen Gorgo", "Captain", "Ephor #1", "Leonidas at 15 yrs", "Leonidas' Father", "Persian",
                                                                  "Elder councilman", "Free Greek-Potter", "Persian General", "Director", "Stelios", "Spartan with Stick"]),
                       ["Leonidas", "Gorgo", "Stelios"])
        XCTAssertEqual(GeminiTranslate.names(series: nil, roles: ["King of Flan", "Captain America", "Anna's Father", "Billy Boy", "Vivian", "Joe Athens"]),
                       ["King of Flan", "Captain America", "Anna", "Billy Boy", "Vivian", "Joe Athens"])
    }

    func testPlacesKeepTheirName() {
        let p = GeminiTranslate.places(in: ["I'm from Bucharest.", "He died at Marathon.", "We burn in Hell.", "Never in Greece,", "nor in London.", "Look at March.", "All the world, all of Asia."])
        XCTAssertEqual(p, ["Bucharest", "Greece", "London", "Marathon"])
        XCTAssertEqual(GeminiTranslate.lostNames("All of Greece", "Toată Grecia", names: p), ["Greece"])
        XCTAssertEqual(GeminiTranslate.lostNames("Queen of Sparta", "Regina Spartei", names: ["Sparta"]), [])
    }

    func testSecondLook() {
        XCTAssertEqual(GeminiTranslate.problems("Councilman Theron.", "Councilman Theron.", names: ["Theron"]), 1)
        XCTAssertEqual(GeminiTranslate.problems("The King of Flan!", "King of Flan!", names: ["King of Flan"]), 0)
        XCTAssertEqual(GeminiTranslate.renamed("Consilierul Theron.", was: "Councilman Theron.", original: "Councilman Theron.", names: ["Theron"]), "Consilierul Theron.")
        let wrong: (String) -> [String] = { $0.contains("omeni") ? ["omeni"] : [] }
        XCTAssertEqual(GeminiTranslate.renamed("Pentru oameni!", was: "Pentru omeni!", original: "To the men!", names: [], misspelled: wrong), "Pentru oameni!")
        XCTAssertNil(GeminiTranslate.renamed("Pentru bărbați!", was: "Pentru oameni!", original: "To the men!", names: [], misspelled: wrong))
        XCTAssertEqual(GeminiTranslate.letters("supu\u{015F}i", to: "Romanian"), "supu\u{0219}i")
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
