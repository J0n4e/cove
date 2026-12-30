import SwiftUI

/// The small round ✕ that forgets a resume point (ClearResume.swift), in the poster badges' glass.
struct ClearResumeButton: View {
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Image(systemName: "xmark").cvFont(PosterBadges.size * 0.42, weight: .bold).foregroundColor(.white)
                .frame(width: PosterBadges.size, height: PosterBadges.size)
                .background(PosterBadgeGlass(shape: Circle()))
                .contentShape(Circle())
        }
        .buttonStyle(.plainHand)
        .focusEffectDisabled()
        .helpLabel("Clear resume point")
    }
}
