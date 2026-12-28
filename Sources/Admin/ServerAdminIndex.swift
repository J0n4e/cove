import SwiftUI

// Manage server's sidebar: section order (Trash last, under a divider; Cove Helper after Overview when it can be
// managed), the icon tiles and subtitles, and the sidebar search index (section titles + card/row titles).

extension ServerAdmin.Tab {
    var icon: String {
        switch self {
        case .overview: return "gauge.with.dots.needle.33percent"
        case .coveHelper: return "sparkles"
        case .users: return "person.2.fill"
        case .libraries: return "books.vertical.fill"
        case .tasks: return "checklist"
        case .devices: return "laptopcomputer.and.iphone"
        case .plugins: return "puzzlepiece.extension.fill"
        case .logs: return "doc.text.fill"
        case .trash: return "trash.fill"
        case .subtitles: return "captions.bubble.fill"
        }
    }

    var tile: Color {
        switch self {
        case .overview: return Color(red: 0.06, green: 0.62, blue: 0.42)
        case .coveHelper: return Color(red: 0.55, green: 0.36, blue: 0.96)
        case .users: return Color(red: 0.23, green: 0.51, blue: 0.96)
        case .libraries: return Color(red: 0.96, green: 0.62, blue: 0.04)
        case .tasks: return Color(red: 0.06, green: 0.73, blue: 0.51)
        case .devices: return Color(red: 0.05, green: 0.65, blue: 0.91)
        case .plugins: return Color(red: 0.93, green: 0.28, blue: 0.60)
        case .logs: return Color(red: 0.42, green: 0.45, blue: 0.50)
        case .trash: return Glass3DTokens.Status.danger
        case .subtitles: return Color(red: 0.39, green: 0.40, blue: 0.95)
        }
    }

    var subtitle: String {
        switch self {
        case .overview: return "Server status, activity and power"
        case .coveHelper: return "The Cove Helper plugin on this server"
        case .users: return "Accounts, passwords and library access"
        case .libraries: return "Scan, add, rename or remove libraries"
        case .tasks: return "The server's scheduled tasks"
        case .devices: return "Devices that use this server"
        case .plugins: return "Installed plugins and their updates"
        case .logs: return "The server's log files"
        case .trash: return "Titles deleted in the last 7 days, with Undo"
        case .subtitles: return "Find Romanian subtitles that need a repair"
        }
    }

    /// The stored last section; unknown values open Overview.
    nonisolated static func from(stored: Int?) -> ServerAdmin.Tab {
        stored.flatMap { ServerAdmin.Tab(rawValue: $0) } ?? .overview
    }
}

/// The sidebar list: every visible section in order, Trash split off below a divider at the bottom.
enum ServerAdminSidebar {
    static func groups(_ visible: [ServerAdmin.Tab]) -> (main: [ServerAdmin.Tab], bottom: [ServerAdmin.Tab]) {
        (visible.filter { $0 != .trash }, visible.filter { $0 == .trash })
    }
    /// The order shown, top to bottom.
    static func order(_ visible: [ServerAdmin.Tab]) -> [ServerAdmin.Tab] {
        let g = groups(visible)
        return g.main + g.bottom
    }
}

/// One search target in Manage server: a section, or a card / row inside it (anchor = the card's id).
struct ServerAdminEntry: Identifiable, Equatable {
    let tab: ServerAdmin.Tab
    let title: String
    var anchor: String? = nil
    var keywords: [String] = []
    var id: String { "\(tab.rawValue)|\(title)" }
    var path: String { anchor == nil ? "Section" : tab.title }
}

enum ServerAdminIndex {
    /// The id of a titled admin card (ServerAdminCard / FormCard in Manage server).
    nonisolated static func anchor(_ cardTitle: String) -> String { "srv." + cardTitle }

    static let all: [ServerAdminEntry] = {
        var out: [ServerAdminEntry] = ServerAdmin.Tab.allCases.map { ServerAdminEntry(tab: $0, title: $0.title) }
        func e(_ t: ServerAdmin.Tab, _ title: String, card: String, _ k: [String] = []) {
            out.append(ServerAdminEntry(tab: t, title: title, anchor: anchor(card), keywords: k))
        }
        e(.overview, "Now", card: "Now", ["playing", "streams", "transcoding", "users", "activity", "tasks running"])
        e(.overview, "Server version", card: "Server", ["version", "os", "update", "address", "cache", "logs path"])
        e(.overview, "Scan all libraries", card: "Server", ["scan", "refresh", "library scan"])
        e(.overview, "Restart server", card: "Power", ["restart", "reboot"])
        e(.overview, "Shut down server", card: "Power", ["shutdown", "power", "stop"])
        e(.overview, "Cove Helper status", card: "Cove Helper", ["plugin", "helper"])
        for c in ["Status", "Pause Keeper", "Resume Keeper", "Subtitle Watcher", "New Items", "Markers",
                  "Playback Insight", "Library Stats", "Updates"] {
            e(.coveHelper, c, card: c, ["helper", "plugin"])
        }
        out.append(ServerAdminEntry(tab: .users, title: "Add, rename or delete users",
                                    keywords: ["password", "library access", "last active", "admin", "account"]))
        out.append(ServerAdminEntry(tab: .libraries, title: "Scan, add or remove a library",
                                    keywords: ["folder", "rename", "scan library", "media"]))
        e(.subtitles, "Check subtitles", card: "Romanian subtitle files", ["romanian", "diacritics", "broken", "encoding", "repair"])
        e(.tasks, "Common tasks", card: "Common", ["run now", "stop", "scheduled", "scan media library"])
        out.append(ServerAdminEntry(tab: .devices, title: "Rename or remove a device", keywords: ["sign out", "client"]))
        out.append(ServerAdminEntry(tab: .plugins, title: "Update or uninstall plugins", keywords: ["install", "catalog"]))
        out.append(ServerAdminEntry(tab: .logs, title: "Server log files", keywords: ["log", "error", "debug"]))
        out.append(ServerAdminEntry(tab: .trash, title: "Undo a delete", keywords: ["deleted", "restore", "7 days", "recycle"]))
        return out
    }()

    /// Matches on the title, the section name and keywords; only sections that are shown.
    static func results(_ query: String, visible: [ServerAdmin.Tab]) -> [ServerAdminEntry] {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return [] }
        let hits = all.filter { e in
            visible.contains(e.tab)
                && ([e.title, e.tab.title] + e.keywords).contains { $0.localizedCaseInsensitiveContains(q) }
        }
        // Title hits first, then the rest, each in index order
        let direct = hits.filter { $0.title.localizedCaseInsensitiveContains(q) }
        return direct + hits.filter { !direct.contains($0) }
    }
}
