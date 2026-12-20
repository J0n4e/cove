import XCTest
import Security
@testable import Cove

/// In-memory Keychain: counts reads, can answer every call with a fixed status.
final class FakeVaultStore: VaultStore {
    var data: Data?
    var reads = 0, writes = 0, deletes = 0
    var readStatus: OSStatus?
    var writeStatus: OSStatus?
    var deleteStatus: OSStatus?
    /// Corrupts what is read back (verify must fail).
    var readBackGarbage = false
    func read() -> (Data?, OSStatus) {
        reads += 1
        if let s = readStatus { return (nil, s) }
        if readBackGarbage { return (Data("{}".utf8), errSecSuccess) }
        return data.map { ($0, errSecSuccess) } ?? (nil, errSecItemNotFound)
    }
    func write(_ d: Data) -> OSStatus {
        writes += 1
        if let s = writeStatus { return s }
        data = d; return errSecSuccess
    }
    func delete() -> OSStatus {
        deletes += 1
        if let s = deleteStatus { return s }
        let had = data != nil; data = nil
        return had ? errSecSuccess : errSecItemNotFound
    }
    var dict: [String: String]? { data.flatMap { try? JSONDecoder().decode([String: String].self, from: $0) } }
}

final class KeychainVaultTests: XCTestCase {
    private func defaults(_ name: String) -> UserDefaults {
        let d = UserDefaults(suiteName: "cove.test.vault." + name)!
        d.removePersistentDomain(forName: "cove.test.vault." + name)
        return d
    }
    private func seeded(_ name: String) -> UserDefaults {
        let d = defaults(name)
        SealedPrefs.sealedSet("{\"a\":\"tok\"}", for: "serverTokens", in: d)
        SealedPrefs.sealedSet("bazkey", for: "bazarrApiKey", in: d)
        d.set("dark", forKey: "bg")
        return d
    }

    func testEnableWritesVerifiesThenDeletesSealedCopies() throws {
        let d = seeded("enable"), s = FakeVaultStore()
        let v = KeychainVault(store: s, defaults: d)
        try v.enable()
        XCTAssertTrue(v.isOn)
        XCTAssertEqual(s.dict, ["serverTokens": "{\"a\":\"tok\"}", "bazarrApiKey": "bazkey"])
        XCTAssertGreaterThanOrEqual(s.reads, 1, "read back before deleting")
        XCTAssertNil(d.object(forKey: "serverTokens"), "no sealed copy left")
        XCTAssertNil(d.object(forKey: "bazarrApiKey"))
        XCTAssertEqual(d.string(forKey: "bg"), "dark")
        XCTAssertEqual(v.get("bazarrApiKey"), "bazkey")
    }

    func testEnableWriteFailureChangesNothing() {
        let d = seeded("enableFail"), s = FakeVaultStore()
        s.writeStatus = errSecAuthFailed
        let v = KeychainVault(store: s, defaults: d)
        XCTAssertThrowsError(try v.enable())
        XCTAssertFalse(v.isOn)
        XCTAssertEqual(SealedPrefs.sealedGet("bazarrApiKey", in: d), "bazkey")
        XCTAssertEqual(SealedPrefs.sealedGet("serverTokens", in: d), "{\"a\":\"tok\"}")
    }

    func testEnableVerifyFailureChangesNothing() {
        let d = seeded("verifyFail"), s = FakeVaultStore()
        s.readBackGarbage = true
        let v = KeychainVault(store: s, defaults: d)
        XCTAssertThrowsError(try v.enable())
        XCTAssertFalse(v.isOn)
        XCTAssertEqual(SealedPrefs.sealedGet("bazarrApiKey", in: d), "bazkey")
        XCTAssertNil(s.data, "the unverified item is removed")
    }

    func testLaunchReadsOnceThenCache() throws {
        let d = seeded("launch"), s = FakeVaultStore()
        try KeychainVault(store: s, defaults: d).enable()
        s.reads = 0
        let v = KeychainVault(store: s, defaults: d)   // the next launch
        v.loadAtLaunch()
        XCTAssertEqual(s.reads, 1)
        XCTAssertEqual(v.get("bazarrApiKey"), "bazkey")
        _ = v.get("serverTokens"); v.loadAtLaunch()
        XCTAssertEqual(s.reads, 1, "later reads hit the cache")
        XCTAssertEqual(v.state, .ok)
    }

