import SwiftUI
import AppKit
import UniformTypeIdentifiers

/// Activity → History: search field + dropdown pills (User, Type, Play method, Device/app, Period) + Export CSV….
/// One row when it fits, else search + export on top and the pills below.
struct HistoryFilterBar: View {
    @EnvironmentObject var emby: Emby
    @ObservedObject var hist: StatsHistoryModel
    let serverName: String

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: Glass3DTokens.Space.m) {
                search
                HistoryFilterPills(hist: hist)
                Spacer(minLength: 0)
                exportPill
            }
            VStack(alignment: .leading, spacing: Glass3DTokens.Space.m) {
                HStack(spacing: Glass3DTokens.Space.m) { search; Spacer(minLength: 0); exportPill }
                HistoryFilterPills(hist: hist)
            }
            VStack(alignment: .leading, spacing: Glass3DTokens.Space.m) {
                HStack(spacing: Glass3DTokens.Space.m) { search; Spacer(minLength: 0); exportPill }
                ScrollView(.horizontal, showsIndicators: false) { HistoryFilterPills(hist: hist) }
            }
        }
    }

    private var search: some View {
        ServerSearchField(placeholder: "Search titles", text: $hist.filter.query).frame(width: 220)
    }

    private var exportPill: some View {
        Button { export() } label: {
            HStack(spacing: Glass3DTokens.Space.s) {
                Image(systemName: "square.and.arrow.up").cvFont(12, weight: .semibold)
                Text("Export CSV\u{2026}").cvFont(13, weight: .semibold).lineLimit(1)
            }
            .padding(.horizontal, Glass3DTokens.Space.m).frame(height: 36)
            .modifier(ClassicClearGlass(shape: Capsule()))
            .contentShape(Capsule())
        }
        .buttonStyle(.plainHand).fixedSize()
        .disabled(hist.filtered.isEmpty)
        .helpLabel("Save the plays shown as a CSV file (one row per play)")
    }

    private func export() {
        let rows = hist.filtered
        guard !rows.isEmpty else { return }
        let panel = NSSavePanel()
        panel.title = "Export History"
        panel.nameFieldStringValue = HistoryCSV.fileName(server: serverName)
        panel.allowedContentTypes = [.commaSeparatedText]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try HistoryCSV.data(rows).write(to: url, options: .atomic)
            emby.toast = Emby.Toast(text: HistoryCSV.toastText(rows.count), icon: "square.and.arrow.up")
        } catch {
            emby.toast = Emby.Toast(text: "Couldn't save the CSV file", icon: "exclamationmark.triangle")
        }
    }
}

/// The five dropdown pills (CleanupMenu, as Cleanup and Insights).
private struct HistoryFilterPills: View {
    @ObservedObject var hist: StatsHistoryModel

    var body: some View {
        let f = hist.filter
        HStack(spacing: Glass3DTokens.Space.m) {
            CleanupMenu(symbol: "person.2", value: f.user.isEmpty ? "All users" : (hist.userName(f.user) ?? "User"),
                        options: [("", "All users")] + hist.users.map { ($0.id, $0.name) },
                        selected: f.user, help: "User") { hist.filter.user = $0 }
            CleanupMenu(symbol: "film.stack", value: f.kind.title,
                        options: HistoryFilter.Kind.allCases.map { ($0, $0.title) },
                        selected: f.kind, help: "Movies or episodes") { hist.filter.kind = $0 }
            CleanupMenu(symbol: "dot.radiowaves.left.and.right", value: f.method.title,
                        options: HistoryFilter.Method.allCases.map { ($0, $0.title) },
                        selected: f.method, help: "Play method") { hist.filter.method = $0 }
            CleanupMenu(symbol: "laptopcomputer", value: f.device.isEmpty ? "All devices" : f.device,
                        options: [("", "All devices")] + deviceOptions.map { ($0, $0) },
                        selected: f.device, help: "Device and app") { hist.filter.device = $0 }
            CleanupMenu(symbol: "calendar", value: f.range.label,
                        options: HistoryFilter.periods.map { ($0.rawValue, $0.label) },
                        selected: f.period, help: "Period") { hist.filter.period = $0 }
        }
    }

    /// The devices seen, plus the remembered one while it isn't among them.
    private var deviceOptions: [String] {
        let d = hist.devices
        return hist.filter.device.isEmpty || d.contains(hist.filter.device) ? d : d + [hist.filter.device]
    }
}

/// Nothing left after the filters.
struct HistoryNoMatch: View {
    let clear: () -> Void
    var body: some View {
        VStack(spacing: Glass3DTokens.Space.m) {
            Image(systemName: "line.3.horizontal.decrease.circle").cvFont(28).foregroundColor(Glass3DTokens.Grey.secondary)
            Text("No plays match").cvFont(Glass3DTokens.Text.cardTitle, weight: .bold).modifier(Glass3DReadableText())
            Text("Try other words or fewer filters.").cvFont(Glass3DTokens.Text.meta + 1).foregroundColor(Glass3DTokens.Grey.secondary)
            Button(action: clear) {
                Text("Clear filters").cvFont(Glass3DTokens.Text.meta + 1, weight: .semibold)
                    .padding(.horizontal, Glass3DTokens.Space.xl).frame(height: 32).classicGlassPill(iconOnly: false)
            }
            .buttonStyle(.plainHand)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, Glass3DTokens.Space.xl)
        .statsCard()
    }
}
