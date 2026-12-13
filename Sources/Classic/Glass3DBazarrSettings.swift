import SwiftUI

/// Settings → Integrations → Bazarr (admins only): address + API key (sealed on this Mac, one Bazarr per Mac),
/// Test connection (Bazarr's version). "Follow Bazarr changes live" and the live status line sit in Integrations →
/// Advanced (BazarrLiveSection); the Gemini key in Subtitles → Repair (GeminiRepairSection).
/// Connection: Integrations/Bazarr/BazarrClient.swift; live: BazarrLive.swift; window: Glass3DBazarrWindow.swift.
struct BazarrSettingsSection: View {
    @ObservedObject private var profile = ProfileModel.shared
    @ObservedObject private var conn = BazarrConnection.shared
    @EnvironmentObject private var emby: Emby
    @State private var addressDraft = BazarrConnection.shared.address
    @State private var keyDraft = ""
    @State private var testing = false
    @State private var addressError: String?

    var body: some View {
        Group { content }
            .onAppear { profile.refreshIfUnknown(emby) }   // role still unknown (failed read): ask again
    }

    @ViewBuilder private var content: some View {
        if profile.admin == true {
            PrefSection(title: "Bazarr", anchor: "bazarr", status: conn.configured) {
                PrefRow(label: "Address") {
                    VStack(alignment: .leading, spacing: Glass3DTokens.Space.xs) {
                        TextField("https://bazarr.example.com", text: $addressDraft).textFieldStyle(.roundedBorder).frame(width: 260)
                            .onSubmit { addressError = conn.saveAddress(addressDraft) }
                        if let addressError {
                            Text(addressError).cvFont(12).foregroundColor(Glass3DTokens.Status.warning)
                                .fixedSize(horizontal: false, vertical: true).frame(maxWidth: 380, alignment: .leading)
                        }
                    }
                }
                PrefRow(label: "API key") {
                    HStack(spacing: Glass3DTokens.Space.s) {
                        SecureField(conn.hasKey ? "Saved \u{2014} paste a new one to replace it" : "Bazarr's API key", text: $keyDraft)
                            .textFieldStyle(.roundedBorder).frame(width: 260)
                        Button("Save") { save() }
                            .disabled(keyDraft.trimmingCharacters(in: .whitespaces).isEmpty || BazarrAPI.normalizedAddress(addressDraft) == nil)
                    }
                }
                BazarrStatusRow(conn: conn, testing: $testing, addressDraft: addressDraft)
                PrefNote("A title's \u{22EF} \u{2192} Subtitles (Bazarr)\u{2026} opens Bazarr for it. Key sealed on this Mac; https outside your home network.")
            }
            .keepsWindowOpen(testing || !keyDraft.isEmpty || addressDraft.trimmingCharacters(in: .whitespacesAndNewlines) != conn.address)
        }
    }

    /// Refused for a public plain-http address (the key would travel unencrypted): nothing is saved.
    private func save() {
        addressError = conn.saveAddress(addressDraft)
        if addressError != nil { return }
        conn.setKey(keyDraft); keyDraft = ""
        addressDraft = conn.address
        testing = true
        Task { await conn.test(); testing = false; BazarrLive.shared.evaluate() }
    }
}

/// Status + Test connection / Disconnect.
private struct BazarrStatusRow: View {
    @ObservedObject var conn: BazarrConnection
    @Binding var testing: Bool
    let addressDraft: String
    var body: some View {
        PrefRow(label: "Status") {
            VStack(alignment: .leading, spacing: Glass3DTokens.Space.s) {
                Text(conn.status ?? (conn.configured ? "Saved \u{2014} click Test connection" : "Not connected"))
                    .foregroundColor(.white.opacity(0.85)).fixedSize(horizontal: false, vertical: true).frame(maxWidth: 380, alignment: .leading)
                if conn.configured {
                    HStack(spacing: Glass3DTokens.Space.s) {
                        Button(testing ? "Testing\u{2026}" : "Test connection") {
                            if conn.saveAddress(addressDraft) != nil { return }
                            testing = true; Task { await conn.test(); testing = false }
                        }.disabled(testing)
                        Button("Disconnect") { conn.disconnect() }
                    }
                }
            }
        }
    }
}

