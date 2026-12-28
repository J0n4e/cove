import Foundation

// "Sync… with Cove": a subtitle's times are compared with another text subtitle of the same video that is timed right
// (a file, or a track inside the video). Languages differ, but most lines start at the same moment, so the start times
// alone give the shift and the speed (25 / 24 / 23.976 pictures per second). Pure, tested in Tests/SubtitleTimingTests.swift.

enum SubtitleTiming {
    /// New time = time * rate + shift (seconds).
    struct Fit: Equatable, Sendable {
        var rate: Double
        var shift: Double
        /// Part of the lines that start with a line of the reference (0…1), before and after.
        var before: Double
        var after: Double
        /// The parts of the film don't agree on one shift: another cut
        var otherCut: Bool
        /// Largest move of any line, in seconds
        var largestMove: Double
    }

    enum Outcome: Equatable, Sendable {
        case fit(Fit)
        case alreadyInSync(Double)
        /// The two don't belong together, or too few lines
        case noMatch
    }

    nonisolated static let rates: [Double] = [1, 25 / 23.976, 23.976 / 25, 25.0 / 24, 24.0 / 25, 24 / 23.976, 23.976 / 24]
    nonisolated static let maxShift = 180.0
    /// Two starts this close are the same line
    nonisolated static let near = 0.4
    nonisolated static let fewest = 25

    // MARK: Times

