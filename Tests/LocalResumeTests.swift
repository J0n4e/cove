import XCTest
@testable import Cove

final class LocalResumeTests: XCTestCase {
    func testRecordKeepsNewestAndDropsFinished() {
        let d = UserDefaults(suiteName: "LocalResumeTests")!
        d.removePersistentDomain(forName: "LocalResumeTests")
        LocalResume.record(server: "s", user: "u", id: "a", seconds: 123, defaults: d)
        LocalResume.record(server: "s", user: "u", id: "b", seconds: 60, defaults: d)
        XCTAssertEqual(LocalResume.entries(server: "s", user: "u", defaults: d).map(\.id), ["b", "a"])
        LocalResume.record(server: "s", user: "u", id: "a", seconds: 0, defaults: d)   // finished
        XCTAssertEqual(LocalResume.entries(server: "s", user: "u", defaults: d).map(\.id), ["b"])
        LocalResume.record(server: "s", user: "u", id: "c", seconds: 10, defaults: d)  // under 30 s: not kept
        XCTAssertEqual(LocalResume.entries(server: "s", user: "u", defaults: d).map(\.id), ["b"])
        XCTAssertTrue(LocalResume.entries(server: "other", user: "u", defaults: d).isEmpty)
    }
}

final class SubtitleFingerprintTests: XCTestCase {
    func testFingerprintDiffersBetweenExternalAndEmbedded() {
        let json = #"[{"Index":5,"Type":"Subtitle","Codec":"subrip","Language":"rum","IsExternal":true,"DisplayTitle":"Romanian (SRT)"},{"Index":5,"Type":"Subtitle","Codec":"subrip","Language":"rum","DisplayTitle":"Romanian"}]"#
        let s = try! JSONDecoder().decode([MStream].self, from: Data(json.utf8))
        XCTAssertNotEqual(Emby.subtitleFingerprint(s[0]), Emby.subtitleFingerprint(s[1]))
    }
}
