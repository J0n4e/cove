import XCTest
@testable import Cove

/// Subtitle Repair: broken characters, cedilla → comma, the word list (certain vs unclear), the Gemini request
/// and answer check, detection badges, Bazarr's upload / mod requests, the local backup and the Gemini key's
/// place among the secrets.
final class SubtitleRepairTests: XCTestCase {

    private func cue(_ n: Int, _ lines: [String]) -> RepairCue {
        RepairCue(number: "\(n)", timing: "00:00:0\(n),000 --> 00:00:0\(n),900", lines: lines)
    }

    // MARK: SRT

    func testSRTRoundTripKeepsNumbersAndTimings() throws {
        let srt = "1\r\n00:00:01,000 --> 00:00:02,500\r\nPrima linie\r\na doua\r\n\r\n2\r\n00:01:00,100 --> 00:01:02,000\r\nAltceva\r\n"
        let cues = try XCTUnwrap(RepairSRT.parse(srt))
        XCTAssertEqual(cues.count, 2)
        XCTAssertEqual(cues[0].timing, "00:00:01,000 --> 00:00:02,500")
        XCTAssertEqual(cues[0].lines, ["Prima linie", "a doua"])
        XCTAssertEqual(cues[1].number, "2")
        let again = try XCTUnwrap(RepairSRT.parse(RepairSRT.serialize(cues)))
        XCTAssertEqual(again, cues)
        XCTAssertNil(RepairSRT.parse("just some text\nwithout cues"))
    }

    // MARK: Level 1 — broken characters

    func testUTF8ReadAsWindows1252IsRepaired() {
        XCTAssertEqual(RepairEncoding.repairLine("Ã®È›i spun cÄƒ vine"), "îți spun că vine")
        XCTAssertEqual(RepairEncoding.repairLine("Ã¢nd È™tii"), "ând știi")
    }

    func testWindows1250ReadAsLatin1IsRepaired() {
        // ş = 0xBA, ţ = 0xFE in Windows-1250, shown as º and þ; ISO-8859-16 reads them as ș ț (comma below)
        XCTAssertEqual(RepairEncoding.repairLine("ºi þara"), "și țara")
        XCTAssertEqual(RepairEncoding.repairLine("mã duc acasã"), "mă duc acasă")
    }

    func testCorrectLinesAreNotTouched() {
        for line in ["Și țara mea frumoasă", "Hello, world!", "Îți mulțumesc, Ana.", "100% - 5 €"] {
            XCTAssertEqual(RepairEncoding.repairLine(line), line)
        }
    }

    // MARK: Level 2 — cedilla → comma below

    func testCedillaBecomesComma() {
        let r = RepairEncoding.repair([cue(1, ["şi ţara lui Ştefan", "Ţepeş"])])
        XCTAssertEqual(r.cues[0].lines, ["și țara lui Ștefan", "Țepeș"])
        XCTAssertEqual(r.cedillas, 5)
        XCTAssertEqual(r.cues[0].timing, "00:00:01,000 --> 00:00:01,900")
    }

    func testTildeOnlyBecomesBreveWhenFileHasNoBreve() {
        let without = RepairEncoding.commaBelow("mã", tildeForBreve: true)
        XCTAssertEqual(without, "mă")
        XCTAssertEqual(RepairEncoding.commaBelow("São Paulo", tildeForBreve: false), "São Paulo")
    }

    // MARK: Level 3 — the word list

    private var smallList: String {
        RoWordList.encode(certain: ["după", "când", "într", "acasă", "mâine"], unclear: ["fata", "si", "sa"])
    }

    func testWordListRoundTripAndOnlyWantedWords() {
        let all = RoWordList.parse(smallList, wanted: ["dupa", "cand", "fata", "si", "nimic"])
        XCTAssertEqual(all.certain, ["dupa": "după", "cand": "când"])
        XCTAssertEqual(all.unclear, ["fata", "si"])
    }

