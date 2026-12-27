import AVKit
import SwiftUI

// AirPlay in the Glass3D player: the system route picker as a bar button (right after Cast), and the glass
// "Playing on <device>" card shown instead of the black video while the picture is on the TV.

/// The bar's AirPlay button: AVRoutePickerView (the system's device list), white like the other bar icons,
/// accent while AirPlay is on, same size and hover as the other buttons.
struct Glass3DAirPlayButton: View {
    let player: AVPlayer?
    let help: String
    @AppStorage("accent") private var accentName = "red"
    @State private var hover = false
    /// Clicked: the system's AirPlay menu is open, so no tooltip until the pointer leaves the button.
    @State private var clicked = false
    /// Detail page AirPlay start: glows when the menu couldn't be opened (Glass3DAirPlayDetail.swift)
    @ObservedObject private var detailStart = AirPlayDetailStart.shared

    var body: some View {
        RoutePicker(player: player, accent: NSColor(Theme.accent(accentName)), help: clicked ? "" : help) { clicked = true }
            .frame(width: 24, height: 24)
            .frame(width: 42, height: 38)
            .background(Capsule().fill(Color.white.opacity(hover ? 0.14 : 0)).padding(.vertical, 2).allowsHitTesting(false))
            .overlay(Capsule().strokeBorder(Theme.accent(accentName), lineWidth: 2).padding(.vertical, 2)
                .shadow(color: Theme.accent(accentName), radius: 6)
                .opacity(detailStart.pulse ? 1 : 0).allowsHitTesting(false))
            .contentShape(Rectangle())
            .onHover { h in
                withAnimation(Glass3DTokens.Motion.fast) { hover = h }
                if !h { clicked = false }
            }
            .helpLabel(clicked ? "" : help)
    }
}

private struct RoutePicker: NSViewRepresentable {
    let player: AVPlayer?
    let accent: NSColor
    let help: String
    let onClick: () -> Void

    final class Coordinator {
        var monitor: Any?
        weak var view: NSView?
        weak var player: AVPlayer?
        var onClick: () -> Void = {}
    }
    func makeCoordinator() -> Coordinator { Coordinator() }

    /// Hosts the one shared picker (AirPlayPicker): the bar comes and goes with the controls, the picker stays.
    final class Host: NSView {
        var picker: AVRoutePickerView
        init(_ picker: AVRoutePickerView) {
            self.picker = picker
            super.init(frame: .zero)
            attach()
        }
        required init?(coder: NSCoder) { nil }
        func attach() {
            // After an AirPlay session ended the shared picker is replaced by a fresh one (AirPlayPicker.current)
            let cur = AirPlayPicker.current()
            if cur !== picker { picker.removeFromSuperview(); picker = cur }
            guard picker.superview !== self else { return }
            picker.removeFromSuperview()
            picker.frame = bounds
            picker.autoresizingMask = [.width, .height]
            addSubview(picker)
        }
        override func layout() { super.layout(); picker.frame = bounds }
    }

    func makeNSView(context: Context) -> Host {
        let host = Host(AirPlayPicker.current())
        let v = host.picker
        v.toolTip = help
        style(v)
        let c = context.coordinator
        c.view = v
        c.player = player
        c.onClick = onClick
        openForDetailStart(v)
        // A click opens the system menu: note it (the button's tooltip would show through the menu). The monitor only
        // observes: it always hands the event on unchanged, and the SwiftUI state change waits until the click has
        // been delivered, so the picker's button gets its mouse-down and nothing redraws under it meanwhile.
        c.monitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { [weak c] e in
            if let c, let v = c.view as? AVRoutePickerView, e.window === v.window,
               v.bounds.contains(v.convert(e.locationInWindow, from: nil)) {
                AirPlayMenu.opened(picker: v, expected: c.player)
                let f = c.onClick
                DispatchQueue.main.async { f() }
            } else if let c, e.window === c.view?.window, AirPlayMenu.open {
                AirPlayMenu.closed("menu closed (click in the player)")
            }
            return e
        }
        return host
    }

    func updateNSView(_ host: Host, context: Context) {
        host.attach()
        let v = host.picker
        context.coordinator.view = v
        context.coordinator.onClick = onClick
        context.coordinator.player = player
        style(v)
        openForDetailStart(v)
        let tip = help.isEmpty ? nil : help
        if v.toolTip != tip { v.toolTip = tip }
    }

    static func dismantleNSView(_ host: Host, coordinator: Coordinator) {
        // The shared picker (and so its player and the AirPlay route) is left untouched
        if let m = coordinator.monitor { NSEvent.removeMonitor(m); coordinator.monitor = nil }
    }

