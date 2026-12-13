import Foundation

/// Ending Cove's sign-ins on the server: on sign-out and when a saved server is removed (POST /Sessions/Logout
/// with the token, best effort, 5 s), and the "Devices signed in to this account" list (GET /Devices, DELETE /Devices).
enum TokenHygiene {
    static let logoutTimeout: TimeInterval = 5

    /// POST <server>/Sessions/Logout (Jellyfin and Emby). The caller adds the auth headers for `token`.
    static func logoutRequest(server: String, token: String) -> URLRequest? {
        guard !token.isEmpty, !server.isEmpty, let url = URL(string: server + "/Sessions/Logout") else { return nil }
        var r = URLRequest(url: url, timeoutInterval: logoutTimeout)
        r.httpMethod = "POST"
        return r
    }

    /// Sign-ins of other users kept for `server` (ProfileUserStore), except `skipping` (already revoked).
    static func otherUserTokens(server: String, skipping: String?, _ all: [String: ProfileUserStore.Entry]) -> [String] {
        let sid = server.lowercased()
        return all.compactMap { k, e in
            guard ProfileUserStore.split(k)?.server == sid, !e.token.isEmpty, e.token != skipping else { return nil }
            return e.token
        }.sorted()
    }
}

/// One device signed in to the current account.
struct AccountDevice: Identifiable, Equatable {
    let id: String          // what DELETE /Devices takes
    let reportedId: String  // what the client reports (Emby ReportedDeviceId)
    let name: String
    let appName: String
    let lastUserId: String?
    let lastSeen: Date?

    func isThisMac(_ myDeviceId: String) -> Bool { !myDeviceId.isEmpty && (reportedId == myDeviceId || id == myDeviceId) }
}

enum AccountDevicesAPI {
    /// Jellyfin filters by user on the server; Emby gets the whole list and Cove filters it.
    static func listPath(jellyfin: Bool, userId: String) -> String {
        jellyfin ? "/Devices?userId=\(AdminQuery.q(userId))" : "/Devices"
    }
    static func removePath(_ d: AccountDevice, jellyfin: Bool) -> String {
        "/Devices?\(jellyfin ? "id" : "Id")=\(AdminQuery.q(d.id))"
    }

    /// The account's devices (LastUserId = this user), This Mac first, then newest activity.
    static func decode(_ data: Data, userId: String, myDeviceId: String) -> [AccountDevice]? {
        guard let items = Self.items(data) else { return nil }
        let all: [AccountDevice] = items.compactMap { o in
            guard let id = Self.str(o, "Id") else { return nil }
            return AccountDevice(id: id, reportedId: Self.str(o, "ReportedDeviceId") ?? id,
                                 name: Self.str(o, "CustomName") ?? Self.str(o, "Name") ?? id,
                                 appName: Self.str(o, "AppName") ?? "", lastUserId: Self.str(o, "LastUserId"),
                                 lastSeen: Self.str(o, "DateLastActivity").flatMap(ServerAdminDate.parse))
        }
        return filter(all, userId: userId, myDeviceId: myDeviceId)
    }

    /// Only Cove's own sign-ins (AppName "Cove"): other apps (Nexview, Home Assistant, Jellyfin Web…) are not
    /// Cove's to manage (owner).
    static func isCove(_ d: AccountDevice) -> Bool { d.appName.trimmingCharacters(in: .whitespaces).lowercased() == "cove" }

    /// The older Cove sign-ins of this account: every Cove device except This Mac.
    static func oldCove(_ devices: [AccountDevice], myDeviceId: String) -> [AccountDevice] {
        devices.filter { isCove($0) && !$0.isThisMac(myDeviceId) }
    }

    static func filter(_ all: [AccountDevice], userId: String, myDeviceId: String) -> [AccountDevice] {
        let mine = all.filter { isCove($0) && ($0.lastUserId.map { $0.lowercased() == userId.lowercased() } ?? false) }
        return mine.sorted { a, b in
            let am = a.isThisMac(myDeviceId), bm = b.isThisMac(myDeviceId)
            if am != bm { return am }
            return (a.lastSeen ?? .distantPast) > (b.lastSeen ?? .distantPast)
        }
    }

    private static func str(_ o: [String: Any], _ k: String) -> String? {
        if let s = o[k] as? String, !s.isEmpty { return s }
        if let n = o[k] as? NSNumber { return n.stringValue }
        return nil
    }
    private static func items(_ data: Data) -> [[String: Any]]? {
        guard let j = try? JSONSerialization.jsonObject(with: data) else { return nil }
        if let a = j as? [[String: Any]] { return a }
        return (j as? [String: Any])?["Items"] as? [[String: Any]]
    }

    /// 401/403 = only an admin may list or sign out devices.
    static func adminOnly(_ status: Int) -> Bool { status == 401 || status == 403 }
    static let adminOnlyText = "Only an admin can sign out other devices."
}

@MainActor
final class AccountDevicesModel: ObservableObject {
    @Published var devices: [AccountDevice] = []
    @Published var loaded = false
    /// The server answered 401/403: no Sign out buttons, the note explains why.
    @Published var adminOnly = false
    @Published var error: String?

    let call: (_ method: String, _ path: String) async -> (Data?, Int)
    let jellyfin: Bool
    let userId: String
    let myDeviceId: String

    init(jellyfin: Bool, userId: String, myDeviceId: String, call: @escaping (_ method: String, _ path: String) async -> (Data?, Int)) {
        self.jellyfin = jellyfin; self.userId = userId; self.myDeviceId = myDeviceId; self.call = call
    }

    func load() async {
        let (d, st) = await call("GET", AccountDevicesAPI.listPath(jellyfin: jellyfin, userId: userId))
        loaded = true
        if AccountDevicesAPI.adminOnly(st) { adminOnly = true; devices = []; return }
        guard st == 200, let d, let l = AccountDevicesAPI.decode(d, userId: userId, myDeviceId: myDeviceId) else {
            error = "Couldn't load the devices (\(st == 0 ? "no answer" : "error \(st)"))."; return
        }
        devices = l; error = nil
    }

    /// Signs out another device. nil = done.
    func signOut(_ dev: AccountDevice) async -> String? {
        let (_, st) = await call("DELETE", AccountDevicesAPI.removePath(dev, jellyfin: jellyfin))
        DebugLog.write("devices: sign out a device, server answered \(st)")
        if AccountDevicesAPI.adminOnly(st) { adminOnly = true; return AccountDevicesAPI.adminOnlyText }
        guard (200..<300).contains(st) else { return "The server didn't sign it out (\(st == 0 ? "no answer" : "error \(st)"))." }
        devices.removeAll { $0.id == dev.id }
        return nil
    }

    /// The older Cove sign-ins (never This Mac).
    var oldCove: [AccountDevice] { AccountDevicesAPI.oldCove(devices, myDeviceId: myDeviceId) }

    /// Signs out every older Cove sign-in, one DELETE each; This Mac is never touched. nil = all done.
    func signOutOldCove() async -> String? {
        var failure: String?
        for d in oldCove {
            if let m = await signOut(d) { failure = m; if adminOnly { break } }
        }
        return failure
    }
}
