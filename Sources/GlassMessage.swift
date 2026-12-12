import SwiftUI

/// A short message in a small glass window (instead of the system alert): "You're up to date", "Update failed"…
struct GlassMessageView: View {
    let title: String
    let text: String
    let close: () -> Void
    @AppStorage("accent") private var accentName = "red"
    var body: some View {
        // An even square (owner): icon on top, title, text, OK across the bottom — everything centred
        VStack(spacing: Glass3DTokens.Space.m) {
            AppIconView(size: 64)
            Text(title).coveFont(size: 15, weight: .bold).glassReadable().multilineTextAlignment(.center)
            Text(text).coveFont(size: 12).foregroundColor(.white.opacity(0.85)).glassReadable()
                .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            // The app's 3D glass primary button (same look as Save in Edit Metadata), not a flat system button
            Button(action: close) { Text("OK").frame(maxWidth: .infinity) }
                .buttonStyle(AboutButton(primary: true, accentName: accentName))
                .keyboardShortcut(.defaultAction)
        }
        .padding(.horizontal, Glass3DTokens.Space.xxl).padding(.bottom, Glass3DTokens.Space.xxl).padding(.top, Glass3DTokens.Space.s)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onExitCommand(perform: close)   // Esc closes, Return = OK
    }
}

enum GlassMessage {
    static let windowID = "glassMessage"
    /// An even square; bigger text sizes / longer texts make the whole square bigger
    static func size(text: String) -> NSSize {
        let scale: CGFloat = TextScale.inApp(UserDefaults.standard.string(forKey: "textSize") ?? "default")
        let extra = CGFloat(max(0, min(3, (text.count - 1) / 34))) * CGFloat(18)
        let side = (CGFloat(260) + extra) * max(CGFloat(1), scale)
        return NSSize(width: side, height: side)
    }
    @MainActor static func show(_ title: String, _ text: String) {
        CoveWindows.show(windowID, title: title, size: GlassMessage.size(text: text),
                         GlassMessageView(title: title, text: text) { CoveWindows.close(windowID) })
    }
}

/// A short yes/no question in the same glass square (instead of an NSAlert with two buttons): Cancel is the
/// default (Return and Esc), the confirm button is the red destructive glass button.
struct GlassConfirmView: View {
    let title: String
    let text: String
    let confirmTitle: String
    let answer: (Bool) -> Void
    @AppStorage("accent") private var accentName = "red"
    var body: some View {
        VStack(spacing: Glass3DTokens.Space.m) {
            AppIconView(size: 64)
            Text(title).coveFont(size: 15, weight: .bold).glassReadable().multilineTextAlignment(.center)
            Text(text).coveFont(size: 12).foregroundColor(.white.opacity(0.85)).glassReadable()
                .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            HStack(spacing: Glass3DTokens.Space.m) {
                Button { answer(false) } label: { Text("Cancel").frame(maxWidth: .infinity) }
                    .buttonStyle(AboutButton(accentName: accentName))
                    .keyboardShortcut(.defaultAction)
                Button(role: .destructive) { answer(true) } label: { Text(confirmTitle).frame(maxWidth: .infinity) }
                    .buttonStyle(GlassButtonStyle(.destructive))
            }
            .focusEffectDisabled()
        }
        .padding(.horizontal, Glass3DTokens.Space.xxl).padding(.bottom, Glass3DTokens.Space.xxl).padding(.top, Glass3DTokens.Space.s)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onExitCommand { answer(false) }   // Esc cancels
        .onDisappear { answer(false) }     // closed with the red traffic light: same as Cancel
    }
}

extension GlassMessage {
    static let confirmID = "glassConfirm"
    /// true = the user clicked the confirm button; Cancel, Esc, Return or closing the window = false.
    @MainActor static func confirm(_ title: String, _ text: String, confirm confirmTitle: String) async -> Bool {
        await withCheckedContinuation { (k: CheckedContinuation<Bool, Never>) in
            let once = ConfirmOnce()
            let answer: (Bool) -> Void = { yes in
                guard once.take() else { return }   // resume once (a button click also triggers onDisappear)
                k.resume(returning: yes)
                CoveWindows.close(confirmID)
            }
            let sq = GlassMessage.size(text: text)   // the message square, a little taller for the two buttons
            CoveWindows.show(confirmID, title: title, size: NSSize(width: sq.width * 1.15, height: sq.height * 1.3),
                             GlassConfirmView(title: title, text: text, confirmTitle: confirmTitle, answer: answer))
        }
    }
}

