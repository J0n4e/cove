import SwiftUI

// Saved views UI: the "Save as view…" / "Edit…" glass window (name, icon, Only on this server), Rename…, Delete
// (confirm), the right-click menu of a view's tab, and the Custom… window of the "Added in the last N days" filter.
// The model and the pure rules are in Sources/Shared/SavedViews.swift and AddedWithin.swift.

@MainActor
enum SavedViewWindows {
    static let editorID = "savedViewEditor"
    static let daysID = "addedDaysCustom"
    static let editorSize = NSSize(width: 420, height: 400)
    static let renameSize = NSSize(width: 360, height: 190)
    static let daysSize = NSSize(width: 320, height: 200)

    /// Library ⋮ → Save as view…: the page's current filters, sort and layout under a new name.
    static func create(lib: LibPref, filters: LibraryFilters, server: String, opened: @escaping (SavedView) -> Void) {
        let draft = SavedView(name: lib.title, icon: SavedViewIcons.fallback, libraryType: lib.kind, libraryName: lib.name,
                              filters: filters, onlyServer: nil)
        CoveWindows.show(editorID, title: "Save as View", size: editorSize,
                         SavedViewEditor(draft: draft, server: server, isNew: true) { v in
            CoveWindows.close(editorID)
            guard let v else { return }
            opened(SavedViewStore.shared.add(v))
        })
    }

    /// Right-click → Edit…: name, icon and Only on this server.
    static func edit(_ v: SavedView, server: String) {
        CoveWindows.show(editorID, title: "Edit View", size: editorSize,
                         SavedViewEditor(draft: v, server: server, isNew: false) { n in
            CoveWindows.close(editorID)
            if let n { SavedViewStore.shared.update(n) }
        })
    }

    /// Right-click → Rename….
    static func rename(_ v: SavedView) {
        CoveWindows.show(editorID, title: "Rename View", size: renameSize, SavedViewRename(view: v) { name in
            CoveWindows.close(editorID)
            guard let name else { return }
            var n = v; n.name = name
            SavedViewStore.shared.update(n)
        })
    }

    /// Right-click → Delete (asks first).
    static func delete(_ v: SavedView) {
        Task {
            let yes = await GlassMessage.confirm("Delete \u{201C}\(v.name)\u{201D}?",
                                                 "The view's tab goes away. Your library and its items are not affected.",
                                                 confirm: "Delete")
            if yes {
                if SavedViewNav.viewId(ClassicNavState.shared.sel) == v.id { ClassicNavState.shared.sel = "home" }
                SavedViewStore.shared.delete(v.id)
            }
        }
    }

    /// Filter → Added → Custom…: 1–365 days.
    static func customDays(current: Int, apply: @escaping (Int) -> Void) {
        CoveWindows.show(daysID, title: "Added in the Last…", size: daysSize, AddedDaysCustomView(days: current > 0 ? current : 30) { d in
            CoveWindows.close(daysID)
            if let d { apply(d) }
        })
    }
}

/// Name, icon (16 choices) and Only on this server; Save / Cancel.
struct SavedViewEditor: View {
    @State var draft: SavedView
    let server: String
    let isNew: Bool
    let done: (SavedView?) -> Void
    @State private var onlyHere = false
    @AppStorage("accent") private var accentName = "red"
    private let columns = Array(repeating: GridItem(.fixed(40), spacing: Glass3DTokens.Space.s), count: 8)

