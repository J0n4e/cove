import XCTest
@testable import Cove

/// Open Watch together groups made visible: which sessions a group's card gets, groups without one, Activity's green
/// dot, the shared list poll and the one-click join.
@MainActor
final class GroupVisibleTests: XCTestCase {
    typealias V = GroupVisibility

    private func session(_ id: String, _ user: String, _ item: String?) -> ActiveSession {
        let np = item.map { #","NowPlayingItem":{"Id":"\#($0)","Name":"Film"}"# } ?? ""
        return try! JSONDecoder().decode(ActiveSession.self, from: Data(#"{"Id":"\#(id)","UserName":"\#(user)"\#(np)}"#.utf8))
    }
    private func json(_ id: String, _ users: [String], _ state: String = "Playing") -> String {
        let p = users.map { "\"\($0)\"" }.joined(separator: ",")
        return #"{"GroupId":"\#(id)","GroupName":"Movie night","State":"\#(state)","Participants":[\#(p)]}"#
    }
    private func group(_ id: String, _ users: [String], _ state: String = "Playing") -> SyncPlayGroupInfo {
        try! JSONDecoder().decode(SyncPlayGroupInfo.self, from: Data(json(id, users, state).utf8))
    }
    private func matched(_ s: [ActiveSession], _ g: [SyncPlayGroupInfo], own: V.Own? = nil) -> [String: [String]] {
        V.matches(s, groups: g, own: own).mapValues { $0.map(\.Id) }
    }

    // MARK: Matching

    func testOneWaitingMemberIsMatched() {
        let s = [session("a", "jonae", "film"), session("x", "other", "show")]
        XCTAssertEqual(matched(s, [group("g", ["Jonae"], "Waiting")]), ["g": ["a"]])
        XCTAssertEqual(matched(s, [group("g", ["jonae", "notplaying"], "Paused")]), ["g": ["a"]])
    }

    func testSeveralItemsWithoutAPairAreNotGuessed() {
        let s = [session("a", "u1", "film"), session("b", "u2", "show")]
        XCTAssertEqual(matched(s, [group("g", ["u1", "u2"])]), [:])
        // The same user on two devices
        XCTAssertEqual(matched([session("a", "u1", "film"), session("b", "u1", "show")], [group("g", ["u1"])]), [:])
    }

    func testAPairWinsOverAThirdItem() {
        let s = [session("a", "u1", "film"), session("b", "u2", "show"), session("c", "u3", "film")]
        XCTAssertEqual(matched(s, [group("g", ["u1", "u2", "u3"])]), ["g": ["a", "c"]])
    }

    func testAnIdleGroupIsNotMatchedToSomethingAMemberWatchesElsewhere() {
        let s = [session("a", "u1", "film")]
        XCTAssertEqual(matched(s, [group("g", ["u1"], "Idle")]), [:])
    }

    func testAPairIsMatchedBeforeALoneMemberWhateverTheOrder() {
        // u1 is in g1's names too, but plays with u3 (g2)
        let s = [session("a", "u1", "film"), session("c", "u3", "film")]
        XCTAssertEqual(matched(s, [group("g1", ["u1", "u2"]), group("g2", ["u1", "u3"])]), ["g2": ["a", "c"]])
    }

    func testASessionTwoGroupsCouldClaimIsLeftAlone() {
        let s = [session("a", "u1", "film")]
        XCTAssertEqual(matched(s, [group("g1", ["u1"]), group("g2", ["u1", "u2"])]), [:])
    }

    func testOwnGroupUsesItsKnownItemOnly() {
        let s = [session("a", "me", "film"), session("b", "u2", "show")]
        XCTAssertEqual(matched(s, [group("g", ["me", "u2"])], own: ("g", "film")), ["g": ["a"]])
        // Known item, nobody seen playing it: no guess from what they play instead
        XCTAssertEqual(matched([session("b", "u2", "show")], [group("g", ["me", "u2"])], own: ("g", "film")), [:])
    }

    // MARK: Groups without a card

    func testUnmatchedGroups() {
        let s = [session("a", "u1", "film")]
        let g = [group("g1", ["u1"]), group("g2", ["u9"], "Idle")]
        let e = NowPlayingGroups.entries(s, groups: g)
        XCTAssertEqual(e.map(\.id), ["group-g1"])
        XCTAssertEqual(V.unmatched(g, entries: e).map(\.GroupId), ["g2"])
        XCTAssertEqual(V.unmatched(g, entries: []).map(\.GroupId), ["g1", "g2"], "no sessions at all: every group")
        XCTAssertTrue(V.unmatched([], entries: e).isEmpty)
    }

    // MARK: Dot

    func testDotOnlyForGroupsThisMacIsNotIn() {
        XCTAssertFalse(V.showsDot([], ownId: nil))
        XCTAssertTrue(V.showsDot([group("g1", ["u"])], ownId: nil))
        XCTAssertFalse(V.showsDot([group("g1", ["u"])], ownId: "g1"))
        XCTAssertTrue(V.showsDot([group("g1", ["u"]), group("g2", ["v"])], ownId: "g1"))
    }

    func testDotNeverSharesTheCountsCorner() {
        XCTAssertEqual(V.cornerWithCount(streams: 0), .topTrailing)
        XCTAssertEqual(V.cornerWithCount(streams: 2), .bottomTrailing)
        XCTAssertEqual(V.dotText, "Someone is watching together")
        XCTAssertEqual(V.tip(base: "", dot: true), V.dotText)
        XCTAssertEqual(V.tip(base: "Activity", dot: true), "Activity · Someone is watching together")
        XCTAssertEqual(V.tip(base: "Activity", dot: false), "Activity")
    }

    func testStorePublishesTheDot() {
        let o = OpenGroups()
        XCTAssertFalse(o.dot)
        o.show(true); XCTAssertTrue(o.dot)
        o.show(false); XCTAssertFalse(o.dot)
    }

    // MARK: Card

    func testCardTextAndButtonState() {
        XCTAssertEqual(V.title("Movie night"), "Watch together · Movie night")
        XCTAssertEqual(V.membersText(["jonae"]), "In the group: jonae")
        XCTAssertEqual(V.membersText(["jonae", "ldoctoru"]), "In the group: jonae, ldoctoru")
        let i = SyncPlayGroup.Info(id: "g", name: "n", participants: [], state: "Playing")
        XCTAssertEqual(V.joinState("g", .notInGroup), .join)
        XCTAssertEqual(V.joinState("g", .joining), .joining)
        XCTAssertEqual(V.joinState("g", .inGroup(i)), .member)
        XCTAssertEqual(V.joinState("other", .inGroup(i)), .join)
    }

    // MARK: Poll timing

    func testIntervals() {
        XCTAssertEqual(V.interval(page: false, failures: 0), 30)
        XCTAssertEqual(V.interval(page: true, failures: 0), 10)
        XCTAssertEqual(V.interval(page: false, failures: 1), 10, "one quick retry")
        XCTAssertEqual(V.interval(page: false, failures: 5), 30, "then back to the slow pace")
    }

    func testWait() {
        let t = Date(timeIntervalSince1970: 1_000_000)
        XCTAssertEqual(V.wait(now: t, lastRead: nil, left: nil, interval: 30), 0)
        XCTAssertEqual(V.wait(now: t, lastRead: t.addingTimeInterval(-12), left: nil, interval: 30), 18)
        XCTAssertEqual(V.wait(now: t, lastRead: t.addingTimeInterval(-12), left: nil, interval: 10), 0, "page opened")
        XCTAssertEqual(V.wait(now: t, lastRead: t.addingTimeInterval(60), left: nil, interval: 10), 10, "clock moved back")
        // Just left a group: once the server has dropped it, then the usual pace
        let left = t.addingTimeInterval(-0.5)
        XCTAssertEqual(V.wait(now: t, lastRead: t.addingTimeInterval(-1), left: left, interval: 30), 1.5)
        XCTAssertEqual(V.wait(now: t.addingTimeInterval(2), lastRead: t, left: left, interval: 30), 0)
        XCTAssertEqual(V.wait(now: t.addingTimeInterval(3), lastRead: t.addingTimeInterval(2), left: left, interval: 30), 29)
    }

    // MARK: Poll

    @MainActor private final class Server {
        var list: Data?
        var paths: [String] = []
        var allowed = true
        var onSend: @MainActor (String) -> Void = { _ in }
    }
    private func make(_ srv: Server) -> SyncPlayGroup {
        let g = SyncPlayGroup()
        g.runsDriver = false
        g.available = { srv.allowed }
        g.send = { path, _, _ in
            srv.paths.append(path)
            srv.onSend(path)
            return path == "/SyncPlay/List" ? srv.list : Data()
        }
        g.sleep = { _ in try await Task.sleep(nanoseconds: 1_000_000) }
        g.log = { _ in }
        return g
    }

    func testAFailedReadKeepsTheGroupsForOneRetryOnly() async {
        let srv = Server(), g = make(srv)
        srv.list = Data("[\(json("g1", ["u"]))]".utf8)
        await g.pollList()
        XCTAssertEqual(g.groups.map(\.GroupId), ["g1"])
        srv.list = nil
        await g.pollList()
        XCTAssertEqual(g.groups.count, 1)
        XCTAssertEqual(g.listFailures, 1)
        await g.pollList()
        XCTAssertTrue(g.groups.isEmpty)
        srv.list = Data("[\(json("g2", ["u"]))]".utf8)
        await g.pollList()
        XCTAssertEqual(g.groups.map(\.GroupId), ["g2"])
        XCTAssertEqual(g.listFailures, 0)
    }

    func testAnAnswerForThePreviousServerIsIgnored() async {
        let srv = Server(), g = make(srv)
        srv.list = Data("[\(json("old", ["u"]))]".utf8)
        srv.onSend = { _ in g.clearList() }   // switched while the request was running
        await g.pollList()
        XCTAssertTrue(g.groups.isEmpty)
        XCTAssertNil(g.lastListAt, "the new server is read at once")
    }

    func testNoRequestWithoutAccess() async {
        let srv = Server(), g = make(srv)
        srv.allowed = false
        await g.pollList()
        XCTAssertTrue(srv.paths.isEmpty)
        XCTAssertGreaterThan(g.listWait(page: false), 0, "and no busy loop")
    }

    func testServiceStopClearsTheGroups() async {
        let s = SyncPlayService(enabled: false)
        s.group.available = { true }
        let d = Data("[\(json("g1", ["u"]))]".utf8)
        s.group.send = { _, _, _ in d }
        await s.group.pollList()
        XCTAssertEqual(s.group.groups.count, 1)
        s.stop()
        XCTAssertTrue(s.group.groups.isEmpty)
    }

    // MARK: One-click join

    private func msg(_ s: String) -> SocketMessage { SocketEnvelope.decode(s)?.message ?? .other("") }

    func testJoinGoesThroughTheExistingRequest() async {
        let srv = Server(), g = make(srv)
        srv.onSend = { if $0 == "/SyncPlay/Join" { g.handle(self.msg(GroupFixtures.groupJoined)) } }
        let failure = await g.joinNow(GroupFixtures.gid)
        XCTAssertNil(failure)
        XCTAssertEqual(g.info?.id, GroupFixtures.gid)
        XCTAssertEqual(srv.paths.filter { $0 != "/SyncPlay/Ping" }, ["/SyncPlay/Join"])
        let again = await g.joinNow(GroupFixtures.gid)
        XCTAssertNil(again)
        XCTAssertEqual(srv.paths.filter { $0 == "/SyncPlay/Join" }.count, 1, "already in it")
        g.reset()
    }

    func testJoinFailuresHaveAText() async {
        let srv = Server(), g = make(srv)
        srv.onSend = { if $0 == "/SyncPlay/Join" { g.handle(self.msg(GroupFixtures.doesNotExist)) } }
        let gone = await g.joinNow("x")
        XCTAssertEqual(gone, "That group no longer exists")
        XCTAssertEqual(g.state, .notInGroup)
        let never = make(Server())   // the server never confirms
        let t = await never.joinNow("x")
        XCTAssertEqual(t, SyncPlayGroup.joinFailedText)
        XCTAssertEqual(never.state, .notInGroup, "the buttons work again")
    }

    func testSwitchingGroupsIgnoresTheOldGroupsGoodbye() async {
        let srv = Server(), g = make(srv)
        g.handle(msg(GroupFixtures.groupJoined))
        let other = GroupFixtures.groupJoined.replacingOccurrences(of: GroupFixtures.gid, with: "g2")
        srv.onSend = {
            guard $0 == "/SyncPlay/Join" else { return }
            g.handle(self.msg(GroupFixtures.groupLeft))   // late, for the group left on purpose
            XCTAssertEqual(g.state, .joining)
            g.handle(self.msg(other))
        }
        let failure = await g.joinNow("g2")
        XCTAssertNil(failure)
        XCTAssertEqual(g.info?.id, "g2")
        XCTAssertEqual(srv.paths.filter { $0 != "/SyncPlay/Ping" }, ["/SyncPlay/Leave", "/SyncPlay/Join"])
        g.reset()
    }

    // MARK: Wiring

    private func src(_ p: String) throws -> String {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        return try String(contentsOf: root.appendingPathComponent(p), encoding: .utf8)
    }

    func testDotInEveryNavigationLayoutAndOnePoll() throws {
        let root = try src("Sources/Classic/ClassicRoot.swift")
        XCTAssertTrue(root.contains(".modifier(ActivityBadgeFeed())"))
        XCTAssertTrue(try src("Sources/Shared/ActivityBadge.swift").contains(".modifier(OpenGroupsFeed())"), "read at the root")
        XCTAssertTrue(root.contains("WatchTogetherDot(enabled: classicDot)"), "sidebar, Classic style")
        XCTAssertTrue(try src("Sources/Classic/Glass3DToolbar.swift").contains("WatchTogetherDot(enabled: enabled"), "Clean style, bar and sidebar")
        XCTAssertTrue(try src("Sources/Classic/ClassicToolbarClassic.swift").contains("WatchTogetherDot(enabled: activity)"))
        XCTAssertFalse(try src("Sources/SyncPlay/NowPlayingGroups.swift").contains("send("), "the page has no poll of its own")
        let feed = try src("Sources/SyncPlay/OpenGroups.swift")
        XCTAssertTrue(feed.contains("AppVisibility.isVisible"))
        XCTAssertTrue(feed.contains("!playback.active"))
        XCTAssertTrue(feed.contains("isJellyfin && service.syncPlayAvailable"))
    }

    func testCardsKeepTheToolsAndTheButton() throws {
        let card = try src("Sources/SyncPlay/NowPlayingGroups.swift")
        XCTAssertTrue(card.contains("if members.count == 1 { SessionAdminControls(s: s)"))
        XCTAssertTrue(card.contains("WatchTogetherJoin(groupId: id, group: group)"))
        XCTAssertTrue(card.contains(".onTapGesture { Task { if let item = await emby.itemRecord(it.Id)"))
        XCTAssertTrue(try src("Sources/Classic/ClassicNowPlaying.swift").contains("NowPlayingSessions(group: emby.syncPlay.group"))
    }

    func testHelpExplainsIt() {
        for id in ["watch-together", "activity"] {
            let t = HelpTopics.all.first { $0.id == id }
            let text = (t?.sections ?? []).flatMap(\.blocks).map(\.plain).joined(separator: " ")
            XCTAssertTrue(text.contains("green dot"), id)
            XCTAssertTrue(text.contains("Watch together"), id)
        }
    }
}