    /// Started from the detail page's AirPlay pill: open the system menu once (Glass3DAirPlayDetail.swift).
    private func openForDetailStart(_ v: AVRoutePickerView) {
        let s = AirPlayDetailStart.shared
        // Not before the picker routes the player: a pick with no player moves only the Mac's sound
        guard s.wantsMenu, let p = player, v.player === p else { return }
        s.claimMenu()
        AirPlayMenu.opened(picker: v, expected: p)
        AirPlayDetailStart.openMenu(in: v) { AirPlayDetailPlayerHook.clicked($0) }
    }

    private func style(_ v: AVRoutePickerView) {
        // The picker must route the AVPlayer that plays: re-set whenever the player instance changes
        if let p = player, !p.allowsExternalPlayback { p.allowsExternalPlayback = true }
        AirPlayPicker.assign(player, to: v)
        v.setRoutePickerButtonColor(.white, for: .normal)
        v.setRoutePickerButtonColor(NSColor.white.withAlphaComponent(0.8), for: .normalHighlighted)
        v.setRoutePickerButtonColor(accent, for: .active)
        v.setRoutePickerButtonColor(accent.withAlphaComponent(0.8), for: .activeHighlighted)
    }
}

/// The bar's AVRoutePickerView: one per AirPlay session. Creating a new picker or re-setting its player when the
/// controls reappear (mouse move) ended the AirPlay route, so the bar hosts this one, and its player is set
/// only when the player instance really changes, never cleared while the picture is on the TV.
/// After a session ends the picker is rebuilt: the one that had routed the old AVPlayer never made the route
/// active again for a new player (owner: AirPlay worked only once per launch).
@MainActor
enum AirPlayPicker {
    private static var picker: AVRoutePickerView?
    private static var generation = 0
    private static let delegate = PickerDelegate()
    /// The system menu is on screen
    fileprivate(set) static var presenting = false
    /// A device is being picked, or the film's page is about to open the menu
    static var picking: Bool { presenting || AirPlayDetailStart.shared.holdsStart }
    /// Set when an AirPlay session ended: the next current() builds a new picker.
    private(set) static var needsRebuild = false

    final class PickerDelegate: NSObject, AVRoutePickerViewDelegate {
        func routePickerViewWillBeginPresentingRoutes(_ v: AVRoutePickerView) {
            MainActor.assumeIsolated { AirPlayPicker.presenting = true; DebugLog.write("airplay: picker will present routes (picker #\(AirPlayPicker.generation), player \(AirPlayPicker.shortId(v.player)))") }
        }
        func routePickerViewDidEndPresentingRoutes(_ v: AVRoutePickerView) {
            MainActor.assumeIsolated { AirPlayPicker.presenting = false; DebugLog.write("airplay: picker did end presenting routes (player \(AirPlayPicker.shortId(v.player)), external active=\(v.player?.isExternalPlaybackActive ?? false), audio route=\(AirPlayRoute.deviceName() ?? "this Mac"))") }
        }
    }

    nonisolated static func shortId(_ o: AnyObject?) -> String {
        guard let o else { return "none" }
        return String(UInt(bitPattern: ObjectIdentifier(o).hashValue), radix: 16).suffix(6).description
    }

    /// The picker to host; a fresh one after an AirPlay session ended (never while the route is active).
    static func current() -> AVRoutePickerView {
        if let p = picker, !AirPlayReconnect.rebuildPicker(needsRebuild: needsRebuild, externalActive: p.player?.isExternalPlaybackActive ?? false) { return p }
        if let old = picker {
            old.player = nil
            old.delegate = nil
            old.removeFromSuperview()
            DebugLog.write("airplay: picker view #\(generation) dropped after the AirPlay session ended")
        }
        let v = AVRoutePickerView()
        v.isRoutePickerButtonBordered = false
        v.delegate = delegate
        generation += 1
        needsRebuild = false; presenting = false
        lastLogged = nil
        picker = v
        DebugLog.write("airplay: picker view created (#\(generation))")
        return v
    }

    /// AirPlay ended: rebuild the picker before the next pick.
    static func markForRebuild() {
        needsRebuild = true
        DebugLog.write("airplay: picker marked for rebuild (session ended)")
    }

    enum Assign: Equatable { case unchanged, set, clear, keepWhileExternal }

    /// What to do with the picker's player: nothing when it's the same instance, keep it while AirPlay plays
    /// (a restart's brief nil must not end the route).
    nonisolated static func decide(current: AnyObject?, new: AnyObject?, externalActive: Bool) -> Assign {
        if current === new { return .unchanged }
        if new == nil { return externalActive ? .keepWhileExternal : .clear }
        return .set
    }

    private static var lastLogged: Assign?
    static func assign(_ player: AVPlayer?, to v: AVRoutePickerView) {
        let d = decide(current: v.player, new: player, externalActive: v.player?.isExternalPlaybackActive ?? false)
        switch d {
        case .set: v.player = player; DebugLog.write("airplay: picker player set (\(shortId(player)), picker #\(generation))")
        case .clear: DebugLog.write("airplay: picker player cleared (was \(shortId(v.player)))"); v.player = nil
        case .keepWhileExternal:
            if lastLogged != d { DebugLog.write("airplay: picker player kept (external playback active, clear skipped)") }
        case .unchanged:
            if lastLogged != d { DebugLog.write("airplay: picker player unchanged") }
        }
        lastLogged = d
    }
}

