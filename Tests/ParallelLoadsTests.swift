import XCTest
@testable import Cove

/// Home rows, the launch server check and item pages load their parts together; the order on screen stays the same.
final class ParallelLoadsTests: XCTestCase {
    private var root: URL { URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent() }
    private func source(_ path: String) throws -> String {
        try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)
    }
    private func body(_ src: String, from start: String, to end: String) -> String {
        guard let a = src.range(of: start), let b = src.range(of: end, range: a.upperBound..<src.endIndex) else { return "" }
        return String(src[a.lowerBound..<b.lowerBound])
    }

    // MARK: ordering helper

    func testInOrderRebuildsStartingOrder() {
        let got = [(2, "c"), (0, "a"), (1, "b")]
        XCTAssertEqual(Emby.inOrder(got, count: 3, empty: ""), ["a", "b", "c"])
    }
    func testInOrderFillsMissingWithEmpty() {
        XCTAssertEqual(Emby.inOrder([(1, [5])], count: 3, empty: [Int]()), [[], [5], []])
        XCTAssertEqual(Emby.inOrder([(7, 1)], count: 2, empty: 0), [0, 0])   // out of range ignored
        XCTAssertEqual(Emby.inOrder([(Int, Int)](), count: 0, empty: 0), [])
    }

    func testParseInfoReadsKindAndVersionFromOneAnswer() {
        let jf = Emby.parseInfo(["ProductName": "Jellyfin Server", "Version": "10.10.3"])
        XCTAssertTrue(jf.jellyfin); XCTAssertEqual(jf.version, "10.10.3")
        let emby = Emby.parseInfo(["ProductName": "Emby Server", "Version": "4.8.0.0"])
        XCTAssertFalse(emby.jellyfin); XCTAssertEqual(emby.version, "4.8.0.0")
        let none = Emby.parseInfo([:])
        XCTAssertFalse(none.jellyfin); XCTAssertNil(none.version)
    }

    func testWhenRunsOnlyWhenAsked() async {
        let yes = await DetailModel.when(true, 0) { 5 }
        let no = await DetailModel.when(false, 0) { 5 }
        XCTAssertEqual(yes, 5); XCTAssertEqual(no, 0)
    }

    // MARK: source guards

    func testHomeRowsLoadTogether() throws {
        let s = body(try source("Sources/Emby+Library.swift"), from: "func loadHome()", to: "nonisolated static func inOrder")
        XCTAssertTrue(s.contains("async let resumeItems"))
        XCTAssertTrue(s.contains("async let upItems"))
        XCTAssertTrue(s.contains("withTaskGroup"))
        XCTAssertTrue(s.contains("Self.inOrder("))
        XCTAssertFalse(s.contains("await latest("), "rows must not be awaited one by one in the loop")
    }

    func testServerInfoFetchedOnceAndLaunchDoesNotWait() throws {
        let src = try source("Sources/Emby+Servers.swift")
        let kind = body(src, from: "func refreshServerKind() async", to: "func refreshServerKindForLaunch")
        XCTAssertEqual(kind.components(separatedBy: "/System/Info/Public").count - 1, 0)
        XCTAssertEqual(kind.components(separatedBy: "publicInfo(").count - 1, 1)
        let resume = body(src, from: "func resume(_ e: SavedServer)", to: "func serverName")
        XCTAssertTrue(resume.contains("await refreshServerKindForLaunch()"))
        let launch = body(src, from: "func refreshServerKindForLaunch", to: "/// The list goes to")
        XCTAssertTrue(launch.contains("Task { await refreshServerKind() }"))
    }

    func testDetailPartsLoadTogether() throws {
        let s = body(try source("Sources/Shared/DetailModel.swift"), from: "func load() async", to: "nonisolated static func when")
        for part in ["async let fullR", "async let epsR", "async let ssR", "async let nextR", "async let kidsR",
                     "async let inR", "async let simR", "async let langR"] {
            XCTAssertTrue(s.contains(part), part)
        }
    }
}
