import SwiftUI

// Settings → Servers: This server (connected to, Sign Out), Saved servers (3 + Show all, Add Server), Sign-in
// security (Keychain switch, devices); Advanced: the live connection.

struct ServersTab: View {
    var body: some View {
        ServerSettings()
        SignInSecuritySection()     // Keychain storage + devices signed in (Glass3DSignInSecurity.swift)
        SettingsAdvanced(tab: .servers) {
            LiveConnectionCard()
        }
    }
}

/// This server and the saved servers.
struct ServerSettings: View {
    @EnvironmentObject var emby: Emby
    @State private var busy: String?
    @State private var showAll = false

    /// Switching or signing out closes Settings (its own window now, no longer a sheet).
    func dismiss() { SettingsWindow.close() }

    func connect(_ srv: SavedServer) {
        guard srv.token != nil else { emby.switchServer(); dismiss(); return }
        busy = srv.id
        Task {
            let result = await emby.resume(srv)
            busy = nil
            switch result {
            case .ok: dismiss()
            case .expired: emby.switchServer(); dismiss()    // the server list asks for the password again
            case .unreachable:
                // Stay on the current server instead of signing out of it
                GlassMessage.show("Couldn't reach \(srv.name)",
                                  "Check that the server is running and try again. You're still connected to \(emby.currentServerName).")
            }
        }
    }

    var body: some View {
        PrefSection(title: "This server", anchor: "currentServer") {
            PrefRow(label: emby.currentServerName,
                    hint: emby.currentServer?.user.isEmpty == false ? "\(emby.currentServer!.user) · \(emby.server)" : emby.server) {
                Button("Sign Out", role: .destructive) { emby.logout(); dismiss() }
            }
        }
        PrefSection(title: "Saved servers", anchor: "savedServers") {
            savedList
            HStack(spacing: Glass3DTokens.Space.m) {
                if emby.servers.count > 3 {
                    Button(showAll ? "Show fewer" : "Show all (\(emby.servers.count))") {
                        withAnimation(Glass3DTokens.Motion.standard) { showAll.toggle() }
                    }
                }
                Spacer(minLength: 0)
                Button("Add Server…") { emby.switchServer(); dismiss() }.settingsAnchor("addServer")
            }
            PrefNote("Click a name to rename it. Connect switches Cove to that server.")
        }
        .keepsWindowOpen(busy != nil)
    }

    private var shown: [SavedServer] { showAll ? emby.servers : Array(emby.servers.prefix(3)) }

    private var savedList: some View {
        VStack(alignment: .leading, spacing: 0) {
            if emby.servers.isEmpty { Text("No saved servers.").cvFont(13).foregroundColor(Glass3DTokens.Grey.secondary).padding(Glass3DTokens.Space.m) }
            ForEach(Array(shown.enumerated()), id: \.element.id) { i, srv in
                serverLine(srv).background(i % 2 == 0 ? Color.white.opacity(0.04) : Color.clear)
            }
        }
        .frame(maxWidth: .infinity)
        .background(RoundedRectangle(cornerRadius: Glass3DTokens.Radius.field).stroke(Color.white.opacity(0.1)))
        .clipShape(RoundedRectangle(cornerRadius: Glass3DTokens.Radius.field))
    }

    private func serverLine(_ srv: SavedServer) -> some View {
        let current = srv.id == emby.server.lowercased()
        return HStack(spacing: Glass3DTokens.Space.m) {
            Image(systemName: "server.rack").foregroundColor(Glass3DTokens.Grey.secondary).frame(width: 20)
            VStack(alignment: .leading, spacing: 2) {
                // Click the name to rename it (helps tell servers apart)
                TextField("Name", text: Binding(get: { srv.name }, set: { emby.renameServer(srv, $0) }))
                    .textFieldStyle(.plain).fontWeight(.semibold).frame(maxWidth: 220)
                HStack(spacing: Glass3DTokens.Space.xs) {
                    ConnectionBadge(address: srv.url)
                    Text((srv.user.isEmpty ? srv.url : "\(srv.user) · \(srv.url)") + " · " + emby.kindLabel(srv))
                        .foregroundColor(Glass3DTokens.Grey.secondary).lineLimit(1).truncationMode(.middle)
                }.coveFont(size: 10)
            }
            Spacer(minLength: 12)
            if current {
                Image(systemName: "checkmark.circle.fill").foregroundStyle(TintShapeStyle())
                    .tip("Connected")
            } else if busy == srv.id {
                Spinner().controlSize(.small)
            } else {
                Button("Connect") { connect(srv) }
                Button { emby.removeServer(srv) } label: { Image(systemName: "minus.circle") }
                    .buttonStyle(HoverButton(backing: true)).tip("Remove this server and its sign-in")
            }
        }
        .padding(.horizontal, Glass3DTokens.Space.m).padding(.vertical, Glass3DTokens.Space.s)
    }
}

/// Advanced: the live connection to the server.
private struct LiveConnectionCard: View {
    @AppStorage(SyncPlayService.liveSocketKey) private var liveSocket = true
    var body: some View {
        PrefSection(title: "Connection") {
            PrefRow(label: "Live connection", hint: "Off: Cove checks for new items every 10 minutes") {
                Toggle("Live connection to the server", isOn: $liveSocket)
            }.settingsAnchor("liveSocket")
        }
    }
}
