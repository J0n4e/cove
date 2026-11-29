import XCTest
@testable import Cove

final class PlaybackOptionsTests: XCTestCase {

    // MARK: Are you still watching?

    func testOffNeverAsks() {
        let off = StillWatchingPrefs()
        XCTAssertFalse(StillWatching.shouldAsk(autoEpisodesInRow: 50, playedSeconds: 50 * 3600, prefs: off))
        var c = StillWatchingCounter()
        for _ in 0..<10 { XCTAssertFalse(c.began(episode: true, auto: true, prefs: off)) }
        XCTAssertFalse(c.played(10 * 3600, prefs: off))
    }

    func testEpisodeCount() {
        let p = StillWatchingPrefs(episodes: 2, hours: 0)
        XCTAssertFalse(StillWatching.shouldAsk(autoEpisodesInRow: 1, playedSeconds: 0, prefs: p))
        XCTAssertTrue(StillWatching.shouldAsk(autoEpisodesInRow: 2, playedSeconds: 0, prefs: p))
        var c = StillWatchingCounter()
        XCTAssertFalse(c.began(episode: true, auto: false, prefs: p))   // started by the user
        XCTAssertFalse(c.began(episode: true, auto: true, prefs: p))    // 1st autoplay
        XCTAssertTrue(c.began(episode: true, auto: true, prefs: p))     // 2nd autoplay: ask
    }

    func testHours() {
        let p = StillWatchingPrefs(episodes: 0, hours: 1)
        XCTAssertFalse(StillWatching.shouldAsk(autoEpisodesInRow: 0, playedSeconds: 3599, prefs: p))
        XCTAssertTrue(StillWatching.shouldAsk(autoEpisodesInRow: 0, playedSeconds: 3600, prefs: p))
        var c = StillWatchingCounter()
        XCTAssertFalse(c.played(3000, prefs: p))
        XCTAssertTrue(c.played(600, prefs: p))
    }

    func testInputAndMoviesReset() {
        let p = StillWatchingPrefs(episodes: 2, hours: 1)
        var c = StillWatchingCounter()
        _ = c.began(episode: true, auto: true, prefs: p)
        _ = c.played(3000, prefs: p)
        c.reset()
        XCTAssertEqual(c, StillWatchingCounter())
        XCTAssertFalse(c.began(episode: true, auto: true, prefs: p))
        XCTAssertFalse(c.began(episode: false, auto: true, prefs: p))   // a movie: never asks, starts over
        XCTAssertEqual(c.autoEpisodesInRow, 0)
        XCTAssertFalse(c.began(episode: true, auto: true, prefs: p))
        XCTAssertTrue(StillWatchingCounter.isUserInput(.keyDown))
        XCTAssertTrue(StillWatchingCounter.isUserInput(.leftMouseDown))
        XCTAssertFalse(StillWatchingCounter.isUserInput(.mouseMoved))
    }

    // MARK: MKV files

    private func query(_ s: String) -> [String: String] {
        Dictionary((URLComponents(string: s)?.queryItems ?? []).map { ($0.name, $0.value ?? "") }, uniquingKeysWith: { $1 })
    }

    func testMKVAsStreamLeavesTheURL() {
        let u = "https://s/Videos/1/master.m3u8?AllowVideoStreamCopy=true&api_key=x"
        XCTAssertEqual(MKVStream.apply(u, containers: ["mkv"], asStream: true), u)
    }

    func testMKVOffConvertsFully() {
        let u = "https://s/Videos/1/master.m3u8?AllowVideoStreamCopy=true&AllowAudioStreamCopy=true&api_key=x"
        let q = query(MKVStream.apply(u, containers: ["mkv"], asStream: false))
        XCTAssertEqual(q["AllowVideoStreamCopy"], "false")
        XCTAssertEqual(q["AllowAudioStreamCopy"], "false")
        XCTAssertEqual(q["EnableAutoStreamCopy"], "false")
        XCTAssertEqual(q["api_key"], "x")
        XCTAssertEqual(query(MKVStream.apply(u, containers: ["webm"], asStream: false))["AllowVideoStreamCopy"], "false")
    }

    func testMKVOffKeepsOtherContainers() {
        let u = "https://s/Videos/1/master.m3u8?AllowVideoStreamCopy=true"
        XCTAssertEqual(MKVStream.apply(u, containers: ["mp4"], asStream: false), u)
        XCTAssertEqual(MKVStream.apply(u, containers: ["mov", "m4v"], asStream: false), u)
    }

    // MARK: Cinema mode

    private func wants(enabled: Bool = true, type: String? = "Movie", start: Double? = nil, collection: Bool = false,
                       isIntro: Bool = false, done: Bool = false) -> Bool {
        CinemaMode.wantsIntros(enabled: enabled, type: type, start: start, collection: collection, trailer: false,
                               startPaused: false, isIntro: isIntro, introsDone: done)
    }

    func testIntrosOnlyForMoviesFromTheBeginning() {
        XCTAssertTrue(wants())
        XCTAssertTrue(wants(start: 0))
        XCTAssertFalse(wants(enabled: false))
        XCTAssertFalse(wants(start: 120))          // resume
        XCTAssertFalse(wants(type: "Episode"))
        XCTAssertFalse(wants(collection: true))
        XCTAssertFalse(wants(isIntro: true))
        XCTAssertFalse(wants(done: true))
    }

    func testSettingsAndHelpAreWired() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let settings = try String(contentsOf: root.appendingPathComponent("Sources/Settings.swift"), encoding: .utf8)
        for s in ["\"stillWatchingEpisodes\"", "\"stillWatchingHours\"", "\"cinemaIntros\") private var cinemaIntros = false",
                  "\"mkvAsStream\") private var mkvAsStream = true", "Play intros before a movie", "Start MKV files as a stream"] {
            XCTAssertTrue(settings.contains(s), s)
        }
        let help = try String(contentsOf: root.appendingPathComponent("Sources/Help/HelpTopics.swift"), encoding: .utf8)
        for s in ["Are you still watching?", "Cinema mode", "MKV files"] { XCTAssertTrue(help.contains(s), s) }
    }
}
