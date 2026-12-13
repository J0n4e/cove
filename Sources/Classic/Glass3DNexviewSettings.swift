import SwiftUI

/// Settings → Integrations → Nexview (admins): address + API token (sealed on this Mac). Used by Activity → Cleanup only
/// ("Requested by" column, filters, sort). Model: Shared/NexviewRequests.swift, connection: Admin/NexviewService.swift.
struct NexviewSettingsSection: View {
    @ObservedObject private var conn = NexviewConnection.shared
    @State private var addressDraft = NexviewConnection.shared.address
    @State private var keyDraft = ""
    @State private var testing = false

    var body: some View {
        PrefSection(title: "Nexview", anchor: "nexview", status: conn.configured) {
            PrefRow(label: "Address") {
                TextField("https://nexview.example.com", text: $addressDraft).textFieldStyle(.roundedBorder).frame(width: 260)
                    .onSubmit { conn.saveAddress(addressDraft) }
            }
            PrefRow(label: "API token") {
                HStack(spacing: Glass3DTokens.Space.s) {
                    SecureField(conn.hasKey ? "Saved \u{2014} paste a new one to replace it" : "nxv_\u{2026}", text: $keyDraft)
                        .textFieldStyle(.roundedBorder).frame(width: 260)
                    Button("Save") {
                        conn.saveAddress(addressDraft); conn.setKey(keyDraft); keyDraft = ""
                        testing = true; Task { await conn.test(); testing = false }
                    }.disabled(keyDraft.trimmingCharacters(in: .whitespaces).isEmpty || NexcrateAPI.normalizedAddress(addressDraft) == nil)
                }
            }
            PrefRow(label: "Status") {
                VStack(alignment: .leading, spacing: Glass3DTokens.Space.s) {
                    Text(conn.status ?? (conn.configured ? "Connected" : "Not connected"))
                        .foregroundColor(.white.opacity(0.85)).fixedSize(horizontal: false, vertical: true).frame(maxWidth: 380, alignment: .leading)
                    if conn.configured {
                        HStack(spacing: Glass3DTokens.Space.s) {
                            Button(testing ? "Testing\u{2026}" : "Test") {
                                conn.saveAddress(addressDraft)
                                testing = true; Task { await conn.test(); testing = false }
                            }.disabled(testing)
                            Button("Disconnect") { conn.disconnect() }
                        }
                    }
                }
            }
            PrefNote("Activity \u{2192} Cleanup shows who requested each title. Read-only token from Nexview \u{2192} Profile \u{2192} Account \u{2192} Security.")
        }
        .keepsWindowOpen(testing || !keyDraft.isEmpty || addressDraft.trimmingCharacters(in: .whitespacesAndNewlines) != conn.address)
    }
}
