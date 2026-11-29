import XCTest
@testable import Cove

/// Cove Helper 0.3.0-beta.6 Added Feed: the socket message, the catch-up, dedupe with OtherIds, the fallback to
/// polling, and the Cove Helper tab's card (hidden without NotifyAdded).
@MainActor
final class HelperAddedFeedTests: XCTestCase {
    private func defaults() -> UserDefaults {
        let name = "helper-feed-\(UUID().uuidString)"
        let d = UserDefaults(suiteName: name)!
        d.removePersistentDomain(forName: name)
        return d
    }

    // MARK: Decoding

    func testSocketMessageFull() throws {
        let j = #"""
        {"MessageType":"CoveHelperItemsAdded","Data":{"Utc":"2026-11-29T10:00:00.0000000Z","Items":[
          {"Id":"e1","Name":"Pilot","Type":"Episode","SeriesName":"Severance","SeriesId":"s1","ParentIndexNumber":2,"IndexNumber":1,"DateCreated":"2026-11-29T09:59:00.0000000Z","Announced":"2026-11-29T10:00:00Z","OtherIds":["e1b"]},
          {"Id":"m1","Name":"Dune","Type":"Movie","ProductionYear":2021}]}}
        """#
        let env = try XCTUnwrap(SocketEnvelope.decode(j))
        guard case .helperItemsAdded(let b) = env.message else { return XCTFail("not decoded") }
        XCTAssertEqual(b.Utc, "2026-11-29T10:00:00.0000000Z")
        XCTAssertEqual(b.entries.count, 2)
        let e = b.entries[0]
        XCTAssertEqual(e.allIds, ["e1", "e1b"])
        let it = try XCTUnwrap(e.item)
        XCTAssertTrue(it.isEpisode)
        XCTAssertEqual(it.SeriesId, "s1")
        XCTAssertEqual(NewMediaDetector.episodeCode(it), "S2:E1")
        XCTAssertEqual(b.entries[1].item?.ProductionYear, 2021)
    }

    func testPartialEntriesAndOddPayload() throws {
        let b = try XCTUnwrap(HelperAddedBatch.decode(Data(#"{"Items":[{"Id":"x"},{"Name":"no id"}]}"#.utf8)))
        XCTAssertNil(b.Utc)
        XCTAssertEqual(b.entries.count, 2)
        XCTAssertNotNil(b.entries[0].item)
        XCTAssertNil(b.entries[1].item, "an entry without an id is ignored")
        XCTAssertEqual(HelperAddedBatch.decode(Data("{}".utf8))?.entries, [])
        XCTAssertNil(HelperAddedBatch.decode(Data("<html>".utf8)))
        // A broken Data stays .other (the socket keeps working)
        let env = try XCTUnwrap(SocketEnvelope.decode(#"{"MessageType":"CoveHelperItemsAdded","Data":"oops"}"#))
        XCTAssertEqual(env.message, .other("CoveHelperItemsAdded"))
    }

    // MARK: Catch-up Since

    func testSincePersistedPerServerAndUser() {
        let d = defaults()
        let s = HelperFeedSince(defaults: d)
        XCTAssertNil(s.get(server: "https://a", userId: "u"))
        s.set("2026-11-29T10:00:00Z", server: "https://A", userId: "u")
        XCTAssertEqual(s.get(server: "https://a", userId: "u"), "2026-11-29T10:00:00Z")
        XCTAssertNil(s.get(server: "https://a", userId: "other"))
        XCTAssertNil(s.get(server: "https://b", userId: "u"))
        XCTAssertEqual(HelperFeedSince(defaults: d).get(server: "https://a", userId: "u"), "2026-11-29T10:00:00Z", "survives a restart")
        XCTAssertNotNil(NewMediaDetector.parseDate(HelperFeedSince.iso(Date())))
    }

    // MARK: Dedupe

    func testDedupeWithOtherIds() {
        let a = HelperAddedEntry(Id: "m1", Name: "Dune", Type: "Movie", OtherIds: ["m1-4k"])
        let copy = HelperAddedEntry(Id: "m1-4k", Name: "Dune", Type: "Movie")
        let b = HelperAddedEntry(Id: "m2", Name: "Heat", Type: "Movie")
        XCTAssertEqual(NewMediaDetector.helperFresh([a, copy, b], seen: []).map(\.Id), ["m1", "m2"])
        // The poll already saw the 4K copy: the item isn't news again
        XCTAssertEqual(NewMediaDetector.helperFresh([a, b], seen: ["m1-4k"]).map(\.Id), ["m2"])
        let st = NewMediaLibraryState(newest: 0, seen: ["x"], checked: 0)
        XCTAssertEqual(NewMediaDetector.rememberIds(["x", "m1-4k", "m1-4k"], in: st).seen, ["x", "m1-4k"])
    }

    func testServiceAnnouncesOnceAndPollSkipsTheCopy() async {
        let src = StubNewMediaSource(), n = StubNotifier(), d = defaults()
        var now = Date(timeIntervalSince1970: 1_795_000_000)
        let svc = NewMediaService(enabled: false, notifier: n, makeSource: { _ in src }, defaults: d, prefs: { NewMediaPrefs() },
                                  now: { now }, sleep: { _ in try await Task.sleep(nanoseconds: 3_600_000_000_000) }, log: { _ in })
        svc.update(NewMediaSession(server: "https://a", userId: "u", token: "t", authHeader: "MediaBrowser"))
        await svc.check()   // baseline
        src.libOf = ["m1": "L1", "m1-4k": "L1"]
        let e = HelperAddedEntry(Id: "m1", Name: "Dune", Type: "Movie", ProductionYear: 2021,
                                 DateCreated: "2026-11-29T10:00:00Z", OtherIds: ["m1-4k"])
        // Another server's message is ignored (active server only)
        await svc.helperItems([e], server: "https://b", userId: "u", catchUp: false)
        XCTAssertTrue(n.posted.isEmpty)
        await svc.helperItems([e], server: "https://a", userId: "u", catchUp: false)
        XCTAssertEqual(n.posted.map(\.body), ["Dune (2021)"])
        // The same item again (catch-up) and the copy found by the next poll: nothing new
        await svc.helperItems([e], server: "https://a", userId: "u", catchUp: true)
        now = now.addingTimeInterval(600)
        src.latestByLib["L1"] = [NewMediaItem(Id: "m1-4k", Name: "Dune", type: "Movie", ProductionYear: 2021, DateCreated: "2026-11-29T10:00:00Z")]
        await svc.check()
        XCTAssertEqual(n.posted.count, 1)
    }

    // MARK: Fallback

    func testFallbackSelection() throws {
        let on = try XCTUnwrap(CoveHelperInfo.decode(Data(#"{"Capabilities":["addedFeed"],"AddedFeed":{"Enabled":true,"Announced":3}}"#.utf8)))
        let old = try XCTUnwrap(CoveHelperInfo.decode(Data(#"{"Capabilities":["pauseKeeper"]}"#.utf8)))
        let off = try XCTUnwrap(CoveHelperInfo.decode(Data(#"{"Capabilities":["addedFeed"],"AddedFeed":{"Enabled":false}}"#.utf8)))
        func mode(_ i: CoveHelperInfo?, jf: Bool = false, live: Bool = true, up: Bool = true, failed: Bool = false) -> HelperFeedMode {
            HelperFeedMode.decide(isJellyfin: jf, info: i, liveSetting: live, socketConnected: up, failed: failed)
        }
        XCTAssertEqual(mode(on), .helper)
        XCTAssertEqual(mode(nil), .polling, "no plugin")
        XCTAssertEqual(mode(old), .polling, "capability absent")
        XCTAssertEqual(mode(off), .polling, "feature off")
        XCTAssertEqual(mode(on, jf: true), .polling, "Jellyfin")
        XCTAssertEqual(mode(on, failed: true), .polling, "catch-up error")
        XCTAssertEqual(mode(on, up: false), .polling, "socket down")
        XCTAssertEqual(mode(on, live: false), .polling, "live connection off")
        XCTAssertEqual(NewMediaService.pollInterval(helperFeed: false), 600, "today's polling unchanged")
        XCTAssertEqual(NewMediaService.pollInterval(helperFeed: true), 1800, "safety net, never off")
        XCTAssertEqual(on.addedFeedLine, "Added Feed: on · 3 announced")
        XCTAssertEqual(off.addedFeedLine, "Added Feed: off")
        XCTAssertNil(old.addedFeedLine)
    }

    func testFallbackSwitchLogs() {
        var lines: [String] = []
        let svc = NewMediaService(enabled: false, notifier: StubNotifier(), makeSource: { _ in StubNewMediaSource() },
                                  defaults: defaults(), log: { lines.append($0) })
        svc.setHelperFeed(true)
        XCTAssertTrue(svc.helperFeedActive)
        svc.setHelperFeed(false)
        XCTAssertFalse(svc.helperFeedActive)
        XCTAssertTrue(lines.contains("notify: polling (no helper feed)"))
    }

    // MARK: Status, settings, card

    func testStatusLine() throws {
        let s = try XCTUnwrap(CoveHelperStatus.decode(Data(#"{"AddedFeed":{"Enabled":true,"Running":true,"Announced":12,"Deduped":1,"LastItems":["Dune","Severance"]}}"#.utf8)))
        XCTAssertEqual(s.addedFeed?.line(), "12 announced · 1 duplicate merged · last: Dune, Severance")
        let e = try XCTUnwrap(CoveHelperStatus.decode(Data(#"{"AddedFeed":{"Error":"Library monitor failed"}}"#.utf8)))
        XCTAssertEqual(e.addedFeed?.errorText, "Library monitor failed")
        XCTAssertEqual(CoveHelperStatus.decode(Data("{}".utf8))?.addedFeed, nil)
    }

    func testCardHiddenWithoutKeyAndKeyNeverAdded() throws {
        let old = try XCTUnwrap(CoveHelperConfig.decode(Data(#"{"Enabled":true}"#.utf8)))
        XCTAssertFalse(old.hasAddedFeed)
        XCTAssertNil(old.applying(old.settings)["NotifyAdded"], "never add a key the plugin doesn't have")
        let c = try XCTUnwrap(CoveHelperConfig.decode(Data(#"{"Enabled":true,"NotifyAdded":false,"Future":1}"#.utf8)))
        XCTAssertTrue(c.hasAddedFeed)
        var s = c.settings
        XCTAssertFalse(s.notifyAdded)
        s.notifyAdded = true
        let o = c.applying(s)
        XCTAssertEqual(o["NotifyAdded"] as? Bool, true)
        XCTAssertNotNil(o["Future"])
        let tab = try String(contentsOfFile: Self.source("Sources/Classic/Glass3DServerCoveHelper.swift"), encoding: .utf8)
        XCTAssertTrue(tab.contains("if model.config?.hasAddedFeed == true { addedFeedCard }"))
        XCTAssertTrue(tab.contains("Notify Cove instantly about new films and episodes"))
    }

    private static func source(_ rel: String) -> String {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent(rel).path
    }
}
