import Foundation

/// Which encode on the server each segment is asked from. Jellyfin runs one encode per play session and starts it again
/// wherever a segment is asked for that it doesn't have. The TV also reads the film's beginning: the encode at the resume
/// position was given up for one from the start, and after the few segments already made nothing came any more
/// (owner's server log). So every other place in the film gets a play session, and with it an encode, of its own.
struct AirPlayServerJobs {
    struct Job: Equatable {
        /// nil: the stream's own play session
        let session: String?
        let start: Int
        var last: Int
    }

    /// A segment this far past the last one asked for still belongs to the same encode.
    static let reach = AirPlayReadAheadPlan.ahead + 3

    private(set) var jobs: [Job]
    private let newId: () -> String

    /// `start`: the segment playback starts in; the stream's own session is there.
    init(start: Int, newId: @escaping () -> String = { UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased() }) {
        jobs = [Job(session: nil, start: start, last: start)]
        self.newId = newId
    }

    /// The play sessions made here (to end their encodes).
    var extra: [String] { jobs.compactMap(\.session) }

    /// The encode for segment `i`: the newest that covers it, or a new one that starts there.
    mutating func job(for i: Int) -> Job {
        if let k = jobs.lastIndex(where: { i >= $0.start && i <= $0.last + Self.reach }) {
            jobs[k].last = max(jobs[k].last, i)
            return jobs[k]
        }
        return add(i)
    }

    /// Segment `i` got nothing from the encode `stuck`: another one that covers it, or a new one.
    mutating func replace(_ stuck: String?, for i: Int) -> Job {
        let j = job(for: i)
        return j.session == stuck ? add(i) : j
    }

    private mutating func add(_ i: Int) -> Job {
        let j = Job(session: newId(), start: i, last: i)
        jobs.append(j)
        return j
    }

    /// Only Jellyfin's own segment links (…/hls1/…) are asked this way.
    static func applies(to url: URL) -> Bool {
        url.path.lowercased().contains("/hls1/") && query(url, "playsessionid") != nil
    }

    static func query(_ url: URL, _ name: String) -> String? {
        URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name.lowercased() == name }?.value
    }

    /// The link with another play session, everything else unchanged.
    static func link(_ url: URL, session: String?) -> URL {
        guard let session, var c = URLComponents(url: url, resolvingAgainstBaseURL: false), let q = c.percentEncodedQueryItems else { return url }
        c.percentEncodedQueryItems = q.map { $0.name.lowercased() == "playsessionid" ? URLQueryItem(name: $0.name, value: session) : $0 }
        return c.url ?? url
    }
}
