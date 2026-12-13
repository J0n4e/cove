import AppKit
import SwiftUI

// MARK: - Overview

struct ServerOverviewTab: View {
    @ObservedObject var model: ServerAdmin
    @AppStorage("accent") private var accentName = "red"
    @State private var confirm: Confirm?

    enum Confirm: Equatable { case restart, shutdown }

    var body: some View {
        ZStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Glass3DTokens.Space.l) {
                    ServerNowCard(model: model, openActivity: openActivity)
                    if let i = model.info { infoCard(i) }
                    else if let e = model.infoError { ServerAdminCard { Text(e).cvFont(13).foregroundColor(Glass3DTokens.Status.danger) } }
                    else { SkeletonShimmer(rows: 2, rowHeight: 44).skeletonCrossfade() }
                    CoveHelperCard()
                    powerCard
                }
                .padding(.bottom, Glass3DTokens.Space.s)
            }
            .scrollIndicators(.never)
            if let c = confirm { confirmSheet(c) }
        }
        .task {
            await model.loadOverview()
            await model.loadUserCount()
            await model.loadTasks()   // Tasks running + the running library scan
        }
        .keepsWindowOpen(confirm != nil)
    }

    /// SERVER: version / OS, update and uptime tags, the running library scan, Scan all libraries, the paths.
    func infoCard(_ i: ServerAdminInfo) -> some View {
        ServerAdminCard(title: "Server") {
            ServerAdminRow(title: "Version", hint: Self.versionLine(i)) {
                Text(i.os).cvFont(12).foregroundColor(Glass3DTokens.Grey.secondary).lineLimit(1)
            }
            if i.restartPending || i.startTime != nil {
                HStack(spacing: Glass3DTokens.Space.s) {
                    if i.restartPending { tag("Restart pending", icon: "arrow.clockwise.circle.fill", color: Glass3DTokens.Status.warning) }
                    if let s = i.startTime { tag("Up since " + ServerAdminDate.relative(s), icon: "clock", color: .gray) }
                }
            }
            if let scan = model.runningScan {
                ServerAdminRowDivider()
                ServerAdminRow(title: "Library scan", hint: "Running \u{00B7} \(Int(scan.progress ?? 0)) %") {
                    ServerProgressBar(percent: scan.progress ?? 0).frame(width: 150)
                }
            }
            ServerAdminRowDivider()
            ServerAdminRow(title: "Scan all libraries", hint: "Finds new and changed files") {
                Button("Scan now") { Task { await model.scanAll(); await model.loadTasks() } }
                    .buttonStyle(AboutButton(accentName: accentName))
            }
            VStack(alignment: .leading, spacing: Glass3DTokens.Space.xs) {
                if let a = i.localAddress { ServerMetaLine(label: "Local address", value: a) }
                if let a = i.wanAddress { ServerMetaLine(label: "Remote address", value: a) }
                if let p = i.cachePath { ServerMetaLine(label: "Cache", value: p) }
                if let p = i.transcodePath { ServerMetaLine(label: "Transcoding", value: p) }
                if let p = i.logPath { ServerMetaLine(label: "Logs", value: p) }
            }.padding(.top, Glass3DTokens.Space.xs)
        }
    }

    /// "Jellyfin 10.11.4 · <update line>".
    static func versionLine(_ i: ServerAdminInfo) -> String {
        var parts = [i.version.isEmpty ? i.product : i.product + " " + i.version]
        if let u = i.updateLine { parts.append(u) }
        return parts.joined(separator: " \u{00B7} ")
    }

    func tag(_ t: String, icon: String, color: Color) -> some View {
        HStack(spacing: Glass3DTokens.Space.xs) {
            Image(systemName: icon).cvFont(11).foregroundColor(color)
            Text(t).cvFont(12, weight: .semibold).foregroundColor(.white)
        }
        .padding(.horizontal, Glass3DTokens.Space.m).frame(height: 24)
        .background(Capsule().fill(Color.white.opacity(0.08)))
        .overlay(Capsule().stroke(Color.white.opacity(0.15), lineWidth: 0.5))
    }

    /// POWER: Restart… and Shut down… (red), each asks first.
    var powerCard: some View {
        ServerAdminCard(title: "Power") {
            ServerAdminRow(title: "Restart server", hint: "Playback stops for about a minute") {
                Button { confirm = .restart } label: { Text("Restart\u{2026}") }
                    .buttonStyle(AboutButton(accentName: accentName)).disabled(busy)
            }
            ServerAdminRowDivider()
            ServerAdminRow(title: "Shut down server", hint: "Needs to be started again on the machine it runs on") {
                Button { confirm = .shutdown } label: { Text("Shut down\u{2026}") }
                    .buttonStyle(GlassButtonStyle(.destructive)).disabled(busy)
            }
            powerStatus
        }
    }

    var busy: Bool { model.power == .restarting || model.power == .shuttingDown }

    @ViewBuilder var powerStatus: some View {
        switch model.power {
        case .none: EmptyView()
        case .restarting:
            HStack(spacing: Glass3DTokens.Space.s) { ProgressView().controlSize(.small); Text("Restarting… waiting for the server to come back.").cvFont(12).foregroundColor(Glass3DTokens.Grey.secondary) }
        case .shuttingDown: Text("Shutting down…").cvFont(12).foregroundColor(Glass3DTokens.Grey.secondary)
        case .back: Text("The server is back.").cvFont(12).foregroundColor(Glass3DTokens.Status.success)
        case .timedOut: Text("The server hasn't come back after 3 minutes. Check it on the machine it runs on.").cvFont(12).foregroundColor(Glass3DTokens.Status.warning)
        case .shutDown: Text("The server is shutting down. Start it again on the machine it runs on.").cvFont(12).foregroundColor(Glass3DTokens.Status.warning)
        case .failed(let m): Text(m).cvFont(12).foregroundColor(Glass3DTokens.Status.danger)
        }
    }

    func confirmSheet(_ c: Confirm) -> some View {
        let restart = c == .restart
        let n = model.streams ?? 0
        return ZStack {
            Color.black.opacity(0.45).ignoresSafeArea().onTapGesture { confirm = nil }
            VStack(alignment: .leading, spacing: Glass3DTokens.Space.m) {
                Text(restart ? "Restart the server?" : "Shut down the server?").cvFont(17, weight: .bold).foregroundColor(.white)
                Text(restart
                     ? "Everyone watching will be interrupted while the server restarts."
                     : "Everyone watching will be interrupted, and the server stays off until it's started again on its machine.")
                    .cvFont(13).foregroundColor(Glass3DTokens.Grey.primary).fixedSize(horizontal: false, vertical: true)
                Text(n == 0 ? "No one is watching right now." : (n == 1 ? "1 stream is playing right now." : "\(n) streams are playing right now."))
                    .cvFont(13, weight: .semibold).foregroundColor(n == 0 ? Glass3DTokens.Grey.secondary : Glass3DTokens.Status.warning)
                HStack {
                    Spacer()
                    Button("Cancel") { confirm = nil }.buttonStyle(AboutButton(accentName: accentName)).keyboardShortcut(.cancelAction)
                    Button(restart ? "Restart" : "Shut Down") {
                        confirm = nil
                        Task { if restart { await model.restart() } else { await model.shutdown() } }
                    }.buttonStyle(GlassButtonStyle(.destructive))
                }
            }
            .padding(Glass3DTokens.Space.xl).frame(width: 420)
            .modifier(PanelSurface(classic: true))
        }
    }

    func openActivity() {
        ProfileActions.open("nowplaying")
        if let w = NSApp.windows.first(where: { !($0 is PanelWindow) && $0.isVisible && $0.canBecomeMain }) {
            w.makeKeyAndOrderFront(nil)
        }
    }
}

