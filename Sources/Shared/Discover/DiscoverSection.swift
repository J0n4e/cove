import Foundation

// The Discover section in the navigation: a section like Favorites and Activity. Its place is part of the per-server
// nav order (NavOrder.discover, right after Home until moved in Settings → Home & Libraries); its name and its Sidebar box
// (shown or hidden) are kept per server too ("discoverTitle.<server>", "discoverShown.<server>").

enum DiscoverSection {
    /// The page's navigation id (`nav.sel`), never a server library id.
    static let navId = "discover"
    static let defaultTitle = "Discover"
    static let icon = "sparkles"

    nonisolated static func titleKey(_ server: String) -> String { "discoverTitle." + NavOrder.serverId(server) }
    nonisolated static func shownKey(_ server: String) -> String { "discoverShown." + NavOrder.serverId(server) }

    /// The name shown in the top bar, sidebar, page title and Settings (blank = "Discover").
    nonisolated static func title(server: String, defaults d: UserDefaults = .standard) -> String {
        let t = (d.string(forKey: titleKey(server)) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return t.isEmpty ? defaultTitle : t
    }

    /// Shown unless its Sidebar box was turned off on this server.
    nonisolated static func shown(server: String, defaults d: UserDefaults = .standard) -> Bool {
        d.object(forKey: shownKey(server)) as? Bool ?? true
    }
}

/// The one place views read and change Discover's name and visibility; changes redraw every observer.
@MainActor
final class DiscoverSectionStore: ObservableObject {
    static let shared = DiscoverSectionStore()
    let defaults: UserDefaults
    init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    func title(server: String) -> String { DiscoverSection.title(server: server, defaults: defaults) }
    func shown(server: String) -> Bool { DiscoverSection.shown(server: server, defaults: defaults) }

    /// The text as typed (Settings' name field); blank falls back to "Discover" everywhere else.
    func rawTitle(server: String) -> String { defaults.string(forKey: DiscoverSection.titleKey(server)) ?? "" }

    func setTitle(_ t: String, server: String) {
        objectWillChange.send()
        defaults.set(t, forKey: DiscoverSection.titleKey(server))
    }

    func setShown(_ v: Bool, server: String) {
        objectWillChange.send()
        defaults.set(v, forKey: DiscoverSection.shownKey(server))
    }
}
