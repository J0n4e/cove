import XCTest
@testable import Cove

/// Engine.IO v4 polling + Socket.IO packet parsing for Bazarr's live connection
/// (Sources/Integrations/Bazarr/BazarrLive.swift).
final class BazarrLiveTests: XCTestCase {
    func testHandshake() {
        // What Bazarr answers through Cloudflare (no WebSocket upgrade offered)
        let p = EngineIO.decodePayload(#"0{"sid":"eTJWIQyUfpXd_FH7AAAG","upgrades":[],"pingTimeout":20000,"pingInterval":25000,"maxPayload":1000000}"#)
        XCTAssertEqual(p, [.open(sid: "eTJWIQyUfpXd_FH7AAAG", pingInterval: 25000, pingTimeout: 20000, upgrades: [])])
        XCTAssertEqual(EngineIO.decodePacket("0not json"), .unknown("0not json"))
    }

    func testNamespaceConnect() {
        XCTAssertEqual(EngineIO.decodePacket(#"40{"sid":"abc"}"#), .message(#"0{"sid":"abc"}"#))
        XCTAssertEqual(EngineIO.decodeSocket(#"0{"sid":"abc"}"#), .connect)
        XCTAssertEqual(EngineIO.decodeSocket("0"), .connect)
        XCTAssertEqual(EngineIO.decodeSocket(#"4{"message":"Not allowed"}"#), .connectError(#"{"message":"Not allowed"}"#))
    }

    func testPingPongCloseNoop() {
        XCTAssertEqual(EngineIO.decodePacket("2"), .ping)
        XCTAssertEqual(EngineIO.decodePacket("3"), .pong)
        XCTAssertEqual(EngineIO.decodePacket("1"), .close)
        XCTAssertEqual(EngineIO.decodePacket("6"), .noop)
    }

    func testDataEvent() {
        let sp = EngineIO.decodeSocket(#"2["data",{"type":"movie","action":"update","payload":975}]"#)
        XCTAssertEqual(sp, .event(name: "data", data: nil))
        XCTAssertEqual(EngineIO.bazarrEvent(sp), BazarrEvent(kind: .movie, action: "update", id: 975))
        // Namespace + ack id before the array
        let ns = EngineIO.decodeSocket(#"2/x,12["data",{"type":"episode","action":"delete","payload":"5"}]"#)
        XCTAssertEqual(EngineIO.bazarrEvent(ns), BazarrEvent(kind: .episode, action: "delete", id: 5))
        // Events Cove doesn't follow
        XCTAssertNil(EngineIO.bazarrEvent(EngineIO.decodeSocket(#"2["data",{"type":"badges","action":"update","payload":null}]"#)))
        XCTAssertNil(EngineIO.bazarrEvent(EngineIO.decodeSocket(#"2["data",{"type":"movie","action":"update","payload":null}]"#)))
        XCTAssertNil(EngineIO.bazarrEvent(EngineIO.decodeSocket(#"2["other",{"type":"movie","payload":1}]"#)))
    }

    func testMultiPacketPayload() {
        let payload = "40{\"sid\":\"x\"}\u{1e}2\u{1e}42[\"data\",{\"type\":\"series\",\"action\":\"update\",\"payload\":3}]\u{1e}42[\"data\",{\"type\":\"movie\",\"action\":\"update\",\"payload\":7}]"
        let p = EngineIO.decodePayload(payload)
        XCTAssertEqual(p.count, 4)
        XCTAssertEqual(p[1], .ping)
        XCTAssertEqual(EngineIO.events(in: payload), [BazarrEvent(kind: .series, action: "update", id: 3),
                                                       BazarrEvent(kind: .movie, action: "update", id: 7)])
        XCTAssertEqual(EngineIO.decodePayload(""), [])
    }

    func testPollPath() {
        XCTAssertEqual(EngineIO.pollPath(sid: nil, t: "abc"), "/api/socket.io/?EIO=4&transport=polling&t=abc")
        XCTAssertEqual(EngineIO.pollPath(sid: "a-b_c", t: "t"), "/api/socket.io/?EIO=4&transport=polling&t=t&sid=a-b_c")
    }

    func testBackoff() {
        XCTAssertEqual(EngineIO.backoff(0), 5)
        XCTAssertEqual(EngineIO.backoff(1), 5)
        XCTAssertEqual(EngineIO.backoff(2), 10)
        XCTAssertEqual(EngineIO.backoff(3), 20)
        XCTAssertEqual(EngineIO.backoff(50), 300)
    }

    func testHistoryFallbackDiff() {
        let a = BazarrHistoryEntry(kind: .movie, id: 1, seriesId: nil, action: 1, timestamp: "t1", path: "/m/a.srt")
        let b = BazarrHistoryEntry(kind: .episode, id: 9, seriesId: 2, action: 3, timestamp: "t2", path: nil)
        // First look only remembers
        XCTAssertEqual(EngineIO.newHistory(seen: nil, now: [a, b]), [])
        XCTAssertEqual(EngineIO.newHistory(seen: [a.key], now: [a, b]), [BazarrEvent(kind: .episode, action: "update", id: 9)])
        // Two new rows for the same film: one change
        let a2 = BazarrHistoryEntry(kind: .movie, id: 1, seriesId: nil, action: 4, timestamp: "t3", path: "/m/a.srt")
        let a3 = BazarrHistoryEntry(kind: .movie, id: 1, seriesId: nil, action: 2, timestamp: "t4", path: "/m/a.srt")
        XCTAssertEqual(EngineIO.newHistory(seen: [a.key, b.key], now: [a3, a2, a, b]), [BazarrEvent(kind: .movie, action: "update", id: 1)])
    }

    func testLiveLogsNeverTheKeyOrAddress() throws {
        let src = try String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/Integrations/Bazarr/BazarrLive.swift"), encoding: .utf8)
        for line in src.split(separator: "\n") where line.contains("DebugLog.write") {
            XCTAssertFalse(line.contains("base") || line.contains("SealedPrefs") || line.contains("address") || line.contains("u)"), String(line))
        }
        XCTAssertTrue(src.contains("Settings → Connect") || src.contains("bazarr live: connected"))
    }
}
