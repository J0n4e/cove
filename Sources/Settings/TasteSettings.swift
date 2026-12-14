import SwiftUI

/// Settings → Home & Libraries → Home: "Recommendations from your taste" (Home's For you / Because you watched /
/// More with rows) and "Reset what Cove learned" for the signed-in server + user.
struct TasteSettingsRows: View {
    @EnvironmentObject var emby: Emby
    @AppStorage(TasteRows.enabledKey) private var tasteRecs = true
    @State private var confirmReset = false

    static let hint = "Learned on this Mac from your watching on this server; nothing leaves your Mac."

    var body: some View {
        PrefRow(label: "Recommendations", hint: Self.hint) {
            Toggle("Recommendations from your taste", isOn: $tasteRecs)
        }.settingsAnchor("tasteRecs")
        PrefRow(label: "What Cove learned", hint: "Starts again from your next plays") {
            Button("Reset what Cove learned…") { confirmReset = true }
                .disabled(emby.userId.isEmpty)
        }.settingsAnchor("tasteReset")
        .alert("Reset what Cove learned?", isPresented: $confirmReset) {
            Button("Reset", role: .destructive) { TasteHome.shared.reset(server: emby.server, userId: emby.userId) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Cove forgets the taste it learned for you on this server. Your plays and favourites on the server are not changed.")
        }
    }
}
