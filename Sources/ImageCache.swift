import SwiftUI
import AppKit
import ImageIO

/// Pictures from the server, kept in memory while Cove runs and on disk (~/Library/Caches/Cove/Images) between
/// launches, so posters and banners seen before appear at once. Links carry the server's image tag, which
/// changes when the artwork changes, so a saved copy is used without asking the server again.
///
/// Pictures on screen download first: a download nobody is waiting for any more (scrolled past) is cancelled,
/// and look-ahead downloads (`prefetch`) run at low priority, a few at a time, only while no picture on screen is
/// loading and no film plays. The rest of a library (`prefetchQuietly`) comes last.
///
/// Measured (40 posters, server 1000 km away, HTTP/2): the wait is the server making the smaller picture (about 0.1 s
/// each, 0.05 s once made), the transfer takes 5 ms. So WebP (a quarter smaller) gained nothing, and the first time
/// it took the server longer; 6 downloads at a time took half as long as 3, more than 6 hardly less.
// @unchecked: jobs/prefetch state are guarded by `lock`, auth by `authLock`; NSCache/URLCache/URLSession are thread-safe
final class ImageCache: @unchecked Sendable {
    static let shared = ImageCache()

    private let memory = NSCache<NSURL, NSImage>()
    let urlCache: URLCache
    private let session: URLSession
    private let lock = NSLock()
    private var _auth: (server: URL?, headers: [String: String]) = (nil, [:])
    private let authLock = NSLock()    // separate from `lock`: makeTask runs while `lock` is held

    /// Sign-in headers and the server they belong to, set by Emby whenever the server or token changes.
    /// Look-ahead downloads still queued for the previous server are dropped.
    func setAuth(server: String, headers: [String: String]) {
        authLock.withLock { _auth = (URL(string: server), headers) }
        lock.withLock { prefetchQueue.removeAll(); quietQueue.removeAll() }
    }

    /// The headers for one picture: only when it is on the server they belong to, so a download queued
    /// before a server switch never sends the new server's token to the old one (or the other way round).
    private func headers(for url: URL) -> [String: String] {
        authLock.withLock {
            if let s = _auth.server, Net.sameOrigin(s, url) { return _auth.headers }
            // Another saved server (notification pictures from the server that isn't the current one)
            for (k, h) in _other { if let s = URL(string: k), Net.sameOrigin(s, url) { return h } }
            return [:]
        }
    }

    private var _other: [String: [String: String]] = [:]

    /// Sign-in headers for a saved server that isn't the current one (only ever sent to that server's origin).
    func setOtherServerAuth(server: String, headers: [String: String]) {
        authLock.withLock { _other[server.lowercased()] = headers.isEmpty ? nil : headers }
    }

    /// The current server's address ("" before sign-in).
    var currentServer: String { authLock.withLock { _auth.server?.absoluteString ?? "" } }

    /// A download and how many views are waiting for it (prefetches pin it, so it is never cancelled).
    // @unchecked: every field is read/written only while ImageCache.lock is held
    private final class Job: @unchecked Sendable { var task: Task<NSImage?, Never>!; var waiters = 0; var pinned = false }
    private var jobs: [URL: Job] = [:]
    private var prefetchQueue: [URL] = []
    private var prefetchRunning = 0
    private var quietQueue: [URL] = []
    private var quietRunning = 0
    private var playing = false

    enum Lane: Equatable { case soon, quiet }
    static let soonLimit = 6
    static let quietLimit = 2

    /// Which look-ahead download may start now. `onScreen`: pictures a view waits for; `soon` / `quiet`: queued;
    /// `room`: the disk limit isn't near, so saving ahead doesn't push out pictures seen before.
    static func nextLane(onScreen: Int, soon: Int, soonRunning: Int, quiet: Int, quietRunning: Int, playing: Bool, room: Bool) -> Lane? {
        guard !playing, onScreen == 0 else { return nil }
        if soon > 0 { return soonRunning < soonLimit ? .soon : nil }
        return quiet > 0 && soonRunning == 0 && quietRunning < quietLimit && room ? .quiet : nil
    }

    static func hasRoom(used: Int, limit: Int) -> Bool { used < limit / 100 * 85 }