    nonisolated static func seconds(_ s: String) -> Double? {
        let p = s.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: ".").components(separatedBy: ":")
        guard p.count == 2 || p.count == 3, let sec = Double(p[p.count - 1]), let m = Int(p[p.count - 2]) else { return nil }
        let h = p.count == 3 ? Int(p[0]) : 0
        guard let h, sec >= 0, m >= 0, h >= 0 else { return nil }
        return Double(h * 3600 + m * 60) + sec
    }

    /// Start, end and whatever follows the end time (a position) of a timing line.
    nonisolated static func parse(_ timing: String) -> (start: Double, end: Double, rest: String)? {
        let p = timing.components(separatedBy: "-->")
        guard p.count == 2, let a = seconds(p[0]) else { return nil }
        let right = p[1].drop { $0 == " " || $0 == "\t" }
        let end = right.prefix { $0 != " " && $0 != "\t" }
        guard let b = seconds(String(end)) else { return nil }
        return (a, b, String(right.dropFirst(end.count)))
    }

    nonisolated static func stamp(_ t: Double) -> String {
        let ms = Int((max(0, t) * 1000).rounded())
        return String(format: "%02d:%02d:%02d,%03d", ms / 3_600_000, ms / 60_000 % 60, ms / 1000 % 60, ms % 1000)
    }

    /// The cues with new times; text, numbers and order stay as they are.
    nonisolated static func apply(_ f: Fit, to cues: [RepairCue]) -> [RepairCue] {
        cues.map { c in
            guard let t = parse(c.timing) else { return c }
            let a = max(0, t.start * f.rate + f.shift)
            let b = max(a + 0.1, t.end * f.rate + f.shift)
            var out = c
            out.timing = stamp(a) + " --> " + stamp(b) + t.rest
            return out
        }
    }

    nonisolated static func starts(_ cues: [RepairCue]) -> [Double] { cues.compactMap { parse($0.timing)?.start }.sorted() }

    // MARK: Comparing

    /// For each time the distance to the nearest reference time (reference - time), both sorted.
    nonisolated static func gaps(_ s: [Double], _ r: [Double]) -> [Double] {
        guard !r.isEmpty else { return [] }
        var j = 0
        return s.map { t in
            while j + 1 < r.count, abs(r[j + 1] - t) <= abs(r[j] - t) { j += 1 }
            return r[j] - t
        }
    }

    nonisolated static func share(_ s: [Double], _ r: [Double]) -> Double {
        s.isEmpty ? 0 : Double(gaps(s, r).filter { abs($0) <= near }.count) / Double(s.count)
    }

    /// The shift most line pairs agree on (tenths of a second, three neighbours together), and how many do.
    nonisolated static func bestShift(_ s: [Double], _ r: [Double], limit: Double) -> (shift: Double, votes: Int) {
        let half = Int(limit * 10)
        var bins = [Int](repeating: 0, count: 2 * half + 1)
        var from = 0
        for t in s {
            while from < r.count, r[from] < t - limit { from += 1 }
            var k = from
            while k < r.count, r[k] <= t + limit {
                let b = Int(((r[k] - t) * 10).rounded()) + half
                if b >= 0, b < bins.count { bins[b] += 1 }
                k += 1
            }
        }
        var best = 1, votes = -1
        for i in 1..<(bins.count - 1) {
            let v = bins[i - 1] + 2 * bins[i] + bins[i + 1]
            // Equal votes: the smaller move
            if v > votes || (v == votes && abs(i - half) < abs(best - half)) { best = i; votes = v }
        }
        return (Double(best - half) / 10, votes)
    }

    /// Straight line through the matching pairs (gap against time): the rest of the shift and of the speed.
    nonisolated static func refine(_ s: [Double], _ r: [Double]) -> (rate: Double, shift: Double) {
        let pairs = zip(s, gaps(s, r)).filter { abs($0.1) <= near }
        guard pairs.count >= fewest, let lo = pairs.first?.0, let hi = pairs.last?.0, hi - lo > 600 else {
            let g = pairs.map(\.1).sorted()
            return (1, g.isEmpty ? 0 : g[g.count / 2])
        }
        let n = Double(pairs.count)
        let mt = pairs.reduce(0) { $0 + $1.0 } / n, mg = pairs.reduce(0) { $0 + $1.1 } / n
        let sxx = pairs.reduce(0) { $0 + ($1.0 - mt) * ($1.0 - mt) }
        let sxy = pairs.reduce(0) { $0 + ($1.0 - mt) * ($1.1 - mg) }
        let slope = sxx > 0 ? sxy / sxx : 0
        return (1 + slope, mg - slope * mt)
    }

    /// Whether parts of the film need clearly different shifts (scenes added or removed).
    nonisolated static func partsDisagree(_ s: [Double], _ r: [Double]) -> Bool {
        guard s.count >= 4 * fewest else { return false }
        let parts = min(8, s.count / fewest)
        var bad = 0
        for p in 0..<parts {
            let part = Array(s[(p * s.count / parts)..<((p + 1) * s.count / parts)])
            let here = share(part, r)
            guard here < 0.45 else { continue }
            let b = bestShift(part, r, limit: 90)
            if abs(b.shift) > 0.7, share(part.map { $0 + b.shift }, r) >= max(0.55, here + 0.25) { bad += 1 }
        }
        return bad > 0
    }

    nonisolated static func compare(_ cues: [RepairCue], with reference: [RepairCue]) -> Outcome {
        let s = starts(cues), r = starts(reference)
        guard s.count >= fewest, r.count >= fewest else { return .noMatch }
        let before = share(s, r)
        var best: (rate: Double, shift: Double, after: Double) = (1, 0, before)
        for rate in rates {
            let moved = s.map { $0 * rate }
            let shift = bestShift(moved, r, limit: maxShift).shift
            var (a, b) = (rate, shift)
            for _ in 0..<3 {
                let f = refine(s.map { $0 * a + b }, r)
                (a, b) = (a * f.rate, b * f.rate + f.shift)
            }
            let after = share(s.map { $0 * a + b }, r)
            // A speed change has to be clearly better than none
            if after > best.after + (rate == 1 ? 0 : 0.03) { best = (a, b, after) }
        }
        let fitted = s.map { $0 * best.rate + best.shift }
        // What two unrelated subtitles reach by chance: the same lines moved well away
        let chance = [-41.3, -23.7, 19.1, 37.9].map { d in share(fitted.map { $0 + d }, r) }.max() ?? 0
        guard best.after >= 0.4, best.after >= chance + 0.15 else { return .noMatch }
        let cut = partsDisagree(fitted, r)
        let move = zip(s, fitted).map { abs($1 - $0) }.max() ?? 0
        if move < 0.15, !cut { return .alreadyInSync(before) }
        return .fit(Fit(rate: best.rate, shift: best.shift, before: before, after: best.after, otherCut: cut, largestMove: move))
    }
}

