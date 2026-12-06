import XCTest
@testable import Cove

/// Settings → Audio language: which audio track a film starts with.
final class AudioLanguageTests: XCTestCase {
    func aud(_ i: Int, _ lang: String?, title: String? = nil, def: Bool = false, ch: Int? = nil) -> MStream {
        var o: [String: Any] = ["Index": i, "Type": "Audio", "IsDefault": def]
        if let lang { o["Language"] = lang }
        if let title { o["DisplayTitle"] = title }
        if let ch { o["Channels"] = ch }
        return try! JSONDecoder().decode(MStream.self, from: JSONSerialization.data(withJSONObject: o))
    }

    func testCodeVariants() {
        for c in ["spa", "es", "Spanish", "Español"] { XCTAssertEqual(AudioLanguage.canonical(c), "spanish", c) }
        for c in ["ron", "rum", "Romanian", "ro"] { XCTAssertEqual(AudioLanguage.canonical(c), "romanian", c) }
        for c in ["eng", "en", "English"] { XCTAssertEqual(AudioLanguage.canonical(c), "english", c) }
        XCTAssertEqual(AudioLanguage.canonical("ger"), "german")
        XCTAssertEqual(AudioLanguage.canonical("deu"), "german")
        XCTAssertEqual(AudioLanguage.canonical("fre"), "french")
        XCTAssertEqual(AudioLanguage.canonical("fra"), "french")
    }

    func testPicksByCodeOrTitle() {
        let s = [aud(1, "spa", def: true), aud(2, "eng"), aud(3, nil, title: "Romanian AC3 5.1")]
        XCTAssertEqual(AudioLanguage.pick(streams: s, preferred: "english"), 2)
        XCTAssertEqual(AudioLanguage.pick(streams: s, preferred: "romanian"), 3)
        XCTAssertEqual(AudioLanguage.pick(streams: s, preferred: "spanish"), 1)
    }

    func testDefaultAmongMatchesWins() {
        let s = [aud(1, "eng", ch: 8), aud(2, "eng", def: true, ch: 2), aud(3, "spa")]
        XCTAssertEqual(AudioLanguage.pick(streams: s, preferred: "english"), 2)
    }

    func testMostChannelsTieBreak() {
        let s = [aud(1, "spa", def: true), aud(2, "eng", ch: 2), aud(3, "eng", ch: 6)]
        XCTAssertEqual(AudioLanguage.pick(streams: s, preferred: "english"), 3)
    }

    func testNoMatchOrNoPreference() {
        let s = [aud(1, "spa", def: true), aud(2, "eng")]
        XCTAssertNil(AudioLanguage.pick(streams: s, preferred: "german"))
        XCTAssertNil(AudioLanguage.pick(streams: s, preferred: ""))
        XCTAssertNil(AudioLanguage.pick(streams: s, preferred: nil))
    }

    func testPlayerAppliesOnlyWithoutAChoice() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let src = try String(contentsOf: root.appendingPathComponent("Sources/PlayerModel.swift"), encoding: .utf8)
        guard let r = src.range(of: "AudioLanguage.pick(") else { return XCTFail("PlayerModel.start must apply AudioLanguage.pick") }
        let before = src[src.startIndex..<r.lowerBound]
        let guardRange = before.range(of: "if req.audio == nil {", options: .backwards)
        XCTAssertNotNil(guardRange)
        XCTAssertLessThan(before.distance(from: guardRange!.upperBound, to: before.endIndex), 200)
        XCTAssertTrue(src.contains("audio: preferred"))
    }
}