/// NOW: stat tiles for what the code already knows (a tile without data is left out) + Open Activity.
struct ServerNowCard: View {
    @ObservedObject var model: ServerAdmin
    let openActivity: () -> Void
    @AppStorage("accent") private var accentName = "red"

    /// (value, label) of the tiles that have data, in order.
    nonisolated static func tiles(streams: Int?, transcoding: Int?, tasksRunning: Int?, users: Int?) -> [(Int, String)] {
        let all: [(Int?, String)] = [(streams, "Playing now"), (transcoding, "Transcoding"),
                                     (tasksRunning, "Tasks running"), (users, "Users")]
        var out: [(Int, String)] = []
        for p in all { if let v = p.0 { out.append((v, p.1)) } }
        return out
    }

    var body: some View {
        let list = Self.tiles(streams: model.streams, transcoding: model.transcoding,
                              tasksRunning: model.tasksLoaded ? model.tasks.filter(\.running).count : nil,
                              users: model.userCount)
        ServerAdminCard(title: "Now") {
            if !list.isEmpty {
                HStack(spacing: Glass3DTokens.Space.m) {
                    ForEach(list, id: \.1) { v, l in tile(v, l) }
                }
            }
            HStack {
                Spacer()
                Button("Open Activity") { openActivity() }.buttonStyle(AboutButton(accentName: accentName))
            }
        }
    }

    private func tile(_ v: Int, _ label: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("\(v)").cvFont(Glass3DTokens.Text.section, weight: .bold).foregroundColor(.white)
            Text(label).cvFont(11).foregroundColor(Glass3DTokens.Grey.secondary).lineLimit(1)
        }
        .padding(.horizontal, Glass3DTokens.Space.m).padding(.vertical, Glass3DTokens.Space.s)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: Glass3DTokens.Radius.row, style: .continuous).fill(Color.white.opacity(Glass3DTokens.Fill.subtle)))
    }
}