    func testCertainWordsFixedAmbiguousLeft() {
        let list = RoWordList.parse(smallList, wanted: RoWordList.wanted([cue(1, ["Dupa ce fata a plecat, CAND?"])]))
        let r = RoWordList.restore([cue(1, ["Dupa ce fata a plecat, CAND?", "Vin maine acasa intr-o zi si sa vezi"])], list: list)
        XCTAssertEqual(r.cues[0].lines[0], "După ce fata a plecat, CÂND?")
        XCTAssertEqual(r.cues[0].lines[1], "Vin maine acasa intr-o zi si sa vezi")   // not wanted above → unknown
        let list2 = RoWordList.parse(smallList, wanted: RoWordList.wanted(r.cues))
        let r2 = RoWordList.restore(r.cues, list: list2)
        XCTAssertEqual(r2.cues[0].lines[1], "Vin mâine acasă într-o zi si sa vezi")
        XCTAssertEqual(r2.fixed, 3)
        XCTAssertEqual(r2.unclear, 3)   // fata, si, sa
    }

    func testWordsWithDiacriticsStayAsWritten() {
        let list = RoWordList(certain: ["dupa": "după"], unclear: [])
        let r = RoWordList.restore([cue(1, ["după, Dupa"])], list: list)
        XCTAssertEqual(r.cues[0].lines, ["după, După"])
        XCTAssertEqual(r.fixed, 1)
    }

    // MARK: Addresses, e-mails, user names and allow-listed plain words are never changed

    func testWebAddressesEmailsAndHandlesAreProtected() {
        for t in ["www.subtitrari-noi.ro", "http://x.ro/a", "Subtitrari-Noi.ro", "nume@mail.com", "Agentuoo7", "Avocatul31",
                  "(www.subs.ro)", "user_name2"] {
            XCTAssertTrue(Romanian.isProtectedToken(t), t)
        }
        for t in ["Subtitrari", "Subtitrari-Noi", "dupa", "plecat.Dupa", "acasa,", "intr-o", "\"Tati\"!", "3"] {
            XCTAssertFalse(Romanian.isProtectedToken(t), t)
        }
    }

    func testOwnersCreditLinesKeepTheirAddresses() {
        // '2 Guns' #1474: the address became www.subtitrări-noi.ro; only the plain-text word may change
        let list = RoWordList(certain: ["subtitrari": "subtitrări"], unclear: [])
        let r = RoWordList.restore([cue(1, ["Agentuoo7 / Subtitrari-Noi Team - www.subtitrari-noi.ro"]),
                                    cue(2, ["Scrie-ne la subtitrari@subtitrari-noi.ro sau pe subtitrari-noi.ro"])], list: list)
        XCTAssertEqual(r.cues[0].lines, ["Agentuoo7 / Subtitrări-Noi Team - www.subtitrari-noi.ro"])
        XCTAssertEqual(r.cues[1].lines, ["Scrie-ne la subtitrari@subtitrari-noi.ro sau pe subtitrari-noi.ro"])
        XCTAssertEqual(r.fixed, 1)
    }

    func testTatiStaysTati() {
        // '2 Guns' #916 / #917: tati (dad) is a real word hunspell lacks; the list must not make it tați
        let list = RoWordList(certain: ["tati": "tați", "asadar": "așadar"], unclear: [])
        let r = RoWordList.restore([cue(916, ["Asadar, tati are probleme, nu?"]), cue(917, ["\"Tati\"!"])], list: list)
        XCTAssertEqual(r.cues[0].lines, ["Așadar, tati are probleme, nu?"])
        XCTAssertEqual(r.cues[1].lines, ["\"Tati\"!"])
        XCTAssertTrue(RoPlainWords.all.contains("tati"))
        XCTAssertTrue(RoPlainWords.all.contains("mami"))
        XCTAssertFalse(RoPlainWords.all.contains("in"), "in → în is a real fix; it must not be allow-listed")
    }

    func testBundledListLeavesOutAllowListedWords() throws {
        let data = try XCTUnwrap(RoWordList.bundledData())
        let list = try XCTUnwrap(RoWordList.load(data, wanted: ["tati", "had", "let", "subtitrari", "dupa"]))
        XCTAssertNil(list.certain["tati"])
        XCTAssertNil(list.certain["had"])
        XCTAssertNil(list.certain["let"])
        XCTAssertEqual(list.certain["subtitrari"], "subtitrări")
        XCTAssertGreaterThan(RoPlainWords.all.count, 200)
        let all = try XCTUnwrap(RoWordList.load(data, wanted: RoPlainWords.all))
        XCTAssertTrue(all.certain.isEmpty, "allow-listed words in ro_diacritics.bin: \(all.certain.keys.sorted())")
    }