/// Settings → Integrations → Advanced → Bazarr extras (admins): "Follow Bazarr changes live" + the live status line.
struct BazarrLiveSection: View {
    @ObservedObject private var profile = ProfileModel.shared
    @ObservedObject private var live = BazarrLive.shared
    @EnvironmentObject private var emby: Emby
    @AppStorage(BazarrConnection.liveKey) private var follow = true

    var body: some View {
        Group {
            if profile.admin == true {
                PrefSection(title: "Bazarr extras") {
                    PrefRow(label: "Live", hint: live.statusLine) {
                        Toggle(isOn: $follow) { Text("Follow Bazarr changes live") }.toggleStyle(.checkbox)
                            .onChange(of: follow) { _, _ in BazarrLive.shared.evaluate() }
                    }.settingsAnchor("bazarrLive")
                }
            }
        }
        .onAppear { profile.refreshIfUnknown(emby) }
    }
}

/// Settings → Subtitles → Repair (admins): the optional Gemini key used by subtitle Repair.
struct GeminiRepairSection: View {
    @ObservedObject private var profile = ProfileModel.shared
    @EnvironmentObject private var emby: Emby
    @State private var draft = ""

    var body: some View {
        Group {
            if profile.admin == true {
                PrefSection(title: "Repair", anchor: "gemini") {
                    GeminiKeyRow(draft: $draft)
                }
                .keepsWindowOpen(!draft.isEmpty)
            }
        }
        .onAppear { profile.refreshIfUnknown(emby) }
    }
}

/// "Gemini API key (optional)": only Subtitle Repair uses it (missing Romanian diacritics with AI). Sealed on
/// this Mac (GeminiKey), never in a settings file (InternalPrefs.secretKeys), never logged; Test asks Google's
/// models list with the key in the x-goog-api-key header.
struct GeminiKeyRow: View {
    @Binding var draft: String
    @State private var isSet = GeminiKey.isSet
    @State private var status: String?
    @State private var testing = false

    var body: some View {
        PrefRow(label: "Gemini API key") {
            VStack(alignment: .leading, spacing: Glass3DTokens.Space.xs) {
                HStack(spacing: Glass3DTokens.Space.s) {
                    SecureField(isSet ? "Saved \u{2014} paste a new one to replace it" : "Gemini API key (optional)", text: $draft)
                        .textFieldStyle(.roundedBorder).frame(width: 260)
                    Button("Save") { save() }.disabled(draft.trimmingCharacters(in: .whitespaces).isEmpty)
                }
                HStack(spacing: Glass3DTokens.Space.s) {
                    Button(testing ? "Testing\u{2026}" : "Test") { test() }.disabled(testing || (!isSet && draft.isEmpty))
                    if isSet { Button("Remove") { GeminiKey.set(nil); isSet = false; status = "Removed." } }
                }
                .buttonStyle(GlassButtonStyle(.secondary))
                if let status {
                    Text(status).cvFont(12).foregroundColor(.white.opacity(0.85))
                        .fixedSize(horizontal: false, vertical: true).frame(maxWidth: 380, alignment: .leading)
                }
                Text(GeminiSettingsText.note).cvFont(12).foregroundColor(Glass3DTokens.Grey.secondary)
                    .fixedSize(horizontal: false, vertical: true).frame(maxWidth: 380, alignment: .leading)
            }
        }
        .keepsWindowOpen(testing)
    }

    private func save() {
        GeminiKey.set(draft); draft = ""
        isSet = GeminiKey.isSet
        test()
    }

    private func test() {
        guard let key = draft.isEmpty ? GeminiKey.value : draft.trimmingCharacters(in: .whitespacesAndNewlines) else { return }
        testing = true; status = nil
        Task { @MainActor in
            let err = await GeminiClient.test(key: key)
            status = err ?? "The key works."
            testing = false
        }
    }
}

enum GeminiSettingsText {
    static let note = "Used only by Repair to add missing diacritics with AI. Without it, Cove uses its built-in word list. Get a key at aistudio.google.com."
}
