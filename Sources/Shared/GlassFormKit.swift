import SwiftUI

// The left-aligned form look for cards with address / key / account fields (Settings → Integrations, Servers,
// Subtitles → Repair, and the form cards in Manage server):
//   header   = small-caps title on the left, status (dot + text) on the right
//   rows     = a fixed label column (FormKit.labelWidth) + a field filling the rest of the width
//   key      = "•••• saved" with a trailing "Replace…" inside the field (click → SecureField + Save)
//   buttons  = ONE right-aligned row at the bottom ("Key sealed on this Mac" grey on its left)
//   hint     = grey text under a thin divider

enum FormKit {
    /// The label column of every form row.
    static let labelWidth = Glass3DTokens.Window.formLabel

    /// "Connected · tested 2 min ago" (minutes since the last test; nil = not tested in this session).
    nonisolated static func testedText(_ base: String, minutesAgo: Int?) -> String {
        guard let m = minutesAgo else { return base }
        if m < 1 { return base + " \u{00B7} tested just now" }
        return base + " \u{00B7} tested \(m) min ago"
    }

    nonisolated static func minutes(since d: Date?, now: Date = Date()) -> Int? {
        d.map { max(0, Int(now.timeIntervalSince($0) / 60)) }
    }
}

/// The card header's status: a green (on) or grey dot and a short text.
struct FormStatus: Equatable {
    var on: Bool
    var text: String
    /// on → "Connected", off → "Not set up".
    static func connected(_ on: Bool, detail: String? = nil) -> FormStatus {
        FormStatus(on: on, text: on ? (detail.map { "Connected \u{00B7} " + $0 } ?? "Connected") : "Not set up")
    }
}

/// A form card: small-caps title + status on the right, then the rows.
struct FormCard<C: View>: View {
    let title: String
    var status: FormStatus? = nil
    @ViewBuilder var content: C

    var body: some View {
        VStack(alignment: .leading, spacing: Glass3DTokens.Space.m) {
            HStack(spacing: Glass3DTokens.Space.s) {
                Text(title.uppercased()).kerning(0.8).coveFont(size: 11, weight: .bold).foregroundColor(.white)
                Spacer(minLength: Glass3DTokens.Space.m)
                if let status { FormStatusLabel(status: status) }
            }
            content
        }
        .buttonStyle(GlassButtonStyle(.secondary))
        .padding(.vertical, Glass3DTokens.Space.m).padding(.horizontal, Glass3DTokens.Space.l)
        .frame(maxWidth: .infinity, alignment: .leading)
        .elevation(2, radius: Glass3DTokens.Radius.panel)
        .padding(.vertical, Glass3DTokens.Space.s)
    }
}

struct FormStatusLabel: View {
    let status: FormStatus
    var body: some View {
        HStack(spacing: Glass3DTokens.Space.xs) {
            Circle().fill(status.on ? Glass3DTokens.Status.success : Glass3DTokens.Grey.tertiary).frame(width: 7, height: 7)
            Text(status.text).coveFont(size: 11)
                .foregroundColor(status.on ? Glass3DTokens.Status.success : Glass3DTokens.Grey.secondary)
                .lineLimit(1).truncationMode(.middle)
        }
    }
}

