import XCTest
@testable import Cove

/// Bazarr requests (paths, query / form parameters), decoding of Bazarr's answers and error messages
/// (Sources/Integrations/Bazarr/BazarrClient.swift, BazarrModels.swift). Fixtures follow Bazarr's own models.
final class BazarrClientTests: XCTestCase {
    typealias API = BazarrAPI

    private func form(_ r: API.Request) -> [String: String] {
        var out: [String: String] = [:]
        for (k, v) in r.form { out[k] = v }
        return out
    }
    private func query(_ path: String) -> [String: [String]] {
        var out: [String: [String]] = [:]
        for q in URLComponents(string: "http://x" + path)?.queryItems ?? [] { out[q.name, default: []].append(q.value ?? "") }
        return out
    }
    private func data(_ s: String) -> Data { Data(s.utf8) }

    let sub = BazarrSubtitle(name: "Romanian", code2: "ro", code3: "rum", path: "/movies/Dune (2021)/Dune.ro.srt",
                             forced: false, hi: true, fileSize: 1000, embeddedTrackId: nil)
    let moviePath = "/movies/Dune (2021)/Dune.mkv"

    // MARK: Address

    func testAddressNormalised() {
        XCTAssertEqual(API.normalizedAddress("bazarr.example.com"), "https://bazarr.example.com")
        XCTAssertEqual(API.normalizedAddress("http://nas:6767/"), "http://nas:6767")
        XCTAssertEqual(API.normalizedAddress("https://bazarr.example.com/api/"), "https://bazarr.example.com")
        XCTAssertEqual(API.normalizedAddress("https://h.example.com/bazarr"), "https://h.example.com/bazarr")
        XCTAssertNil(API.normalizedAddress("   "))
        XCTAssertNil(API.normalizedAddress("ftp://x"))
    }

    // MARK: Reading

    func testReadPaths() {
        XCTAssertEqual(API.status().path, "/api/system/status")
        XCTAssertEqual(API.status().method, "GET")
        XCTAssertNil(API.status().body)
        XCTAssertEqual(API.moviesPage(start: 250, length: 250).path, "/api/movies?start=250&length=250")
        XCTAssertEqual(query(API.movies(ids: [7, 9]).path)["radarrid[]"], ["7", "9"])
        XCTAssertEqual(query(API.episodes(seriesId: 3).path)["seriesid[]"], ["3"])
        XCTAssertEqual(query(API.episodes(ids: [11]).path)["episodeid[]"], ["11"])
        XCTAssertEqual(API.history(.movie).path, "/api/movies/history?start=0&length=20")
        XCTAssertEqual(API.history(.episode).path, "/api/episodes/history?start=0&length=20")
        XCTAssertEqual(API.languages().path, "/api/system/languages")
        XCTAssertEqual(API.settings().path, "/api/system/settings")
    }

    // MARK: Manual search + download

    func testManualSearch() {
        let m = API.manualSearch(.movie(radarrId: 42))
        XCTAssertEqual(m.method, "GET")
        XCTAssertEqual(m.path, "/api/providers/movies?radarrid=42")
        XCTAssertEqual(m.timeout, 90)
        XCTAssertEqual(API.manualSearch(.episode(seriesId: 3, episodeId: 77)).path, "/api/providers/episodes?episodeid=77")
    }

    func testDownloadForm() {
        let c = BazarrCandidate(provider: "opensubtitlescom", subtitle: "gAS=+/&x", language: "ro", score: 95, origScore: 90,
                                releaseInfo: ["Dune.2021.1080p"], hi: true, forced: false, originalFormat: true,
                                matches: [], dontMatches: [], uploader: nil, url: nil)
        let r = API.download(.movie(radarrId: 42), c)
        XCTAssertEqual(r.method, "POST")
        XCTAssertEqual(r.path, "/api/providers/movies")
        XCTAssertEqual(form(r), ["radarrid": "42", "hi": "True", "forced": "False", "original_format": "False",
                                 "provider": "opensubtitlescom", "subtitle": "gAS=+/&x"])
        XCTAssertEqual(r.contentType, "application/x-www-form-urlencoded")
        // The pickled id survives the form encoding
        XCTAssertTrue(String(data: r.body!, encoding: .utf8)!.contains("subtitle=gAS%3D%2B%2F%26x"))
        let e = API.download(.episode(seriesId: 3, episodeId: 77), c)
        XCTAssertEqual(e.path, "/api/providers/episodes")
        XCTAssertEqual(form(e)["seriesid"], "3")
        XCTAssertEqual(form(e)["episodeid"], "77")
    }

