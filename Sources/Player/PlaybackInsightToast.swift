import SwiftUI

/// Playback Insight's short notes in the player ("Server is busy — starting at a lower quality"): the shared toast
/// look, above the controls, never taking clicks and never waking the controls.
struct PlaybackInsightToast: View {
    @ObservedObject var model: PlayerModel
    var body: some View {
        VStack(spacing: Glass3DTokens.Space.s) {
            Spacer()
            if let t = model.insightToast {
                Label(t, systemImage: "info.circle").cvFont(14, weight: .semibold)
                    .toastStyle(height: Glass3DTokens.Toast.compactHeight)
                    .transition(.toast(from: .bottom))
            }
        }
        .padding(.bottom, Glass3DTokens.Space.xxl * 4)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .allowsHitTesting(false)
        .animation(Glass3DTokens.Toast.animation, value: model.insightToast)
    }
}