/// What the panel shows of a result, and which tracks can be the reference (pure).
enum SubtitleTimingText {
    struct Line: Equatable, Sendable, Identifiable {
        var id: Int
        var old: String
        var new: String
        var text: String
        var reference: String
    }

    /// "2.4 s later" / "0.8 s earlier" / "no change".
    nonisolated static func move(_ d: Double) -> String {
        abs(d) < 0.05 ? "no change" : String(format: "%.1f s ", abs(d)) + (d > 0 ? "later" : "earlier")
    }

    nonisolated static func summary(_ f: SubtitleTiming.Fit, first: Double, last: Double) -> String {
        let a = first * f.rate + f.shift - first, b = last * f.rate + f.shift - last
        if abs(a - b) < 0.15 { return "Every line: \(move((a + b) / 2))." }
        return "Start of the video: \(move(a)). End: \(move(b)). The subtitle ran at another speed."
    }

    nonisolated static func match(_ f: SubtitleTiming.Fit) -> String {
        "Lines that start together with the reference: \(Int((f.before * 100).rounded())) % before, \(Int((f.after * 100).rounded())) % after."
    }

    /// Lines spread over the film, each next to the reference line that starts with it.
    nonisolated static func samples(old: [RepairCue], new: [RepairCue], reference: [RepairCue], count: Int = 5) -> [Line] {
        let ref = reference.compactMap { c in SubtitleTiming.parse(c.timing).map { ($0.start, c.lines.joined(separator: " / ")) } }
            .sorted { $0.0 < $1.0 }
        guard !ref.isEmpty, old.count == new.count else { return [] }
        let gaps = SubtitleTiming.gaps(new.map { SubtitleTiming.parse($0.timing)?.start ?? 0 }, ref.map(\.0))
        var hits: [Line] = []
        for (i, c) in new.enumerated() where abs(gaps[i]) <= SubtitleTiming.near {
            guard let t = SubtitleTiming.parse(c.timing)?.start, let o = SubtitleTiming.parse(old[i].timing)?.start,
                  let r = ref.min(by: { abs($0.0 - t) < abs($1.0 - t) }) else { continue }
            hits.append(Line(id: i, old: short(o), new: short(t), text: plain(c.lines.joined(separator: " / ")), reference: plain(r.1)))
        }
        guard hits.count > count, count > 1 else { return hits }
        return (0..<count).map { hits[$0 * (hits.count - 1) / (count - 1)] }
    }

    /// Without <i> and {\\an8}: only for showing.
    nonisolated static func plain(_ s: String) -> String {
        s.replacingOccurrences(of: "<[^>]+>|\\{\\\\[^}]*\\}", with: "", options: .regularExpression)
    }

    /// "0:12:05.3"
    nonisolated static func short(_ t: Double) -> String {
        let d = Int((max(0, t) * 10).rounded())
        return String(format: "%d:%02d:%02d.%d", d / 36000, d / 600 % 60, d / 10 % 60, d % 10)
    }

    /// The other text subtitles of the title. Tracks inside the video first: they are timed with it. Forced ones have too few lines.
    nonisolated static func references(_ streams: [MStream], own: Int?) -> [MStream] {
        let ok = streams.filter {
            $0.`Type` == "Subtitle" && $0.Index != own && $0.IsForced != true
                && ServerRepairAPI.isText(codec: $0.Codec, path: $0.Path ?? "")
        }
        return ok.filter { $0.IsExternal != true } + ok.filter { $0.IsExternal == true }
    }

    nonisolated static func label(_ s: MStream) -> String {
        let name = s.DisplayTitle ?? SubtitleFilesAPI.languageName(s.Language) ?? "Track \(s.Index)"
        return name + (s.IsExternal == true ? " (file)" : " (inside the video)")
    }
}
