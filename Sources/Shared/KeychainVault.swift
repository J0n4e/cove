import Foundation
import Security

// Opt-in "Keep sign-ins in the macOS Keychain" (Settings → Servers → Sign-in security).
// When on, every sealed secret (InternalPrefs.secretKeys) lives ONLY in ONE generic-password Keychain item
// (service "eu.jonae.cove.vault", account "secrets") as a JSON dictionary: no sealed copy stays in the preferences.
// The item is read ONCE per launch (early, at app start; macOS may ask there), then served from memory.
// Cove isn't signed by Apple, so macOS treats each update as a new app and asks once after every update.

/// The Keychain seam (tests use a fake).
protocol VaultStore: AnyObject {
    /// The item's data, or nil with the OSStatus (errSecItemNotFound, errSecAuthFailed, …).
    func read() -> (Data?, OSStatus)
    func write(_ data: Data) -> OSStatus
    func delete() -> OSStatus
}

/// The real login Keychain (legacy file keychain: the data-protection keychain needs an Apple entitlement).
/// Interactive: macOS may show its access prompt.
final class LiveVaultStore: VaultStore {
    static let service = "eu.jonae.cove.vault"
    static let account = "secrets"
    private var base: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: Self.service,
         kSecAttrAccount as String: Self.account]
    }
    func read() -> (Data?, OSStatus) {
        var q = base
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: CFTypeRef?
        let s = SecItemCopyMatching(q as CFDictionary, &out)
        return (s == errSecSuccess ? out as? Data : nil, s)
    }
    func write(_ data: Data) -> OSStatus {
        let s = SecItemUpdate(base as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        guard s == errSecItemNotFound else { return s }
        var add = base
        add[kSecValueData as String] = data
        add[kSecAttrLabel as String] = "Cove sign-ins"
        return SecItemAdd(add as CFDictionary, nil)
    }
    func delete() -> OSStatus { SecItemDelete(base as CFDictionary) }
}

// @unchecked: the mutable cache/state are guarded by `lock`; the store is only used under it
final class KeychainVault: @unchecked Sendable {
    static let shared = KeychainVault(store: LiveVaultStore(), defaults: .standard)
    /// The on/off switch: a normal preference, never exported (InternalPrefs.keys), kept by Reset.
    static let modeKey = "keychainVault"
    /// Refused / cancelled / auth failed (also -25315 errSecInteractionRequired).
    static let deniedStatuses: Set<OSStatus> = [-128, errSecAuthFailed, errSecInteractionNotAllowed, -25315]
    static let deniedNotice = Notification.Name("KeychainVaultDenied")

    enum LoadState: Equatable { case notLoaded, ok, missing, denied(OSStatus), failed(OSStatus) }
    /// What the denied alert's buttons do.
    enum DeniedChoice: Equatable { case signInAgain, stopUsing, later }

    let store: VaultStore
    let d: UserDefaults
    private let lock = NSLock()
    private var cache: [String: String] = [:]
    private(set) var state: LoadState = .notLoaded
    /// A write failed: retried with the next write and at quit.
    private(set) var dirty = false
    /// After a refused read, nothing is written to the Keychain (the item still holds the old sign-ins, which a
    /// later launch may be allowed to read) until the user picks "Sign in again".
    private(set) var writesBlocked = false
    /// The denied alert is shown once per launch.
    private var alertPending = false
    /// Called after a failed write (the app shows a toast).
    var onWriteFailed: ((OSStatus) -> Void)?

    init(store: VaultStore, defaults: UserDefaults) { self.store = store; self.d = defaults }

    var isOn: Bool { d.bool(forKey: Self.modeKey) }
    /// The pref names that live in the vault (every sealed secret except the sealing key's seed).
    static var names: Set<String> { InternalPrefs.secretKeys.subtracting(["sealedSeed"]) }
    func covers(_ name: String) -> Bool { isOn && Self.names.contains(name) }

    // MARK: Launch read (once)

    /// Reads the item once; later calls do nothing. Run at app start, before any window loads data.
    func loadAtLaunch() {
        lock.lock(); defer { lock.unlock() }
        loadLocked()
    }

    private func loadLocked() {
        guard isOn, state == .notLoaded else { return }
        let (data, s) = store.read()
        if s == errSecSuccess, let data, let dict = try? JSONDecoder().decode([String: String].self, from: data) {
            cache = dict; state = .ok
            DebugLog.write("vault: mode on, read ok, \(dict.count) secrets")
        } else if s == errSecItemNotFound {
            cache = [:]; state = .missing
            DebugLog.write("vault: mode on, item missing (status \(s)), 0 secrets")
        } else if Self.deniedStatuses.contains(s) {
            cache = [:]; state = .denied(s); writesBlocked = true; alertPending = true
            DebugLog.write("vault: mode on, read denied (status \(s))")
        } else {
            cache = [:]; state = .failed(s); writesBlocked = true; alertPending = true
            DebugLog.write("vault: mode on, read failed (status \(s))")
        }
    }

    /// true once per launch when the denied alert should be shown.
    func takeDeniedAlert() -> Bool {
        lock.lock(); defer { lock.unlock() }
        let p = alertPending; alertPending = false; return p
    }

