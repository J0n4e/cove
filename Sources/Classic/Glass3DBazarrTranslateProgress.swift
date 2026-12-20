import SwiftUI

/// Under the source subtitle row while Bazarr translates it: "Translating to Romanian…" + the same thin bar as
/// Repair (determinate when Bazarr reports lines, else indeterminate with the elapsed time), then the result.
struct BazarrTranslateProgressView: View {
    @ObservedObject var queue = TranslateQueue.shared
    let run: TranslateRun

    var body: some View {
        switch run.phase {
        case .running:
            TimelineView(.periodic(from: .now, by: 0.25)) { ctx in
                VStack(alignment: .leading, spacing: Glass3DTokens.Space.xs) {
                    Text(TranslateProgress.statusText(language: run.languageName, value: run.value, max: run.max,
                                                      elapsed: ctx.date.timeIntervalSince(run.started)))
                        .cvFont(12).foregroundColor(Glass3DTokens.Grey.secondary)
                        .monospacedDigit()
                    if let v = TranslateProgress.smoothed(value: run.value, max: run.max,
                                                          since: run.valueSince.map { ctx.date.timeIntervalSince($0) } ?? 0,
                                                          secondsPerLine: run.secondsPerLine) {
                        ProgressView(value: v).progressViewStyle(.linear).controlSize(.small)
                    } else {
                        ProgressView().progressViewStyle(.linear).controlSize(.small).opacity(0.6)
                    }
                }
            }
            .help("Bazarr is translating this subtitle")
        case .done:
            HStack(spacing: Glass3DTokens.Space.s) {
                Image(systemName: "checkmark.circle.fill").foregroundColor(Glass3DTokens.Status.success)
                Text(TranslateProgress.doneText(language: run.languageName)).cvFont(12, weight: .semibold)
                    .foregroundColor(Glass3DTokens.Status.success)
                Spacer(minLength: 0)
                dismissButton
            }
        case .stillRunning:
            HStack(spacing: Glass3DTokens.Space.s) {
                Text(TranslateProgress.timeoutText()).cvFont(12).foregroundColor(Glass3DTokens.Grey.secondary)
                Spacer(minLength: 0)
                dismissButton
            }
        case .failed(let why):
            VStack(alignment: .trailing, spacing: Glass3DTokens.Space.xs) {
                SubtitleMessageCard(symbol: "exclamationmark.triangle.fill", title: "Translation to \(run.languageName) failed",
                                    text: why)
                dismissButton
            }
        }
    }

    private var dismissButton: some View {
        Button("OK") { queue.dismiss(run.key) }.buttonStyle(GlassButtonStyle(.secondary))
    }
}