    func testDeniedNoRetrySignedOutAndAlertOnce() throws {
        let d = seeded("denied"), s = FakeVaultStore()
        try KeychainVault(store: s, defaults: d).enable()
        let saved = s.data
        s.reads = 0; s.readStatus = errSecAuthFailed
        let v = KeychainVault(store: s, defaults: d)
        v.loadAtLaunch()
        XCTAssertEqual(v.state, .denied(errSecAuthFailed))
        XCTAssertNil(v.get("serverTokens"), "runs signed out")
        XCTAssertNil(v.get("bazarrApiKey")); v.loadAtLaunch()
        XCTAssertEqual(s.reads, 1, "no repeated prompts this launch")
        XCTAssertTrue(v.takeDeniedAlert())
        XCTAssertFalse(v.takeDeniedAlert(), "alert once")
        // Writes while refused don't overwrite the item (a later launch may still be allowed)
        let writes = s.writes
        v.set(nil, for: "serverTokens")
        XCTAssertEqual(s.writes, writes)
        XCTAssertEqual(s.data, saved)
        for st: OSStatus in [-128, -25293, -25308, -25315] { XCTAssertTrue(KeychainVault.deniedStatuses.contains(st)) }
    }

    func testDeniedAlertChoices() throws {
        XCTAssertEqual(KeychainVaultText.choice(0), .signInAgain)
        XCTAssertEqual(KeychainVaultText.choice(1), .stopUsing)
        XCTAssertEqual(KeychainVaultText.choice(2), .later)
        XCTAssertEqual(KeychainVaultText.choice(nil), .later)
        let d = seeded("stop"), s = FakeVaultStore()
        try KeychainVault(store: s, defaults: d).enable()
        s.readStatus = -128
        let v = KeychainVault(store: s, defaults: d)
        v.loadAtLaunch()
        v.handle(.stopUsing)
        XCTAssertFalse(v.isOn)
        XCTAssertEqual(s.deletes, 0, "no delete (it would prompt again)")
        // new tokens are stored sealed
        SealedPrefs.sealedSet("new", for: "serverTokens", in: d)
        XCTAssertEqual(SealedPrefs.sealedGet("serverTokens", in: d), "new")
    }

    func testSignInAgainAllowsWrites() throws {
        let d = seeded("again"), s = FakeVaultStore()
        try KeychainVault(store: s, defaults: d).enable()
        s.readStatus = errSecAuthFailed
        let v = KeychainVault(store: s, defaults: d)
        v.loadAtLaunch()
        v.handle(.signInAgain)
        s.readStatus = nil
        v.set("fresh", for: "serverTokens")
        XCTAssertEqual(s.dict, ["serverTokens": "fresh"])
        XCTAssertNil(d.object(forKey: "serverTokens"))
    }

    func testWriteFailureKeepsCacheAndReports() throws {
        let d = seeded("writeFail"), s = FakeVaultStore()
        let v = KeychainVault(store: s, defaults: d)
        try v.enable()
        var reported: OSStatus?
        v.onWriteFailed = { reported = $0 }
        s.writeStatus = errSecAuthFailed
        v.set("k2", for: "bazarrApiKey")
        XCTAssertEqual(reported, errSecAuthFailed)
        XCTAssertEqual(v.get("bazarrApiKey"), "k2", "cache kept")
        XCTAssertTrue(v.dirty)
        s.writeStatus = nil
        v.retryIfDirty()
        XCTAssertFalse(v.dirty)
        XCTAssertEqual(s.dict?["bazarrApiKey"], "k2")
    }

    func testTurnOffMovesBackThenDeletes() throws {
        let d = seeded("off"), s = FakeVaultStore()
        let v = KeychainVault(store: s, defaults: d)
        try v.enable()
        XCTAssertEqual(try v.disable(), errSecSuccess)
        XCTAssertFalse(v.isOn)
        XCTAssertNil(s.data, "item deleted")
        XCTAssertEqual(SealedPrefs.sealedGet("bazarrApiKey", in: d), "bazkey")
        XCTAssertEqual(SealedPrefs.sealedGet("serverTokens", in: d), "{\"a\":\"tok\"}")
    }

