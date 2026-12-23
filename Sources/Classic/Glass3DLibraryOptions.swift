import SwiftUI

// Manage server → Libraries → Options…: downloader order per content type + common options (rules in
// Sources/Admin/LibraryOptionsEdit.swift). A fixed-size glass window through ItemAdminWindows (sizingOptions = []).

enum LibraryOptionsWindow {
    @MainActor static func open(_ lib: AdminLibrary, kind: ServerAdminKind, emby: Emby, onSaved: @escaping () -> Void = {}) {
        let id = "admin-libopts-" + lib.id
        ItemAdminWindows.show(id, title: "Library Options", size: NSSize(width: 700, height: 720), emby: emby,
                              LibraryOptionsView(lib: lib, kind: kind, close: { ItemAdminWindows.close(id) }, onSaved: onSaved))
    }
}

@MainActor
final class LibraryOptionsModel: ObservableObject {
    @Published var loaded = false
    @Published var error: String?
    @Published var baseline: [TypeFetchers] = []
    @Published var edited: [TypeFetchers] = []
    @Published var bools: [String: Bool] = [:]
    @Published var strings: [String: String] = [:]
    @Published var languages: [(String, String)] = []
    @Published var countries: [(String, String)] = []
    var original: [String: Any] = [:]
    var saveId = ""

    func load(_ lib: AdminLibrary, kind: ServerAdminKind, emby: Emby) async {
        let (d, st) = await emby.adminCall("GET", LibraryOptionsEdit.listPath(kind))
        guard st == 200, let d, let o = LibraryOptionsEdit.options(from: d, itemId: lib.itemId, name: lib.name, kind: kind) else {
            error = AdminMessage.text(status: st == 200 ? 500 : st, action: "read the library options")
            loaded = true
            return
        }
        original = o.options; saveId = o.id
        let (ad, ast) = await emby.adminCall("GET", LibraryOptionsEdit.availablePath(lib.collectionType))
        let avail = (ast == 200 ? ad : nil).map(LibraryOptionsEdit.decodeAvailable) ?? []
        baseline = LibraryOptionsEdit.lists(options: original, available: avail)
        edited = baseline
        bools = LibraryOptionsEdit.bools(original)
        strings = LibraryOptionsEdit.strings(original)
        if strings[LibraryOptionsEdit.languageKey] != nil {
            let (cd, _) = await emby.adminCall("GET", "/Localization/Cultures")
            languages = LibraryOptionsEdit.decodeChoices(cd, codeKey: "TwoLetterISOLanguageName", current: strings[LibraryOptionsEdit.languageKey])
        }
        if strings[LibraryOptionsEdit.countryKey] != nil {
            let (cd, _) = await emby.adminCall("GET", "/Localization/Countries")
            countries = LibraryOptionsEdit.decodeChoices(cd, codeKey: "TwoLetterISORegionName", current: strings[LibraryOptionsEdit.countryKey])
        }
        if avail.isEmpty && ast != 200 { error = AdminMessage.text(status: ast, action: "read the available downloaders") }
        loaded = true
    }

    var summary: [String] {
        LibraryOptionsEdit.summary(original: original, baseline: baseline, edited: edited, bools: bools, strings: strings)
    }

    /// nil = saved (the new options become the baseline).
    func save(emby: Emby) async -> String? {
        let full = LibraryOptionsEdit.apply(original: original, baseline: baseline, edited: edited, bools: bools, strings: strings)
        let r = LibraryOptionsEdit.save(id: saveId, options: full)
        let (_, st) = await emby.adminCall(r.method, r.path, body: r.body)
        if let m = AdminMessage.text(status: st, action: "save the library options") { return m }
        original = full; baseline = edited
        return nil
    }
}

struct LibraryOptionsView: View {
    let lib: AdminLibrary
    let kind: ServerAdminKind
    let close: () -> Void
    var onSaved: () -> Void = {}
    @EnvironmentObject var emby: Emby
    @AppStorage("accent") private var accentName = "red"
    @StateObject private var model = LibraryOptionsModel()
    @ObservedObject private var ratings = LibraryRatingsRun.shared
    @State private var confirming = false
    @State private var busy = false
    @State private var saveError = ""
    @State private var savedMovieOrder = false
    @State private var savedNote = ""

