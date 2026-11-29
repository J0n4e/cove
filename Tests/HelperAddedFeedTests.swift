import XCTest
@testable import Cove

/// Cove Helper 0.3.0-beta.6 New Items: the socket message, the catch-up, dedupe with OtherIds, the fallback to
/// polling, and the Cove Helper tab's card (hidden without NotifyNewItems).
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
        {"MessageType":"CoveHelperItemsAdded","Data":{"Items":[
          {"Id":"e1","OtherIds":["e1b"],"Name":"Pilot","Type":"Episode","Year":2022,"SeriesName":"Severance","SeriesId":"s1",
           "SeasonNumber":2,"EpisodeNumber":1,"DateCreated":"2026-11-29T09:59:00.000Z","LibraryNames":["TV","TV 4K"]},
          {"Id":"m1","OtherIds":[],"Name":"Dune","Type":"Movie","Year":2021,"DateCreated":"2026-11-29T09:58:00.000Z","LibraryNames":["Movies"]}]}}
        """#
        let env = try XCTUnwrap(SocketEnvelope.decode(j))
        guard case .helperItemsAdded(let b) = env.message else { return XCTFail("not decoded") }
        XCTAssertNil(b.Now, "socket messages carry no Now")
        XCTAssertEqual(b.entries.count, 2)
        let e = b.entries[0]
        XCTAssertEqual(e.allIds, ["e1", "e1b"])
        XCTAssertEqual(e.LibraryNames, ["TV", "TV 4K"])
        // Next since for a socket message = the newest DateCreated
        XCTAssertEqual(NewMediaDetector.parseDate(b.nextSince(now: Date.distantFuture)), NewMediaDetector.parseDate("2026-11-29T09:59:00.000Z"))
        let it = try XCTUnwrap(e.item)
        XCTAssertTrue(it.isEpisode)
        XCTAssertEqual(it.SeriesId, "s1")
        XCTAssertEqual(NewMediaDetector.episodeCode(it), "S2:E1")
        XCTAssertEqual(b.entries[1].item?.ProductionYear, 2021)
        XCTAssertEqual(b.entries[1].item?.DateCreated, "2026-11-29T09:58:00.000Z")
    }

    func testCatchUpAnswerUsesNow() throws {
        let j = #"{"Items":[{"Id":"12345","OtherIds":["12399"],"Name":"Pilot","Type":"Episode","Year":2004,"SeriesName":"Lost","SeriesId":"12000","SeasonNumber":1,"EpisodeNumber":1,"DateCreated":"2026-11-29T11:58:02.000Z","LibraryNames":["TV","TV 4K"]}],"Now":"2026-11-29T12:00:00.000Z"}"#
        let b = try XCTUnwrap(HelperAddedBatch.decode(Data(j.utf8)))
        XCTAssertEqual(b.Now, "2026-11-29T12:00:00.000Z")
        XCTAssertEqual(b.nextSince(), "2026-11-29T12:00:00.000Z")
        XCTAssertEqual(NewMediaDetector.episodeCode(try XCTUnwrap(b.entries[0].item)), "S1:E1")
        // Nothing dated: local now
        let now = Date(timeIntervalSince1970: 1_795_000_000)
        XCTAssertEqual(HelperAddedBatch(Items: []).nextSince(now: now), HelperFeedSince.iso(now))
    }

    func testPartialEntriesAndOddPayload() throws {
        let b = try XCTUnwrap(HelperAddedBatch.decode(Data(#"{"Items":[{"Id":"x"},{"Name":"no id"}]}"#.utf8)))
        XCTAssertNil(b.Now)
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
        let a = HelperAddedEntry(Id: "m1", OtherIds: ["m1-4k"], Name: "Dune", Type: "Movie")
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
        let e = HelperAddedEntry(Id: "m1", OtherIds: ["m1-4k"], Name: "Dune", Type: "Movie", Year: 2021,
                                 DateCreated: "2026-11-29T10:00:00Z")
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
        let on = try XCTUnwrap(CoveHelperInfo.decode(Data(#"{"Capabilities":["pauseKeeper","manage","newItems"],"SettingsSchema":2,"NewItems":{"Enabled":true,"DelaySeconds":60,"Sent":3}}"#.utf8)))
        let old = try XCTUnwrap(CoveHelperInfo.decode(Data(#"{"Capabilities":["pauseKeeper"]}"#.utf8)))
        let off = try XCTUnwrap(CoveHelperInfo.decode(Data(#"{"Capabilities":["newItems"],"NewItems":{"Enabled":false,"DelaySeconds":60,"Sent":0}}"#.utf8)))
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
        XCTAssertEqual(on.newItemsLine, "New Items: on · 3 sent")
        XCTAssertEqual(off.newItemsLine, "New Items: off")
        XCTAssertNil(old.newItemsLine)
        // The draft spec's capability is not the plugin's
        let draft = try XCTUnwrap(CoveHelperInfo.decode(Data(#"{"Capabilities":["addedFeed"]}"#.utf8)))
        XCTAssertEqual(mode(draft), .polling)
        // Off = the capability isn't listed (plugin lists it only while on)
        let unlisted = try XCTUnwrap(CoveHelperInfo.decode(Data(#"{"Capabilities":["manage"],"NewItems":{"Enabled":false,"DelaySeconds":60,"Sent":2}}"#.utf8)))
        XCTAssertEqual(mode(unlisted), .polling)
        XCTAssertEqual(unlisted.newItemsLine, "New Items: off")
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
        let s = try XCTUnwrap(CoveHelperStatus.decode(Data(#"{"NewItems":{"Enabled":true,"Running":true,"DelaySeconds":60,"Pending":2,"Sent":12,"Deduplicated":1,"LastSentUtc":null,"LastItem":"Dune (2021)","Error":null}}"#.utf8)))
        XCTAssertEqual(s.newItems?.line(), "12 sent · 1 duplicate merged · 2 waiting · last: Dune (2021)")
        XCTAssertEqual(s.newItems?.delaySeconds, 60)
        let now = Date()
        let t = try XCTUnwrap(CoveHelperStatus.decode(Data(#"{"NewItems":{"Sent":3,"Deduplicated":0,"Pending":0,"LastItem":"Lost S1E1","LastSentUtc":"\#(HelperFeedSince.iso(now.addingTimeInterval(-300)))"}}"#.utf8)))
        let line = try XCTUnwrap(t.newItems?.line(now: now))
        XCTAssertTrue(line.hasPrefix("3 sent · 0 duplicates merged · 0 waiting · last: Lost S1E1"), line)
        let e = try XCTUnwrap(CoveHelperStatus.decode(Data(#"{"NewItems":{"Error":"Library monitor failed"}}"#.utf8)))
        XCTAssertEqual(e.newItems?.errorText, "Library monitor failed")
        XCTAssertEqual(e.newItems?.line(), "Library monitor failed")
        XCTAssertEqual(CoveHelperStatus.decode(Data("{}".utf8))?.newItems, nil)
    }

    func testCardHiddenWithoutKeyAndKeyNeverAdded() throws {
        let old = try XCTUnwrap(CoveHelperConfig.decode(Data(#"{"Enabled":true}"#.utf8)))
        XCTAssertFalse(old.hasNewItems)
        XCTAssertNil(old.applying(old.settings)["NotifyNewItems"], "never add a key the plugin doesn't have")
        XCTAssertNil(old.applying(old.settings)["NotifyDelaySeconds"])
        let c = try XCTUnwrap(CoveHelperConfig.decode(Data(#"{"Enabled":true,"NotifyNewItems":false,"NotifyDelaySeconds":90,"Future":1}"#.utf8)))
        XCTAssertTrue(c.hasNewItems)
        var s = c.settings
        XCTAssertFalse(s.notifyNewItems)
        XCTAssertEqual(s.notifyDelaySeconds, 90)
        s.notifyNewItems = true
        s.notifyDelaySeconds = 5000
        let o = c.applying(s)
        XCTAssertEqual(o["NotifyNewItems"] as? Bool, true)
        XCTAssertEqual(o["NotifyDelaySeconds"] as? Int, 600, "clamped to 10–600")
        XCTAssertNotNil(o["Future"])
        XCTAssertEqual(CoveHelperSettings.clampDelay(1), 10)
        XCTAssertEqual(CoveHelperSettings().notifyDelaySeconds, 60)
        let tab = try String(contentsOfFile: Self.source("Sources/Classic/Glass3DServerCoveHelper.swift"), encoding: .utf8)
        XCTAssertTrue(tab.contains("if model.config?.hasNewItems == true { newItemsCard }"))
        XCTAssertTrue(tab.contains("ServerAdminCard(title: \"New Items\")"))
        XCTAssertTrue(tab.contains("Wait before announcing"))
        XCTAssertTrue(tab.contains("Notify Cove instantly about new films and episodes"))
    }

    // MARK: Socket auth fallback

    func testQueryAuthFallbackRequest() throws {
        var r = try XCTUnwrap(ServerSocket.request(server: "https://emby.example", deviceId: "dev1", authorization: "MediaBrowser x", path: "/embywebsocket"))
        r.setValue("tok", forHTTPHeaderField: "X-Emby-Token")
        XCTAssertEqual(r.url?.scheme, "wss")
        XCTAssertFalse(r.url!.absoluteString.contains("api_key"), "header auth first")
        let f = try XCTUnwrap(ServerSocket.queryAuthRequest(r, token: "tok"))
        let q = URLComponents(url: f.url!, resolvingAgainstBaseURL: false)?.queryItems ?? []
        XCTAssertEqual(q.first { $0.name == "api_key" }?.value, "tok")
        XCTAssertEqual(q.first { $0.name == "deviceId" }?.value, "dev1")
        XCTAssertEqual(f.url?.scheme, "wss")
        XCTAssertEqual(f.value(forHTTPHeaderField: "X-Emby-Token"), "tok", "headers kept")
        XCTAssertEqual(ServerSocket.request(server: "http://e:8096", deviceId: "d", authorization: "a", path: "/embywebsocket")?.url?.scheme, "ws")
        XCTAssertTrue(ServerSocket.retriesWithFallback(status: 401))
        XCTAssertTrue(ServerSocket.retriesWithFallback(status: 403))
        XCTAssertFalse(ServerSocket.retriesWithFallback(status: 500))
        XCTAssertFalse(ServerSocket.retriesWithFallback(status: nil))
    }

    private static func source(_ rel: String) -> String {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent(rel).path
    }
}
