import XCTest
@testable import Cove

/// Audit round "Bazarr & settings safety": settings files never carry sign-ins or keys, Bazarr only touches the
/// title's own files, http only on the home network, a calmer live connection and job matching by file.
final class BazarrSettingsSafetyTests: XCTestCase {

    // MARK: Settings Save / Load / Reset (B2, N1)

    private func suite() throws -> (UserDefaults, String) {
        let name = "cove.tests.settings.\(UUID().uuidString)"
        return (try XCTUnwrap(UserDefaults(suiteName: name)), name)
    }

    /// Fills every secret the app keeps, plus two normal settings.
    private func fill(_ d: UserDefaults) {
        for k in ["serverTokens", "serverUserTokens", "traktClientId", "traktAccess", "traktRefresh",
                  "nexcrateKey", "nexviewToken", "bazarrApiKey"] {
            SealedPrefs.set("secret-\(k)", for: k, in: d)
        }
        d.set("https://bazarr.example.com", forKey: "bazarrAddress")
        d.set("https://crate.example.com", forKey: "nexcrateAddress")
        d.set(["delete"], forKey: "nexcrateScopes")
        d.set("https://nexview.example.com", forKey: "nexviewAddress")
        d.set("me", forKey: "traktUser")
        d.set(Date(), forKey: "traktExpires")
        d.set("dark", forKey: "accent")
        d.set(0.5, forKey: "playerVolume")
    }

    func testExportedFileHasNoSecret() throws {
        let (d, name) = try suite(); defer { d.removePersistentDomain(forName: name) }
        fill(d)
        let domain = try XCTUnwrap(d.persistentDomain(forName: name))
        XCTAssertNotNil(domain["sealedSeed"] ?? domain["bazarrApiKey"])     // the secrets really are in the domain
        let out = SettingsBackup.exportable(domain)
        XCTAssertEqual(out["accent"] as? String, "dark")
        XCTAssertEqual(out["playerVolume"] as? Double, 0.5)
        let data = try PropertyListSerialization.data(fromPropertyList: out, format: .xml, options: 0)
        let text = String(decoding: data, as: UTF8.self)
        for k in InternalPrefs.secretKeys {
            XCTAssertNil(out[k], k)
            XCTAssertFalse(text.contains("<key>\(k)</key>"), k)
        }
        XCTAssertTrue(text.contains("<key>accent</key>"))
    }

    func testLoadKeepsSignInsAndKeys() throws {
        let (d, name) = try suite(); defer { d.removePersistentDomain(forName: name) }
        fill(d)
        let current = try XCTUnwrap(d.persistentDomain(forName: name))
        // A file from elsewhere that (wrongly) carries a key and an address
        let file: [String: Any] = ["accent": "blue", "bazarrApiKey": Data([1, 2, 3]),
                                   "bazarrAddress": "http://attacker.example.com", "serverTokens": Data([9])]
        SettingsBackup.load(file, into: d, current: current)
        XCTAssertEqual(d.string(forKey: "accent"), "blue")
        XCTAssertNil(d.object(forKey: "playerVolume"))                       // not in the file: back to default
        XCTAssertEqual(SealedPrefs.get("bazarrApiKey", in: d), "secret-bazarrApiKey")
        XCTAssertEqual(SealedPrefs.get("serverTokens", in: d), "secret-serverTokens")
        XCTAssertEqual(SealedPrefs.get("traktAccess", in: d), "secret-traktAccess")
        XCTAssertEqual(SealedPrefs.get("nexviewToken", in: d), "secret-nexviewToken")
        XCTAssertEqual(d.string(forKey: "bazarrAddress"), "https://bazarr.example.com")
    }

    func testResetKeepsSignInsAndKeys() throws {
        let (d, name) = try suite(); defer { d.removePersistentDomain(forName: name) }
        fill(d)
        SettingsBackup.reset(d)
        XCTAssertNil(d.object(forKey: "accent"))
        for k in ["serverTokens", "serverUserTokens", "traktClientId", "traktAccess", "traktRefresh",
                  "nexcrateKey", "nexviewToken", "bazarrApiKey"] {
            XCTAssertEqual(SealedPrefs.get(k, in: d), "secret-\(k)", k)
        }
        XCTAssertEqual(d.string(forKey: "nexcrateAddress"), "https://crate.example.com")
        XCTAssertEqual(d.string(forKey: "traktUser"), "me")
    }