/// Lets the confirm window answer only once.
@MainActor final class ConfirmOnce {
    private var done = false
    func take() -> Bool { if done { return false }; done = true; return true }
}

/// A question with several answers in the same glass square (Playback Insight's subtitle question): one button per
/// answer (the first is the primary one) and an optional "Don't ask again" box. Esc or closing the window = nil.
struct GlassChoiceView: View {
    let title: String
    let text: String
    let choices: [String]
    let offerDontAsk: Bool
    let answer: (Int?, Bool) -> Void
    /// false while measuring the window height: no stretching, so the measured height is the content's own.
    var fill = true
    @State private var dontAsk = false
    @AppStorage("accent") private var accentName = "red"
    var body: some View {
        VStack(spacing: Glass3DTokens.Space.m) {
            AppIconView(size: 64)
            Text(title).coveFont(size: 15, weight: .bold).glassReadable().multilineTextAlignment(.center)
            Text(text).coveFont(size: 12).foregroundColor(.white.opacity(0.85)).glassReadable()
                .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
            // the buttons sit right under the text (owner: no tall window with the buttons far below)
            VStack(spacing: Glass3DTokens.Space.s) {
                ForEach(Array(choices.enumerated()), id: \.offset) { i, c in
                    Button { answer(i, dontAsk) } label: { Text(c).lineLimit(1).frame(maxWidth: .infinity) }
                        .buttonStyle(AboutButton(primary: i == 0, accentName: accentName))
                }
            }
            .focusEffectDisabled()
            if offerDontAsk {
                Toggle(isOn: $dontAsk) { Text("Don't ask again").coveFont(size: 12).foregroundColor(.white.opacity(0.85)) }
                    .toggleStyle(.checkbox)
            }
        }
        .padding(.horizontal, Glass3DTokens.Space.xxl).padding(.bottom, Glass3DTokens.Space.xxl).padding(.top, Glass3DTokens.Space.s)
        .frame(maxWidth: .infinity, maxHeight: fill ? CGFloat.infinity : nil, alignment: .top)
        .onExitCommand { answer(nil, dontAsk) }
        .onDisappear { answer(nil, dontAsk) }
    }
}

extension GlassMessage {
    static let choiceID = "glassChoice"
    /// The index of the answer clicked (nil: Esc / window closed) and whether "Don't ask again" was ticked.
    @MainActor static func choose(_ title: String, _ text: String, choices: [String], offerDontAsk: Bool) async -> (Int?, Bool) {
        await withCheckedContinuation { (k: CheckedContinuation<(Int?, Bool), Never>) in
            let once = ConfirmOnce()
            let answer: (Int?, Bool) -> Void = { i, dont in
                guard once.take() else { return }
                k.resume(returning: (i, dont))
                CoveWindows.close(choiceID)
            }
            let width = GlassMessage.size(text: text).width * 1.2
            // Sized to its content: the real view measured at this width (plus the title-bar room CoveWindows adds)
            let probe = NSHostingView(rootView: GlassChoiceView(title: title, text: text, choices: choices,
                                                                offerDontAsk: offerDontAsk, answer: { _, _ in }, fill: false)
                .padding(.top, Glass3DTokens.Space.xl)
                .frame(width: width)
                .fixedSize(horizontal: false, vertical: true))
            let h = GlassMessage.contentHeight(measured: probe.fittingSize.height,
                                               screen: NSScreen.main?.visibleFrame.height ?? 800)
            CoveWindows.show(choiceID, title: title, size: NSSize(width: width, height: h),
                             GlassChoiceView(title: title, text: text, choices: choices, offerDontAsk: offerDontAsk, answer: answer))
        }
    }
}

extension GlassMessage {
    /// A content-sized window's height: the measured content, never below a small square's floor and never
    /// taller than the screen (minus a margin).
    nonisolated static func contentHeight(measured: CGFloat, screen: CGFloat) -> CGFloat {
        let floor: CGFloat = 200
        let cap = max(floor, screen - 80)
        guard measured.isFinite, measured > 0 else { return floor }
        return min(max(measured.rounded(.up), floor), cap)
    }
}
