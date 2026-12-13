import Foundation
import Security
import os

/// Where a Keychain copy of a secret lives. The real one is the login (file) Keychain; tests inject a fake.
protocol KeychainStore: AnyObject {
    /// The item's data, or nil with the OSStatus (errSecItemNotFound, errSecInteractionNotAllowed, …).
    func read(_ account: String) -> (Data?, OSStatus)
    func write(_ account: String, _ data: Data) -> OSStatus
    func delete(_ account: String) -> OSStatus
}

/// The login Keychain, never allowed to show a prompt. Uses the legacy file Keychain on purpose: the data
/// protection Keychain (kSecUseDataProtectionKeychain) needs an application-identifier entitlement from a
/// provisioning profile, which a self-signed, non-sandboxed Cove doesn't have (it would fail with -34018).
final class SystemKeychainStore: KeychainStore {
    static let service = "eu.jonae.cove"
    private let lock = NSLock()

    private func base(_ account: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: Self.service,
         kSecAttrAccount as String: account]
    }

    /// Runs `body` with Keychain user interaction switched off for this process (legacy Keychain: an access
    /// prompt becomes errSecInteractionNotAllowed instead of a dialog), then puts the old setting back.
    private func quiet<T>(_ body: () -> T) -> T {
        lock.lock(); defer { lock.unlock() }
        var was: DarwinBoolean = true
        let got = SecKeychainGetUserInteractionAllowed(&was) == errSecSuccess
        SecKeychainSetUserInteractionAllowed(false)
        defer { SecKeychainSetUserInteractionAllowed(got ? was.boolValue : true) }
        return body()
    }

    /// Also ask the modern API not to show UI (errSecInteractionNotAllowed instead).
    private func noUI(_ q: inout [String: Any]) {
        q[kSecUseAuthenticationUI as String] = kSecUseAuthenticationUIFail
    }

    func read(_ account: String) -> (Data?, OSStatus) {
        var q = base(account)
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        noUI(&q)
        return quiet {
            var out: CFTypeRef?
            let s = SecItemCopyMatching(q as CFDictionary, &out)
            return (s == errSecSuccess ? out as? Data : nil, s)
        }
    }

    func write(_ account: String, _ data: Data) -> OSStatus {
        var q = base(account)
        noUI(&q)
        return quiet {
            let s = SecItemUpdate(q as CFDictionary, [kSecValueData as String: data] as CFDictionary)
            guard s == errSecItemNotFound else { return s }
            var add = base(account)
            add[kSecValueData as String] = data
            add[kSecAttrLabel as String] = "Cove (\(account))"
            add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            noUI(&add)
            return SecItemAdd(add as CFDictionary, nil)
        }
    }

    func delete(_ account: String) -> OSStatus {
        var q = base(account)
        noUI(&q)
        return quiet { SecItemDelete(q as CFDictionary) }
    }
}

/// In-memory store: used while unit tests run (so CI never touches a real Keychain) and by tests directly.
final class MemoryKeychainStore: KeychainStore {
    var items: [String: Data] = [:]
    /// Status to answer every call with instead (e.g. errSecInteractionNotAllowed), for tests.
    var failWith: OSStatus?
    private let lock = NSLock()
    func read(_ a: String) -> (Data?, OSStatus) {
        lock.lock(); defer { lock.unlock() }
        if let f = failWith { return (nil, f) }
        return items[a].map { ($0, errSecSuccess) } ?? (nil, errSecItemNotFound)
    }
    func write(_ a: String, _ d: Data) -> OSStatus {
        lock.lock(); defer { lock.unlock() }
        if let f = failWith { return f }
        items[a] = d; return errSecSuccess
    }
    func delete(_ a: String) -> OSStatus {
        lock.lock(); defer { lock.unlock() }
        if let f = failWith { return f }
        return items.removeValue(forKey: a) == nil ? errSecItemNotFound : errSecSuccess
    }
}

