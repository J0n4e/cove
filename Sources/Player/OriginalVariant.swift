import AVFoundation
import Foundation

/// For an HDR video it passes through, Jellyfin's master playlist offers two streams at the same bitrate: the original
/// and an SDR one it converts ("for backward compatibility"). While a 4K film loaded slowly, AVPlayer moved to the
/// converted one: the server ended the original's remux and cut the new stream differently, and playback failed with
/// CoreMedia -12927 / -15628 (owner's logs, both failures). So AVPlayer only gets to see the original. The rest of the
/// playlist (in-stream subtitles, HDR and Dolby Vision signalling) stays as the server wrote it.
enum OriginalVariant {
    static let scheme = "cove-master"

    /// Only where it is known to work: macOS 26 and later (played through it in a test; macOS 15 rejected the playlist
    /// in the unit test), on a Mac that plays HDR (else AVPlayer refuses a playlist with nothing but HDR, -11868).
    @MainActor static var usable: Bool {
        if #available(macOS 26, *) { return AVPlayer.eligibleForHDRPlayback }
        return false
    }

    /// The master playlist without the SDR streams, its links absolute. Nil: nothing to leave out.
    static func filter(_ master: String, base: URL) -> String? {
        let lines = master.split(whereSeparator: \.isNewline).map(String.init)
        let streams = lines.filter { $0.hasPrefix("#EXT-X-STREAM-INF") }
        let isHDR: (String) -> Bool = { $0.contains("VIDEO-RANGE=PQ") || $0.contains("VIDEO-RANGE=HLG") }
        guard streams.contains(where: isHDR), streams.contains(where: { !isHDR($0) }) else { return nil }
        var out: [String] = []
        var dropURL = false
        for l in lines {
            if l.hasPrefix("#EXT-X-STREAM-INF") {
                dropURL = !isHDR(l)
                if !dropURL { out.append(l) }
            } else if l.hasPrefix("#") {
                out.append(absoluteURI(l, base: base))
            } else if dropURL {
                dropURL = false
            } else {
                out.append(URL(string: l, relativeTo: base)?.absoluteString ?? l)
            }
        }
        return out.joined(separator: "\n") + "\n"
    }

    /// `URI="…"` inside a tag, made absolute
    private static func absoluteURI(_ line: String, base: URL) -> String {
        guard let r = line.range(of: "URI=\""), let end = line[r.upperBound...].firstIndex(of: "\""),
              let u = URL(string: String(line[r.upperBound..<end]), relativeTo: base)?.absoluteString else { return line }
        return line.replacingCharacters(in: r.upperBound..<end, with: u)
    }

    /// An asset whose master playlist is `text`; everything it links to loads from the server as usual.
    static func asset(_ text: String) -> AVURLAsset? {
        guard let u = URL(string: "\(scheme)://playlist/master.m3u8") else { return nil }
        let a = AVURLAsset(url: u)
        let loader = MasterLoader(Data(text.utf8))
        a.resourceLoader.setDelegate(loader, queue: loader.queue)
        objc_setAssociatedObject(a.resourceLoader, &MasterLoader.key, loader, .OBJC_ASSOCIATION_RETAIN)   // the delegate is weak
        return a
    }
}

/// Hands AVPlayer the filtered master playlist.
final class MasterLoader: NSObject, AVAssetResourceLoaderDelegate, @unchecked Sendable {
    nonisolated(unsafe) static var key: UInt8 = 0
    let queue = DispatchQueue(label: "cove.master-playlist")
    private let data: Data
    init(_ data: Data) { self.data = data }

    func resourceLoader(_ resourceLoader: AVAssetResourceLoader,
                        shouldWaitForLoadingOfRequestedResource loadingRequest: AVAssetResourceLoadingRequest) -> Bool {
        guard loadingRequest.request.url?.scheme == OriginalVariant.scheme else { return false }
        if let i = loadingRequest.contentInformationRequest {
            i.contentType = "public.m3u-playlist"
            i.contentLength = Int64(data.count)
            i.isByteRangeAccessSupported = false
        }
        if let d = loadingRequest.dataRequest {
            let from = min(max(0, Int(d.requestedOffset)), data.count)
            let to = d.requestsAllDataToEndOfResource ? data.count : min(data.count, from + d.requestedLength)
            d.respond(with: data.subdata(in: from..<to))
        }
        loadingRequest.finishLoading()
        return true
    }
}