    /// The names the stores really use are all excluded.
    @MainActor func testStoreKeyNamesAreExcluded() {
        for k in [BazarrConnection.keyName, BazarrConnection.addressKey, NexcrateConnection.keyName,
                  NexcrateConnection.addressKey, NexcrateConnection.scopesKey, NexviewConnection.keyName,
                  NexviewConnection.addressKey, ServerStore.tokensKey, ProfileUserStore.key, "sealedSeed"] {
            XCTAssertTrue(InternalPrefs.contains(k), k)
        }
        XCTAssertFalse(InternalPrefs.contains(BazarrConnection.liveKey))     // a normal setting
    }

    // MARK: Delete only the title's own files (N3)

    private func sub(_ path: String?, _ code2: String = "en") -> BazarrSubtitle {
        BazarrSubtitle(name: "English", code2: code2, code3: "eng", path: path, forced: false, hi: false, fileSize: nil, embeddedTrackId: nil)
    }

    func testFlatMovieFolderOtherFilmBlocked() {
        let media = "/movies/1408.2007.mkv"
        let own = sub("/movies/1408.2007.en.srt")
        let other = sub("/movies/Mortal.Engines.2018.en.srt")
        XCTAssertTrue(BazarrMatcher.canDelete(own, mediaPath: media))
        XCTAssertFalse(BazarrMatcher.canDelete(other, mediaPath: media))
        XCTAssertNil(BazarrAPI.delete(.movie(radarrId: 1), other, mediaPath: media))
        XCTAssertNotNil(BazarrAPI.delete(.movie(radarrId: 1), own, mediaPath: media))
        let r = BazarrMatcher.ownSubtitles([own, other], mediaPath: media)
        XCTAssertEqual(r.shown, [own])
        XCTAssertEqual(r.foreign, 1)
        // And the other way round
        XCTAssertFalse(BazarrMatcher.canDelete(own, mediaPath: "/movies/Mortal.Engines.2018.mkv"))
    }

    func testSharedSeasonFolder() {
        let media = "/tv/Show/Season 1/Show.S01E01.mkv"
        XCTAssertTrue(BazarrMatcher.canDelete(sub("/tv/Show/Season 1/Show.S01E01.en.hi.srt"), mediaPath: media))
        XCTAssertTrue(BazarrMatcher.canDelete(sub("/tv/Show/Season 1/show.s01e01.EN.srt"), mediaPath: media))   // case
        XCTAssertFalse(BazarrMatcher.canDelete(sub("/tv/Show/Season 1/Show.S01E02.en.srt"), mediaPath: media))
        XCTAssertFalse(BazarrMatcher.canDelete(sub("/tv/Show/Season 1/Show.S01E010.en.srt"), mediaPath: media))
        XCTAssertNil(BazarrAPI.delete(.episode(seriesId: 1, episodeId: 2), sub("/tv/Show/Season 1/Show.S01E02.en.srt"), mediaPath: media))
    }

    func testStem() {
        XCTAssertEqual(BazarrPaths.stem("/m/1408.(2007).Bluray-1080p.mkv"), "1408.(2007).Bluray-1080p")
        XCTAssertEqual(BazarrPaths.stem("/m/noext"), "noext")
        XCTAssertFalse(BazarrPaths.namedAfterVideo("/m/a.en.srt", video: ""))
    }

    // MARK: Sync reference (N4)

    func testSyncReferenceUsesStemRule() {
        let movie = "/movies/1408.2007.mkv"
        let syncing = "/movies/1408.2007.en.srt"
        let refs: [BazarrSyncReference] = [
            .init(kind: .audio, value: "a:0", label: "Audio"),
            .init(kind: .embeddedSubtitle, value: "s:1", label: "Embedded subtitle: English (s:1)"),
            .init(kind: .externalSubtitle, value: "/media/movies/1408.2007.ro.srt", label: "own, other mount"),
            .init(kind: .externalSubtitle, value: "/media/movies/Mortal.Engines.2018.en.srt", label: "other film, same folder"),
            .init(kind: .externalSubtitle, value: "/media/other/1408.2007.de.srt", label: "other folder"),
        ]
        let u = BazarrSyncRefs.usable(refs, syncing: syncing, mediaPath: movie)
        XCTAssertEqual(u.map(\.value), ["a:0", "s:1", "/media/movies/1408.2007.ro.srt"])
    }

    // MARK: http only at home (N2)