    func testGeminiCannotChangeAddressesOrTati() {
        let original = ["Agentuoo7 / Subtitrari-Noi Team - www.subtitrari-noi.ro", "Asadar, tati are probleme"]
        let ai = ["Agentuoo7 / Subtitrări-Noi Team - www.subtitrări-noi.ro", "Așadar, tați are probleme"]
        let r = GeminiAPI.validate([(1, cue(1, original))], answer: [1: ai.joined(separator: GeminiAPI.lineBreak)])
        XCTAssertEqual(r.cues[0].lines, ["Agentuoo7 / Subtitrări-Noi Team - www.subtitrari-noi.ro", "Așadar, tati are probleme"])
        XCTAssertEqual(r.fixed, 2)
        XCTAssertEqual(r.unsure, 2, "the address word and tati count as left unsure")
        XCTAssertTrue(GeminiAPI.prompt([(1, cue(1, original))]).contains("Never change web addresses, e-mails or user names"))
    }

    func testBundledWordListLoads() throws {
        let data = try XCTUnwrap(RoWordList.bundledData(), "Resources/ro_diacritics.bin missing from the bundle")
        XCTAssertLessThan(data.count, 3_000_000)
        let list = try XCTUnwrap(RoWordList.load(data, wanted: ["dupa", "cand", "multumesc", "fata", "sa"]))
        XCTAssertEqual(list.certain["dupa"], "după")
        XCTAssertEqual(list.certain["cand"], "când")
        XCTAssertEqual(list.certain["multumesc"], "mulțumesc")
        XCTAssertNil(list.certain["fata"])
        XCTAssertTrue(list.unclear.contains("fata"))
        XCTAssertTrue(list.unclear.contains("sa"))
    }

    // MARK: Gemini

    func testGeminiRequestHasKeyInHeaderAndNoTimings() throws {
        let batch = [(1, cue(1, ["Dupa ce", "a plecat"])), (2, cue(2, ["Si ce?"]))]
        let prompt = GeminiAPI.prompt(batch)
        XCTAssertTrue(prompt.contains("1\tDupa ce<br>a plecat"))
        XCTAssertTrue(prompt.contains("2\tSi ce?"))
        XCTAssertFalse(prompt.contains("-->"))
        XCTAssertFalse(prompt.contains("00:00:01"))
        let r = GeminiAPI.generateRequest(model: "gemini-2.5-flash", key: "SECRET-KEY", prompt: prompt)
        XCTAssertEqual(r.value(forHTTPHeaderField: "x-goog-api-key"), "SECRET-KEY")
        XCTAssertFalse(r.url!.absoluteString.contains("SECRET-KEY"))
        XCTAssertEqual(r.url!.absoluteString, "https://generativelanguage.googleapis.com/v1beta/models/gemini-2.5-flash:generateContent")
        XCTAssertEqual(r.httpMethod, "POST")
        let body = String(decoding: try XCTUnwrap(r.httpBody), as: UTF8.self)
        XCTAssertFalse(body.contains("-->"))
        XCTAssertFalse(body.contains("SECRET-KEY"))
        let m = GeminiAPI.modelsRequest(key: "SECRET-KEY")
        XCTAssertFalse(m.url!.absoluteString.contains("SECRET-KEY"))
        XCTAssertEqual(m.value(forHTTPHeaderField: "x-goog-api-key"), "SECRET-KEY")
    }