    static var directory: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Cove/Images", isDirectory: true)
    }

    private init() {
        memory.totalCostLimit = 200 * 1024 * 1024   // decoded pictures, about 200 MB
        urlCache = URLCache(memoryCapacity: 50 * 1024 * 1024, diskCapacity: Self.diskLimit,
                            directory: Self.directory)
        let cfg = URLSessionConfiguration.default
        // The session itself caches nothing: it would store each request together with its sign-in headers.
        // makeTask saves the picture by hand, keyed by the bare link, so the cache on disk holds no token.
        cfg.urlCache = nil
        cfg.requestCachePolicy = .reloadIgnoringLocalCacheData
        cfg.httpMaximumConnectionsPerHost = 10   // (HTTP/1.1) look-ahead takes 6 at most, so the screen never waits for it
        cfg.timeoutIntervalForRequest = 60
        cfg.httpAdditionalHeaders = Net.englishHeaders   // same language as every other server request
        // Same redirect rule as the rest of the app: image links carry the token, so never follow them to another host
        session = URLSession(configuration: cfg, delegate: SameHostRedirects(), delegateQueue: nil)
        // Pictures saved by older versions are keyed by links that contain the sign-in token: drop them once
        if !UserDefaults.standard.bool(forKey: "imageCacheTokenFree") {
            urlCache.removeAllCachedResponses()
            UserDefaults.standard.set(true, forKey: "imageCacheTokenFree")
        }
        // Up to 1.15 the session also cached each request together with its sign-in headers: drop those once
        if !UserDefaults.standard.bool(forKey: "imageCacheNoHeaders") {
            urlCache.removeAllCachedResponses()
            UserDefaults.standard.set(true, forKey: "imageCacheNoHeaders")
        }
        // URLCache trims on its own schedule only; keep the folder within the limit from the start (background)
        trimDiskIfNeeded(force: true)
    }

    // MARK: Disk limit (audit D9)

    /// Most the saved pictures may take on disk.
    static let diskLimit = 1024 * 1024 * 1024
    /// One saved file: its size and when it was last used (read or written).
    struct DiskFile: Equatable { let url: URL; let size: Int; let used: Date }

    /// The files to delete so the folder fits `limit`: least recently used first, stopping as soon as it fits.
    static func filesToTrim(_ files: [DiskFile], limit: Int) -> [URL] {
        var total = files.reduce(0) { $0 + $1.size }
        guard total > limit else { return [] }
        var out: [URL] = []
        let oldestFirst = files.sorted { $0.used != $1.used ? $0.used < $1.used : $0.url.path < $1.url.path }
        for f in oldestFirst {
            if total <= limit { break }
            out.append(f.url); total -= f.size
        }
        return out
    }

    /// Deletes the least recently used saved pictures in `dir` until it holds at most `limit` bytes. URLCache's
    /// own database files are counted but never deleted; a picture whose file is gone is simply downloaded again.
    @discardableResult
    static func trimDisk(_ dir: URL, limit: Int) -> [URL] {
        let keys: [URLResourceKey] = [.isRegularFileKey, .fileSizeKey, .totalFileAllocatedSizeKey,
                                      .contentAccessDateKey, .contentModificationDateKey]
        guard let en = FileManager.default.enumerator(at: dir, includingPropertiesForKeys: keys) else { return [] }
        var files: [DiskFile] = []
        var fixed = 0
        for case let u as URL in en {
            guard let v = try? u.resourceValues(forKeys: Set(keys)), v.isRegularFile == true else { continue }
            let size = v.totalFileAllocatedSize ?? v.fileSize ?? 0
            if u.lastPathComponent.hasPrefix("Cache.db") { fixed += size; continue }
            // Access dates aren't always kept up to date by the file system: a newer write counts as a use too
            let used = max(v.contentAccessDate ?? .distantPast, v.contentModificationDate ?? .distantPast)
            files.append(DiskFile(url: u, size: size, used: used))
        }
        let drop = filesToTrim(files, limit: max(0, limit - fixed))
        for u in drop { try? FileManager.default.removeItem(at: u) }
        if !drop.isEmpty { DebugLog.write("images: trimmed \(drop.count) saved pictures to stay under \(limit / 1_048_576) MB") }
        return drop
    }

    private let lastTrim = Locked<Date>(.distantPast)

    /// Trims the folder in the background; after a write at most once a minute.
    func trimDiskIfNeeded(force: Bool = false) {
        let go = lastTrim.withLock { last -> Bool in
            guard force || Date().timeIntervalSince(last) > 60 else { return false }
            last = Date(); return true
        }
        guard go else { return }
        Task.detached(priority: .utility) { ImageCache.trimDisk(ImageCache.directory, limit: ImageCache.diskLimit) }
    }

    /// Unpacks a downloaded picture here, off the main thread, and gives its real size in memory.
    /// NSImage(data:) kept the picture compressed and unpacked it on the main thread the first time it was
    /// drawn, so a row of new posters made scrolling stutter; and its cost was counted as 4 × the compressed
    /// size, while an unpacked picture takes 10–20 × that, so the 200 MB limit let memory grow far past it.
    ///
    /// Decoded at most `maxPixelSize` on the long side (a full-window backdrop on a 5K display needs about that,
    /// so nothing on screen gets softer), and a picture whose header claims more than `maxSourcePixels` is
    /// refused before decoding: a few KB of PNG can claim 50000 × 50000 pixels, about 10 GB once unpacked.
    static func decode(_ data: Data) -> (NSImage, Int)? {
        guard let src = CGImageSourceCreateWithData(data as CFData, nil),
              CGImageSourceGetCount(src) > 0 else { return nil }
        if let p = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
           let w = (p[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue,
           let h = (p[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue,
           !acceptsSource(width: w, height: h) {
            DebugLog.write("images: refused a \(w)×\(h) picture (over \(maxSourcePixels / 1_000_000) MP)")
            return nil
        }
        let opts: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                     kCGImageSourceCreateThumbnailWithTransform: true,
                                     kCGImageSourceShouldCacheImmediately: true,
                                     kCGImageSourceThumbnailMaxPixelSize: maxPixelSize]
        guard let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary) else { return nil }
        return (NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height)), cg.bytesPerRow * cg.height)
    }

    /// Longest side of a decoded picture, in pixels (about twice the largest size Cove shows one at).
    static let maxPixelSize = 3840
    /// Pictures whose header claims more pixels than this are not decoded at all.
    static let maxSourcePixels = 100_000_000

    /// A picture of this size may be decoded (false for empty or absurd sizes).
    static func acceptsSource(width: Int, height: Int) -> Bool {
        guard width > 0, height > 0 else { return false }
        return width.multipliedReportingOverflow(by: height).overflow == false && width * height <= maxSourcePixels
    }

    /// Already decoded and in memory (no waiting, no flash).
    func cached(_ url: URL) -> NSImage? { memory.object(forKey: url as NSURL) }

    private func makeTask(_ url: URL, priority: TaskPriority) -> Task<NSImage?, Never> {
        let headers = headers(for: url)
        return Task(priority: priority) { [memory, urlCache, self] in
            // Looked up and stored by the bare link (no headers), so a saved copy is found whatever the sign-in
            let key = URLRequest(url: url)
            // A link with the server's image tag changes when the artwork changes, so its copy is kept. Without a
            // tag (cast and people pictures) a copy is only trusted for a week, then fetched again.
            let tagged = url.query?.contains("tag=") ?? false
            if let c = urlCache.cachedResponse(for: key),
               tagged || (c.userInfo?["saved"] as? Date ?? .distantPast) > Date().addingTimeInterval(-7 * 86400),
               let (img, cost) = ImageCache.decode(c.data) {
                memory.setObject(img, forKey: url as NSURL, cost: cost)
                return img
            }
            guard let (data, resp) = await self.download(url, headers: headers),
                  let (img, cost) = ImageCache.decode(data) else { return nil }
            self.save(data, resp, for: key)
            memory.setObject(img, forKey: url as NSURL, cost: cost)
            return img
        }
    }

    private func download(_ url: URL, headers: [String: String]) async -> (Data, URLResponse)? {
        var r = URLRequest(url: url)
        r.cachePolicy = .reloadIgnoringLocalCacheData
        for (k, v) in headers { r.setValue(v, forHTTPHeaderField: k) }
        guard let (data, resp) = try? await ResponseCap.data(for: r, session: session, limit: ResponseCap.images, what: "image"),
              (resp as? HTTPURLResponse)?.statusCode ?? 200 == 200 else { return nil }
        return (data, resp)
    }

    /// Saved copies are kept no matter what caching rules the server sends
    private func save(_ data: Data, _ resp: URLResponse, for key: URLRequest) {
        urlCache.storeCachedResponse(CachedURLResponse(response: resp, data: data, userInfo: ["saved": Date()],
                                                       storagePolicy: .allowed), for: key)
        if urlCache.currentDiskUsage > ImageCache.diskLimit { trimDiskIfNeeded() }
    }

    /// Saves a picture for later without keeping it in memory; nothing to do when it is saved already.
    private func saveOnly(_ url: URL) async {
        let key = URLRequest(url: url)
        guard urlCache.cachedResponse(for: key) == nil,
              let (data, resp) = await download(url, headers: headers(for: url)),
              let src = CGImageSourceCreateWithData(data as CFData, nil), CGImageSourceGetCount(src) > 0 else { return }
        save(data, resp, for: key)
    }

    /// The picture for a view on screen. If the view goes away first, its share of the download is dropped, and
    /// the download stops when no one else needs it.
    func image(_ url: URL) async -> NSImage? {
        if let m = cached(url) { return m }
        let job = lock.withLock { () -> Job in
            if let j = jobs[url] { j.waiters += 1; return j }
            let j = Job(); j.waiters = 1
            j.task = makeTask(url, priority: .userInitiated)
            jobs[url] = j
            return j
        }
        return await withTaskCancellationHandler {
            let img = await job.task.value
            lock.withLock { if jobs[url] === job { jobs[url] = nil } }
            pumpPrefetch()
            return img
        } onCancel: {
            lock.withLock {
                job.waiters -= 1
                if job.waiters <= 0 && !job.pinned { job.task.cancel(); if jobs[url] === job { jobs[url] = nil } }
            }
            pumpPrefetch()
        }
    }

    /// Downloads pictures ahead of time (next banners, posters further along a row) at low priority.
    func prefetch(_ urls: [URL?]) {
        lock.withLock {
            for case let u? in urls where cached(u) == nil && jobs[u] == nil && !prefetchQueue.contains(u) {
                prefetchQueue.append(u)
            }
        }
        pumpPrefetch()
    }

    /// The rest of a library's posters: saved on disk only, two at a time, after everything else.
    func prefetchQuietly(_ urls: [URL?]) {
        lock.withLock {
            let queued = Set(quietQueue)
            quietQueue += urls.compactMap { $0 }.filter { !queued.contains($0) }
        }
        pumpPrefetch()
    }

    /// Look-ahead downloads still waiting
    var prefetchWaiting: Int { lock.withLock { prefetchQueue.count + quietQueue.count } }

    /// A film plays: nothing is downloaded ahead until it ends.
    func setPlaying(_ on: Bool) {
        lock.withLock { playing = on }
        if !on { pumpPrefetch() }
    }

    private func pumpPrefetch() {
        while true {
            let next: (Lane, URL)? = lock.withLock {
                guard !(prefetchQueue.isEmpty && quietQueue.isEmpty) else { return nil }
                let lane = Self.nextLane(onScreen: jobs.values.reduce(0) { $0 + ($1.waiters > 0 ? 1 : 0) },
                                         soon: prefetchQueue.count, soonRunning: prefetchRunning,
                                         quiet: quietQueue.count, quietRunning: quietRunning, playing: playing,
                                         room: prefetchQueue.isEmpty && Self.hasRoom(used: urlCache.currentDiskUsage, limit: Self.diskLimit))
                switch lane {
                case .soon: prefetchRunning += 1; return (.soon, prefetchQueue.removeFirst())
                case .quiet: quietRunning += 1; return (.quiet, quietQueue.removeFirst())
                case nil: return nil
                }
            }
            guard let (lane, url) = next else { return }
            if lane == .quiet {
                Task(priority: .background) {
                    await self.saveOnly(url)
                    self.lock.withLock { self.quietRunning -= 1 }
                    self.pumpPrefetch()
                }
                continue
            }
            let job = lock.withLock { () -> Job in
                if let j = jobs[url] { j.pinned = true; return j }
                let j = Job(); j.pinned = true
                j.task = makeTask(url, priority: .utility)
                jobs[url] = j
                return j
            }
            Task(priority: .utility) {
                _ = await job.task.value
                self.lock.withLock {
                    if self.jobs[url] === job { self.jobs[url] = nil }
                    self.prefetchRunning -= 1
                }
                self.pumpPrefetch()
            }
        }
    }

    /// Bytes used on disk.
    var diskUsage: Int { urlCache.currentDiskUsage }

    func clear() {
        // Stop downloads first, so none of them saves a picture again right after the cache was emptied
        lock.withLock {
            prefetchQueue.removeAll(); quietQueue.removeAll()
            for job in jobs.values { job.task.cancel() }
            jobs.removeAll()
        }
        memory.removeAllObjects()
        urlCache.removeAllCachedResponses()
        BlurHash.cache.removeAllObjects()
    }
}

