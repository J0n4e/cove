import XCTest
@testable import Cove

/// v1.20.5 tidy-up: the lock wrapper behind the former `nonisolated(unsafe)` statics (audit D2), the image
/// cache's disk trimming and the capped image-tag map (audit D9).
final class TidyUpTests: XCTestCase {
    func testLockedSurvivesConcurrentWrites() {
        let counter = Locked(0)
        let dict = Locked<[Int: Int]>([:])
        DispatchQueue.concurrentPerform(iterations: 10_000) { i in
            counter.withLock { $0 += 1 }
            dict.withLock { $0[i % 97, default: 0] += 1 }
        }
        XCTAssertEqual(counter.current, 10_000)
        XCTAssertEqual(dict.withLock { $0.values.reduce(0, +) }, 10_000)
    }

    func testLiveRefreshDelayStillSettable() {
        let old = LiveRefresh.afterStopDelay
        LiveRefresh.afterStopDelay = 0.25
        XCTAssertEqual(LiveRefresh.afterStopDelay, 0.25)
        LiveRefresh.afterStopDelay = old
    }

    private func file(_ name: String, _ size: Int, _ age: TimeInterval) -> ImageCache.DiskFile {
        ImageCache.DiskFile(url: URL(fileURLWithPath: "/tmp/\(name)"), size: size, used: Date(timeIntervalSince1970: 1_000_000 - age))
    }

    func testTrimPicksOldestFirstAndStopsUnderLimit() {
        let files = [file("new", 100, 1), file("oldest", 100, 300), file("mid", 100, 100), file("old", 100, 200)]
        let drop = ImageCache.filesToTrim(files, limit: 250)
        XCTAssertEqual(drop.map(\.lastPathComponent), ["oldest", "old"])
        let left = files.filter { !drop.contains($0.url) }.reduce(0) { $0 + $1.size }
        XCTAssertLessThanOrEqual(left, 250)
        XCTAssertTrue(ImageCache.filesToTrim(files, limit: 400).isEmpty, "nothing to do when it already fits")
    }

    func testTrimDiskDeletesLeastRecentlyUsedFiles() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("trim-\(UUID().uuidString)", isDirectory: true)
        let fs = dir.appendingPathComponent("fsCachedData", isDirectory: true)
        try FileManager.default.createDirectory(at: fs, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let blob = Data(repeating: 7, count: 64 * 1024)
        for (i, name) in ["a", "b", "c", "d"].enumerated() {
            let u = fs.appendingPathComponent(name)
            try blob.write(to: u)
            let when = Date(timeIntervalSinceNow: Double(i - 10) * 3600)   // a oldest … d newest
            try FileManager.default.setAttributes([.modificationDate: when], ofItemAtPath: u.path)
            var v = URLResourceValues(); v.contentAccessDate = when
            var uu = u; try uu.setResourceValues(v)
        }
        try Data(repeating: 1, count: 1024).write(to: dir.appendingPathComponent("Cache.db"))
        let sizes = try FileManager.default.contentsOfDirectory(at: fs, includingPropertiesForKeys: [.totalFileAllocatedSizeKey])
            .map { try $0.resourceValues(forKeys: [.totalFileAllocatedSizeKey]).totalFileAllocatedSize ?? 0 }
        let one = sizes.max() ?? blob.count
        // Room for the database and two pictures: the two oldest go
        let dbSize = try dir.appendingPathComponent("Cache.db").resourceValues(forKeys: [.totalFileAllocatedSizeKey])
            .totalFileAllocatedSize ?? 1024
        let dropped = ImageCache.trimDisk(dir, limit: dbSize + 2 * one + one / 2)
        XCTAssertEqual(Set(dropped.map(\.lastPathComponent)), ["a", "b"])
        let left = try FileManager.default.contentsOfDirectory(atPath: fs.path).sorted()
        XCTAssertEqual(left, ["c", "d"])
        XCTAssertTrue(FileManager.default.fileExists(atPath: dir.appendingPathComponent("Cache.db").path), "URLCache's database is never deleted")
    }

    private func item(_ id: String) throws -> Item {
        try JSONDecoder().decode(Item.self, from: Data(#"{"Id":"\#(id)","Name":"n","ImageTags":{"Primary":"t\#(id)"}}"#.utf8))
    }

    @MainActor func testImageTagsAreCapped() throws {
        Emby.imageTags.withLock { $0.removeAll() }
        defer { Emby.imageTags.withLock { $0.removeAll() } }
        let n = Emby.imageTagCap + 500
        Emby.remember(try (0..<n).map { try item("i\($0)") })
        XCTAssertEqual(Emby.imageTags.withLock { $0.count }, Emby.imageTagCap)
        XCTAssertNil(Emby.imageTags.withLock { $0["i0|Primary"] }, "oldest out first")
        XCTAssertEqual(Emby.imageTags.withLock { $0["i\(n - 1)|Primary"] }, "ti\(n - 1)")
    }
}
