import SwiftUI

/// Items without poster / backdrop in one library: every movie, show and collection is paged through (neither
/// server can filter on a missing image) and the ones without it are listed, each with Edit images, Refresh
/// metadata and Identify, plus "Refresh all" (two at a time, with progress).
struct ItemMissingView: View {
    let kind: ItemAdminAPI.Missing
    let lib: LibPref
    @EnvironmentObject var emby: Emby
    @AppStorage("accent") private var accentName = "red"
    @State private var rows: [ItemAdminAPI.MissingRow] = []
    @State private var scanned = 0
    @State private var total: Int?
    @State private var scanning = true
    @State private var error = ""
    @State private var refreshing = false
    @State private var done = 0
    @State private var fixed: Set<String> = []

    var body: some View {
        VStack(alignment: .leading, spacing: Glass3DTokens.Space.m) {
            ItemAdminHeader(title: kind.title, subtitle: lib.title)
            HStack {
                Text(status).cvFont(12).foregroundColor(.white.opacity(0.7))
                if scanning || refreshing { Spinner().controlSize(.small) }
                Spacer()
                Button(refreshing ? "Refreshing \(done) of \(rows.count)…" : "Refresh all missing") { refreshAll() }
                    .buttonStyle(AboutButton(primary: true, accentName: accentName))
                    .disabled(rows.isEmpty || scanning || refreshing).opacity(rows.isEmpty || scanning ? 0.5 : 1)
            }
            if !error.isEmpty { Text(error).cvFont(11).foregroundColor(Glass3DTokens.Status.warning) }
            ScrollView {
                LazyVStack(spacing: Glass3DTokens.Space.s) { ForEach(rows) { row($0) } }.padding(.bottom, Glass3DTokens.Space.m)
            }.classicScrollBars()
        }
        .padding(.horizontal, 24).padding(.bottom, Glass3DTokens.Space.xxl)
        .foregroundColor(.white)
        .task { await scan() }
        .keepsWindowOpen(refreshing)
    }

    var status: String {
        if scanning { return "Checking \(scanned)\(total.map { " of \($0)" } ?? "") items…" }
        return rows.isEmpty ? "Every item has a \(kind == .poster ? "poster" : "backdrop")." : "\(rows.count) items"
    }

    func scan() async {
        scanning = true; rows = []; scanned = 0
        var start = 0
        let limit = 300
        while !Task.isCancelled {
            var page: (rows: [ItemAdminAPI.MissingRow], pageCount: Int, total: Int?) = ([], 0, nil)
            let err = await ItemAdminService.send(ItemAdminAPI.missingPage(userId: emby.userId, libraryId: lib.id, start: start, limit: limit),
                                                  emby: emby, action: "read the library", timeout: 60) { page = ItemAdminAPI.decodeMissing($0, kind) }
            if let err { error = err; break }
            rows += page.rows
            scanned += page.pageCount
            total = page.total ?? total
            start += page.pageCount
            if page.pageCount < limit || (total.map { start >= $0 } ?? false) { break }
        }
        scanning = false
    }

    func item(_ r: ItemAdminAPI.MissingRow) -> Item? {
        let o: [String: Any] = ["Id": r.id, "Name": r.name, "Type": r.type as Any, "ProductionYear": r.year as Any]
        guard let d = try? JSONSerialization.data(withJSONObject: o.compactMapValues { $0 is NSNull ? nil : $0 }) else { return nil }
        return try? JSONDecoder().decode(Item.self, from: d)
    }

    func row(_ r: ItemAdminAPI.MissingRow) -> some View {
        HStack(spacing: Glass3DTokens.Space.m) {
            ItemAdminThumb(url: nil, placeholder: r.type == "Series" ? "tv" : "film").frame(width: 46, height: 69)
            VStack(alignment: .leading, spacing: Glass3DTokens.Space.xs) {
                HStack(spacing: Glass3DTokens.Space.s) {
                    Text(r.name + (r.year.map { " (\($0))" } ?? "")).cvFont(13, weight: .semibold).lineLimit(1)
                    if fixed.contains(r.id) { Image(systemName: "checkmark.circle.fill").cvFont(12).foregroundColor(Glass3DTokens.Status.success) }
                }
                if let p = r.path { Text(p).cvFont(10).foregroundColor(.white.opacity(0.5)).lineLimit(1).truncationMode(.middle) }
            }
            Spacer(minLength: 8)
            if let it = item(r) {
                Button("Edit metadata") { MetadataEditorWindow.open(r.id, name: r.name, emby: emby) }
                    .buttonStyle(AboutButton(accentName: accentName))
                Button("Edit images") { ItemAdminWindows.images(it, emby: emby) }.buttonStyle(AboutButton(accentName: accentName))
                Button("Refresh") { ItemAdminWindows.refresh(it, emby: emby) }.buttonStyle(AboutButton(accentName: accentName))
                if ItemAdminAPI.searchKind(r.type) != nil {
                    Button("Identify") { ItemAdminWindows.identify(it, emby: emby) }.buttonStyle(AboutButton(accentName: accentName))
                }
            }
        }
        .itemAdminCard()
    }

    /// One row of `refreshAll`: search for missing metadata, then whether the picture is there now.
    /// (A main-actor function rather than a `@MainActor in` closure, which the region checker can't follow.)
    @MainActor static func refreshOne(_ id: String, _ name: String, _ k: ItemAdminAPI.Missing, _ emby: Emby) async -> (String, Bool) {
        _ = await ItemAdminService.refresh(id, name: name, mode: .missing, replaceImages: false,
                                           emby: emby, toast: false)
        let rec = await ItemAdminService.record(id, emby: emby)
        return (id, rec.map { !ItemAdminAPI.isMissing($0, k) } ?? false)
    }

    /// "Search for missing metadata" on every listed item, two at a time; rows that got the picture get a ✓.
    func refreshAll() {
        refreshing = true; done = 0
        let list = rows
        let k = kind
        let emby = self.emby
        Task { @MainActor in
            var i = 0
            while i < list.count {
                let batch = Array(list[i..<min(i + 2, list.count)])
                await withTaskGroup(of: (String, Bool).self) { g in
                    for r in batch {
                        let id = r.id, name = r.name
                        g.addTask { await Self.refreshOne(id, name, k, emby) }
                    }
                    for await (id, ok) in g { done += 1; if ok { fixed.insert(id) } }
                }
                i += 2
            }
            refreshing = false
            emby.toast = Emby.Toast(text: "\(fixed.count) of \(list.count) now have a \(k == .poster ? "poster" : "backdrop")",
                                    icon: "checkmark.circle.fill")
        }
    }
}