/// Trial: keep a copy of every sealed secret in the macOS Keychain, to find out whether updates make macOS ask
/// for Keychain access. SealedPrefs always keeps its own copy, so switching back never loses anything.
/// Reads try the Keychain first without ever allowing a prompt; any failure falls back to SealedPrefs, and a
/// failure that means "macOS wants permission" switches the trial off by itself (and says so once).
final class KeychainTrial: @unchecked Sendable {
    static let enabledKey = "keychainTrial"
    static let migratedKey = "keychainTrialMigrated"
    static let fallbackCountKey = "keychainTrialFallbacks"
    static let lastFallbackKey = "keychainTrialLastFallback"
    static let switchedBackKey = "keychainTrialSwitchedBack"
    static let noticePendingKey = "keychainTrialNotice"
    static let stateKeys: Set<String> = [enabledKey, migratedKey, fallbackCountKey, lastFallbackKey,
                                         switchedBackKey, noticePendingKey]
    static let changed = Notification.Name("CoveKeychainTrialChanged")
    static let notice = "macOS asked for Keychain permission after the update — Cove switched back to its own storage. Nothing to do."

    /// Statuses that mean the item exists but macOS wants the user to allow access (or the ACL refused us).
    static let permissionStatuses: Set<OSStatus> = [errSecInteractionNotAllowed, errSecAuthFailed,
                                                     errSecUserCanceled, -25315 /* errSecInteractionRequired */]

    /// The app's instance on UserDefaults.standard. Unit tests get an in-memory store so CI never touches a real Keychain.
    static let shared: KeychainTrial = {
        let testing = NSClassFromString("XCTestCase") != nil
        let t = KeychainTrial(store: testing ? MemoryKeychainStore() : SystemKeychainStore(), defaults: .standard)
        t.launch()
        return t
    }()

    let store: KeychainStore
    let d: UserDefaults
    private let lock = NSLock()
    /// Values already read from the Keychain this launch (one read and one log line per name).
    private var cache: [String: String] = [:]
    var log: (String) -> Void = { DebugLog.write($0) }

    init(store: KeychainStore, defaults: UserDefaults) {
        self.store = store
        self.d = defaults
    }

    /// Default ON for the trial beta.
    var enabled: Bool { d.object(forKey: Self.enabledKey) as? Bool ?? true }
    var fallbackCount: Int { d.integer(forKey: Self.fallbackCountKey) }
    var lastFallback: String? { d.string(forKey: Self.lastFallbackKey) }
    var switchedBack: Bool { d.bool(forKey: Self.switchedBackKey) }

    /// Every secret name: the InternalPrefs list.
    static var names: [String] { InternalPrefs.secretKeys.sorted() }

    /// Sealed (or, for plain keys like sealedSeed, the stored string) value, never the Keychain.
    func sealedValue(_ name: String) -> String? {
        SealedPrefs.sealedGet(name, in: d) ?? (d.object(forKey: name) as? String)
    }

    // MARK: Launch / migration

    func launch() {
        if enabled && !d.bool(forKey: Self.migratedKey) { migrate() }
        let count = enabled ? Self.names.filter { store.read($0).0 != nil }.count : 0
        log("keychain: \(count) items, mode \(enabled ? "on" : "off"), last fallback \(lastFallback ?? "none")")
    }

    /// Copies every existing secret into the Keychain. Deletes nothing.
    @discardableResult
    func migrate() -> Int {
        var copied = 0
        for name in Self.names {
            guard enabled, let v = sealedValue(name) else { continue }
            let s = store.write(name, Data(v.utf8))
            if s == errSecSuccess { copied += 1; remember(name, v) }
            else { failed(name, s, what: "copy") }
        }
        if enabled { d.set(true, forKey: Self.migratedKey) }
        log("keychain: copied \(copied) secrets")
        return copied
    }

    // MARK: Read / write (SealedPrefs calls these for UserDefaults.standard)

