import Foundation
import os

extension Emby {
    func chapterImage(_ id: String, _ index: Int, _ tag: String) -> URL? {
        URL(string: "\(server)/Items/\(id)/Images/Chapter/\(index)?maxWidth=320&tag=\(tag)")
    }

    /// `plain`: skip the server's image enhancers (e.g. the TV-set frame some plugins draw on episode stills).
    /// Remembers each item's image tags (from any list the server sends), keyed "id|Kind".
    /// Capped: a long session browsing a big server would otherwise keep every tag it ever saw.
    /// Oldest written first out when full (audit D9: was 50,000).
    nonisolated static let imageTags = Locked(BoundedMap<String>(cap: imageTagCap))
    nonisolated static let imageTagCap = 10_000

    private nonisolated static func putTag(_ m: inout BoundedMap<String>, _ k: String, _ tag: String, onlyNew: Bool) {
        if !onlyNew || m[k] == nil { m[k] = tag }
    }

    /// `saved`: a list saved earlier (SavedLists): it only fills in what isn't known yet, never an older tag over a newer.
    nonisolated static func remember(_ items: [Item], saved: Bool = false) {
        imageTags.withLock { imageTags in
            for it in items {
                for (k, v) in it.ImageTags ?? [:] { putTag(&imageTags, it.Id + "|" + k, v, onlyNew: saved) }
                if let b = it.BackdropImageTags?.first { putTag(&imageTags, it.Id + "|Backdrop", b, onlyNew: saved) }
                if let p = it.ParentBackdropItemId, let b = it.ParentBackdropImageTags?.first { putTag(&imageTags, p + "|Backdrop", b, onlyNew: saved) }
                if let p = it.ParentLogoItemId, let t = it.ParentLogoImageTag { putTag(&imageTags, p + "|Logo", t, onlyNew: saved) }
                if let p = it.SeriesId, let t = it.SeriesPrimaryImageTag { putTag(&imageTags, p + "|Primary", t, onlyNew: saved) }
                if let p = it.ParentThumbItemId, let t = it.ParentThumbImageTag { putTag(&imageTags, p + "|Thumb", t, onlyNew: saved) }
                if let p = it.SeriesId, let t = it.SeriesThumbImageTag { putTag(&imageTags, p + "|Thumb", t, onlyNew: saved) }
                // Blurred previews: match each hash to the item that owns that image (by its tag)
                for (kind, byTag) in it.ImageBlurHashes ?? [:] {
                    for (tag, hash) in byTag {
                        if it.ImageTags?[kind] == tag || (kind == "Backdrop" && it.BackdropImageTags?.first == tag) {
                            BlurHash.remember(it.Id, kind, hash)
                        } else if kind == "Backdrop", let p = it.ParentBackdropItemId, it.ParentBackdropImageTags?.first == tag {
                            BlurHash.remember(p, kind, hash)
                        } else if kind == "Primary", let p = it.SeriesId, it.SeriesPrimaryImageTag == tag {
                            BlurHash.remember(p, kind, hash)
                        } else if kind == "Logo", let p = it.ParentLogoItemId, it.ParentLogoImageTag == tag {
                            BlurHash.remember(p, kind, hash)
                        }
                    }
                }
            }
        }
    }

    func image(_ id: String, _ kind: String = "Primary", width: Int = 400, plain: Bool = false) -> URL? {
        let tag = Self.imageTags.withLock { $0[id + "|" + kind] }
        // quality=80: noticeably smaller files, no visible difference. The tag makes the link change when the
        // artwork changes, so the saved copy can be trusted until then.
        // No token in the link: ImageCache sends it in headers, so the saved copies on disk don't contain it
        return URL(string: "\(server)/Items/\(id)/Images/\(kind)?maxWidth=\(width)&quality=80"
            + (tag.map { "&tag=\($0)" } ?? "")
            + (plain ? "&EnableImageEnhancers=false" : ""))
    }

    /// An episode card's picture: always a wide one when the server has any (EpisodeImagePick).
    func episodeImage(_ ep: Item, width: Int) -> URL? {
        let p = EpisodeImagePick.pick(ep)
        return image(p.itemId, p.imageType, width: width, plain: true)
    }
}