/// Drop-in for SwiftUI's `AsyncImage` that goes through `ImageCache`. While a picture loads, a blurred preview
/// of it is shown when the server sent one (Jellyfin's "blurhash").
struct CachedImage<Content: View>: View {
    let url: URL?
    let content: (AsyncImagePhase) -> Content
    @State private var phase: AsyncImagePhase = .empty
    @State private var shownURL: URL?    // the full picture for this link is already showing

    init(url: URL?, @ViewBuilder content: @escaping (AsyncImagePhase) -> Content) {
        self.url = url
        self.content = content
        // A picture already in memory shows on the first frame (no grey flash when going back to a page);
        // otherwise the blurred preview, if there is one
        if let url, let img = ImageCache.shared.cached(url) {
            _phase = State(initialValue: .success(Image(nsImage: img)))
            _shownURL = State(initialValue: url)
        } else if let url, let blur = BlurHash.preview(for: url) {
            _phase = State(initialValue: .success(Image(nsImage: blur)))
        }
    }

    init<I: View, P: View>(url: URL?, @ViewBuilder content: @escaping (Image) -> I,
                           @ViewBuilder placeholder: @escaping () -> P) where Content == _ConditionalContent<I, P> {
        self.init(url: url) { phase in
            if let img = phase.image { content(img) } else { placeholder() }
        }
    }

