import SwiftUI

/// Side windows (Settings, About, Help, Manage server, admin tools, update/messages) never close by themselves
/// (owner): they close only with their close button (✕), Esc or ⌘W (PanelWindow). Unsaved-changes questions on
/// close stay with each window's own delegate.
extension View {
    /// Kept for its call sites: windows no longer close by themselves, so there is nothing to hold open.
    func keepsWindowOpen(_ active: Bool) -> some View { self }
}