/// One form row: the label in the fixed left column, the control filling the rest.
struct FormField<C: View>: View {
    let label: String
    @ViewBuilder var control: C
    var body: some View {
        HStack(alignment: .center, spacing: Glass3DTokens.Space.m) {
            Text(label).foregroundColor(Glass3DTokens.Grey.primary).lineLimit(1)
                .frame(width: FormKit.labelWidth, alignment: .leading)
            control.frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

/// The dark rounded field chrome (full width) around any content.
struct FormBox<C: View>: View {
    @ViewBuilder var content: C
    var body: some View {
        HStack(spacing: Glass3DTokens.Space.s) { content }
            .padding(.horizontal, Glass3DTokens.Space.m).padding(.vertical, Glass3DTokens.Space.s)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: Glass3DTokens.Radius.field, style: .continuous).fill(Color.black.opacity(0.30)))
            .overlay(RoundedRectangle(cornerRadius: Glass3DTokens.Radius.field, style: .continuous)
                .stroke(Color.white.opacity(Glass3DTokens.Stroke.subtle)))
    }
}

/// A full-width text field in the form look.
struct FormTextField: View {
    let placeholder: String
    @Binding var text: String
    var onSubmit: () -> Void = {}
    var body: some View {
        FormBox { TextField(placeholder, text: $text).textFieldStyle(.plain).foregroundColor(.white).onSubmit(onSubmit) }
    }
}

/// A full-width secure field in the form look.
struct FormSecureField: View {
    let placeholder: String
    @Binding var text: String
    var onSubmit: () -> Void = {}
    var body: some View {
        FormBox { SecureField(placeholder, text: $text).textFieldStyle(.plain).foregroundColor(.white).onSubmit(onSubmit) }
    }
}

/// A plain line inside the field chrome with a trailing grey link ("Signed in with nexcrate" · "Enter key instead…").
struct FormLinkBox: View {
    let text: String
    let link: String
    let action: () -> Void
    var body: some View {
        FormBox {
            Text(text).foregroundColor(.white).lineLimit(1)
            Spacer(minLength: Glass3DTokens.Space.s)
            Button(link, action: action).buttonStyle(.plainHand).foregroundColor(Glass3DTokens.Grey.secondary)
        }
    }
}

/// A saved secret: "•••• saved" + "Replace…"; while replacing (or when nothing is saved) a SecureField + Save.
struct FormSecretField: View {
    let saved: Bool
    let placeholder: String
    @Binding var draft: String
    var canSave = true
    let onSave: () -> Void
    @State private var replacing = false

    var body: some View {
        if saved && !replacing && draft.isEmpty {
            FormLinkBox(text: "\u{2022}\u{2022}\u{2022}\u{2022}\u{2022}\u{2022}\u{2022}\u{2022}\u{2022}\u{2022}\u{2022}\u{2022} saved",
                        link: "Replace\u{2026}") { replacing = true }
        } else {
            HStack(spacing: Glass3DTokens.Space.s) {
                FormSecureField(placeholder: placeholder, text: $draft) { if canSave && !draft.isEmpty { save() } }
                Button("Save") { save() }
                    .disabled(!canSave || draft.trimmingCharacters(in: .whitespaces).isEmpty)
                if saved {
                    Button("Cancel") { draft = ""; replacing = false }
                }
            }
        }
    }

    private func save() { onSave(); replacing = false }
}

/// The ONE button row at the bottom of a form card: an optional grey note on the left, buttons on the right.
struct FormButtonRow<C: View>: View {
    var note: String? = nil
    @ViewBuilder var buttons: C
    var body: some View {
        HStack(spacing: Glass3DTokens.Space.s) {
            if let note { Text(note).coveFont(size: 12).foregroundColor(Glass3DTokens.Grey.secondary).lineLimit(1) }
            Spacer(minLength: Glass3DTokens.Space.m)
            buttons
        }
    }
}

/// A status / error line inside a form (left-aligned, wraps).
struct FormMessage: View {
    let text: String
    var warning = false
    var body: some View {
        Text(text).coveFont(size: 12)
            .foregroundColor(warning ? Glass3DTokens.Status.warning : Glass3DTokens.Grey.primary)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Grey help text under a thin divider at the end of a form card.
struct FormHint: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        VStack(alignment: .leading, spacing: Glass3DTokens.Space.s) {
            Rectangle().fill(Color.white.opacity(Glass3DTokens.Stroke.subtle)).frame(height: 0.5)
            Text(text).coveFont(size: 12).foregroundColor(Glass3DTokens.Grey.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// Disconnect / Remove in a form: the secondary button shape with a red outline and red text.
struct FormDangerButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        FormDangerFace(c: configuration)
    }
}

private struct FormDangerFace: View {
    let c: ButtonStyleConfiguration
    @State private var hover = false
    @Environment(\.isEnabled) private var enabled
    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Glass3DTokens.Radius.button, style: .continuous)
        c.label
            .coveFont(size: 13, weight: .medium)
            .foregroundColor(Glass3DTokens.Status.danger)
            .padding(.horizontal, Glass3DTokens.Space.m).padding(.vertical, Glass3DTokens.Space.xs)
            .background(shape.fill(Glass3DTokens.Status.danger.opacity(hover ? 0.16 : 0.08)))
            .overlay(shape.stroke(Glass3DTokens.Status.danger.opacity(0.7), lineWidth: 1))
            .opacity(enabled ? (c.isPressed ? 0.7 : 1) : 0.45)
            .contentShape(shape)
            .onHover { hover = $0 }
            .animation(Glass3DTokens.Motion.fast, value: hover)
    }
}