    func testTurnOffDeleteFailureStillMovesBack() throws {
        let d = seeded("offDel"), s = FakeVaultStore()
        let v = KeychainVault(store: s, defaults: d)
        try v.enable()
        s.deleteStatus = errSecAuthFailed
        XCTAssertEqual(try v.disable(), errSecAuthFailed)
        XCTAssertFalse(v.isOn)
        XCTAssertEqual(SealedPrefs.sealedGet("bazarrApiKey", in: d), "bazkey")
        XCTAssertTrue(KeychainVault.removeByHandText.contains("eu.jonae.cove.vault"))
    }

    func testExportExcludesModeAndSecrets() throws {
        let d = seeded("export"), s = FakeVaultStore()
        try KeychainVault(store: s, defaults: d).enable()
        var domain = d.dictionaryRepresentation()
        domain["bazarrApiKey"] = Data([1])   // even if a sealed value were present
        let out = SettingsBackup.exportable(domain)
        XCTAssertNil(out[KeychainVault.modeKey])
        for k in InternalPrefs.secretKeys { XCTAssertNil(out[k], k) }
        XCTAssertEqual(out["bg"] as? String, "dark")
        SettingsBackup.reset(d)
        XCTAssertTrue(d.bool(forKey: KeychainVault.modeKey), "Reset keeps the mode")
    }

    func testVaultNamesSkipSeed() {
        XCTAssertFalse(KeychainVault.names.contains("sealedSeed"))
        XCTAssertTrue(KeychainVault.names.contains("serverTokens"))
        XCTAssertEqual(LiveVaultStore.service, "eu.jonae.cove.vault")
        XCTAssertEqual(LiveVaultStore.account, "secrets")
    }
}

final class TokenHygieneTests: XCTestCase {
    func testLogoutRequest() {
        let r = TokenHygiene.logoutRequest(server: "https://s.example", token: "t")
        XCTAssertEqual(r?.url?.absoluteString, "https://s.example/Sessions/Logout")
        XCTAssertEqual(r?.httpMethod, "POST")
        XCTAssertEqual(r?.timeoutInterval, 5)
        XCTAssertNil(TokenHygiene.logoutRequest(server: "https://s.example", token: ""))
    }