    func get(_ name: String) -> String? {
        let sealed = sealedValue(name)
        guard enabled else { return SealedPrefs.sealedGet(name, in: d) }
        if let c = cached(name) { return c }
        let (data, s) = store.read(name)
        if let data, let v = String(data: data, encoding: .utf8) {
            remember(name, v)
            log("keychain: read \(name) ok")
            return v
        }
        let plain = SealedPrefs.sealedGet(name, in: d)
        if s == errSecItemNotFound {
            // Nothing in either place is normal (no key set); a sealed value without its copy gets it back
            if let sealed { failed(name, s, what: "read"); if enabled { _ = store.write(name, Data(sealed.utf8)) } }
            return plain
        }
        failed(name, s, what: "read")
        return plain
    }

    /// The sealed copy is always written first; the Keychain copy follows while the trial is on.
    func set(_ value: String?, for name: String) {
        SealedPrefs.sealedSet(value, for: name, in: d)
        lock.withLock { cache[name] = nil }
        guard enabled else { return }
        if let value, !value.isEmpty {
            let s = store.write(name, Data(value.utf8))
            if s == errSecSuccess { remember(name, value) } else { failed(name, s, what: "write") }
        } else {
            let s = store.delete(name)
            if s != errSecSuccess && s != errSecItemNotFound { failed(name, s, what: "delete") }
        }
    }

    // MARK: Switch

    /// On: copy everything in again. Off: remove Cove's Keychain items (best effort); SealedPrefs keeps all.
    func setEnabled(_ on: Bool) {
        d.set(on, forKey: Self.enabledKey)
        lock.withLock { cache = [:] }
        if on {
            d.set(false, forKey: Self.switchedBackKey)
            d.set(false, forKey: Self.migratedKey)
            migrate()
        } else {
            var removed = 0
            for name in Self.names where store.delete(name) == errSecSuccess { removed += 1 }
            log("keychain: mode off, removed \(removed) items, sealed copies kept")
        }
        NotificationCenter.default.post(name: Self.changed, object: nil)
    }

    /// The line under the switch in Settings.
    var statusLine: String {
        if switchedBack { return "Keychain: needed permission — switched back" + (lastFallback.map { " (\($0))" } ?? "") }
        if !enabled { return "Keychain: off — Cove's own storage" }
        if fallbackCount == 0 { return "Keychain: OK, no prompts so far" }
        return "Keychain: on, \(fallbackCount) fallback\(fallbackCount == 1 ? "" : "s") (last: \(lastFallback ?? "?"))"
    }

    /// The one-time notice, if one is waiting; cleared when taken.
    func takeNotice() -> String? {
        guard d.bool(forKey: Self.noticePendingKey) else { return nil }
        d.set(false, forKey: Self.noticePendingKey)
        return Self.notice
    }

    // MARK: Private

    private func cached(_ n: String) -> String? { lock.withLock { cache[n] } }
    private func remember(_ n: String, _ v: String) { lock.withLock { cache[n] = v } }

    private func failed(_ name: String, _ s: OSStatus, what: String) {
        let stamp = ISO8601DateFormatter().string(from: Date())
        d.set(fallbackCount + 1, forKey: Self.fallbackCountKey)
        d.set("\(stamp) \(what) \(name) status \(s)", forKey: Self.lastFallbackKey)
        log("keychain: \(what) \(name) fallback (status \(s))")
        guard Self.permissionStatuses.contains(s), enabled else { return }
        // macOS wants permission: stop using the Keychain now. Nothing is deleted anywhere.
        d.set(false, forKey: Self.enabledKey)
        d.set(true, forKey: Self.switchedBackKey)
        d.set(true, forKey: Self.noticePendingKey)
        lock.withLock { cache = [:] }
        log("keychain: needed permission (status \(s)) — switched back to sealed storage")
        Logger(subsystem: "eu.jonae.cove", category: "keychain")
            .notice("Keychain needed permission (status \(s, privacy: .public)); switched back")
        NotificationCenter.default.post(name: Self.changed, object: nil)
    }
}