    var body: some View {
        content(phase)
            .task(id: url) {
                guard let url else { phase = .empty; return }
                // Shown from memory on the first frame: setting it again would redraw every poster scrolling in
                if shownURL == url { return }
                if let img = ImageCache.shared.cached(url) { phase = .success(Image(nsImage: img)); shownURL = url; return }
                // A preview not decoded yet is decoded off the main thread (it's cached for the next time)
                var blur = BlurHash.cachedPreview(for: url)
                if blur == nil, BlurHash.key(for: url) != nil {
                    blur = await Task.detached(priority: .userInitiated) { BlurHash.preview(for: url) }.value
                }
                if Task.isCancelled { return }
                if let blur { phase = .success(Image(nsImage: blur)) }
                else if case .success = phase {} else { phase = .empty }
                if let img = await ImageCache.shared.image(url) {
                    withAnimation(Glass3DTokens.Motion.standard) { phase = .success(Image(nsImage: img)) }
                    shownURL = url
                } else if !Task.isCancelled, phase.image == nil {
                    phase = .failure(URLError(.cannotDecodeContentData))
                }
            }
    }
}

// MARK: - Raster: small unchanging decorations drawn once

/// Glossy badges and glass edges are many layers each (the heart alone is ten: eight black copies for the outline,
/// the glossy symbol, its shine). SwiftUI draws every layer of every poster on the CPU and gives each its own
/// view, which AppKit adds and removes as posters scroll by: most of the time a scrolling grid took. These are
/// drawn once into a picture, exactly as they look, and the picture is reused everywhere.
@MainActor
enum Raster {
    private static let cache = NSCache<NSString, NSImage>()

