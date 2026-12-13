import SwiftUI

/// Settings → Integrations → Nexview (admins): address + API token (sealed on this Mac). Used by Activity → Cleanup only
/// ("Requested by" column, filters, sort). Model: Shared/NexviewRequests.swift, connection: Admin/NexviewService.swift.
/// Drawn in the shared left-aligned form look (GlassFormKit).
struct NexviewSettingsSection: View {
    @ObservedObject private var conn = NexviewConnection.shared
    @State private var addressDraft = NexviewConnection.shared.address
    @State private var keyDraft = ""
    @State private var testing = false
    @State private var testedAt: Date?

    private var status: FormStatus {
        guard conn.configured else { return .connected(false) }
        return FormStatus(on: true, text: FormKit.testedText("Connected", minutesAgo: FormKit.minutes(since: testedAt)))
    }

    var body: some View {
        FormCard(title: "Nexview", status: status) {
            FormField(label: "Address") {
                FormTextField(placeholder: "https://nexview.example.com", text: $addressDraft) { conn.saveAddress(addressDraft) }
            }
            FormField(label: "API token") {
                FormSecretField(saved: conn.hasKey, placeholder: "nxv_\u{2026}", draft: $keyDraft,
                                canSave: NexcrateAPI.normalizedAddress(addressDraft) != nil) {
                    conn.saveAddress(addressDraft); conn.setKey(keyDraft); keyDraft = ""
                    runTest()
                }
            }
            if let s = conn.status, s != "Connected" { FormMessage(text: s) }
            FormButtonRow(note: conn.hasKey ? "Key sealed on this Mac" : nil) {
                if conn.configured {
                    Button(testing ? "Testing\u{2026}" : "Test connection") {
                        conn.saveAddress(addressDraft)
                        runTest()
                    }.disabled(testing)
                    Button("Disconnect") { conn.disconnect(); testedAt = nil }.buttonStyle(FormDangerButtonStyle())
                }
            }
            FormHint("Activity \u{2192} Cleanup shows who requested each title. Read-only token from Nexview \u{2192} Profile \u{2192} Account \u{2192} Security.")
        }
        .settingsAnchor("nexview")
        .keepsWindowOpen(testing || !keyDraft.isEmpty || addressDraft.trimmingCharacters(in: .whitespacesAndNewlines) != conn.address)
    }

    private func runTest() {
        testing = true
        Task { await conn.test(); testing = false; testedAt = Date() }
    }
}
