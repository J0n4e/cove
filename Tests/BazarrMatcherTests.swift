import XCTest
@testable import Cove

/// Cove title → Bazarr title, and which of Bazarr's subtitle files belong to it
/// (Sources/Integrations/Bazarr/BazarrMatcher.swift).
final class BazarrMatcherTests: XCTestCase {
    typealias M = BazarrMatcher

    func movie(_ id: Int, imdb: String, path: String, subs: [BazarrSubtitle] = []) -> BazarrMovie {
        BazarrMovie(radarrId: id, title: "T\(id)", year: "2000", imdbId: imdb, path: path, subtitles: subs, missing: [], audio: [])
    }
    func sub(_ path: String?, _ code2: String = "en", code3: String = "eng", forced: Bool = false, hi: Bool = false,
             embedded: Int? = nil) -> BazarrSubtitle {
        BazarrSubtitle(name: "English", code2: code2, code3: code3, path: path, forced: forced, hi: hi, fileSize: nil, embeddedTrackId: embedded)
    }
    func ref(imdb: String? = nil, path: String? = nil) -> BazarrCoveRef {
        BazarrCoveRef(itemId: "i", type: "Movie", name: "X", imdb: imdb, tmdb: nil, tvdb: nil, path: path,
                      seriesId: nil, season: nil, episode: nil)
    }

    // MARK: Films

    func testMovieByImdb() {
        let list = [movie(1, imdb: "tt0450385", path: "/movies/1408 (2007)/1408.mkv"), movie(2, imdb: "tt1571234", path: "/movies/ME/ME.mkv")]
        XCTAssertEqual(M.movie(ref(imdb: "tt0450385"), in: list), .movie(list[0]))
        XCTAssertEqual(M.movie(ref(imdb: "TT0450385"), in: list), .movie(list[0]))
        XCTAssertEqual(M.movie(ref(imdb: "0450385"), in: list), .movie(list[0]))
    }

    func testMovieFallsBackToTheFileName() {
        let list = [movie(1, imdb: "", path: "/movies/21 (2008)/21.2008.1080p.mkv")]
        // Different mounts, same file name
        XCTAssertEqual(M.movie(ref(path: "/data/movies/21 (2008)/21.2008.1080p.mkv"), in: list), .movie(list[0]))
        // Two films with that name: no guess
        let two = list + [movie(2, imdb: "", path: "/movies/other/21.2008.1080p.mkv")]
        if case .movie = M.movie(ref(path: "/data/x/21.2008.1080p.mkv"), in: two) { XCTFail("ambiguous name must not match") }
    }

    func testMovieNotFoundHasAReason() {
        let list = [movie(1, imdb: "tt1", path: "/movies/a/a.mkv")]
        guard case .notFound(let why) = M.movie(ref(imdb: "tt9999999", path: "/data/b/b.mkv"), in: list) else { return XCTFail() }
        XCTAssertTrue(why.contains("Not in Bazarr"))
        XCTAssertTrue(why.contains("tt9999999"))
        guard case .notFound(let noId) = M.movie(ref(), in: list) else { return XCTFail() }
        XCTAssertTrue(noId.contains("no IMDb id"))
        XCTAssertNil(M.movie(ref(imdb: "tt1"), in: []).target)
    }

    func testCoveRefFromServerRecord() throws {
        let d: [String: Any] = ["Id": "abc", "Type": "Episode", "Name": "Pilot", "ProviderIds": ["IMDB": "tt1", "Tvdb": "55"],
                                "SeriesId": "s1", "ParentIndexNumber": 1, "IndexNumber": 2,
                                "MediaSources": [["Path": "/data/tv/Show/S01E02.mkv"]]]
        let r = try XCTUnwrap(M.coveRef(d))
        XCTAssertEqual(r.imdb, "tt1")
        XCTAssertEqual(r.tvdb, "55")
        XCTAssertEqual(r.season, 1)
        XCTAssertEqual(r.episode, 2)
        XCTAssertEqual(r.path, "/data/tv/Show/S01E02.mkv")
        XCTAssertEqual(r.seriesId, "s1")
    }