    /// `content` drawn once per key and screen scale; `pad` leaves room for its shadow, outside its own size.
    @ViewBuilder static func view<V: View>(_ key: String, scale: CGFloat, pad: CGFloat = 4,
                                           @ViewBuilder _ content: () -> V) -> some View {
        if let img = image(key, scale: scale, pad: pad, content) {
            Image(nsImage: img).padding(-pad)
        } else {
            content()
        }
    }

    static func image<V: View>(_ key: String, scale: CGFloat, pad: CGFloat, _ content: () -> V) -> NSImage? {
        let k = "\(key)@\(scale)" as NSString
        if let c = cache.object(forKey: k) { return c }
        let r = ImageRenderer(content: content().padding(pad).environment(\.colorScheme, .dark))
        r.scale = scale
        guard let img = r.nsImage else { return nil }
        cache.setObject(img, forKey: k)
        return img
    }
}

// MARK: - BlurHash (https://blurha.sh): a short text that decodes to a tiny blurred picture

enum BlurHash {
    /// Hashes by "itemId|Kind", filled from the item lists the server sends (Jellyfin only).
    /// Oldest first when full (it used to clear every hash at 2,000, which a 1,000-movie library passes while scrolling)
    static let hashes = Locked(BoundedMap<String>(cap: hashCap))
    static let hashCap = 20_000
    // NSCache is thread-safe; the reference itself never changes after init
    nonisolated(unsafe) static let cache: NSCache<NSString, NSImage> = { let c = NSCache<NSString, NSImage>(); c.countLimit = 1_000; return c }()

