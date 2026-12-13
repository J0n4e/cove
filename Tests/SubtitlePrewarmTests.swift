import XCTest
@testable import Cove

/// Fresh-start freeze with an embedded subtitle (Sources/Player/SubtitlePrewarm.swift).
final class SubtitlePrewarmTests: XCTestCase {
    private func item(_ id: String) -> Item {
        try! JSONDecoder().decode(Item.self, from: Data("{\"Id\":\"\(id)\",\"Name\":\"Film \(id)\",\"Type\":\"Movie\"}".utf8))
    }
    private func stream(_ i: Int, lang: String, codec: String = "subrip", external: Bool = false) -> MStream {
        let json = "{\"Index\":\(i),\"Type\":\"Subtitle\",\"Language\":\"\(lang)\",\"Codec\":\"\(codec)\",\"IsExternal\":\(external)}"
        return try! JSONDecoder().decode(MStream.self, from: Data(json.utf8))
    }

    // MARK: once per item per session

    func testPrewarmOncePerItem() {
        let k = SubtitlePrewarmRules.key(itemId: "hp1", sourceId: "s", index: 3)
        var done: Set<String> = []
        XCTAssertTrue(SubtitlePrewarmRules.shouldPrewarm(k, done: done))
        done.insert(k)
        XCTAssertFalse(SubtitlePrewarmRules.shouldPrewarm(k, done: done))
        // another track or another film is its own prewarm
        XCTAssertTrue(SubtitlePrewarmRules.shouldPrewarm(SubtitlePrewarmRules.key(itemId: "hp1", sourceId: "s", index: 4), done: done))
        XCTAssertTrue(SubtitlePrewarmRules.shouldPrewarm(SubtitlePrewarmRules.key(itemId: "hp2", sourceId: "s", index: 3), done: done))
    }

    func testOnlyEmbeddedTextTracksArePrewarmed() {
        XCTAssertTrue(SubtitlePrewarmRules.needsPrewarm(stream(3, lang: "rum")))
        XCTAssertFalse(SubtitlePrewarmRules.needsPrewarm(stream(3, lang: "rum", external: true)))
        XCTAssertFalse(SubtitlePrewarmRules.needsPrewarm(stream(3, lang: "rum", codec: "pgssub")))
        XCTAssertFalse(SubtitlePrewarmRules.needsPrewarm(nil))
    }

    // MARK: next item

    func testNextItemInCollection() {
        let films = ["hp1", "hp2", "hp3"].map(item)
        XCTAssertEqual(SubtitlePrewarmRules.next(after: films[0], in: films)?.Id, "hp2")
        XCTAssertEqual(SubtitlePrewarmRules.next(after: films[1], in: films)?.Id, "hp3")
        XCTAssertNil(SubtitlePrewarmRules.next(after: films[2], in: films))
        XCTAssertNil(SubtitlePrewarmRules.next(after: item("other"), in: films))
    }

    func testNextTrackFollowsLanguagePlayingNow() {
        let s = [stream(2, lang: "eng"), stream(3, lang: "rum")]
        XCTAssertEqual(SubtitlePrewarmRules.track(streams: s, currentLang: "Romanian", alwaysLang: "English"), 3)
        XCTAssertEqual(SubtitlePrewarmRules.track(streams: s, currentLang: nil, alwaysLang: "English"), 2)
        XCTAssertNil(SubtitlePrewarmRules.track(streams: s, currentLang: nil, alwaysLang: nil))
    }

    // MARK: readiness

    func testReadyNowSelects() {
        XCTAssertEqual(SubtitlePrewarmRules.readiness(ready: true, waited: 0, toastShown: false), .selectNow)
    }

    func testNotReadyDefersWithToastThenWaitsThenSelectsWhenReady() {
        XCTAssertEqual(SubtitlePrewarmRules.readiness(ready: false, waited: 0, toastShown: false), .deferWithToast)
        XCTAssertEqual(SubtitlePrewarmRules.readiness(ready: false, waited: 30, toastShown: true), .keepWaiting)
        XCTAssertEqual(SubtitlePrewarmRules.readiness(ready: true, waited: 48, toastShown: true), .selectNow)
        XCTAssertEqual(SubtitlePrewarmRules.readiness(ready: false, waited: 120, toastShown: true), .giveUp)
    }

    // MARK: stall

    func testStallWithNoCaptionDeselects() {
        XCTAssertEqual(SubtitlePrewarmRules.onStall(selected: true, captionSeen: false, deselects: 0), .deselect)
        XCTAssertEqual(SubtitlePrewarmRules.onStall(selected: true, captionSeen: true, deselects: 0), .ignore)
        XCTAssertEqual(SubtitlePrewarmRules.onStall(selected: false, captionSeen: false, deselects: 0), .ignore)
        XCTAssertEqual(SubtitlePrewarmRules.onStall(selected: true, captionSeen: false,
                                                    deselects: SubtitlePrewarmRules.maxStallDeselects), .ignore)
    }
}

/// The Keychain test is gone: its own preference keys are removed on launch, other keys stay.
final class KeychainTrialRemovedTests: XCTestCase {
    func testLeftoverKeysRemoved() {
        let d = UserDefaults(suiteName: "cove.test.keychainLeftovers")!
        d.removePersistentDomain(forName: "cove.test.keychainLeftovers")
        for k in KeychainTrialLeftovers.keys { d.set(true, forKey: k) }
        d.set("x", forKey: "server")
        KeychainTrialLeftovers.clean(in: d)
        for k in KeychainTrialLeftovers.keys { XCTAssertNil(d.object(forKey: k), k) }
        XCTAssertEqual(d.string(forKey: "server"), "x")
    }
}