    // MARK: Shows + episodes

    func testSeriesTvdbThenImdb() {
        let list = [BazarrSeries(sonarrSeriesId: 1, title: "A", imdbId: "tt100", tvdbId: 500, path: "/tv/A"),
                    BazarrSeries(sonarrSeriesId: 2, title: "B", imdbId: "tt200", tvdbId: 600, path: "/tv/B")]
        XCTAssertEqual(M.series(tvdb: "600", imdb: "tt100", in: list)?.sonarrSeriesId, 2)   // TVDB wins
        XCTAssertEqual(M.series(tvdb: nil, imdb: "tt100", in: list)?.sonarrSeriesId, 1)
        XCTAssertEqual(M.series(tvdb: "999", imdb: "tt200", in: list)?.sonarrSeriesId, 2)
        XCTAssertNil(M.series(tvdb: "999", imdb: "tt999", in: list))
    }

    func testEpisodeBySeasonAndNumber() {
        let eps = [BazarrEpisode(sonarrEpisodeId: 10, sonarrSeriesId: 1, season: 1, episode: 1, title: "", path: "", subtitles: [], missing: [], audio: []),
                   BazarrEpisode(sonarrEpisodeId: 11, sonarrSeriesId: 1, season: 2, episode: 1, title: "", path: "", subtitles: [], missing: [], audio: [])]
        XCTAssertEqual(M.episode(season: 2, episode: 1, in: eps)?.sonarrEpisodeId, 11)
        XCTAssertNil(M.episode(season: 3, episode: 1, in: eps))
        XCTAssertNil(M.episode(season: nil, episode: 1, in: eps))
        var r = ref(); r.season = 3; r.episode = 1
        XCTAssertTrue(M.episodeNotFound(r).contains("season 3 episode 1"))
    }

    // MARK: Own folder only (the 1408 / Mortal Engines case)

    func testForeignPathsHiddenAndNeverDeletable() {
        let media = "/movies/1408 (2007)/1408.2007.mkv"
        let own = sub("/movies/1408 (2007)/1408.2007.en.srt")
        let foreign = sub("/movies/Mortal Engines (2018)/Mortal.Engines.2018.en.srt")
        let embedded = sub(nil, embedded: 2)
        let r = M.ownSubtitles([own, foreign, embedded, own], mediaPath: media)
        XCTAssertEqual(r.shown, [own])          // duplicates collapse, embedded left out
        XCTAssertEqual(r.foreign, 1)
        XCTAssertTrue(M.canDelete(own, mediaPath: media))
        XCTAssertFalse(M.canDelete(foreign, mediaPath: media))
        XCTAssertFalse(M.canDelete(embedded, mediaPath: media))
        // A sub-folder (Subs/) is not the video's folder either
        XCTAssertFalse(M.canDelete(sub("/movies/1408 (2007)/Subs/1408.en.srt"), mediaPath: media))
        // A same-named folder elsewhere doesn't count
        XCTAssertFalse(M.canDelete(sub("/other/1408 (2007)/1408.2007.en.srt"), mediaPath: media))
        // Only subtitle files
        XCTAssertFalse(M.canDelete(sub("/movies/1408 (2007)/1408.2007.mkv"), mediaPath: media))
        // No media path known: nothing deletable
        XCTAssertFalse(M.canDelete(own, mediaPath: ""))
    }

    func testFolderHelpers() {
        XCTAssertEqual(BazarrPaths.folder("/movies/A/b.srt"), "/movies/A")
        XCTAssertEqual(BazarrPaths.folder("/movies//A/b.srt"), "/movies/A")
        XCTAssertEqual(BazarrPaths.folder("C:\\Movies\\A\\b.srt"), "/C:/Movies/A")
        XCTAssertEqual(BazarrPaths.folder("b.srt"), "")
        XCTAssertTrue(BazarrPaths.isSubtitleFile("/x/a.en.SRT"))
        XCTAssertFalse(BazarrPaths.isSubtitleFile("/x/srt"))
    }