    // MARK: Sync / translate

    func testSyncForm() throws {
        let r = try XCTUnwrap(API.sync(.movie(radarrId: 42), sub, .init(reference: "a:0", maxOffsetSeconds: 120, noFixFramerate: false, gss: true)))
        XCTAssertEqual(r.method, "PATCH")
        XCTAssertEqual(r.path, "/api/subtitles")
        XCTAssertEqual(form(r), ["action": "sync", "language": "ro", "path": sub.path!, "type": "movie", "id": "42",
                                 "forced": "False", "hi": "True", "reference": "a:0", "max_offset_seconds": "120",
                                 "no_fix_framerate": "False", "gss": "True"])
        // Automatic reference: no reference sent (Bazarr then uses the video)
        let auto = try XCTUnwrap(API.sync(.episode(seriesId: 3, episodeId: 77), sub, .init()))
        XCTAssertNil(form(auto)["reference"])
        XCTAssertEqual(form(auto)["type"], "episode")
        XCTAssertEqual(form(auto)["id"], "77")
        XCTAssertEqual(form(auto)["max_offset_seconds"], "60")
    }

    func testSyncAndTranslateNeedAFile() {
        var embedded = sub
        embedded.path = nil; embedded.embeddedTrackId = 2
        XCTAssertNil(API.sync(.movie(radarrId: 1), embedded, .init()))
        XCTAssertNil(API.translate(.movie(radarrId: 1), embedded, to: "en"))
        XCTAssertNil(API.translate(.movie(radarrId: 1), sub, to: ""))
    }

    func testTranslateForm() throws {
        let r = try XCTUnwrap(API.translate(.movie(radarrId: 42), sub, to: "en"))
        XCTAssertEqual(r.method, "PATCH")
        XCTAssertEqual(form(r), ["action": "translate", "language": "en", "path": sub.path!, "type": "movie", "id": "42",
                                 "forced": "False", "hi": "True"])
    }

    func testSyncReferencesPath() {
        let r = API.syncReferences(.movie(radarrId: 42), path: "/movies/A & B/a.en.srt")
        XCTAssertEqual(query(r.path)["subtitlesPath"], ["/movies/A & B/a.en.srt"])
        XCTAssertEqual(query(r.path)["radarrMovieId"], ["42"])
        XCTAssertEqual(query(API.syncReferences(.episode(seriesId: 1, episodeId: 5), path: "/tv/x.srt").path)["sonarrEpisodeId"], ["5"])
    }

    // MARK: Delete

    func testDeleteForm() throws {
        let r = try XCTUnwrap(API.delete(.movie(radarrId: 42), sub, mediaPath: moviePath))
        XCTAssertEqual(r.method, "DELETE")
        XCTAssertEqual(r.path, "/api/movies/subtitles")
        XCTAssertEqual(form(r), ["radarrid": "42", "language": "ro", "forced": "False", "hi": "True", "path": sub.path!])
        let ep = BazarrSubtitle(name: "English", code2: "en", code3: "eng", path: "/tv/Show/Season 1/S01E01.en.srt",
                                forced: true, hi: false, fileSize: nil, embeddedTrackId: nil)
        let e = try XCTUnwrap(API.delete(.episode(seriesId: 3, episodeId: 77), ep, mediaPath: "/tv/Show/Season 1/S01E01.mkv"))
        XCTAssertEqual(e.path, "/api/episodes/subtitles")
        XCTAssertEqual(form(e)["seriesid"], "3")
        XCTAssertEqual(form(e)["episodeid"], "77")
        XCTAssertEqual(form(e)["forced"], "True")
    }

    func testDeleteRefusedOutsideTheFolder() {
        let foreign = BazarrSubtitle(name: "English", code2: "en", code3: "eng", path: "/movies/Mortal Engines (2018)/Mortal Engines.en.srt",
                                     forced: false, hi: false, fileSize: nil, embeddedTrackId: nil)
        XCTAssertNil(API.delete(.movie(radarrId: 1), foreign, mediaPath: "/movies/1408 (2007)/1408.mkv"))
        var embedded = sub
        embedded.path = nil; embedded.embeddedTrackId = 3
        XCTAssertNil(API.delete(.movie(radarrId: 1), embedded, mediaPath: moviePath))
        var notSub = sub
        notSub.path = "/movies/Dune (2021)/Dune.mkv"
        XCTAssertNil(API.delete(.movie(radarrId: 1), notSub, mediaPath: moviePath))
    }

