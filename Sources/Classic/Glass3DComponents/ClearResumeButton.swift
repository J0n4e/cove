import SwiftUI

/// The small round ✕ that forgets a resume point (ClearResume.swift), in the poster badges' glass.
struct ClearResumeButton: View {
    var size: CGFloat = PosterBadges.size
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Image(systemName: "xmark").cvFont(size * 0.42, weight: .bold).foregroundColor(.white)
                .frame(width: size, height: size)
                .background(PosterBadgeGlass(shape: Circle()))
                .contentShape(Circle())
        }
        .buttonStyle(.plainHand)
        .focusEffectDisabled()
        .helpLabel("Clear resume point")
    }
}

/// The ✕ right after a card's time left, while the pointer is on the card. Its place is kept free, so nothing moves.
struct ClearResumeSlot: View {
    let shown: Bool
    let action: () -> Void
    static let size: CGFloat = 18
    /// No taller than the line of text beside it
    static let lineHeight: CGFloat = 12

    var body: some View {
        Color.clear.frame(width: Self.size, height: Self.lineHeight)
            .overlay {
                if shown { ClearResumeButton(size: Self.size, action: action).reportsThumbnailInnerHover() }
            }
    }
}

/// "S3·E3 · 42m left" on an episode picture, with the ✕ after it (`onClear` nil: not started).
struct EpisodeInfoLine: View {
    let text: String
    let onClear: (() -> Void)?
    @Environment(\.cardHover) private var hover

    var body: some View {
        HStack(spacing: Glass3DTokens.Space.s) {
            Text(text).cvFont(10, weight: .semibold).foregroundColor(.white).lineLimit(1)
                .classicBlackOutline()
            if let onClear { ClearResumeSlot(shown: hover, action: onClear) }
        }
    }
}