    // MARK: The server's track for a Bazarr file

    private func track(_ i: Int, _ lang: String?, _ path: String?, external: Bool = true) -> MStream {
        var s = MStream(Index: i, Type: "Subtitle", DisplayTitle: nil, IsDefault: false, Language: lang,
                        Codec: "subrip", VideoRange: nil, Width: nil, Height: nil, BitRate: nil)
        s.IsExternal = external; s.Path = path
        return s
    }

    /// The Golden Glove: the Romanian file has no ".ro", so the server knows no language for it.
    func testFileWithoutLanguageCodeIsFoundByName() {
        let ro = sub("/movies/G/Glove.srt", "ro", code3: "rum")
        let all = [track(0, "eng", "/media/G/Glove.en.srt"), track(1, nil, "/media/G/Glove.srt"), track(4, "eng", nil, external: false)]
        XCTAssertEqual(M.tracks(of: ro, in: all).map(\.Index), [1])
    }

    func testTwoFilesOfOneLanguageAreToldApartByName() {
        let ro = sub("/movies/G/Glove.ro.srt", "ro", code3: "rum")
        XCTAssertEqual(M.tracks(of: ro, in: [track(0, "ron", "/media/G/Glove.2.ro.srt"), track(1, "ron", "/media/G/Glove.ro.srt")]).map(\.Index), [1])
    }

    func testWithoutPathsTheLanguageDecides() {
        let ro = sub("/movies/G/Glove.ro.srt", "ro", code3: "rum")
        XCTAssertEqual(M.tracks(of: ro, in: [track(0, "eng", nil), track(1, "ron", nil), track(2, "ron", nil, external: false)]).map(\.Index), [1])
        XCTAssertNil(M.isSameFile(ro, streamPath: nil, external: true))
        XCTAssertEqual(M.isSameFile(ro, streamPath: "/x/Glove.ro.srt", external: false), false)
    }

    // MARK: The player's current subtitle

    func testShowingSubtitleLanguageTwins() {
        let ro = sub("/m/a.ro.srt", "ro", code3: "rum")
        XCTAssertTrue(M.isShowing(ro, streamLanguage: "ron", external: true, forced: false, hi: false))
        XCTAssertTrue(M.isShowing(ro, streamLanguage: "rum", external: true, forced: nil, hi: nil))
        XCTAssertTrue(M.isShowing(ro, streamLanguage: "ro", external: true, forced: false, hi: false))
        XCTAssertFalse(M.isShowing(ro, streamLanguage: "ron", external: false, forced: false, hi: false))   // embedded track
        XCTAssertFalse(M.isShowing(ro, streamLanguage: "eng", external: true, forced: false, hi: false))
        XCTAssertFalse(M.isShowing(ro, streamLanguage: "ron", external: true, forced: false, hi: true))     // HI is another file
    }

    // MARK: Events

    func testEventConcernsTarget() {
        XCTAssertTrue(M.concerns(BazarrEvent(kind: .movie, action: "update", id: 5), .movie(radarrId: 5)))
        XCTAssertFalse(M.concerns(BazarrEvent(kind: .movie, action: "update", id: 6), .movie(radarrId: 5)))
        XCTAssertTrue(M.concerns(BazarrEvent(kind: .episode, action: "update", id: 9), .episode(seriesId: 1, episodeId: 9)))
        XCTAssertTrue(M.concerns(BazarrEvent(kind: .series, action: "update", id: 1), .episode(seriesId: 1, episodeId: 9)))
        XCTAssertFalse(M.concerns(BazarrEvent(kind: .episode, action: "update", id: 5), .movie(radarrId: 5)))
    }

    func testMissingLine() {
        XCTAssertNil(M.missingLine([]))
        XCTAssertEqual(M.missingLine([BazarrLanguage(name: "Romanian", code2: "ro", code3: "rum"),
                                      BazarrLanguage(name: "English", code2: "en", code3: "eng", hi: true)]), "Romanian, English HI")
    }
}
