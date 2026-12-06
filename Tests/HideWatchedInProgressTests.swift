import XCTest
@testable import Cove

/// "Hide watched" in a series' episode row never hides an episode in progress (also a re-watch of a watched one),
/// and the row starts at that episode. Pure: SeriesPlayTarget.visibleEpisodes / startEpisode.
final class HideWatchedInProgressTests: XCTestCase {
    private func ep(_ id: String, _ e: Int, played: Bool = false, pos: Int64? = nil, runtime: Int64 = 13_200_000_000) -> Item {
        var ud = "\"Played\":\(played)"
        if let pos { ud += ",\"PlaybackPositionTicks\":\(pos)" }
        let json = "{\"Id\":\"\(id)\",\"Name\":\"n\(id)\",\"Type\":\"Episode\",\"ParentIndexNumber\":1,\"IndexNumber\":\(e),\"RunTimeTicks\":\(runtime),\"UserData\":{\(ud)}}"
        return try! JSONDecoder().decode(Item.self, from: Data(json.utf8))
    }
    private func secs(_ it: Item) -> Double {
        let t = Double(it.UserData?.PlaybackPositionTicks ?? 0) / 10_000_000
        return t > 30 ? t : 0
    }
    private func shown(_ eps: [Item], hide: Bool = true) -> [String] {
        SeriesPlayTarget.visibleEpisodes(eps, hideWatched: hide, resumeAt: secs, isPlayed: { $0.UserData?.Played ?? false }).map(\.Id)
    }

    func testWatchedHidden() { XCTAssertEqual(shown([ep("e1", 1, played: true), ep("e2", 2)]), ["e2"]) }

    func testWatchedAndInProgressKept() {
        // Seinfeld S1: E1 watched, E2 watched + 3m left (re-watch), E3 unwatched
        let eps = [ep("e1", 1, played: true), ep("e2", 2, played: true, pos: 12_000_000_000), ep("e3", 3)]
        XCTAssertEqual(shown(eps), ["e2", "e3"])
        XCTAssertEqual(SeriesPlayTarget.startEpisode(eps.filter { shown(eps).contains($0.Id) }, resumeAt: secs)?.Id, "e2")
    }

    func testUnwatchedKept() { XCTAssertEqual(shown([ep("e1", 1), ep("e2", 2, pos: 900_000_000)]), ["e1", "e2"]) }

    func testUnder30sWatchedHidden() {
        XCTAssertEqual(shown([ep("e1", 1, played: true, pos: 200_000_000), ep("e2", 2)]), ["e2"])
    }

    func testFinishedTailHidden() {
        XCTAssertEqual(shown([ep("e1", 1, played: true, pos: 13_200_000_000), ep("e2", 2)]), ["e2"])
    }

    func testShowAllKeepsEverything() {
        XCTAssertEqual(shown([ep("e1", 1, played: true), ep("e2", 2)], hide: false), ["e1", "e2"])
    }

    func testNoInProgressStartsAtBeginning() {
        XCTAssertNil(SeriesPlayTarget.startEpisode([ep("e1", 1), ep("e2", 2)], resumeAt: secs))
    }

    func testRowWiredToFilterAndStart() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let model = try String(contentsOf: root.appendingPathComponent("Sources/Shared/DetailModel.swift"), encoding: .utf8)
        XCTAssertTrue(model.contains("SeriesPlayTarget.visibleEpisodes("))
        let detail = try String(contentsOf: root.appendingPathComponent("Sources/Classic/ClassicDetail.swift"), encoding: .utf8)
        XCTAssertTrue(detail.contains("startAt: model.startEpisodeId"))
    }
}