// MARK: - Tasks

struct ServerTasksTab: View {
    @ObservedObject var model: ServerAdmin
    @State private var query = ""

    var body: some View {
        VStack(alignment: .leading, spacing: Glass3DTokens.Space.m) {
            HStack(spacing: Glass3DTokens.Space.s) {
                Image(systemName: "magnifyingglass").cvFont(12).foregroundColor(Glass3DTokens.Grey.secondary)
                TextField("Filter tasks", text: $query).textFieldStyle(.plain).cvFont(13).foregroundColor(.white)
                if !query.isEmpty {
                    Button { query = "" } label: { Image(systemName: "xmark.circle.fill").foregroundColor(Glass3DTokens.Grey.secondary) }
                        .buttonStyle(.plainHand)
                }
            }
            .padding(.horizontal, Glass3DTokens.Space.m).frame(height: 30).frame(maxWidth: 320)
            .background(Capsule().fill(Color.white.opacity(0.08)))
            .overlay(Capsule().stroke(Color.white.opacity(0.15), lineWidth: 0.5))

            if let e = model.tasksError, model.tasks.isEmpty {
                ServerAdminNotice(icon: "exclamationmark.triangle", text: e)
            } else if !model.tasksLoaded {
                SkeletonShimmer(rows: 4).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top).skeletonCrossfade()
            } else {
                let sections = ServerTaskGrouping.sections(model.tasks, query: query)
                if sections.isEmpty {
                    ServerAdminNotice(icon: "magnifyingglass", text: "No tasks match \u{201C}\(query)\u{201D}.")
                } else {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: Glass3DTokens.Space.l) {
                            ForEach(sections, id: \.title) { s in
                                ServerAdminCard(title: s.title) {
                                    ForEach(Array(s.tasks.enumerated()), id: \.element.id) { i, t in
                                        if i > 0 { Rectangle().fill(Color.white.opacity(0.10)).frame(height: 0.5) }
                                        ServerTaskRow(task: t, model: model)
                                    }
                                }
                            }
                        }.padding(.bottom, Glass3DTokens.Space.s)
                    }
                    .scrollIndicators(.never)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .task { await model.pollTasks() }   // cancelled when the tab goes away
    }
}

struct ServerTaskRow: View {
    let task: ServerTask
    @ObservedObject var model: ServerAdmin
    @AppStorage("accent") private var accentName = "red"

    var body: some View {
        HStack(alignment: .center, spacing: Glass3DTokens.Space.m) {
            VStack(alignment: .leading, spacing: Glass3DTokens.Space.xs) {
                Text(task.name).cvFont(13, weight: .semibold).foregroundColor(.white).lineLimit(1)
                if task.running {
                    HStack(spacing: Glass3DTokens.Space.s) {
                        ServerProgressBar(percent: task.progress ?? 0).frame(maxWidth: 260)
                        Text(task.state == .cancelling ? "Stopping…" : "Running · \(Int(task.progress ?? 0)) %")
                            .cvFont(11).foregroundColor(Glass3DTokens.Grey.secondary)
                    }
                } else {
                    Text(lastLine).cvFont(11).foregroundColor(task.last?.failed == true ? Glass3DTokens.Status.danger : Glass3DTokens.Grey.secondary).lineLimit(1)
                        .help(task.last?.error ?? "")
                }
                if !task.triggers.isEmpty {
                    Text(task.triggers.joined(separator: " · ")).cvFont(11).foregroundColor(Glass3DTokens.Grey.tertiary).lineLimit(1)
                }
            }
            Spacer(minLength: 8)
            if task.running {
                Button { Task { await model.stop(task) } } label: { Label("Stop", systemImage: "stop.fill") }
                    .buttonStyle(AboutButton(accentName: accentName)).disabled(task.state == .cancelling)
            } else {
                Button { Task { await model.run(task) } } label: { Label("Run now", systemImage: "play.fill") }
                    .buttonStyle(AboutButton(accentName: accentName))
            }
        }
        .padding(.vertical, Glass3DTokens.Space.xs)
        .contentShape(Rectangle())
        .help(task.description)
    }

    var lastLine: String {
        guard let r = task.last, !r.status.isEmpty else { return "Never run" }
        var parts = [r.failed ? "Failed" : r.status]
        if let e = r.end { parts.append(ServerAdminDate.relative(e)) }
        if let d = r.duration { parts.append("took " + ServerAdminDate.duration(d)) }
        return parts.joined(separator: " · ")
    }
}