    func testGeminiAnswerParsing() {
        let d = Data(#"{"candidates":[{"content":{"parts":[{"text":"1\tDupă ce<br>a plecat\n2: Și ce?\n"}]}}]}"#.utf8)
        let text = GeminiAPI.responseText(d) ?? ""
        XCTAssertEqual(GeminiAPI.parseLines(text), [1: "După ce<br>a plecat", 2: "Și ce?"])
    }

    func testValidatorAcceptsOnlyDiacriticChangesAndKeepsTimings() {
        let batch = [(1, cue(1, ["Dupa ce a plecat, si"])), (2, cue(2, ["Tara mea", "e frumoasa"]))]
        let answer = [1: "După ce a venit, și",                // "plecat" → "venit": a changed word, kept
                      2: "Țara mea<br>e frumoasă"]
        let r = GeminiAPI.validate(batch, answer: answer)
        XCTAssertFalse(r.rejected)
        XCTAssertEqual(r.cues[0].lines, ["După ce a plecat, și"])
        XCTAssertEqual(r.cues[1].lines, ["Țara mea", "e frumoasă"])
        XCTAssertEqual(r.fixed, 4)
        XCTAssertEqual(r.cues.map(\.timing), batch.map { $0.1.timing })
        XCTAssertEqual(r.cues.map(\.number), ["1", "2"])
    }

    func testValidatorRejectsMissingCuesAndChangedLineCounts() {
        let batch = [(1, cue(1, ["Dupa"])), (2, cue(2, ["Tara", "mea"]))]
        let missing = GeminiAPI.validate(batch, answer: [1: "După"])
        XCTAssertTrue(missing.rejected)
        XCTAssertEqual(missing.cues, batch.map { $0.1 })
        let extra = GeminiAPI.validate(batch, answer: [1: "După", 2: "Țara<br>mea", 3: "x"])
        XCTAssertTrue(extra.rejected)
        let joined = GeminiAPI.validate(batch, answer: [1: "După", 2: "Țara mea"])   // <br> lost
        XCTAssertFalse(joined.rejected)
        XCTAssertEqual(joined.cues[1].lines, ["Tara", "mea"])
        XCTAssertEqual(joined.keptLines, 1)
        let words = GeminiAPI.validate([(1, cue(1, ["Tara mea"]))], answer: [1: "Țara mea de acolo"])   // extra words
        XCTAssertEqual(words.cues[0].lines, ["Tara mea"])
    }

    func testPicksNewestStableFlashModel() {
        let d = Data(#"""
        {"models":[
          {"name":"models/gemini-2.0-flash","supportedGenerationMethods":["generateContent"]},
          {"name":"models/gemini-2.5-flash","supportedGenerationMethods":["generateContent","countTokens"]},
          {"name":"models/gemini-2.5-flash-lite","supportedGenerationMethods":["generateContent"]},
          {"name":"models/gemini-3.0-flash-preview","supportedGenerationMethods":["generateContent"]},
          {"name":"models/gemini-2.5-pro","supportedGenerationMethods":["generateContent"]},
          {"name":"models/text-embedding-004","supportedGenerationMethods":["embedContent"]}
        ]}
        """#.utf8)
        XCTAssertEqual(GeminiAPI.pickModel(d), "gemini-2.5-flash")
        XCTAssertNil(GeminiAPI.pickModel(Data("{}".utf8)))
    }

    // MARK: Detection

    func testDetectionThresholds() {
        let plain300 = String(repeating: "abcdefghij ", count: 30)          // 300 letters, no diacritics
        XCTAssertTrue(RepairDetect.analyze(plain300).noDiacritics)
        XCTAssertNil(RepairDetect.analyze(String(repeating: "abcdefghij ", count: 29)).badge)   // 290: too short
        // 1 diacritic in 301 letters = 0.33 % → fine; 1 in 401 = 0.25 % → no diacritics
        XCTAssertFalse(RepairDetect.analyze(plain300 + "ă").noDiacritics)
        XCTAssertTrue(RepairDetect.analyze(String(repeating: "abcdefghij ", count: 40) + "ă").noDiacritics)
        let broken = RepairDetect.analyze(plain300 + " Ã¢ Ã® È™")
        XCTAssertTrue(broken.broken)
        XCTAssertEqual(broken.badge, "\u{26A0} Broken characters")
        XCTAssertEqual(RepairDetect.analyze(plain300).badge, "\u{26A0} No diacritics")
        XCTAssertFalse(RepairDetect.analyze("São João ã ã ă").broken)   // real ă present: ã doesn't count
    }

    // MARK: Bazarr requests

    private let ro = BazarrSubtitle(name: "Romanian", code2: "ro", code3: "rum", path: "/movies/X/X.ro.hi.srt",
                                    forced: false, hi: true, fileSize: nil, embeddedTrackId: nil)

    func testUploadRequestForMovie() {
        let up = BazarrAPI.upload(.movie(radarrId: 7), code2: "ro", forced: false, hi: true, text: "1\nA\n", boundary: "B0")
        XCTAssertEqual(up.path, "/api/movies/subtitles")
        XCTAssertEqual(up.fields.map { $0.0 + "=" + $0.1 }, ["radarrid=7", "language=ro", "forced=false", "hi=true"])
        XCTAssertEqual(up.contentType, "multipart/form-data; boundary=B0")
        let body = String(decoding: up.body, as: UTF8.self)
        XCTAssertTrue(body.contains("Content-Disposition: form-data; name=\"hi\"\r\n\r\ntrue\r\n"))
        XCTAssertTrue(body.contains("name=\"file\"; filename=\"cove-repair.ro.srt\""))
        XCTAssertTrue(body.contains("1\nA\n"))
        XCTAssertTrue(body.hasSuffix("--B0--\r\n"))
    }

    func testUploadRequestForEpisode() {
        let up = BazarrAPI.upload(.episode(seriesId: 3, episodeId: 44), code2: "ro", forced: true, hi: false, text: "x")
        XCTAssertEqual(up.path, "/api/episodes/subtitles")
        XCTAssertEqual(up.fields.map { $0.0 + "=" + $0.1 }, ["seriesid=3", "episodeid=44", "language=ro", "forced=true", "hi=false"])
    }

    func testModRequests() throws {
        let r = try XCTUnwrap(BazarrAPI.mod(.movie(radarrId: 7), ro, .ocr))
        XCTAssertEqual(r.method, "PATCH")
        XCTAssertEqual(r.path, "/api/subtitles")
        XCTAssertEqual(r.form.map { $0.0 + "=" + $0.1 },
                       ["action=OCR_fixes", "language=ro", "path=/movies/X/X.ro.hi.srt", "type=movie", "id=7", "forced=False", "hi=True"])
        XCTAssertEqual(BazarrAPI.Mod.allCases.map(\.rawValue), ["common", "OCR_fixes", "remove_HI", "remove_tags", "fix_uppercase"])
        var ass = ro; ass.path = "/movies/X/X.ro.ass"
        XCTAssertNil(BazarrAPI.mod(.movie(radarrId: 7), ass, .common))
        XCTAssertFalse(SubtitleRepairModel.canRepair(ass))
        XCTAssertTrue(SubtitleRepairModel.canRepair(ro))
    }

    func testUploadJobIsFound() {
        let jobs = [BazarrJob(id: 4, name: "Uploading cove-repair.ro.srt", status: "running"),
                    BazarrJob(id: 2, name: "Uploading cove-repair.ro.srt", status: "completed")]
        let mine = BazarrJobs.mine(jobs, after: 3, action: .upload, subtitlePath: "cove-repair.ro.srt")
        XCTAssertEqual(mine.map(\.id), [4])
        XCTAssertEqual(BazarrJobs.state(mine), .running)
    }

    // MARK: Backup

    func testBackupStoreRoundTrip() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("cove-repair-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = RepairBackupStore(dir: dir)
        let b = RepairBackup(server: "https://s", itemId: "i1", itemName: "Film", code2: "ro", forced: false, hi: false,
                             fileName: "Film.ro.srt", created: Date(timeIntervalSince1970: 1_000_000), text: "ORIGINAL")
        XCTAssertTrue(store.saveIfNew(b))
        XCTAssertEqual(store.load(b.key), b)
        var second = b; second.text = "ALREADY REPAIRED"
        XCTAssertFalse(store.saveIfNew(second))                  // the first original stays
        XCTAssertEqual(store.load(b.key)?.text, "ORIGINAL")
        var hi = b; hi.hi = true
        XCTAssertNotEqual(hi.key, b.key)
        store.saveIfNew(hi)
        var other = b; other.itemId = "i2"
        store.saveIfNew(other)
        XCTAssertEqual(store.forItem(server: "https://S", itemId: "i1").count, 2)
        store.delete(b.key)
        XCTAssertNil(store.load(b.key))
        XCTAssertEqual(store.forItem(server: "https://s", itemId: "i1").map(\.hi), [true])
        let attrs = try FileManager.default.attributesOfItem(atPath: dir.appendingPathComponent(hi.key + ".json").path)
        XCTAssertEqual((attrs[.posixPermissions] as? NSNumber)?.intValue, 0o600)
    }

    func testServerRepairBackupNotesMethodAndFollowsNewFile() {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("cove-repair-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = RepairBackupStore(dir: dir)
        let old = "/media/Film/Film.rum.srt", new = "/media/Film/Film.rum.0.srt"
        let b = RepairBackup(server: "https://s", itemId: "i1", itemName: "Film", code2: "rum", forced: false, hi: false,
                             fileName: "Film.rum.srt", created: Date(), text: "ORIGINAL", method: nil, viaServer: true, serverPath: old)
        XCTAssertTrue(store.saveIfNew(b))
        // Legacy / not saved yet: plain "Repaired"
        XCTAssertEqual(RepairMethod.badge(store.load(b.key)?.method), "Repaired \u{00B7} backup kept")
        for (m, label) in [(RepairMethod.gemini, "Repaired with Gemini"), (.geminiAndWordList, "Repaired with Gemini + word list"),
                           (.wordList, "Repaired with word list")] {
            store.setServerResult(b.key, path: new, method: m)
            let saved = store.load(b.key)
            XCTAssertEqual(saved?.method, m)
            XCTAssertEqual(RepairMethod.label(saved?.method), label)
            XCTAssertEqual(saved?.serverPath, new)                 // follows the uploaded file
            XCTAssertEqual(saved?.fileName, "Film.rum.0.srt")
            XCTAssertEqual(saved?.text, "ORIGINAL")                // the original stays for Undo
            XCTAssertEqual(saved?.key, b.key)                      // key has no path: same backup
            XCTAssertEqual(RepairBackupStore.serverBackup(for: new, in: store.all())?.method, m)
            XCTAssertNil(RepairBackupStore.serverBackup(for: old, in: store.all()))
        }
        // New file not listed yet: the old path stays, the method is still noted
        store.setServerResult(b.key, path: nil, method: .gemini)
        XCTAssertEqual(store.load(b.key)?.serverPath, new)
        XCTAssertEqual(store.load(b.key)?.method, .gemini)
        // A Bazarr backup never badges a server row
        var bz = b; bz.viaServer = nil; bz.serverPath = new
        XCTAssertNil(RepairBackupStore.serverBackup(for: new, in: [bz]))
    }

    // MARK: Gemini key

    func testGeminiKeyIsASecretNeverExported() throws {
        XCTAssertTrue(InternalPrefs.secretKeys.contains(GeminiKey.name))
        let name = "cove.tests.gemini.\(UUID().uuidString)"
        let d = try XCTUnwrap(UserDefaults(suiteName: name)); defer { d.removePersistentDomain(forName: name) }
        SealedPrefs.set("AIza-secret", for: GeminiKey.name, in: d)
        d.set("dark", forKey: "accent")
        let domain = try XCTUnwrap(d.persistentDomain(forName: name))
        let out = SettingsBackup.exportable(domain)
        XCTAssertNil(out[GeminiKey.name])
        XCTAssertEqual(out["accent"] as? String, "dark")
        SettingsBackup.load(["accent": "blue"], into: d, current: domain)
        XCTAssertEqual(SealedPrefs.get(GeminiKey.name, in: d), "AIza-secret")
        SettingsBackup.reset(d)
        XCTAssertEqual(SealedPrefs.get(GeminiKey.name, in: d), "AIza-secret")
    }

    // MARK: Preview

    func testPreviewListsFiveChangedCues() {
        let a = (1...8).map { cue($0, ["linia \($0)"]) }
        var b = a
        for i in [1, 2, 3, 5, 6, 7] { b[i].lines = ["schimbată \(i)"] }
        let p = RepairPipeline.preview(a, b)
        XCTAssertEqual(p.map(\.id), [1, 2, 3, 5, 6])
        XCTAssertEqual(p[0].before, "linia 2")
        XCTAssertEqual(p[0].after, "schimbată 1")
    }

    // MARK: Encoding, save guard, Gemini batches (fix/repair-encoding)

    func testWindows1250BytesDecodeWithoutReplacementChars() throws {
        let srt = "1\r\n00:00:01,000 --> 00:00:02,000\r\nDacă nu găseşti al patrulea şofer,\r\nîţi spun\r\n"
        let bytes = try XCTUnwrap(srt.data(using: .windowsCP1250))
        XCTAssertNil(String(data: bytes, encoding: .utf8))          // not UTF-8: a lossy read would give U+FFFD
        let d = RepairEncoding.decode(bytes)
        XCTAssertNotNil(d.legacyEncoding)
        XCTAssertEqual(RepairDetect.replacementCount(d.text), 0)
        XCTAssertEqual(Romanian.strip(d.text), Romanian.strip(srt))
        XCTAssertTrue(d.text.contains("Dacă nu găs"))
        XCTAssertTrue(RepairDetect.analyze(d).broken)
        XCTAssertEqual(RepairDetect.analyze(d).badge, "\u{26A0} Broken characters")
        let utf = RepairEncoding.decode(Data(srt.utf8))
        XCTAssertNil(utf.legacyEncoding)
        XCTAssertEqual(utf.text, srt)
    }

    func testReplacementCharCountsAsBroken() {
        XCTAssertEqual(RepairDetect.replacementCount("Dac\u{FFFD} nu g\u{FFFD}se"), 2)
        XCTAssertTrue(RepairDetect.analyze("Dac\u{FFFD} nu gase").broken)
        XCTAssertFalse(RepairDetect.analyze("Dacă nu găsești").broken)
    }

    func testRepairStopsOnReplacementCharsBeforeAnything() {
        XCTAssertEqual(RepairGuard.afterRead("Dac\u{FFFD} nu"), .stop(RepairGuard.unreadable))
        XCTAssertEqual(RepairGuard.afterRead("Dacă nu"), .proceed)
    }

    func testSaveGuardRefusesDamagedText() {
        XCTAssertNil(RepairGuard.saveProblem(original: "Daca nu gasesti", new: "Dacă nu găsești"))
        XCTAssertEqual(RepairGuard.saveProblem(original: "Daca nu", new: "Dac\u{FFFD} nu"), RepairGuard.unreadable)
        XCTAssertEqual(RepairGuard.saveProblem(original: "Daca nu gasesti", new: "Dac nu gasesti"), RepairGuard.lostLetters)
    }

    func testGeminiRequestTurnsThinkingOffWithoutTimings() throws {
        let batch = [(1, cue(1, ["Dupa ce"]))]
        let r = GeminiAPI.generateRequest(model: "gemini-2.5-flash", key: "K", prompt: GeminiAPI.prompt(batch))
        XCTAssertEqual(r.timeoutInterval, 150)
        let o = try XCTUnwrap(JSONSerialization.jsonObject(with: try XCTUnwrap(r.httpBody)) as? [String: Any])
        let cfg = try XCTUnwrap(o["generationConfig"] as? [String: Any])
        let thinking = try XCTUnwrap(cfg["thinkingConfig"] as? [String: Any])
        XCTAssertEqual(thinking["thinkingBudget"] as? Int, 0)
        let body = String(decoding: try XCTUnwrap(r.httpBody), as: UTF8.self)
        XCTAssertFalse(body.contains("-->"))
        XCTAssertFalse(body.contains("00:00:0"))
        XCTAssertNil(GeminiAPI.thinkingConfig(model: "gemini-2.5-pro"))
    }

    func testGeminiBatchSplittingAndRetry() {
        XCTAssertEqual(GeminiAPI.batchSize, 80)
        XCTAssertEqual(GeminiAPI.batches(count: 0), [])
        XCTAssertEqual(GeminiAPI.batches(count: 80), [0..<80])
        let b = GeminiAPI.batches(count: 1500)
        XCTAssertEqual(b.count, 19)
        XCTAssertEqual(b.first, 0..<80)
        XCTAssertEqual(b.last, 1440..<1500)
        XCTAssertEqual(b.map(\.count).reduce(0, +), 1500)
        XCTAssertTrue(GeminiAPI.shouldRetry(status: -1))
        XCTAssertTrue(GeminiAPI.shouldRetry(status: 503))
        XCTAssertTrue(GeminiAPI.shouldRetry(status: 429))   // busy: waits 2 / 6 / 15 s (RepairReviewTests)
        XCTAssertFalse(GeminiAPI.shouldRetry(status: 200))
    }
}