    // MARK: Search missing / scan disk

    func testTitleActions() {
        let m = API.titleAction(.movie(radarrId: 42), .searchMissing)
        XCTAssertEqual(m.method, "PATCH")
        XCTAssertEqual(m.path, "/api/movies")
        XCTAssertEqual(form(m), ["radarrid": "42", "action": "search-missing"])
        let s = API.titleAction(.episode(seriesId: 3, episodeId: 77), .scanDisk)
        XCTAssertEqual(s.path, "/api/series")
        XCTAssertEqual(form(s), ["seriesid": "3", "action": "scan-disk"])
    }

    // MARK: Decoding

    let moviesJSON = """
    {"data":[{"alternativeTitles":[],"audio_language":[{"name":"English","code2":"en","code3":"eng"}],
      "created_at_timestamp":"x","fanart":null,"imdbId":"tt1160419","missing_subtitles":[{"name":"Romanian","code2":"ro","code3":"rum","forced":false,"hi":true}],
      "monitored":true,"overview":"","path":"/movies/Dune (2021)/Dune.mkv","poster":"","profileId":1,"radarrId":42,"sceneName":"",
      "subtitles":[{"name":"English","code2":"en","code3":"eng","path":"/movies/Dune (2021)/Dune.en.srt","forced":false,"hi":false,"file_size":123,"embedded_track_id":null,"id":5},
                   {"name":"English","code2":"en","code3":"eng","path":null,"forced":false,"hi":false,"file_size":null,"embedded_track_id":2,"id":6}],
      "tags":[],"title":"Dune","year":"2021"}],"total":1}
    """

    func testDecodeMovies() throws {
        let m = try XCTUnwrap(BazarrDecode.movies(data(moviesJSON)).first)
        XCTAssertEqual(m.radarrId, 42)
        XCTAssertEqual(m.imdbId, "tt1160419")
        XCTAssertEqual(m.subtitles.count, 2)
        XCTAssertTrue(m.subtitles[0].isExternal)
        XCTAssertFalse(m.subtitles[1].isExternal)
        XCTAssertEqual(m.subtitles[0].fileName, "Dune.en.srt")
        XCTAssertEqual(m.missing.first?.label, "Romanian HI")
        XCTAssertEqual(m.audio.first?.code2, "en")
        XCTAssertEqual(BazarrDecode.total(data(moviesJSON)), 1)
    }