    static func remember(_ id: String, _ kind: String, _ hash: String) {
        hashes.withLock { $0[id + "|" + kind] = hash }
    }

    /// The blurred preview for an image link (…/Items/{id}/Images/{Kind}?…), if the server sent a hash.
    static func preview(for url: URL) -> NSImage? {
        guard let key = key(for: url) else { return nil }
        guard let hash = hashes.withLock({ $0[key] }) else { return nil }
        if let c = cache.object(forKey: hash as NSString) { return c }
        guard let img = decode(hash, width: 32, height: 32) else { return nil }
        cache.setObject(img, forKey: hash as NSString)
        return img
    }

    /// "itemId|Kind" for an image link (…/Items/{id}/Images/{Kind}?…); nil for other links and for logos
    /// (transparent title art: a blurred square would look wrong, so they just fade in).
    static func key(for url: URL) -> String? {
        let parts = url.pathComponents
        guard let i = parts.firstIndex(of: "Items"), parts.count > i + 3, parts[i + 2] == "Images" else { return nil }
        guard parts[i + 3] != "Logo" else { return nil }
        return parts[i + 1] + "|" + parts[i + 3]
    }

    /// The preview only if it was already decoded (never decodes, so it's cheap on the main thread).
    static func cachedPreview(for url: URL) -> NSImage? {
        guard let key = key(for: url), let hash = hashes.withLock({ $0[key] }) else { return nil }
        return cache.object(forKey: hash as NSString)
    }

    private static let chars = Array("0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz#$%*+,-.:;=?@[]^_{|}~")
    private static func b83(_ s: Substring) -> Int? {
        var v = 0
        for c in s { guard let d = chars.firstIndex(of: c) else { return nil }; v = v * 83 + d }
        return v
    }
    private static func toLinear(_ v: Int) -> Double {
        let x = Double(v) / 255
        return x <= 0.04045 ? x / 12.92 : pow((x + 0.055) / 1.055, 2.4)
    }
    private static func toSRGB(_ v: Double) -> UInt8 {
        let x = max(0, min(1, v))
        let s = x <= 0.0031308 ? x * 12.92 : 1.055 * pow(x, 1 / 2.4) - 0.055
        return UInt8(max(0, min(255, Int(s * 255 + 0.5))))
    }

    static func decode(_ hash: String, width: Int, height: Int) -> NSImage? {
        guard hash.count >= 6, let size = b83(hash.prefix(1)) else { return nil }
        let nx = size % 9 + 1, ny = size / 9 + 1
        guard hash.count == 4 + 2 * nx * ny, let qMax = b83(hash.dropFirst().prefix(1)) else { return nil }
        let maxV = Double(qMax + 1) / 166
        var colors: [(Double, Double, Double)] = []
        for i in 0..<(nx * ny) {
            if i == 0 {
                guard let v = b83(hash.dropFirst(2).prefix(4)) else { return nil }
                colors.append((toLinear(v >> 16), toLinear((v >> 8) & 255), toLinear(v & 255)))
            } else {
                guard let v = b83(hash.dropFirst(4 + i * 2).prefix(2)) else { return nil }
                func q(_ x: Int) -> Double { let d = Double(x - 9) / 9; return (d < 0 ? -1 : 1) * d * d * maxV }
                colors.append((q(v / (19 * 19)), q((v / 19) % 19), q(v % 19)))
            }
        }
        var px = [UInt8](repeating: 255, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                var r = 0.0, g = 0.0, b = 0.0
                for j in 0..<ny {
                    for i in 0..<nx {
                        let basis = cos(Double.pi * Double(x * i) / Double(width)) * cos(Double.pi * Double(y * j) / Double(height))
                        let c = colors[i + j * nx]
                        r += c.0 * basis; g += c.1 * basis; b += c.2 * basis
                    }
                }
                let o = (y * width + x) * 4
                px[o] = toSRGB(r); px[o + 1] = toSRGB(g); px[o + 2] = toSRGB(b)
            }
        }
        guard let provider = CGDataProvider(data: Data(px) as CFData),
              let cg = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                               space: CGColorSpaceCreateDeviceRGB(),
                               bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                               provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
        else { return nil }
        return NSImage(cgImage: cg, size: NSSize(width: width, height: height))
    }
}
