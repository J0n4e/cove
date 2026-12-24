import XCTest
@testable import Cove

/// Lists saved on this Mac: shown at once, replaced by the server's answer, never another account's, bounded.
@MainActor
final class SavedListsTests: XCTestCase {
    private func item(_ id: String, played: Bool = false) -> Item {
        try! JSONDecoder().decode(Item.self, from: Data(#"{"Id":"\#(id)","Name":"T\#(id)","ImageTags":{"Primary":"t"},"UserData":{"Played":\#(played),"IsFavorite":false,"PlaybackPositionTicks":0}}"#.utf8))
    }
    private func items(_ r: Range<Int>) -> [Item] { r.map { item("i\($0)") } }

    private func store() -> SavedLists {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("lists-\(UUID().uuidString)", isDirectory: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        return SavedLists(dir: dir)
    }

    private func account(_ server: String = "https://jf.test", _ user: String = "u1") -> SavedLists.Account {
        SavedLists.Account(server: server, user: user)!
    }

    private func model(_ s: SavedLists, _ a: SavedLists.Account? = nil, lib: String = "L", fetch: @escaping LibraryModel.Fetch) -> LibraryModel {
        LibraryModel(lib: LibPref(id: lib, name: "Movies", title: "Movies", kind: "movies"),
                     defaults: UserDefaults(suiteName: "SavedListsTests-\(UUID().uuidString)")!, store: s, account: a ?? account(), fetch: fetch)
    }

    private func page(_ all: [Item], _ start: Int, _ limit: Int) -> ItemList {
        ItemList(Items: Array(all.dropFirst(start).prefix(limit)), TotalRecordCount: all.count)
    }

    // MARK: Keys

    func testEveryChoiceHasItsOwnKey() {
        func key(_ a: SavedLists.Account, lib: String = "L", types: String = "Movie", sort: String = "name", desc: Bool = false,
                 watch: String = "all", genre: String = "", letter: String = "", fav: Bool = false, group: Bool = false,
                 days: Int = 0) -> String? {
            SavedLists.libraryKey(a, lib: lib, types: types, sort: sort, desc: desc, watch: watch, genre: genre, letter: letter,
                                  favorites: fav, grouping: group, addedDays: days)?.text
        }
        let a = account()
        let all = [key(a), key(account("https://other.test")), key(account("https://jf.test", "u2")), key(a, lib: "M"),
                   key(a, types: "BoxSet"), key(a, sort: "latest"), key(a, desc: true), key(a, watch: "unwatched"), key(a, genre: "Drama"),
                   key(a, letter: "S"), key(a, fav: true), key(a, group: true), key(a, days: 30)]
        XCTAssertEqual(Set(all.compactMap { $0 }).count, 13)
        XCTAssertNil(key(a, sort: "random"), "a random order is never saved")
        XCTAssertNil(SavedLists.Account(server: "https://jf.test", user: ""))
        XCTAssertNil(SavedLists.Account(server: "", user: "u1"))
    }

    // MARK: Store

    func testWrittenListComesBackOnlyForItsAccount() async {
        let s = store(), a = account()
        let k = SavedLists.homeKey(a, settings: ["x"])
        s.write(k, rows: [.init(title: "Movies", libId: "L", items: items(0..<3))], total: 9, asked: Date())
        let got = await s.read(k)
        XCTAssertEqual(got?.items.map(\.id), ["i0", "i1", "i2"])
        XCTAssertEqual(got?.total, 9)
        let other = await s.read(SavedLists.homeKey(account("https://jf.test", "u2"), settings: ["x"]))
        XCTAssertNil(other)
        // A file in the wrong place isn't believed
        let wrong = SavedLists.homeKey(a, settings: ["y"])
        try? FileManager.default.copyItem(at: s.file(k), to: s.file(wrong))
        let copied = await s.read(wrong)
        XCTAssertNil(copied)
        let old = await s.read(k, now: Date().addingTimeInterval(SavedLists.maxAge + 60))
        XCTAssertNil(old, "too old")
    }

    func testRemovingAServerKeepsTheOthers() async {
        let s = store()
        let a = SavedLists.homeKey(account("https://a"), settings: []), b = SavedLists.homeKey(account("https://b"), settings: [])
        for k in [a, b] { s.write(k, rows: [.init(title: "r", items: items(0..<1))], total: 1, asked: Date()) }
        s.removeServer("HTTPS://A")
        let gone = await s.read(a), kept = await s.read(b)
        XCTAssertNil(gone); XCTAssertNotNil(kept)
        XCTAssertGreaterThan(s.totalBytes(), 0)
        s.clear()
        XCTAssertEqual(s.totalBytes(), 0)
    }

    func testPrunesOldThenLeastRecentlyRefreshed() {
        let now = Date(timeIntervalSince1970: 1_000_000)
        func f(_ size: Int, _ age: TimeInterval) -> (size: Int, date: Date) { (size, now.addingTimeInterval(-age)) }
        XCTAssertEqual(SavedLists.toPrune([f(10, 1), f(10, 50), f(10, 20)], maxBytes: 25, maxAge: 100, now: now), [1])
        XCTAssertEqual(SavedLists.toPrune([f(10, 1), f(10, 200)], maxBytes: 100, maxAge: 100, now: now), [1])
        XCTAssertEqual(SavedLists.toPrune([f(10, 1)], maxBytes: 100, maxAge: 100, now: now), [])
    }

    func testLocalChangesWinOverAnOlderCopy() async {
        let s = store(), a = account(), k = SavedLists.homeKey(a, settings: [])
        let asked = Date(timeIntervalSinceNow: -100)
        s.write(k, rows: [.init(title: "r", items: items(0..<3))], total: 3, asked: asked)
        s.note(a, played: ["i0": true], seconds: ["i1": 600])
        s.note(a, favorite: ["i2": true])
        let got = await s.read(k)
        XCTAssertEqual(got?.items[0].UserData?.Played, true)
        XCTAssertEqual(got?.items[1].UserData?.PlaybackPositionTicks, 6_000_000_000)
        XCTAssertEqual(got?.items[2].UserData?.IsFavorite, true)
        // Asked for after the change: the server knows better
        s.write(k, rows: [.init(title: "r", items: items(0..<3))], total: 3, asked: Date().addingTimeInterval(1))
        let fresh = await s.read(k)
        XCTAssertEqual(fresh?.items[0].UserData?.Played, false)
    }

    func testChangedIgnoresAnEmptiedMap() {
        XCTAssertEqual(SavedLists.changed(["a": true, "b": true], ["a": true, "b": false, "c": true]), ["b": false, "c": true])
        XCTAssertEqual(SavedLists.changed(["a": true], [:]), [:])
    }

    // MARK: Library page

    func testSavedListShowsFirstThenTheServersAnswerTakesItsPlace() async {
        let s = store()
        let first = model(s) { start, limit, _ in self.page(self.items(0..<1000), start, limit) }
        await first.load(reset: true)
        await s.settle()

        // One film was added at the front since then
        let now = [item("new")] + items(0..<1000)
        var gate: CheckedContinuation<Void, Never>?
        var held = true
        let m = model(s) { start, limit, _ in
            if held { held = false; await withCheckedContinuation { gate = $0 } }
            return self.page(now, start, limit)
        }
        XCTAssertTrue(m.opening, "neither a skeleton nor an empty page before the disk was asked")
        let t = Task { await m.load(reset: true) }
        while gate == nil { await Task.yield() }
        XCTAssertEqual(m.items.first?.id, "i0")
        XCTAssertEqual(m.items.count, 100); XCTAssertEqual(m.total, 1000)
        XCTAssertFalse(m.loading, "no skeleton, no spinner"); XCTAssertFalse(m.opening); XCTAssertTrue(m.stale)
        m.cellWillShow(99)   // scrolled to the end meanwhile: the next page waits for the refresh
        XCTAssertNil(m.pageTask)
        gate?.resume()
        await t.value
        XCTAssertEqual(m.items.first?.id, "new"); XCTAssertFalse(m.stale)
        await m.pageTask?.value
        XCTAssertEqual(m.items.count, 200)
        XCTAssertEqual(m.items.map(\.id), now.prefix(200).map(\.id), "nothing skipped or repeated")
        XCTAssertEqual(m.total, 1001)
    }

    func testFailedRefreshKeepsTheSavedListAndCanBeRetried() async {
        let s = store()
        await model(s) { start, limit, _ in self.page(self.items(0..<3), start, limit) }.load(reset: true)
        await s.settle()
        var fail = true
        let m = model(s) { start, limit, _ in fail ? nil : self.page(self.items(0..<4), start, limit) }
        await m.load(reset: true)
        XCTAssertEqual(m.items.count, 3); XCTAssertTrue(m.loadFailed); XCTAssertTrue(m.stale); XCTAssertFalse(m.loading)
        fail = false
        m.retry()
        for _ in 0..<200 where m.items.count != 4 { try? await Task.sleep(nanoseconds: 5_000_000) }
        XCTAssertEqual(m.items.count, 4); XCTAssertFalse(m.loadFailed); XCTAssertFalse(m.stale)
    }

    func testAnotherAccountSeesNothingSaved() async {
        let s = store()
        await model(s) { start, limit, _ in self.page(self.items(0..<3), start, limit) }.load(reset: true)
        await s.settle()
        let m = model(s, account("https://jf.test", "u2")) { _, _, _ in nil }
        await m.load(reset: true)
        XCTAssertTrue(m.items.isEmpty); XCTAssertTrue(m.loadFailed)
    }

    func testAReloadKeepsTheLengthOnScreen() async {
        var calls: [(Int, Int)] = []
        let m = model(store()) { start, limit, _ in calls.append((start, limit)); return self.page(self.items(0..<1000), start, limit) }
        await m.load(reset: true)
        await m.load(reset: false); await m.load(reset: false)
        XCTAssertEqual(m.items.count, 300)
        calls = []
        await m.load(reset: true)
        XCTAssertEqual(m.items.count, 300, "the page doesn't shrink under the reader")
        XCTAssertEqual(calls.map(\.0), [0]); XCTAssertEqual(calls.map(\.1), [300])
    }

    func testRefreshLimitAndSavedCount() {
        XCTAssertEqual(LibraryModel.refreshLimit(want: 0, have: 0), 100)
        XCTAssertEqual(LibraryModel.refreshLimit(want: 101, have: 0), 200)
        XCTAssertEqual(LibraryModel.refreshLimit(want: 5000, have: 0), 500)
        XCTAssertEqual(LibraryModel.savedCount(items: 250, total: 250), 250)
        XCTAssertEqual(LibraryModel.savedCount(items: 300, total: 1000), 100)
    }

    // MARK: Home

    private func row(_ id: String, taste: Bool = false) -> Row { Row(title: id, items: [item("x" + id)], libId: id, taste: taste) }

    func testHomeSavesNeitherRandomNorTasteRows() {
        let resume = Row(title: "Continue Watching", items: [item("r")], feed: .resume)
        let saved = HomeModel.rowsToSave([resume, row("A"), row("B"), row("T", taste: true)], random: ["B"])
        XCTAssertEqual(saved.map(\.title), ["Continue Watching", "A"])
        let back = HomeModel.rows(from: saved + [.init(title: "", feed: HomeModel.bannerFeed, items: [item("h")])])
        XCTAssertEqual(back.map(\.id), [resume.id, "A"])
        XCTAssertEqual(back.first?.feed, .resume)
    }

    func testRowsThatCouldNotBeReadStay() {
        let shown = [row("A"), row("B"), row("C")]
        XCTAssertEqual(HomeModel.keepingFailed([row("A"), row("C")], shown: shown, failed: ["B"]).map(\.id), ["A", "B", "C"])
        XCTAssertEqual(HomeModel.keepingFailed([row("C")], shown: shown, failed: ["A"]).map(\.id), ["A", "C"])
        XCTAssertEqual(HomeModel.keepingFailed([row("A")], shown: shown, failed: []).map(\.id), ["A"], "gone on the server")
    }

    // MARK: Faster requests

    func testOneTypePerJellyfinLibrary() {
        let page = "Movie,Series,Video,MusicVideo", home = "Movie,Series,BoxSet,Video,MusicVideo"
        XCTAssertEqual(Emby.libraryTypes(page, kind: "movies", jellyfin: true), "Movie")
        XCTAssertEqual(Emby.libraryTypes(home, kind: "tvshows", jellyfin: true), "Series")
        XCTAssertEqual(Emby.libraryTypes(home, kind: "boxsets", jellyfin: true), "BoxSet")
        XCTAssertEqual(Emby.libraryTypes("BoxSet", kind: "movies", jellyfin: true), "BoxSet", "the Collections tab")
        for k in [nil, "homevideos", "musicvideos", "mixed"] { XCTAssertEqual(Emby.libraryTypes(home, kind: k, jellyfin: true), home) }
        XCTAssertEqual(Emby.libraryTypes(home, kind: "movies", jellyfin: false), home, "Emby's results would change")
    }
}