    func testDecodeSeriesAndEpisodes() {
        let s = BazarrDecode.series(data(#"{"data":[{"sonarrSeriesId":3,"title":"Show","imdbId":"tt0944947","tvdbId":121361,"path":"/tv/Show"}],"total":1}"#))
        XCTAssertEqual(s.first?.tvdbId, 121361)
        let e = BazarrDecode.episodes(data(#"{"data":[{"sonarrEpisodeId":77,"sonarrSeriesId":3,"season":1,"episode":2,"title":"Ep","path":"/tv/Show/S01E02.mkv","subtitles":[],"missing_subtitles":[],"audio_language":[]}]}"#))
        XCTAssertEqual(e.first?.season, 1)
        XCTAssertEqual(e.first?.episode, 2)
        XCTAssertEqual(e.first?.sonarrSeriesId, 3)
    }

    func testDecodeCandidatesSortedByScore() {
        let j = #"""
        {"data":[{"provider":"a","subtitle":"s1","language":"en","score":70,"release_info":["R1"],"hearing_impaired":"False","forced":"False","original_format":"False","matches":["title"],"dont_matches":[]},
                 {"provider":"b","subtitle":"s2","language":"ro","score":95,"release_info":["R2","R3"],"hearing_impaired":"True","forced":"False","original_format":"False","matches":["title","year"],"dont_matches":["source"]},
                 {"provider":"c","subtitle":"","language":"ro","score":99}]}
        """#
        let c = BazarrDecode.candidates(data(j))
        XCTAssertEqual(c.map(\.provider), ["b", "a"])   // empty subtitle id dropped, best first
        XCTAssertTrue(c[0].hi)
        XCTAssertEqual(c[0].release, "R2 \u{00B7} R3")
        XCTAssertEqual(c[0].dontMatches, ["source"])
    }

    func testDecodeSyncReferences() {
        let j = #"{"data":{"audio_tracks":[{"stream":"a:0","name":"","language":"English"}],"embedded_subtitles_tracks":[{"stream":"s:1","name":"Full","language":"eng"}],"external_subtitles_tracks":[{"name":"x","path":"/movies/D/D.en.srt","language":"en"}]}}"#
        let r = BazarrDecode.syncReferences(data(j))
        XCTAssertEqual(r.map(\.value), ["a:0", "s:1", "/movies/D/D.en.srt"])
        XCTAssertEqual(r[0].label, "Audio: English (a:0)")
        XCTAssertEqual(r[2].kind, .externalSubtitle)
    }

    func testSettingsOnlyReadsSyncAndTranslator() {
        let j = #"{"opensubtitlescom":{"password":"secret"},"subsync":{"max_offset_seconds":90,"gss":false,"no_fix_framerate":true},"translator":{"translator_type":"gemini"}}"#
        let d = BazarrDecode.syncDefaults(data(j))
        XCTAssertEqual(d, BazarrSyncDefaults(maxOffsetSeconds: 90, gss: false, noFixFramerate: true, translator: "gemini"))
        XCTAssertEqual(BazarrDecode.translatorName("gemini"), "Gemini")
        XCTAssertEqual(BazarrDecode.translatorName(nil), "Bazarr's translator")
        XCTAssertEqual(BazarrDecode.syncDefaults(data("{}")), BazarrSyncDefaults())
    }

    func testEnabledLanguages() {
        let j = #"[{"name":"Romanian","code2":"ro","code3":"rum","enabled":true},{"name":"Abkhazian","code2":"ab","code3":"abk","enabled":false},{"name":"English","code2":"en","code3":"eng","enabled":true}]"#
        XCTAssertEqual(BazarrDecode.enabledLanguages(data(j)).map(\.code2), ["en", "ro"])
    }

    func testVersionAndHistory() {
        XCTAssertEqual(BazarrDecode.version(data(#"{"data":{"bazarr_version":"1.6.2","python_version":"3.12"}}"#)), "1.6.2")
        XCTAssertNil(BazarrDecode.version(data("<html>")))
        let h = BazarrDecode.history(data(#"{"data":[{"action":6,"radarrId":975,"timestamp":"57 minutes ago","parsed_timestamp":"12/09/26 06:38:59","subtitles_path":"/movies/x.srt"}],"total":1}"#), kind: .movie)
        XCTAssertEqual(h.first?.id, 975)
        XCTAssertEqual(h.first?.timestamp, "12/09/26 06:38:59")
        let e = BazarrDecode.history(data(#"{"data":[{"action":1,"sonarrEpisodeId":5,"sonarrSeriesId":2,"timestamp":"now"}]}"#), kind: .episode)
        XCTAssertEqual(e.first?.seriesId, 2)
        XCTAssertEqual(e.first?.timestamp, "now")
    }

    // MARK: Errors

    func testErrorMessages() {
        XCTAssertNil(API.message(status: 204, action: .sync))
        XCTAssertTrue(API.message(status: 0, action: .load)!.contains("Couldn't reach Bazarr"))
        XCTAssertTrue(API.message(status: 401, action: .load)!.contains("API key"))
        XCTAssertTrue(API.message(status: 404, action: .download)!.contains("not found"))
        XCTAssertTrue(API.message(status: 409, action: .sync)!.contains("Bazarr's log"))
        XCTAssertTrue(API.message(status: 415, action: .translate)!.contains("Picture-based"))
        XCTAssertEqual(API.message(status: 500, action: .sync), "Subtitle file not found \u{2014} path mapping?")
        XCTAssertTrue(API.message(status: 501, action: .sync)!.contains("file"))
        XCTAssertEqual(API.message(status: 502, action: .translate), "Translation failed \u{2014} check Bazarr's log.")
        XCTAssertTrue(API.message(status: 500, action: .search, body: "Movie file not found. Path mapping issue?")!
            .contains("Path mapping"))
        XCTAssertEqual(BazarrDecode.errorText(data("\"Movie not found\"")), "Movie not found")
        XCTAssertNil(BazarrDecode.errorText(data("<html>error</html>")))
    }

    func testRequestNeverCarriesTheKey() {
        // The key goes only into the X-API-KEY header (BazarrConnection.send), never into a path or a form
        let src = try? String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/Integrations/Bazarr/BazarrClient.swift"), encoding: .utf8)
        XCTAssertTrue(src?.contains("forHTTPHeaderField: \"X-API-KEY\"") == true)
        XCTAssertFalse(src?.contains("apikey=") == true)
    }
}