    var trimmed: String { draft.name.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        VStack(alignment: .leading, spacing: Glass3DTokens.Space.l) {
            Text(isNew ? "Save as view" : "Edit view").coveFont(size: 15, weight: .bold).glassReadable()
            VStack(alignment: .leading, spacing: Glass3DTokens.Space.s) {
                Text("Name").cvFont(Glass3DTokens.Text.meta, weight: .medium).foregroundColor(Glass3DTokens.Grey.secondary)
                SavedViewNameField(text: $draft.name, submit: save)
            }
            VStack(alignment: .leading, spacing: Glass3DTokens.Space.s) {
                Text("Icon").cvFont(Glass3DTokens.Text.meta, weight: .medium).foregroundColor(Glass3DTokens.Grey.secondary)
                LazyVGrid(columns: columns, alignment: .leading, spacing: Glass3DTokens.Space.s) {
                    ForEach(SavedViewIcons.all, id: \.self) { s in
                        let on = draft.icon == s
                        Button { draft.icon = s } label: {
                            Image(systemName: s).cvFont(15, weight: .semibold)
                                .foregroundStyle(on ? Theme.accent(accentName) : Color.white)
                                .frame(width: 36, height: 36)
                                .classicSelectedPill(on)
                                .contentShape(Capsule())
                        }
                        .buttonStyle(HoverButton(backing: true))
                        .helpLabel(s)
                    }
                }
            }
            Toggle(isOn: $onlyHere) { Text("Only on this server").cvFont(12) }.toggleStyle(.checkbox)
                .helpLabel("Show this view only while you're connected to this server")
            Text("Uses \(draft.libraryName)'s current filters, sort and layout.")
                .cvFont(Glass3DTokens.Text.meta).foregroundColor(Glass3DTokens.Grey.secondary)
            Spacer(minLength: 0)
            HStack(spacing: Glass3DTokens.Space.m) {
                Spacer()
                Button { done(nil) } label: { Text("Cancel").frame(minWidth: 80) }
                    .buttonStyle(AboutButton(accentName: accentName))
                    .keyboardShortcut(.cancelAction)
                Button(action: save) { Text("Save").frame(minWidth: 80) }
                    .buttonStyle(AboutButton(primary: true, accentName: accentName))
                    .keyboardShortcut(.defaultAction)
                    .disabled(trimmed.isEmpty)
            }
            .focusEffectDisabled()
        }
        .padding(.horizontal, Glass3DTokens.Space.xxl).padding(.bottom, Glass3DTokens.Space.xxl).padding(.top, Glass3DTokens.Space.s)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .onAppear { onlyHere = draft.onlyServer != nil }
        .onExitCommand { done(nil) }
    }

    func save() {
        guard !trimmed.isEmpty else { return }
        var v = draft
        v.name = trimmed
        v.onlyServer = onlyHere ? (draft.onlyServer ?? server) : nil
        done(v)
    }
}

/// Rename…: the name field only.
struct SavedViewRename: View {
    let view: SavedView
    let done: (String?) -> Void
    @State private var name = ""
    @AppStorage("accent") private var accentName = "red"
    var trimmed: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }
    var body: some View {
        VStack(alignment: .leading, spacing: Glass3DTokens.Space.l) {
            Text("Rename view").coveFont(size: 15, weight: .bold).glassReadable()
            SavedViewNameField(text: $name) { if !trimmed.isEmpty { done(trimmed) } }
            Spacer(minLength: 0)
            HStack(spacing: Glass3DTokens.Space.m) {
                Spacer()
                Button { done(nil) } label: { Text("Cancel").frame(minWidth: 80) }
                    .buttonStyle(AboutButton(accentName: accentName)).keyboardShortcut(.cancelAction)
                Button { done(trimmed) } label: { Text("Rename").frame(minWidth: 80) }
                    .buttonStyle(AboutButton(primary: true, accentName: accentName)).keyboardShortcut(.defaultAction)
                    .disabled(trimmed.isEmpty)
            }
            .focusEffectDisabled()
        }
        .padding(.horizontal, Glass3DTokens.Space.xxl).padding(.bottom, Glass3DTokens.Space.xxl).padding(.top, Glass3DTokens.Space.s)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .onAppear { name = view.name }
        .onExitCommand { done(nil) }
    }
}

