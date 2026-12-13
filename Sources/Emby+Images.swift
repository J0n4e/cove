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

    nonisolated static func remember(_ items: [Item]) {
        imageTags.withLock { imageTags in
            for it in items {
                for (k, v) in it.ImageTags ?? [:] { imageTags[it.Id + "|" + k] = v }
                if let b = it.BackdropImageTags?.first { imageTags[it.Id + "|Backdrop"] = b }
                if let p = it.ParentBackdropItemId, let b = it.ParentBackdropImageTags?.first { imageTags[p + "|Backdrop"] = b }
                if let p = it.ParentLogoItemId, let t = it.ParentLogoImageTag { imageTags[p + "|Logo"] = t }
                if let p = it.SeriesId, let t = it.SeriesPrimaryImageTag { imageTags[p + "|Primary"] = t }
                if let p = it.ParentThumbItemId, let t = it.ParentThumbImageTag { imageTags[p + "|Thumb"] = t }
                if let p = it.SeriesId, let t = it.SeriesThumbImageTag { imageTags[p + "|Thumb"] = t }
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
