import SwiftUI

/// Under a page whose numbers came from Cove Helper's Library Stats: "Calculated 5 minutes ago on the server"
/// (+ " · newer plays since" when the server says they're outdated) and, for admins, Refresh (the server computes
/// them again; the page reloads when it's done).
struct LibraryStatsCaption: View {
    @EnvironmentObject var emby: Emby
    @ObservedObject private var refresher = LibraryStatsRefresher.shared
    let source: LibraryStatsSource
    let isAdmin: Bool
    let onRefreshed: () -> Void

    var body: some View {
        HStack(spacing: Glass3DTokens.Space.s) {
            Image(systemName: "server.rack").cvFont(Glass3DTokens.Text.meta).foregroundColor(Glass3DTokens.Grey.tertiary)
            Text(source.caption()).cvFont(Glass3DTokens.Text.meta).foregroundColor(Glass3DTokens.Grey.secondary)
                .lineLimit(1)
            if isAdmin {
                if refresher.running {
                    Spinner().controlSize(.small)
                    Text("Computing on the server\u{2026}").cvFont(Glass3DTokens.Text.meta).foregroundColor(Glass3DTokens.Grey.tertiary)
                } else {
                    Button("Refresh") { refresh() }
                        .buttonStyle(AboutButton())
                        .helpLabel("Compute the statistics again on the server")
                }
            }
            Spacer(minLength: 0)
        }
    }

    private func refresh() {
        Task {
            let e = await refresher.refresh(isAdmin: isAdmin, call: { m, p in await emby.adminCall(m, p) })
            if let e { GlassMessage.show("Couldn't refresh the statistics", e) } else { onRefreshed() }
        }
    }
}