    var body: some View {
        VStack(alignment: .leading, spacing: Glass3DTokens.Space.m) {
            ItemAdminHeader(title: "Library Options", subtitle: lib.name + " · " + lib.typeTitle)
            if !model.loaded {
                SkeletonShimmer(rows: 5).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top).skeletonCrossfade()
            } else if model.baseline.isEmpty && model.bools.isEmpty && model.strings.isEmpty {
                ServerAdminNotice(icon: "exclamationmark.triangle", text: model.error ?? "This library has no options Cove can edit.")
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: Glass3DTokens.Space.m) {
                        if !model.bools.isEmpty || !model.strings.isEmpty { common }
                        ForEach(model.edited.indices, id: \.self) { i in typeCard(i) }
                    }.padding(.bottom, Glass3DTokens.Space.s)
                }.scrollIndicators(.never)
            }
            footer
        }
        .padding(.horizontal, Glass3DTokens.Space.xl).padding(.bottom, Glass3DTokens.Space.xl)
        .foregroundColor(.white)
        .dropdownLayer()
        .keepsWindowOpen(busy || !model.summary.isEmpty)
        .task { await model.load(lib, kind: kind, emby: emby) }
    }

    // MARK: Common options

    var common: some View {
        VStack(alignment: .leading, spacing: Glass3DTokens.Space.s) {
            Text("Options").cvFont(14, weight: .bold)
            ForEach(LibraryOptionsEdit.shownToggles(model.original), id: \.key) { t in
                Toggle(isOn: Binding(get: { model.bools[t.key] ?? false }, set: { model.bools[t.key] = $0; confirming = false })) {
                    Text(t.title).cvFont(13)
                }.toggleStyle(.switch).controlSize(.small)
            }
            if model.strings[LibraryOptionsEdit.languageKey] != nil, !model.languages.isEmpty {
                pill(LibraryOptionsEdit.languageKey, model.languages)
            }
            if model.strings[LibraryOptionsEdit.countryKey] != nil, !model.countries.isEmpty {
                pill(LibraryOptionsEdit.countryKey, model.countries)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .itemAdminCard()
    }

    func pill(_ key: String, _ options: [(String, String)]) -> some View {
        HStack {
            Text(LibraryOptionsEdit.title(forKey: key)).cvFont(13)
            Spacer()
            GlassPicker(selection: Binding(get: { model.strings[key] ?? "" }, set: { model.strings[key] = $0; confirming = false }),
                        options: options)
        }
    }

    // MARK: Downloader lists

    func typeCard(_ i: Int) -> some View {
        let t = model.edited[i]
        return VStack(alignment: .leading, spacing: Glass3DTokens.Space.s) {
            Text(LibraryOptionsEdit.typeTitle(t.type)).cvFont(14, weight: .bold)
            HStack(alignment: .top, spacing: Glass3DTokens.Space.l) {
                if !t.metadata.isEmpty {
                    list("Metadata downloaders", t.metadata) { model.edited[i].metadata = $0; confirming = false }
                }
                if !t.images.isEmpty {
                    list("Image downloaders", t.images) { model.edited[i].images = $0; confirming = false }
                }
            }
            Text(LibraryOptionsEdit.note).cvFont(11).foregroundColor(Glass3DTokens.Grey.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .itemAdminCard()
    }

    func list(_ title: String, _ rows: [FetcherRow], set: @escaping ([FetcherRow]) -> Void) -> some View {
        VStack(alignment: .leading, spacing: Glass3DTokens.Space.xs) {
            Text(title).cvFont(12, weight: .semibold).foregroundColor(Glass3DTokens.Grey.primary)
            ForEach(Array(rows.enumerated()), id: \.element.id) { idx, r in
                HStack(spacing: Glass3DTokens.Space.s) {
                    Toggle(isOn: Binding(get: { r.enabled }, set: { _ in set(LibraryOptionsEdit.toggled(rows, name: r.name)) })) {
                        Text(r.name).cvFont(12).lineLimit(1).truncationMode(.tail)
                            .foregroundColor(r.enabled ? .white : Glass3DTokens.Grey.secondary)
                    }.toggleStyle(.checkbox)
                    Spacer(minLength: 0)
                    Button { set(LibraryOptionsEdit.move(rows, index: idx, by: -1)) } label: { Image(systemName: "chevron.up").cvFont(10, weight: .bold) }
                        .buttonStyle(HoverButton(backing: true)).disabled(idx == 0).help("Move up")
                    Button { set(LibraryOptionsEdit.move(rows, index: idx, by: 1)) } label: { Image(systemName: "chevron.down").cvFont(10, weight: .bold) }
                        .buttonStyle(HoverButton(backing: true)).disabled(idx == rows.count - 1).help("Move down")
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
    }

    // MARK: Footer

    var footer: some View {
        VStack(alignment: .leading, spacing: Glass3DTokens.Space.s) {
            if confirming {
                let lines = model.summary
                VStack(alignment: .leading, spacing: Glass3DTokens.Space.xs) {
                    Text("Save these changes?").cvFont(12, weight: .semibold)
                    ForEach(lines, id: \.self) { Text($0).cvFont(11).foregroundColor(Glass3DTokens.Grey.primary).lineLimit(2) }
                }
                .frame(maxWidth: .infinity, alignment: .leading).itemAdminCard()
            }
            if savedMovieOrder { ratingsOffer }
            if !saveError.isEmpty {
                Text(saveError).cvFont(12).foregroundColor(Glass3DTokens.Status.warning).fixedSize(horizontal: false, vertical: true)
            } else if !savedNote.isEmpty {
                Text(savedNote).cvFont(12).foregroundColor(Glass3DTokens.Grey.primary)
            }
            HStack {
                if busy { Spinner().controlSize(.small) }
                Spacer()
                Button(model.summary.isEmpty ? "Close" : "Cancel") { close() }
                    .buttonStyle(AboutButton(accentName: accentName)).keyboardShortcut(.cancelAction)
                Button(confirming ? "Save changes" : "Save…") { save() }
                    .buttonStyle(AboutButton(primary: true, accentName: accentName)).keyboardShortcut(.defaultAction)
                    .disabled(busy || !model.loaded || model.summary.isEmpty)
            }.focusEffectDisabled()
        }
    }

    var ratingsOffer: some View {
        HStack(spacing: Glass3DTokens.Space.m) {
            Image(systemName: "star.circle").cvFont(18).foregroundStyle(.tint)
            VStack(alignment: .leading, spacing: 2) {
                if ratings.libraryId == lib.itemId {
                    Text("Refreshing ratings… \(ratings.done) of \(ratings.total)").cvFont(12, weight: .semibold)
                    ServerProgressBar(percent: ratings.total > 0 ? Double(ratings.done) * 100 / Double(ratings.total) : 0).frame(maxWidth: 240)
                } else {
                    Text("Refresh the movie ratings with the new order?").cvFont(12, weight: .semibold)
                    Text("Only ratings change; descriptions and everything else stay. Runs in the background, 3 at a time.")
                        .cvFont(11).foregroundColor(Glass3DTokens.Grey.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer()
            if ratings.libraryId == lib.itemId {
                Button("Stop") { ratings.stop() }.buttonStyle(AboutButton(accentName: accentName))
            } else {
                Button("Refresh ratings now") { ratings.start(libraryId: lib.itemId, name: lib.name, emby: emby) }
                    .buttonStyle(AboutButton(accentName: accentName)).disabled(ratings.running)
            }
        }
        .itemAdminCard()
    }

    func save() {
        if !confirming { confirming = true; saveError = ""; savedNote = ""; return }
        let movieOrder = LibraryOptionsEdit.metadataChanged("Movie", baseline: model.baseline, edited: model.edited)
        busy = true; saveError = ""
        Task {
            let e = await model.save(emby: emby)
            busy = false
            if let e { saveError = e; return }
            confirming = false
            savedNote = "Saved. New downloads use these options."
            if movieOrder { savedMovieOrder = true }
            onSaved()
        }
    }
}
