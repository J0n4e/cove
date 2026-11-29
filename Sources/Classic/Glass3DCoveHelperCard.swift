import AppKit
import SwiftUI

/// Manage server → Overview: whether the optional Cove Helper plugin is installed. Hidden on Jellyfin.
struct CoveHelperCard: View {
    @EnvironmentObject var emby: Emby
    @AppStorage("accent") private var accentName = "red"

    var body: some View {
        if !emby.isJellyfin {
            ServerAdminCard(title: "Cove Helper") {
                if let h = emby.coveHelper {
                    HStack(spacing: Glass3DTokens.Space.xs) {
                        Circle().fill(Glass3DTokens.Status.success).frame(width: 8, height: 8)
                        Text("Cove Helper" + (h.version.map { " " + $0 } ?? ""))
                            .cvFont(13, weight: .semibold).foregroundColor(.white)
                        Spacer(minLength: 0)
                        if h.canManage {
                            Button { ServerAdminNav.shared.tab = ServerAdmin.Tab.coveHelper.rawValue } label: {
                                Label("Manage", systemImage: "slider.horizontal.3")
                            }
                            .buttonStyle(AboutButton(accentName: accentName)).help("Open the Cove Helper tab")
                        }
                    }
                    Text(h.pauseKeeperLine).cvFont(13).foregroundColor(Glass3DTokens.Grey.primary)
                    if let c = h.countsLine { Text(c).cvFont(12).foregroundColor(Glass3DTokens.Grey.primary) }
                } else {
                    HStack(spacing: Glass3DTokens.Space.s) {
                        Text("Cove Helper is not installed on this server").cvFont(13).foregroundColor(Glass3DTokens.Grey.primary)
                        Spacer(minLength: 0)
                        Button("Learn more") { NSWorkspace.shared.open(CoveHelperInfo.learnMoreURL) }
                            .buttonStyle(AboutButton(accentName: accentName))
                    }
                }
            }
            .task { await emby.probeCoveHelper(force: true) }
        }
    }
}
