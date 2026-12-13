import XCTest
import Security
@testable import Cove

final class KeychainTrialTests: XCTestCase {
    private var suiteName = ""
    private var d: UserDefaults!
    private var store: MemoryKeychainStore!
    private var lines: [String] = []

    override func setUp() {
        suiteName = "kc-trial-\(UUID().uuidString)"
        d = UserDefaults(suiteName: suiteName)
        store = MemoryKeychainStore()
        lines = []
    }

    override func tearDown() { d.removePersistentDomain(forName: suiteName) }

    private func trial() -> KeychainTrial {
        let t = KeychainTrial(store: store, defaults: d)
        t.log = { [unowned self] in self.lines.append($0) }
        return t
    }

    private func kc(_ n: String) -> String? { store.items[n].flatMap { String(data: $0, encoding: .utf8) } }

    func testDefaultIsOn() {
        XCTAssertTrue(trial().enabled)
    }

    func testDualWrite() {
        let t = trial()
        t.set("tok-123", for: "traktAccess")
        XCTAssertEqual(kc("traktAccess"), "tok-123")
        XCTAssertEqual(SealedPrefs.sealedGet("traktAccess", in: d), "tok-123")
        t.set(nil, for: "traktAccess")
        XCTAssertNil(kc("traktAccess"))
        XCTAssertNil(SealedPrefs.sealedGet("traktAccess", in: d))
    }

    func testReadPrefersKeychain() {
        let t = trial()
        SealedPrefs.sealedSet("sealed-value", for: "bazarrApiKey", in: d)
        store.items["bazarrApiKey"] = Data("keychain-value".utf8)
        XCTAssertEqual(t.get("bazarrApiKey"), "keychain-value")
        XCTAssertTrue(lines.contains("keychain: read bazarrApiKey ok"))
    }

    func testInteractionNotAllowedFallsBackSwitchesOffAndLosesNothing() {
        let t = trial()
        t.set("secret-1", for: "geminiApiKey")
        let fresh = trial()                 // new launch: nothing cached
        store.failWith = errSecInteractionNotAllowed
        XCTAssertEqual(fresh.get("geminiApiKey"), "secret-1")
        XCTAssertFalse(fresh.enabled)
        XCTAssertTrue(fresh.switchedBack)
        XCTAssertEqual(fresh.fallbackCount, 1)
        XCTAssertTrue(fresh.lastFallback?.contains("status \(errSecInteractionNotAllowed)") ?? false)
        XCTAssertEqual(SealedPrefs.sealedGet("geminiApiKey", in: d), "secret-1")
        XCTAssertEqual(fresh.takeNotice(), KeychainTrial.notice)
        XCTAssertNil(fresh.takeNotice())   // one time only
        XCTAssertTrue(fresh.statusLine.hasPrefix("Keychain: needed permission — switched back"))
        // Later reads don't touch the Keychain any more and still work
        store.failWith = nil
        store.items["geminiApiKey"] = Data("stale".utf8)
        XCTAssertEqual(fresh.get("geminiApiKey"), "secret-1")
    }

    func testOtherErrorFallsBackButStaysOn() {
        let t = trial()
        SealedPrefs.sealedSet("v", for: "nexviewToken", in: d)
        store.failWith = errSecIO
        XCTAssertEqual(t.get("nexviewToken"), "v")
        XCTAssertTrue(t.enabled)
        XCTAssertEqual(t.fallbackCount, 1)
    }

    func testToggleOffRemovesKeychainCopyKeepsSealed() {
        let t = trial()
        t.set("a", for: "traktAccess")
        t.set("b", for: "nexcrateKey")
        t.setEnabled(false)
        XCTAssertTrue(store.items.isEmpty)
        XCTAssertEqual(SealedPrefs.sealedGet("traktAccess", in: d), "a")
        XCTAssertEqual(t.get("nexcrateKey"), "b")
        t.set("c", for: "traktAccess")       // off: sealed only
        XCTAssertNil(kc("traktAccess"))
        XCTAssertEqual(t.get("traktAccess"), "c")
        XCTAssertEqual(t.statusLine, "Keychain: off — Cove's own storage")
    }

    func testMigrationCopiesEverySecretKey() {
        for k in InternalPrefs.secretKeys where k != "sealedSeed" { SealedPrefs.sealedSet("v-\(k)", for: k, in: d) }
        d.set("seed-xyz", forKey: "sealedSeed")    // stored plain
        let t = trial()
        t.launch()
        for k in InternalPrefs.secretKeys where k != "sealedSeed" { XCTAssertEqual(kc(k), "v-\(k)", k) }
        XCTAssertNotNil(kc("sealedSeed"))
        XCTAssertTrue(d.bool(forKey: KeychainTrial.migratedKey))
        XCTAssertTrue(lines.contains { $0.hasPrefix("keychain: \(InternalPrefs.secretKeys.count) items, mode on") })
        for k in InternalPrefs.secretKeys where k != "sealedSeed" {
            XCTAssertEqual(SealedPrefs.sealedGet(k, in: d), "v-\(k)", k)   // nothing deleted
        }
    }

    func testToggleBackOnCopiesAgainAndClearsSwitchedBack() {
        let t = trial()
        SealedPrefs.sealedSet("x", for: "traktRefresh", in: d)
        store.failWith = errSecAuthFailed
        _ = t.get("traktRefresh")
        XCTAssertFalse(t.enabled)
        store.failWith = nil
        t.setEnabled(true)
        XCTAssertFalse(t.switchedBack)
        XCTAssertEqual(kc("traktRefresh"), "x")
    }

    func testLogNeverContainsValues() {
        let t = trial()
        t.set("TOPSECRET", for: "bazarrApiKey")
        _ = trial().get("bazarrApiKey")
        t.launch()
        XCTAssertFalse(lines.contains { $0.contains("TOPSECRET") })
    }

    func testOtherSuitesNeverUseTheKeychain() {
        SealedPrefs.set("only-sealed", for: "traktAccess", in: d)
        XCTAssertEqual(SealedPrefs.get("traktAccess", in: d), "only-sealed")
        XCTAssertNil(kc("traktAccess"))
    }

    func testTrialStateIsInternal() {
        for k in KeychainTrial.stateKeys { XCTAssertTrue(InternalPrefs.contains(k), k) }
    }
}