/// The system AirPlay menu is open (opened from the bar's picker): the player keeps its controls (and so the picker,
/// the menu's target) on screen until the menu closes, as for the Cast menu. Ends on the menu's end of tracking, a
/// route change, or after 60 s at most.
@MainActor
enum AirPlayMenu {
    private static var openedAt: Date?
    /// When the menu was last opened (AirPlayFailure.triedSincePick)
    private(set) static var lastOpened: Date?
    private static var observers: [NSObjectProtocol] = []
    nonisolated static let maxOpen: TimeInterval = 60

    nonisolated static func isOpen(openedAt: Date?, now: Date) -> Bool {
        openedAt.map { now.timeIntervalSince($0) < maxOpen } ?? false
    }
    static var open: Bool { isOpen(openedAt: openedAt, now: Date()) }

    static func opened(picker: AVRoutePickerView, expected: AVPlayer?) {
        openedAt = Date(); lastOpened = openedAt
        let p = picker.player
        DebugLog.write("airplay: menu opened (picker player \(p == nil ? "none" : "set"), matches=\(p != nil && p === expected), allowsExternalPlayback=\(p?.allowsExternalPlayback ?? false), picker player \(AirPlayPicker.shortId(p)), playing \(AirPlayPicker.shortId(expected)))")
        if observers.isEmpty {
            observers.append(NotificationCenter.default.addObserver(forName: NSMenu.didEndTrackingNotification, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { closed("menu closed") }
            })
        }
        PlayerModel.airPlayMenuOpened(for: expected)
        // What the pick did, once the route had time to come up (audio-only AirPlay: sound moves, the picture stays;
        // macOS has no AVPlayer.externalPlaybackType, so the audio route tells it)
        for delay in [3.0, 8.0] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak picker] in
                MainActor.assumeIsolated {
                    let ext = picker?.player?.isExternalPlaybackActive ?? false
                    let audio = AirPlayRoute.deviceName()
                    DebugLog.write("airplay: after menu \(Int(delay)) s: external playback active=\(ext), audio route=\(audio ?? "this Mac")\(audio != nil && !ext ? " (audio-only AirPlay)" : "")")
                }
            }
        }
    }

    static func closed(_ why: String) {
        guard openedAt != nil else { return }
        openedAt = nil
        DebugLog.write("airplay: \(why)")
    }
}

/// "Playing on <device>": the film's backdrop dimmed, a dark glass card in the middle with Stop AirPlay. Other clicks
/// pass through to the player (click to pause, controls), which keep driving the TV.
struct AirPlayPlayingCard: View {
    @EnvironmentObject var emby: Emby
    let item: Item
    let device: String
    let stop: () -> Void

    var body: some View {
        ZStack {
            // The picture sits in an overlay: on its own, filling, it was taller than the window, made the whole player that
            // tall and pushed the control bar below the window's edge (owner)
            Color.black.overlay { CachedImage(url: item.backdropId.flatMap { emby.image($0, "Backdrop", width: 1280) }) { phase in
                if let img = phase.image { img.resizable().aspectRatio(contentMode: .fill) } else { Color.black }
            } }
            .overlay(Color.black.opacity(0.62))
            .clipped()
            .ignoresSafeArea()
            .allowsHitTesting(false)
            VStack(spacing: Glass3DTokens.Space.m) {
                Image(systemName: "airplayvideo").cvFont(40, weight: .medium)
                Text("Playing on \(device)").cvFont(18, weight: .semibold).multilineTextAlignment(.center)
                Text(item.Name).cvFont(13).foregroundColor(Glass3DTokens.Grey.secondary).lineLimit(1)
                Button("Stop AirPlay", action: stop)
                    .buttonStyle(GlassButtonStyle(.secondary))
                    .focusable(false)   // Space stays play/pause
                    .help("Continue on this Mac at the same position")
                    .padding(.top, Glass3DTokens.Space.xs)
            }
            .foregroundColor(.white)
            .padding(.horizontal, 36).padding(.vertical, Glass3DTokens.Space.xxl)
            .frame(maxWidth: 420)
            .background(RoundedRectangle(cornerRadius: Glass3DTokens.Radius.panel, style: .continuous).fill(Color.black.opacity(0.35)))
            .background(RoundedRectangle(cornerRadius: Glass3DTokens.Radius.panel, style: .continuous).fill(.ultraThinMaterial))
            .overlay(RoundedRectangle(cornerRadius: Glass3DTokens.Radius.panel, style: .continuous)
                .strokeBorder(Color.white.opacity(0.15), lineWidth: 0.75))
            .environment(\.colorScheme, .dark)
        }
        .transition(.opacity)
    }
}
