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
    @State private var testedAt: Date?

    var body: some View {
        Group { content }
            .onAppear { profile.refreshIfUnknown(emby) }   // role still unknown (failed read): ask again
    }

    @ViewBuilder private var content: some View {
        if profile.admin == true {
            FormCard(title: "Bazarr", status: status) {
                FormField(label: "Address") {
                    FormTextField(placeholder: "https://bazarr.example.com", text: $addressDraft) { addressError = conn.saveAddress(addressDraft) }
                }
                if let addressError { FormMessage(text: addressError, warning: true) }
                FormField(label: "API key") {
                    FormSecretField(saved: conn.hasKey, placeholder: "Bazarr's API key", draft: $keyDraft,
                                    canSave: BazarrAPI.normalizedAddress(addressDraft) != nil) { save() }
                }
                if !conn.configured, let s = conn.status { FormMessage(text: s) }
                FormButtonRow(note: conn.hasKey ? "Key sealed on this Mac" : nil) {
                    if conn.configured {
                        Button(testing ? "Testing\u{2026}" : "Test connection") {
                            if conn.saveAddress(addressDraft) != nil { return }
                            runTest()
                        }.disabled(testing)
                        Button("Disconnect") { conn.disconnect(); testedAt = nil }.buttonStyle(FormDangerButtonStyle())
                    }
                }
                FormHint("A title's \u{22EF} \u{2192} Subtitles (Bazarr)\u{2026} opens Bazarr for it \u{00B7} https needed outside your home network")
            }
            .settingsAnchor("bazarr")
            .keepsWindowOpen(testing || !keyDraft.isEmpty || addressDraft.trimmingCharacters(in: .whitespacesAndNewlines) != conn.address)
        }
    }

    /// "Connected · Bazarr 1.6.2 · tested 2 min ago" (the last test's answer) / "Not set up".
    private var status: FormStatus {
        guard conn.configured else { return .connected(false) }
        return FormStatus(on: true, text: FormKit.testedText(conn.status ?? "Connected", minutesAgo: FormKit.minutes(since: testedAt)))
    }

    private func runTest() {
        testing = true
        Task { await conn.test(); testing = false; testedAt = Date(); BazarrLive.shared.evaluate() }
    }

    /// Refused for a public plain-http address (the key would travel unencrypted): nothing is saved.
    private func save() {
        addressError = conn.saveAddress(addressDraft)
        if addressError != nil { return }
        conn.setKey(keyDraft); keyDraft = ""
        addressDraft = conn.address
        runTest()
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

/// Settings → Subtitles → Repair (admins): the optional Gemini key used by subtitle Repair (a form card).
struct GeminiRepairSection: View {
    @ObservedObject private var profile = ProfileModel.shared
    @EnvironmentObject private var emby: Emby
    @State private var draft = ""

    var body: some View {
        Group {
            if profile.admin == true {
                GeminiKeyRow(draft: $draft)
                    .settingsAnchor("gemini")
                    .keepsWindowOpen(!draft.isEmpty)
            }
        }
        .onAppear { profile.refreshIfUnknown(emby) }
    }
}

/// "Gemini API key (optional)": only Subtitle Repair uses it (missing Romanian diacritics with AI). Sealed on
/// this Mac (GeminiKey), never in a settings file (InternalPrefs.secretKeys), never logged; Test asks Google's
/// models list with the key in the x-goog-api-key header. Drawn as the Repair form card.
struct GeminiKeyRow: View {
    @Binding var draft: String
    @State private var isSet = GeminiKey.isSet
    @State private var status: String?
    @State private var testing = false
    @State private var testedAt: Date?
    @State private var works = false

    private var header: FormStatus {
        guard isSet else { return FormStatus(on: false, text: "No key \u{00B7} word list") }
        return FormStatus(on: true, text: FormKit.testedText(works ? "Key works" : "Key saved", minutesAgo: FormKit.minutes(since: testedAt)))
    }

    var body: some View {
        FormCard(title: "Repair", status: header) {
            FormField(label: "Gemini key") {
                FormSecretField(saved: isSet, placeholder: "Gemini API key (optional)", draft: $draft) { save() }
            }
            if let status { FormMessage(text: status) }
            FormButtonRow(note: isSet ? "Key sealed on this Mac" : nil) {
                Button(testing ? "Testing\u{2026}" : "Test connection") { test() }.disabled(testing || (!isSet && draft.isEmpty))
                if isSet {
                    Button("Remove") { GeminiKey.set(nil); isSet = false; works = false; testedAt = nil; status = "Removed." }
                        .buttonStyle(FormDangerButtonStyle())
                }
            }
            FormHint(GeminiSettingsText.note)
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
            works = err == nil
            testedAt = Date()
            testing = false
        }
    }
}

enum GeminiSettingsText {
    static let note = "Used by Repair to add missing diacritics, and by Create subtitles to translate. Without it, Repair uses the built-in word list and Create can't translate. Get a key at aistudio.google.com."
}