    func testPlainHTTPOnlyLocal() {
        for a in ["http://192.168.1.5:6767", "http://bazarr.local:6767", "http://localhost:6767", "http://nas:6767",
                  "https://bazarr.example.com", "bazarr.example.com"] {
            XCTAssertNil(BazarrAPI.addressProblem(a), a)
        }
        for a in ["http://bazarr.example.com", "http://8.8.8.8:6767", "HTTP://bazarr.example.com/api"] {
            XCTAssertNotNil(BazarrAPI.addressProblem(a), a)
            XCTAssertTrue(BazarrAPI.addressProblem(a)?.contains("https") == true, a)
        }
    }

    // MARK: Live connection (N5)

    func testPollThrottle() {
        XCTAssertEqual(EngineIO.nextPollDelay(elapsed: 0), 1, accuracy: 0.001)
        XCTAssertEqual(EngineIO.nextPollDelay(elapsed: 0.3), 0.7, accuracy: 0.001)
        XCTAssertEqual(EngineIO.nextPollDelay(elapsed: 25), 0, accuracy: 0.001)
        XCTAssertEqual(EngineIO.nextPollDelay(elapsed: -3), 1, accuracy: 0.001)
    }

    func testEventsCoalescePerTitle() {
        let m5 = BazarrEvent(kind: .movie, action: "update", id: 5)
        let e9 = BazarrEvent(kind: .episode, action: "update", id: 9)
        let e5 = BazarrEvent(kind: .episode, action: "update", id: 5)
        let s1 = BazarrEvent(kind: .series, action: "update", id: 1)
        XCTAssertEqual(EngineIO.coalesce([m5, m5, e9, m5, e5, e9, s1]), [m5, e9, e5, s1])
        XCTAssertEqual(EngineIO.coalesce([]), [])
    }

    func testFlushDebounceWithCap() {
        let now = Date()
        XCTAssertEqual(EngineIO.flushDelay(firstAt: now, now: now), 2, accuracy: 0.001)
        XCTAssertEqual(EngineIO.flushDelay(firstAt: now.addingTimeInterval(-9), now: now), 1, accuracy: 0.001)
        XCTAssertEqual(EngineIO.flushDelay(firstAt: now.addingTimeInterval(-30), now: now), 0, accuracy: 0.001)
    }

    // MARK: Translate / Sync wait (N6)

    func testJobMatchedBySubtitleFile() {
        let jobs = [BazarrJob(id: 60, name: "Syncing /movies/A/A.2001.en.srt", status: "completed"),
                    BazarrJob(id: 61, name: "Syncing /movies/B/B.2002.en.srt", status: "running"),
                    BazarrJob(id: 62, name: "Translating from EN to RO using Google Translate", status: "completed"),
                    BazarrJob(id: 63, name: "Translating from EN to DE using Google Translate", status: "running"),
                    BazarrJob(id: 64, name: "Translating from EN to RO using Google Translate", status: "running")]
        // Bazarr's path is under another mount: matched by the file name
        XCTAssertEqual(BazarrJobs.mine(jobs, after: 59, action: .sync, subtitlePath: "/media/filme/A/A.2001.en.srt").map(\.id), [60])
        XCTAssertEqual(BazarrJobs.state(BazarrJobs.mine(jobs, after: 59, action: .sync, subtitlePath: "/x/A.2001.en.srt")), .done)
        // Nothing names it: every new sync job (old behaviour)
        XCTAssertEqual(BazarrJobs.mine(jobs, after: 59, action: .sync, subtitlePath: "/x/C.en.srt").map(\.id), [60, 61])
        // Translate: newest job with both languages
        XCTAssertEqual(BazarrJobs.mine(jobs, after: 59, action: .translate, subtitlePath: "/x/A.2001.en.srt", from: "en", to: "ro").map(\.id), [64])
        XCTAssertEqual(BazarrJobs.mine(jobs, after: 59, action: .translate, subtitlePath: nil, from: "en", to: "de").map(\.id), [63])
        XCTAssertEqual(BazarrJobs.mine(jobs, after: 59, action: .translate, subtitlePath: nil, from: "en", to: "fr").map(\.id), [62, 63, 64])
    }

    /// Closing the window cancels the wait: it ends at once, without a message.
    @MainActor func testCancelledWaitEndsAtOnce() async {
        let start = Date()
        let t = Task { @MainActor in await BazarrConnection.shared.waitForJobs(after: 0, action: .sync, subtitlePath: "/x/a.en.srt") }
        t.cancel()
        let r = await t.value
        XCTAssertNil(r)
        XCTAssertLessThan(Date().timeIntervalSince(start), 5)
    }
}
