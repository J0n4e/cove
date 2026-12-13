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
        FormCard(title: "Sign-in security", status: FormStatus(on: vaultOn, text: vaultOn ? "In the macOS Keychain" : "Sealed on this Mac")) {
            FormField(label: "Storage") {
                Toggle(KeychainVaultText.toggle, isOn: Binding(get: { vaultOn }, set: { v in Task { await change(v) } }))
                    .disabled(working)
            }.settingsAnchor("keychain")
            if emby.loggedIn {
                AccountDevicesRows(emby: emby).id(emby.server + "|" + emby.userId)
            }
            FormHint(KeychainVaultText.note)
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

/// "Cove sign-ins on this account": This Mac, then "Older Cove sign-ins: N" with ONE button that signs them all
/// out (glass confirmation; never This Mac). Other apps' devices are not listed (owner).
struct AccountDevicesRows: View {
    @EnvironmentObject var emby: Emby
    @StateObject private var model: AccountDevicesModel
    @State private var showOld = false
    @State private var working = false

    init(emby: Emby) {
        _model = StateObject(wrappedValue: AccountDevicesModel(jellyfin: emby.isJellyfin, userId: emby.userId, myDeviceId: emby.deviceId,
                                                               call: { [weak emby] m, p in await emby?.adminCall(m, p) ?? (nil, 0) }))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Glass3DTokens.Space.m) {
            FormField(label: "Devices") {
                FormBox {
                    if !model.loaded { Spinner().controlSize(.small); Spacer(minLength: 0) }
                    else if model.adminOnly {
                        Text(AccountDevicesAPI.adminOnlyText + " Ask an admin, or remove them in the server's Devices page.")
                            .coveFont(size: 12).foregroundColor(Glass3DTokens.Grey.secondary).fixedSize(horizontal: false, vertical: true)
                    } else if let e = model.error {
                        Text(e).coveFont(size: 12).foregroundColor(Glass3DTokens.Status.warning)
                    } else {
                        summary
                    }
                }
            }
            if model.loaded && !model.adminOnly && model.error == nil && showOld {
                ForEach(model.oldCove) { d in
                    Text([d.name, d.lastSeen.map { ServerAdminDate.relative($0) } ?? ""].filter { !$0.isEmpty }.joined(separator: " \u{00B7} "))
                        .coveFont(size: 11).foregroundColor(Glass3DTokens.Grey.secondary).lineLimit(1)
                        .padding(.leading, FormKit.labelWidth + Glass3DTokens.Space.m)
                }
            }
            if model.loaded && !model.adminOnly && model.error == nil && !model.oldCove.isEmpty {
                FormButtonRow(note: "Only Cove's own sign-ins") {
                    Button("Sign out old Cove sign-ins (\(model.oldCove.count))", role: .destructive) { Task { await signOutOld(model.oldCove.count) } }
                        .buttonStyle(FormDangerButtonStyle())
                        .disabled(working)
                }
            }
        }
        .settingsAnchor("devices")
        .task { await model.load() }
    }

    /// "This Mac · 2 min ago" and, on the right, "Older Cove sign-ins: N" (click to list them).
    @ViewBuilder private var summary: some View {
        let me = model.devices.first(where: { $0.isThisMac(emby.deviceId) })
        Text(me.map { m in "This Mac" + (m.lastSeen.map { " \u{00B7} " + ServerAdminDate.relative($0) } ?? "") } ?? "This Mac")
            .foregroundColor(.white).lineLimit(1)
        Spacer(minLength: Glass3DTokens.Space.s)
        let old = model.oldCove
        if old.isEmpty {
            Text("No other Cove sign-ins").coveFont(size: 12).foregroundColor(Glass3DTokens.Grey.secondary)
        } else {
            Button(showOld ? "Hide" : "Older Cove sign-ins: \(old.count)") { showOld.toggle() }.buttonStyle(.plainHand)
                .foregroundColor(Glass3DTokens.Grey.secondary)
        }
    }

    private func signOutOld(_ n: Int) async {
        guard await GlassMessage.confirm("Sign out \(n) old Cove sign-in\(n == 1 ? "" : "s")?",
                                         "Older Cove sign-ins on other Macs (or from before) have to sign in again. This Mac stays signed in.",
                                         confirm: "Sign out") else { return }
        working = true; defer { working = false }
        if let m = await model.signOutOldCove() { GlassMessage.show("Not all signed out", m) }
    }
}
