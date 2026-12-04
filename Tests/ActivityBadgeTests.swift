import XCTest
@testable import Cove

final class ActivityBadgeTests: XCTestCase {
    private let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    private func src(_ f: String) throws -> String { try String(contentsOf: root.appendingPathComponent(f), encoding: .utf8) }

    private func sessions(_ json: String) throws -> [ActiveSession] {
        try JSONDecoder().decode([ActiveSession].self, from: Data(json.utf8))
    }

    func testCountIgnoresSessionsWithoutItem() throws {
        let list = try sessions(#"""
        [{"Id":"a","NowPlayingItem":{"Id":"m","Name":"Film"}},{"Id":"b"},{"Id":"c","PlayState":{"IsPaused":false}}]
        """#)
        XCTAssertEqual(ActivityBadge.count(list), 1)
        XCTAssertEqual(ActivityBadge.count([]), 0)
        // Same rule as the page: the page shows Emby.playingSessions
        XCTAssertEqual(ActivityBadge.count(list), Emby.playingSessions(list).count)
    }

    func testSessionsMessageGivesCount() throws {
        let env = try XCTUnwrap(SocketEnvelope.decode(LeftoversTests.sessionsMessage))
        guard case .sessions(let live) = env.message else { return XCTFail("not decoded as Sessions") }
        XCTAssertEqual(ActivityBadge.count(live.list), 2)
        let empty = try XCTUnwrap(SocketEnvelope.decode(#"{"MessageType":"Sessions","Data":[{"Id":"x","UserName":"u"}]}"#))
        guard case .sessions(let none) = empty.message else { return XCTFail("not decoded as Sessions") }
        XCTAssertEqual(ActivityBadge.count(none.list), 0, "stopped session without an item: no badge")
    }

    @MainActor func testPublishOnlyChanges() {
        let nav = ClassicNavState()
        XCTAssertTrue(ActivityBadge.publish(2, .socket, nav: nav))
        XCTAssertEqual(nav.activeCount, 2)
        XCTAssertFalse(ActivityBadge.publish(2, .poll, nav: nav))
        XCTAssertTrue(ActivityBadge.publish(sessions: [], .page, nav: nav))
        XCTAssertEqual(nav.activeCount, 0)
        XCTAssertEqual(ActivityBadge.logLine(1, .stop), "activity badge: 1 (stop)")
    }

    func testStopTriggersRefresh() {
        XCTAssertTrue(ActivityBadge.refreshOnPlaybackChange(was: true, now: false))
        XCTAssertFalse(ActivityBadge.refreshOnPlaybackChange(was: false, now: true))
        XCTAssertFalse(ActivityBadge.refreshOnPlaybackChange(was: false, now: false))
        XCTAssertEqual(ActivityBadge.stopRefreshDelay, 2)
    }

    func testWiring() throws {
        let page = try src("Sources/Classic/ClassicNowPlaying.swift")
        XCTAssertTrue(page.contains("ActivityBadge.publish(sessions: s, .page)"), "the page publishes its count")
        XCTAssertFalse(page.contains("NowPlayingLive.stopText"), "leaving the page must not end the badge's subscription")
        let rootView = try src("Sources/Classic/ClassicRoot.swift")
        XCTAssertTrue(rootView.contains(".modifier(ActivityBadgeFeed())"))
        XCTAssertTrue(rootView.contains("ActivityBadge.publish(sessions: await emby.nowPlaying(), .poll)"))
        XCTAssertFalse(rootView.contains("nowPlaying().count"), "one counting rule only")
        let feed = try src("Sources/Shared/ActivityBadge.swift")
        XCTAssertTrue(feed.contains("NowPlayingLive.startText"))
        XCTAssertTrue(feed.contains(".stop)"))
    }
}
