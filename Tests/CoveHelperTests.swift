import XCTest
@testable import Cove

final class CoveHelperTests: XCTestCase {
    func testFullJSON() {
        let j = #"{"Name":"Cove Helper","Version":"0.3.0","Capabilities":["pauseKeeper","autoUpdate","future"],"PauseKeeper":{"Enabled":true,"Running":true,"MaxPauseMinutes":120,"StopPlayerAtMax":true,"SessionsKeptAlive":12,"PlayersStopped":3,"PausedNow":1}}"#
        let i = CoveHelperInfo.decode(Data(j.utf8))
        XCTAssertEqual(i?.version, "0.3.0")
        XCTAssertEqual(i?.pauseKeeper?.maxPauseMinutes, 120)
        XCTAssertEqual(i?.pauseKeeper?.sessionsKeptAlive, 12)
        XCTAssertTrue(i?.has("pauseKeeper") ?? false)
        XCTAssertTrue(i?.has("autoUpdate") ?? false)
        XCTAssertFalse(i?.has("nope") ?? true)
        XCTAssertTrue(i?.pauseKeeperOn ?? false)
        XCTAssertEqual(i?.pauseKeeperLine, "Pause Keeper: on · keeps paused sessions alive (stops the player after 120 min)")
        XCTAssertEqual(i?.countsLine, "12 kept alive · 3 players stopped · 1 paused now")
    }

    func testPartialJSON() {
        let i = CoveHelperInfo.decode(Data(#"{"Version":"0.1.0"}"#.utf8))
        XCTAssertNotNil(i)
        XCTAssertEqual(i?.version, "0.1.0")
        XCTAssertFalse(i?.has("pauseKeeper") ?? true)
        XCTAssertFalse(i?.pauseKeeperOn ?? true)
        XCTAssertNil(i?.countsLine)
        XCTAssertEqual(i?.pauseKeeperLine, "Pause Keeper: off")
    }

    func testAbsent() {
        XCTAssertNil(CoveHelperInfo.decode(Data()))
        XCTAssertNil(CoveHelperInfo.decode(Data("<html>Not found</html>".utf8)))
        XCTAssertNil(CoveHelperInfo.decode(Data("[]".utf8)))
    }

    func testHelpAndReadmeMention() throws {
        XCTAssertTrue(HelpTopics.all.contains { $0.sections.contains { $0.heading.contains("Cove Helper") } })
    }
}
