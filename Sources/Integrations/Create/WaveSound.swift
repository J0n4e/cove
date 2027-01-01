import Foundation

// The sound for Create subtitles…: plain 16-bit WAV from the server, read by Cove itself. A long film is cut into pieces
// of a few minutes: macOS got stuck on one file with a whole film in it (FLAC without a length in its header), and this
// way a piece that hangs can be given up. Pure parts tested in Tests/CreateSubtitlesTests.swift.

struct WaveSound: Sendable {
    /// Seconds per piece; the cut is made at the quietest spot of the last `search` seconds
    nonisolated static let piece = 480.0
    nonisolated static let search = 30.0

    private let data: Data
    private let start: Int
    let rate: Int
    let samples: Int
    var seconds: Double { Double(samples) / Double(rate) }

    /// Mono, 16 bit. The sizes in the header aren't used: a server that streams while it converts can't know them.
    nonisolated init?(_ d: Data) {
        let b = d.startIndex == 0 ? d : Data(d)
        func n(_ at: Int, _ bytes: Int) -> Int { (0..<bytes).reduce(0) { $0 | Int(b[at + $1]) << (8 * $1) } }
        guard b.count > 44, b.prefix(4) == Data("RIFF".utf8), b[8..<12] == Data("WAVE".utf8) else { return nil }
        var at = 12, found = 0
        while at + 8 <= b.count {
            let id = b[at..<(at + 4)], size = n(at + 4, 4)
            if id == Data("fmt ".utf8), at + 24 <= b.count {
                guard n(at + 10, 2) == 1, n(at + 22, 2) == 16 else { return nil }
                found = n(at + 12, 4)
            } else if id == Data("data".utf8) {
                guard found > 0 else { return nil }
                data = b; start = at + 8; rate = found; samples = (b.count - at - 8) / 2
                return
            }
            at += 8 + size + size % 2
        }
        return nil
    }

    nonisolated private func sample(_ i: Int) -> Int {
        Int(Int16(bitPattern: UInt16(data[start + 2 * i]) | UInt16(data[start + 2 * i + 1]) << 8))
    }

    /// The whole sound in pieces that follow each other without a gap.
    nonisolated func pieces(length: Double = piece, search: Double = search) -> [CreatedSubtitle.Window] {
        var out: [CreatedSubtitle.Window] = [], at = 0.0
        while seconds - at > length * 1.25 {
            let cut = quietest(from: at + length - search, to: at + length)
            out.append(.init(start: at, end: cut))
            at = cut
        }
        if seconds > at { out.append(.init(start: at, end: seconds)) }
        return out
    }

    /// The middle of the quietest 0.4 s, so no word is cut in two.
    nonisolated func quietest(from: Double, to: Double) -> Double {
        let step = max(1, rate / 10), width = 4
        let a = max(0, Int(from * Double(rate))), b = min(samples, Int(to * Double(rate)))
        guard b - a > step * width else { return to }
        let loud = stride(from: a, to: b - step, by: step).map { s in
            stride(from: s, to: s + step, by: 4).reduce(0) { $0 + abs(sample($1)) }
        }
        guard loud.count >= width else { return to }
        let best = (0...(loud.count - width)).min { x, y in
            loud[x..<(x + width)].reduce(0, +) < loud[y..<(y + width)].reduce(0, +)
        } ?? 0
        return Double(a + (best + width / 2) * step) / Double(rate)
    }

    /// One piece as a WAV file of its own, with the right sizes in its header.
    nonisolated func file(_ w: CreatedSubtitle.Window) -> Data {
        let a = min(samples, max(0, Int(w.start * Double(rate)))), b = min(samples, max(a, Int(w.end * Double(rate))))
        let bytes = (b - a) * 2
        var out = Data()
        func add(_ v: Int, _ n: Int) { for k in 0..<n { out.append(UInt8(v >> (8 * k) & 255)) } }
        out.append(contentsOf: "RIFF".utf8); add(36 + bytes, 4); out.append(contentsOf: "WAVEfmt ".utf8)
        add(16, 4); add(1, 2); add(1, 2); add(rate, 4); add(rate * 2, 4); add(2, 2); add(16, 2)
        out.append(contentsOf: "data".utf8); add(bytes, 4)
        out.append(data[(start + 2 * a)..<(start + 2 * b)])
        return out
    }
}

/// Work that may hang: after `seconds` the caller goes on with `TimeLimit.Reached`, whatever the work does.
enum TimeLimit {
    struct Reached: Error {}

    private final class Box<T: Sendable>: @unchecked Sendable {
        private let lock = NSLock()
        private var waiting: CheckedContinuation<T, Error>?
        private var result: Result<T, Error>?
        func finish(_ r: Result<T, Error>) {
            lock.lock()
            guard result == nil else { lock.unlock(); return }
            result = r
            let w = waiting
            waiting = nil
            lock.unlock()
            w?.resume(with: r)
        }
        func wait(_ c: CheckedContinuation<T, Error>) {
            lock.lock()
            if let r = result { lock.unlock(); c.resume(with: r) } else { waiting = c; lock.unlock() }
        }
    }

    nonisolated static func run<T: Sendable>(_ seconds: Double, _ work: @escaping @Sendable () async throws -> T) async throws -> T {
        let box = Box<T>()
        let job = Task.detached {
            do { box.finish(.success(try await work())) } catch { box.finish(.failure(error)) }
        }
        let clock = Task.detached {
            try? await Task.sleep(for: .seconds(seconds))
            if Task.isCancelled { return }
            box.finish(.failure(Reached()))
            job.cancel()
        }
        defer { clock.cancel() }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { box.wait($0) }
        } onCancel: {
            box.finish(.failure(CancellationError()))
            job.cancel()
        }
    }
}