    // MARK: Get / set (SealedPrefs routes here for vault names while the mode is on)

    func get(_ name: String) -> String? {
        lock.lock(); defer { lock.unlock() }
        loadLocked()
        return cache[name]
    }

    func set(_ value: String?, for name: String) {
        lock.lock()
        loadLocked()
        if let value, !value.isEmpty { cache[name] = value } else { cache.removeValue(forKey: name) }
        d.removeObject(forKey: name)   // never a sealed copy while the vault is on
        let s = writesBlocked ? errSecSuccess : flushLocked()
        let cb = onWriteFailed
        lock.unlock()
        if s != errSecSuccess { cb?(s) }
    }

    /// Writes the whole cache to the item. Returns the status; keeps `dirty` on failure.
    private func flushLocked() -> OSStatus {
        guard let data = try? JSONEncoder().encode(cache) else { dirty = true; return errSecParam }
        let s = store.write(data)
        dirty = s != errSecSuccess
        DebugLog.write("vault: write \(s == errSecSuccess ? "ok" : "failed (status \(s))"), \(cache.count) secrets")
        return s
    }

    /// Retries a failed write (at quit).
    func retryIfDirty() {
        lock.lock(); defer { lock.unlock() }
        if dirty && !writesBlocked && isOn { _ = flushLocked() }
    }

    // MARK: Turning on / off

    enum VaultError: LocalizedError, Equatable {
        case write(OSStatus), verify, read(OSStatus), sealVerify
        var errorDescription: String? {
            switch self {
            case .write(let s): return "macOS Keychain refused to save (error \(s)). Nothing was changed."
            case .verify: return "The Keychain copy didn't read back the same. Nothing was changed."
            case .read(let s): return "macOS Keychain couldn't be read (error \(s)). Nothing was changed."
            case .sealVerify: return "Cove couldn't store the sign-ins in its own storage. Nothing was changed."
            }
        }
    }

    /// Moves every sealed secret into the item: write → read back and compare → only then remove the sealed values
    /// and switch the mode on. Any failure: nothing changed.
    func enable() throws {
        lock.lock(); defer { lock.unlock() }
        guard !isOn else { return }
        var all: [String: String] = [:]
        for n in Self.names { if let v = SealedPrefs.sealedGet(n, in: d) { all[n] = v } }
        guard let data = try? JSONEncoder().encode(all) else { throw VaultError.verify }
        let w = store.write(data)
        guard w == errSecSuccess else { DebugLog.write("vault: enable failed, write status \(w)"); throw VaultError.write(w) }
        let (back, r) = store.read()
        guard r == errSecSuccess, let back, (try? JSONDecoder().decode([String: String].self, from: back)) == all else {
            _ = store.delete()   // our own fresh item: no prompt
            DebugLog.write("vault: enable failed, verify status \(r)")
            throw VaultError.verify
        }
        for n in all.keys { d.removeObject(forKey: n) }
        d.set(true, forKey: Self.modeKey)
        cache = all; state = .ok; dirty = false; writesBlocked = false
        DebugLog.write("vault: mode on, \(all.count) secrets moved")
    }

    /// Moves the secrets back to Cove's own storage, verifies, switches the mode off, then deletes the item.
    /// Returns the delete status (not errSecSuccess: tell the user how to remove the item by hand).
    @discardableResult
    func disable() throws -> OSStatus {
        lock.lock(); defer { lock.unlock() }
        guard isOn else { return errSecSuccess }
        loadLocked()
        if case .denied(let s) = state { throw VaultError.read(s) }
        if case .failed(let s) = state { throw VaultError.read(s) }
        let all = cache
        for (n, v) in all { SealedPrefs.sealedSet(v, for: n, in: d) }
        guard all.allSatisfy({ SealedPrefs.sealedGet($0.key, in: d) == $0.value }) else {
            for n in all.keys { d.removeObject(forKey: n) }
            throw VaultError.sealVerify
        }
        d.set(false, forKey: Self.modeKey)
        cache = [:]; state = .notLoaded; dirty = false; writesBlocked = false
        let s = store.delete()
        DebugLog.write("vault: mode off, \(all.count) secrets moved back, delete status \(s)")
        return s == errSecItemNotFound ? errSecSuccess : s
    }

    /// The denied alert's answer. "Stop using the Keychain": mode off, the unreadable secrets are gone (no delete,
    /// it would prompt again this launch). "Sign in again": later sign-ins replace the item.
    func handle(_ choice: DeniedChoice) {
        lock.lock(); defer { lock.unlock() }
        switch choice {
        case .stopUsing:
            let pending = cache   // sign-ins made since launch move to Cove's own storage
            d.set(false, forKey: Self.modeKey)
            for (n, v) in pending { SealedPrefs.sealedSet(v, for: n, in: d) }
            cache = [:]; state = .notLoaded; writesBlocked = false; dirty = false
            DebugLog.write("vault: mode off after refusal, \(pending.count) secrets kept")
        case .signInAgain:
            writesBlocked = false
            if !cache.isEmpty { _ = flushLocked() }
        case .later: break
        }
    }

    static let removeByHandText = "Open Keychain Access (Applications → Utilities), search for \u{201C}eu.jonae.cove.vault\u{201D} and delete that item."
}
