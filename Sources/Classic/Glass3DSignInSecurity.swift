import Security
import SwiftUI

/// Texts and the denied-alert mapping of the opt-in Keychain storage.
enum KeychainVaultText {
    static let toggle = "Keep sign-ins in the macOS Keychain"
    static let confirmTitle = "Keep sign-ins in the Keychain?"
    static let confirmText = "More secure: other apps can't read your sign-ins without asking you. Because Cove isn't signed by Apple, macOS will ask once after every Cove update \u{2014} click Always Allow."
    static let deniedText = "macOS Keychain access was refused. Allow it next time Cove starts, or sign in again."
    static let note = "Off: Cove keeps sign-ins and keys in its own sealed storage (never asks; protects backups and copied files, not against other programs running as you). On: they live only in the macOS Keychain, so other apps must ask you first; macOS asks once after every Cove update."

    /// The alert's buttons in order: Sign in again, Stop using the Keychain, Later (Esc / closed = Later).
    static func choice(_ index: Int?) -> KeychainVault.DeniedChoice {
        switch index {
        case 0: return .signInAgain
        case 1: return .stopUsing
        default: return .later
        }
    }
}

/// Settings → Servers → Sign-in security: the Keychain switch and the devices signed in to this account.
struct SignInSecuritySection: View {
    @EnvironmentObject var emby: Emby
    @State private var vaultOn = KeychainVault.shared.isOn
    @State private var working = false

    var body: some View {
        PrefSection(title: "Sign-in security") {
            PrefRow(label: "Storage", hint: "macOS asks once after every update") {
                Toggle(KeychainVaultText.toggle, isOn: Binding(get: { vaultOn }, set: { v in Task { await change(v) } }))
                    .disabled(working)
            }.settingsAnchor("keychain")
            PrefNote(KeychainVaultText.note)
            if emby.loggedIn {
                AccountDevicesRows(emby: emby).id(emby.server + "|" + emby.userId)
            }
        }
    }

    private func change(_ on: Bool) async {
        guard on != vaultOn, !working else { return }
        working = true; defer { working = false; vaultOn = KeychainVault.shared.isOn }
        if on {
            guard await GlassMessage.confirm(KeychainVaultText.confirmTitle, KeychainVaultText.confirmText, confirm: "Turn on") else { return }
            do { try KeychainVault.shared.enable() }
            catch { GlassMessage.show("Keychain not turned on", error.localizedDescription) }
        } else {
            do {
                let s = try KeychainVault.shared.disable()
                if s != errSecSuccess {
                    GlassMessage.show("Keychain item left behind", "Your sign-ins are back in Cove's own storage, but macOS didn't let Cove delete the Keychain item (error \(s)). " + KeychainVault.removeByHandText)
                }
            } catch { GlassMessage.show("Keychain still on", error.localizedDescription) }
        }
    }
}

/// "Devices signed in to this account": app, device, last activity; This Mac marked; Sign out per device.
struct AccountDevicesRows: View {
    @EnvironmentObject var emby: Emby
    @StateObject private var model: AccountDevicesModel
    @State private var showAll = false

    init(emby: Emby) {
        _model = StateObject(wrappedValue: AccountDevicesModel(jellyfin: emby.isJellyfin, userId: emby.userId, myDeviceId: emby.deviceId,
                                                               call: { [weak emby] m, p in await emby?.adminCall(m, p) ?? (nil, 0) }))
    }

    var body: some View {
        PrefRow(label: "Devices") {
            VStack(alignment: .leading, spacing: Glass3DTokens.Space.s) {
                Text("Devices signed in to this account").fontWeight(.semibold)
                if !model.loaded { Spinner().controlSize(.small) }
                else if model.adminOnly {
                    Text(AccountDevicesAPI.adminOnlyText + " Ask an admin, or remove them in the server's Devices page.")
                        .coveFont(size: 12).foregroundColor(Glass3DTokens.Grey.secondary).fixedSize(horizontal: false, vertical: true)
                } else if let e = model.error {
                    Text(e).coveFont(size: 12).foregroundColor(Glass3DTokens.Status.warning)
                } else {
                    ForEach(showAll ? model.devices : Array(model.devices.prefix(3))) { d in row(d) }
                    if model.devices.count > 3 {
                        Button(showAll ? "Show fewer" : "Show all (\(model.devices.count))") { showAll.toggle() }
                            .buttonStyle(GlassButtonStyle(.secondary))
                    }
                }
            }
            .frame(maxWidth: 440, alignment: .leading)
        }
        .settingsAnchor("devices")
        .task { await model.load() }
    }

    private func row(_ d: AccountDevice) -> some View {
        let mine = d.isThisMac(emby.deviceId)
        return HStack(spacing: Glass3DTokens.Space.m) {
            VStack(alignment: .leading, spacing: 2) {
                Text(mine ? "This Mac" : d.name).fontWeight(.semibold)
                Text([d.appName, mine ? d.name : "", d.lastSeen.map { ServerAdminDate.relative($0) } ?? ""]
                        .filter { !$0.isEmpty }.joined(separator: " \u{00B7} "))
                    .coveFont(size: 11).foregroundColor(Glass3DTokens.Grey.secondary).lineLimit(1)
            }
            Spacer(minLength: 0)
            if !model.adminOnly {
                Button("Sign out", role: .destructive) { Task { await signOut(d, mine: mine) } }
            }
        }
    }

    private func signOut(_ d: AccountDevice, mine: Bool) async {
        let name = mine ? "this Mac" : "\u{201C}\(d.name)\u{201D}"
        guard await GlassMessage.confirm("Sign out \(name)?",
                                         mine ? "Cove signs out of this server on this Mac." : "\(d.appName.isEmpty ? "The app" : d.appName) on that device has to sign in again.",
                                         confirm: "Sign out") else { return }
        if mine { emby.logout(); SettingsWindow.close(); return }
        if let m = await model.signOut(d) { GlassMessage.show("Not signed out", m) }
    }
}
