import XCTest
@testable import Cove

final class SubtitleTextTests: XCTestCase {
    /// Old Windows-1250 bytes of "Când e în eclipsă, uşa ţine." (shown with today's ș ț)
    private let ro = Data([0x43, 0xE2, 0x6E, 0x64, 0x20, 0x65, 0x20, 0xEE, 0x6E, 0x20, 0x65, 0x63, 0x6C, 0x69, 0x70, 0x73, 0xE3, 0x2C,
                           0x20, 0x75, 0xBA, 0x61, 0x20, 0xFE, 0x69, 0x6E, 0x65, 0x2E])

    func testOldRomanianFileKeepsItsLetters() {
        XCTAssertEqual(SubtitleText.decode(ro, language: "ro"), "Când e în eclipsă, ușa ține.")
    }

    func testWindowsQuotesAndDashesStay() {
        // "„uşa ţine” – …" in Windows-1250: the ISO sets have control characters there
        let d = Data([0x84, 0x75, 0xBA, 0x61, 0x20, 0xFE, 0x69, 0x6E, 0x65, 0x94, 0x20, 0x96, 0x20, 0x85])
        XCTAssertEqual(SubtitleText.decode(d, language: "ro"), "„ușa ține” – …")
        XCTAssertEqual(RepairEncoding.decode(d).legacyEncoding, "Windows-1250")
    }

    func testRomanianWithoutALanguageIsRecognised() {
        // "să că şi " five times
        let words = Data([0x73, 0xE3, 0x20, 0x63, 0xE3, 0x20, 0xBA, 0x69, 0x20])
        let d = (0..<5).reduce(Data()) { a, _ in a + words }
        XCTAssertEqual(SubtitleText.decode(d, language: nil), String(repeating: "să că și ", count: 5))
    }

    func testOtherLanguagesStayWestern() {
        let es = Data([0x6D, 0x61, 0xF1, 0x61, 0x6E, 0x61, 0x20, 0xE8])   // "mañana è"
        XCTAssertEqual(SubtitleText.decode(es, language: "es"), "mañana è")
        XCTAssertEqual(SubtitleText.decode(es, language: nil), "mañana è")
        XCTAssertEqual(SubtitleText.decode(Data([0xB3]), language: "pl"), "ł")
    }

    func testUTF8IsLeftAlone() {
        XCTAssertEqual(SubtitleText.decode(Data("și țară ş".utf8), language: "ro"), "și țară ş")
        XCTAssertEqual(SubtitleText.decode(Data("日本".utf8), language: nil), "日本")
    }

    func testLanguageFromTheFingerprint() {
        XCTAssertEqual(SubtitleText.language(fingerprint: "ext~subrip~rum~Romanian~"), "ro")
        XCTAssertNil(SubtitleText.language(fingerprint: "ext~subrip~~Track 2~"))
        XCTAssertNil(SubtitleText.language(fingerprint: nil))
    }
}