/// A one-line text field on a dark glass capsule (as the library's Find field).
struct SavedViewNameField: View {
    @Binding var text: String
    let submit: () -> Void
    @FocusState private var focused: Bool
    var body: some View {
        TextField("View name", text: $text)
            .textFieldStyle(.plain).cvFont(13).foregroundColor(.white)
            .focused($focused)
            .onSubmit(submit)
            .padding(.horizontal, Glass3DTokens.Space.l)
            .frame(height: 36)
            .background(Capsule().fill(Color.black.opacity(0.3)))
            .background(ClassicGlassBacking(shape: Capsule()))
            .contentShape(Capsule())
            .onAppear { focused = true }
    }
}

/// Custom… number of days, 1–365, with − / + glass buttons.
struct AddedDaysCustomView: View {
    @State var days: Int
    let done: (Int?) -> Void
    @AppStorage("accent") private var accentName = "red"
    func step(_ d: Int) { days = min(AddedWithin.customRange.upperBound, max(AddedWithin.customRange.lowerBound, days + d)) }
    var body: some View {
        VStack(spacing: Glass3DTokens.Space.l) {
            Text("Added in the last").coveFont(size: 15, weight: .bold).glassReadable()
            HStack(spacing: Glass3DTokens.Space.m) {
                Button { step(-1) } label: { Image(systemName: "minus").frame(width: 28, height: 28) }
                    .buttonStyle(GlassButtonStyle(.icon)).disabled(days <= AddedWithin.customRange.lowerBound)
                    .helpLabel("One day less")
                Text(days == 1 ? "1 day" : "\(days) days").cvFont(15, weight: .semibold) { $0.monospacedDigit() }
                    .frame(minWidth: 90)
                Button { step(1) } label: { Image(systemName: "plus").frame(width: 28, height: 28) }
                    .buttonStyle(GlassButtonStyle(.icon)).disabled(days >= AddedWithin.customRange.upperBound)
                    .helpLabel("One day more")
            }
            Spacer(minLength: 0)
            HStack(spacing: Glass3DTokens.Space.m) {
                Button { done(nil) } label: { Text("Cancel").frame(maxWidth: .infinity) }
                    .buttonStyle(AboutButton(accentName: accentName)).keyboardShortcut(.cancelAction)
                Button { done(days) } label: { Text("Apply").frame(maxWidth: .infinity) }
                    .buttonStyle(AboutButton(primary: true, accentName: accentName)).keyboardShortcut(.defaultAction)
            }
            .focusEffectDisabled()
        }
        .padding(.horizontal, Glass3DTokens.Space.xxl).padding(.bottom, Glass3DTokens.Space.xxl).padding(.top, Glass3DTokens.Space.s)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onKeyPress(.upArrow) { step(1); return .handled }
        .onKeyPress(.downArrow) { step(-1); return .handled }
        .onExitCommand { done(nil) }
    }
}

/// Right-click on a view's tab (top bar and sidebar). Dragging tabs isn't possible in the bar, so views move with
/// Move Left / Move Right among the views next to the same library.
struct SavedViewContextMenu: View {
    let view: SavedView
    @EnvironmentObject var emby: Emby
    var body: some View {
        Button("Edit…") { SavedViewWindows.edit(view, server: emby.server) }
        Button("Rename…") { SavedViewWindows.rename(view) }
        Divider()
        Button("Move Left") { SavedViewStore.shared.move(view.id, by: -1, libs: emby.libs, server: emby.server) }
        Button("Move Right") { SavedViewStore.shared.move(view.id, by: 1, libs: emby.libs, server: emby.server) }
        Divider()
        Button("Delete…", role: .destructive) { SavedViewWindows.delete(view) }
    }
}

extension View {
    /// The view's right-click menu on its tab; `view` nil = no menu (libraries, Home…).
    @ViewBuilder func savedViewMenu(_ view: SavedView?) -> some View {
        if let view { contextMenu { SavedViewContextMenu(view: view) } } else { self }
    }
}
