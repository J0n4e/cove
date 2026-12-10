import Foundation

/// Size limits for answers Cove keeps in memory. A broken or hostile server could otherwise stream an endless
/// body to a library request, a subtitle or a picture and Cove would buffer all of it. The limits sit far above
/// anything a real server sends (a 10,000-item library page is a few MB of JSON), so normal pages are unaffected.
enum ResponseCap {
    /// API answers (JSON): library pages, item details, sessions.
    static let json = 64 * 1024 * 1024
    /// Subtitle files (SRT / VTT), whole tracks included.
    static let subtitles = 20 * 1024 * 1024
    /// Posters, backdrops and other pictures (before decoding; decoding has its own pixel cap).
    static let images = 50 * 1024 * 1024

    /// The answer was larger than allowed; it was stopped and not used.
    struct TooLarge: Error, Equatable { let limit: Int }

    /// True when the declared Content-Length (-1 = unknown) is already over the limit.
    static func declaredTooLarge(_ expected: Int64, limit: Int) -> Bool {
        expected > Int64(limit)
    }

    /// Collects a byte stream, throwing `TooLarge` once more than `limit` bytes arrived (checked every 64 KB,
    /// so at most one chunk past the limit is ever held).
    static func collect<S: AsyncSequence>(_ bytes: S, limit: Int, sizeHint: Int64 = -1) async throws -> Data
    where S.Element == UInt8 {
        var data = Data()
        if sizeHint > 0 { data.reserveCapacity(Int(min(sizeHint, Int64(limit)))) }
        let chunkSize = 65_536
        var chunk = [UInt8]()
        chunk.reserveCapacity(chunkSize)
        for try await b in bytes {
            chunk.append(b)
            if chunk.count == chunkSize {
                guard data.count + chunk.count <= limit else { throw TooLarge(limit: limit) }
                data.append(contentsOf: chunk)
                chunk.removeAll(keepingCapacity: true)
            }
        }
        guard data.count + chunk.count <= limit else { throw TooLarge(limit: limit) }
        data.append(contentsOf: chunk)
        return data
    }

    /// `session.data(for:)` with a size limit: refuses a too-large Content-Length at once and stops a body that
    /// grows past the limit while streaming. `what` names the request in the debug log (never the URL/token).
    static func data(for request: URLRequest, session: URLSession, limit: Int,
                                 what: String) async throws -> (Data, URLResponse) {
        let (bytes, resp) = try await session.bytes(for: request)
        if declaredTooLarge(resp.expectedContentLength, limit: limit) {
            bytes.task.cancel()
            logCapped(what, limit: limit, declared: resp.expectedContentLength)
            throw TooLarge(limit: limit)
        }
        do {
            let data = try await collect(bytes, limit: limit, sizeHint: resp.expectedContentLength)
            return (data, resp)
        } catch let e as TooLarge {
            bytes.task.cancel()
            logCapped(what, limit: limit, declared: resp.expectedContentLength)
            throw e
        }
    }

    static func logCapped(_ what: String, limit: Int, declared: Int64) {
        let mb = limit / (1024 * 1024)
        let size = declared > 0 ? " (server said \(declared / (1024 * 1024)) MB)" : ""
        DebugLog.write("net: \(what) answer is over the \(mb) MB limit\(size); stopped and not used")
    }
}