    func testRevokeIsCalledOnSignOutAndRemove() throws {
        let src = try ["Sources/Emby+Auth.swift", "Sources/Emby+Servers.swift"].map {
            try String(contentsOfFile: #filePath.replacingOccurrences(of: "Tests/KeychainVaultTests.swift", with: $0))
        }.joined(separator: "\n")
        func body(_ name: String) -> String {
            guard let r = src.range(of: name) else { return "" }
            return String(src[r.lowerBound...].prefix(900))
        }
        XCTAssertTrue(body("func logout() {").contains("revoke(server: server, token: token)"))
        let remove = body("func removeServer(_ e: SavedServer) {")
        XCTAssertTrue(remove.contains("revoke(server: e.url, token: t)"))
        XCTAssertTrue(remove.contains("TokenHygiene.otherUserTokens"))
        XCTAssertTrue(src.contains("TokenHygiene.logoutRequest("))
    }

    func testOtherUserTokensForRemovedServer() {
        let all: [String: ProfileUserStore.Entry] = [
            "https://a.example|u1": .init(user: "x", token: "t1"),
            "https://a.example|u2": .init(user: "y", token: "t2"),
            "https://b.example|u3": .init(user: "z", token: "t3"),
        ]
        XCTAssertEqual(TokenHygiene.otherUserTokens(server: "https://A.example", skipping: "t1", all), ["t2"])
    }

    private let json = """
    {"Items":[
     {"Id":"mac","Name":"Mac","AppName":"Cove","LastUserId":"U1","DateLastActivity":"2026-12-01T10:00:00Z"},
     {"Id":"tv","Name":"Living room","AppName":"Jellyfin Web","LastUserId":"u1","DateLastActivity":"2026-12-10T10:00:00Z"},
     {"Id":"old","Name":"Old Mac","AppName":"Cove","LastUserId":"u1","DateLastActivity":"2026-11-01T10:00:00Z"},
     {"Id":"7","ReportedDeviceId":"phone","Name":"Phone","AppName":"Emby","LastUserId":"u2"}
    ]}
    """

    func testDeviceListFilterAndThisMac() {
        let l = AccountDevicesAPI.decode(Data(json.utf8), userId: "u1", myDeviceId: "mac")!
        XCTAssertEqual(l.map(\.id), ["mac", "old"], "only this user's Cove devices (no Jellyfin Web), This Mac first")
        XCTAssertTrue(l[0].isThisMac("mac"))
        XCTAssertFalse(l[1].isThisMac("mac"))
        XCTAssertEqual(AccountDevicesAPI.listPath(jellyfin: true, userId: "u1"), "/Devices?userId=u1")
        XCTAssertEqual(AccountDevicesAPI.removePath(l[1], jellyfin: true), "/Devices?id=old")
        XCTAssertEqual(AccountDevicesAPI.removePath(l[1], jellyfin: false), "/Devices?Id=old")
    }

    @MainActor
    func testForbiddenHidesSignOut() async {
        let m = AccountDevicesModel(jellyfin: true, userId: "u1", myDeviceId: "mac") { _, _ in (nil, 403) }
        await m.load()
        XCTAssertTrue(m.adminOnly)
        XCTAssertTrue(m.devices.isEmpty)
        let ok = AccountDevicesModel(jellyfin: true, userId: "u1", myDeviceId: "mac") { [json] method, _ in
            method == "GET" ? (Data(json.utf8), 200) : (nil, 401)
        }
        await ok.load()
        XCTAssertFalse(ok.adminOnly)
        XCTAssertEqual(ok.devices.count, 2)
        let msg = await ok.signOut(ok.devices[1])
        XCTAssertEqual(msg, AccountDevicesAPI.adminOnlyText)
        XCTAssertTrue(ok.adminOnly, "the buttons hide after a 401/403")
    }

    @MainActor
    func testSignOutDeviceRemovesRow() async {
        var calls: [String] = []
        let m = AccountDevicesModel(jellyfin: false, userId: "u1", myDeviceId: "mac") { [json] method, path in
            calls.append(method + " " + path)
            return method == "GET" ? (Data(json.utf8), 200) : (nil, 204)
        }
        await m.load()
        let msg = await m.signOut(m.devices[1])
        XCTAssertNil(msg)
        XCTAssertEqual(m.devices.map(\.id), ["mac"])
        XCTAssertEqual(calls.last, "DELETE /Devices?Id=old")
    }

    @MainActor
    func testBulkSignOutSkipsThisMac() async {
        var calls: [String] = []
        let m = AccountDevicesModel(jellyfin: true, userId: "u1", myDeviceId: "mac") { [json] method, path in
            calls.append(method + " " + path)
            return method == "GET" ? (Data(json.utf8), 200) : (nil, 204)
        }
        await m.load()
        XCTAssertEqual(m.oldCove.map(\.id), ["old"])
        let msg = await m.signOutOldCove()
        XCTAssertNil(msg)
        XCTAssertEqual(calls.filter { $0.hasPrefix("DELETE") }, ["DELETE /Devices?id=old"], "never This Mac, never other apps")
        XCTAssertTrue(m.oldCove.isEmpty, "N = 0: the button hides")
        XCTAssertEqual(m.devices.map(\.id), ["mac"])
    }

    func testOnlyCoveDevicesListed() {
        let d = { (app: String) in AccountDevice(id: app, reportedId: app, name: app, appName: app, lastUserId: "u1", lastSeen: nil) }
        let l = AccountDevicesAPI.filter([d("Cove"), d("Nexview"), d("Home Assistant"), d("Jellyfin Android")], userId: "u1", myDeviceId: "x")
        XCTAssertEqual(l.map(\.appName), ["Cove"])
        XCTAssertTrue(AccountDevicesAPI.oldCove([], myDeviceId: "x").isEmpty)
    }

    func testDevicesUIHasOneBulkButton() throws {
        let t = try String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/Classic/Glass3DSignInSecurity.swift"), encoding: .utf8)
        XCTAssertTrue(t.contains("Sign out old Cove sign-ins"))
        XCTAssertTrue(t.contains("No other Cove sign-ins"))
        XCTAssertTrue(t.contains("if old.isEmpty"))
    }
}
