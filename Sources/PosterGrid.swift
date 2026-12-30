import AppKit
import Combine
import SwiftUI

/// Library poster grid on NSCollectionView (see PosterLook). LazyVGrid rebuilds a full SwiftUI card for every poster that
/// scrolls in; here cells are reused and drawn natively: the poster picture, one picture of its badges and glass edge
/// (drawn once per look, see Raster), and two text labels. Hover is done on the cell itself with Core Animation (zoom,
/// brighter edge, accent glow); the badges are baked in and hit-tested; nothing is swapped.
/// How the posters look: size, corners, label fonts.
struct PosterLook: Equatable {
    var size: CGSize { PosterGridMetrics.posterSize(width: PosterGridMetrics.posterWidth) }
    var radius: CGFloat { Glass3DTokens.Radius.poster }
    var titleFont: NSFont { ClassicFont.nsFont(12, .regular) }
    var yearFont: NSFont { ClassicFont.nsFont(10, .regular) }
    static let titleH: CGFloat = 16, yearH: CGFloat = 13
}

/// Grid geometry (pure, tested): posters are always 2:3, the columns follow the width (at least one).
enum PosterGridMetrics {
    /// Poster width in the grid; the height follows from the 2:3 ratio
    static let posterWidth: CGFloat = 150
    static let aspect: CGFloat = 3.0 / 2.0
    static func posterSize(width: CGFloat) -> CGSize { CGSize(width: width, height: (width * aspect).rounded()) }
    /// How many columns of `item` wide posters fit `width` with `gutter` between them (never fewer than one)
    static func columns(width: CGFloat, item: CGFloat, gutter: CGFloat) -> Int {
        guard width.isFinite, item > 0 else { return 1 }
        return max(1, Int(floor((width + gutter) / (item + gutter))))
    }
}

struct PosterGrid: NSViewRepresentable {
    let emby: Emby
    let items: [Item]
    var look = PosterLook()
    var insets = NSEdgeInsets(top: 0, left: 40, bottom: 24, right: 92)
    /// The page header (title, tabs, controls): it scrolls with the posters, above them
    var header: AnyView? = nil
    /// Under the posters while the next page loads (a spinner) or failed to (Try Again); nil: nothing
    var footer: AnyView? = nil
    /// Height of the see-through top bar the grid runs under: the content starts below it and scrolls up under it
    var topInset: CGFloat = 0
    /// Gutters between posters, across and down (one token for every library grid)
    var spacing: CGFloat = Glass3DTokens.Space.posterGutter
    var lineSpacing: CGFloat = Glass3DTokens.Space.posterGutter
    /// Opens any page (a person from the header): links in the header can't reach the NavigationStack themselves
    var push: ((any Hashable) -> Void)? = nil
    /// Called when the item at this index is about to show (for paging).
    var willShow: (Int) -> Void = { _ in }
    let open: (Item) -> Void

    func makeCoordinator() -> Coordinator { Coordinator() }

    /// Extra room on each side of the grid so each poster sits centered in its column, as LazyVGrid's adaptive
    /// columns do: as many columns as fit, the spare width shared out between them.
    static func centering(width: CGFloat, item: CGFloat, spacing: CGFloat) -> CGFloat {
        let n = CGFloat(PosterGridMetrics.columns(width: width, item: item, gutter: spacing))
        let column = (width - spacing * (n - 1)) / n
        return max(0, (column - item) / 2)
    }

    func makeNSView(context: Context) -> NSScrollView {
        let layout = NSCollectionViewFlowLayout()
        let cv = PosterCollectionView()
        cv.collectionViewLayout = layout
        cv.backgroundColors = [.clear]
        cv.isSelectable = false
        cv.register(PosterGridCell.self, forItemWithIdentifier: PosterGridCell.id)
        cv.register(PosterGridFooter.self, forSupplementaryViewOfKind: NSCollectionView.elementKindSectionFooter,
                    withIdentifier: PosterGridFooter.id)
        cv.dataSource = context.coordinator
        cv.delegate = context.coordinator
        cv.coordinator = context.coordinator
        cv.autoresizingMask = [.width]   // follow the window width (columns re-flow)
        let sv = NSScrollView()
        sv.documentView = cv
        sv.drawsBackground = false
        sv.automaticallyAdjustsContentInsets = false
        sv.hasVerticalScroller = true
        // Thin overlay scroll bar with a light knob, shown only while scrolling
        ClassicOverlayScrollers.style(sv)
        sv.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(context.coordinator, selector: #selector(Coordinator.scrolled),
                                               name: NSView.boundsDidChangeNotification, object: sv.contentView)
        context.coordinator.cv = cv
        return sv
    }

    /// Take the space offered. Without this SwiftUI asks the scroll view's fittingSize on every frame,
    /// which measures the whole collection view through Auto Layout.
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSScrollView, context: Context) -> CGSize? {
        CGSize(width: proposal.width ?? 800, height: proposal.height ?? 600)
    }

    func updateNSView(_ sv: NSScrollView, context: Context) {
        let c = context.coordinator
        if sv.contentInsets.top != topInset {
            let atTop = sv.contentView.bounds.origin.y <= -sv.contentInsets.top + 1
            sv.contentInsets = NSEdgeInsets(top: topInset, left: 0, bottom: 0, right: 0)
            if atTop { sv.contentView.scroll(to: NSPoint(x: 0, y: -topInset)); sv.reflectScrolledClipView(sv.contentView) }
        }
        if let layout = c.cv?.collectionViewLayout as? NSCollectionViewFlowLayout,
           layout.minimumInteritemSpacing != spacing || layout.minimumLineSpacing != lineSpacing {
            layout.minimumInteritemSpacing = spacing
            layout.minimumLineSpacing = lineSpacing
        }
        // On a Favorites page: no heart on the posters, everything there is a favorite
        let inFavorites = context.environment.inFavorites
        if c.inFavorites != inFavorites { c.inFavorites = inFavorites; c.refreshVisible() }
        c.setHeader(header.map {
            AnyView($0.environmentObject(emby).environment(\.classicGlass, true)
                .environment(\.pagePush, push).environment(\.inFavorites, inFavorites)
                .environment(\.appBG, context.environment.appBG)
                .tint(Theme.accent(UserDefaults.standard.string(forKey: "accent") ?? "red")))
        })
        c.setFooter(footer.map {
            AnyView($0.environmentObject(emby).environment(\.classicGlass, true)
                .tint(Theme.accent(UserDefaults.standard.string(forKey: "accent") ?? "red")))
        })
        c.insets = insets
        if c.look != look { c.look = look; c.cv?.reloadData() }
        c.applyLayout()
        c.emby = emby
        c.watchPlayed(emby)
        c.willShow = willShow
        c.open = open
        c.scale = context.environment.displayScale
        let ids = items.map(\.id)
        if ids != c.ids {
            // Next page appended: insert only the new posters, the ones on screen stay as they are
            if let tail = GridDiff.appendedTail(old: c.ids, new: ids), let cv = c.cv,
               cv.numberOfSections == 1, cv.numberOfItems(inSection: 0) == c.ids.count {
                c.items = items; c.ids = ids
                cv.insertItems(at: Set(tail.map { IndexPath(item: $0, section: 0) }))
                c.refreshVisible()
                return
            }
            c.items = items; c.ids = ids
            c.cv?.reloadData()
        } else {
            // Same posters, maybe new state (watched, favorite): refresh the ones on screen
            c.items = items
            c.refreshVisible()
        }
    }

    @MainActor
    final class Coordinator: NSObject, NSCollectionViewDataSource, NSCollectionViewDelegate {
        weak var cv: PosterCollectionView?
        var emby: Emby?
        var items: [Item] = []
        var ids: [String] = []
        var scale: CGFloat = 2
        var insets = NSEdgeInsets()
        var look = PosterLook()
        var inFavorites = false
        private var watchers: [AnyCancellable] = []
        /// The page header, at the top of the scrolling content (see PosterGrid.header)
        private var headerHost: NSHostingController<AnyView>?
        private var headerH: CGFloat = 0

        /// The footer's content; the footer view itself is the collection view's (see PosterGridFooter)
        private var footer: AnyView?
        func setFooter(_ view: AnyView?) {
            let had = footer != nil
            footer = view
            (cv?.supplementaryView(forElementKind: NSCollectionView.elementKindSectionFooter, at: IndexPath(item: 0, section: 0))
                as? PosterGridFooter)?.show(view)
            guard had != (view != nil), let layout = cv?.collectionViewLayout as? NSCollectionViewFlowLayout else { return }
            layout.footerReferenceSize = CGSize(width: 0, height: view == nil ? 0 : 64)
        }

        func collectionView(_ cv: NSCollectionView, viewForSupplementaryElementOfKind kind: NSCollectionView.SupplementaryElementKind,
                            at ip: IndexPath) -> NSView {
            guard let v = cv.makeSupplementaryView(ofKind: kind, withIdentifier: PosterGridFooter.id, for: ip) as? PosterGridFooter else {
                fatalError("PosterGrid: item for \(PosterGridFooter.id) is not \(PosterGridFooter.self); check the registration")
            }
            v.show(footer)
            return v
        }

        func setHeader(_ view: AnyView?) {
            guard let view, let cv else { headerHost?.view.removeFromSuperview(); headerHost = nil; headerH = 0; return }
            if let h = headerHost { h.rootView = view } else {
                let h = NSHostingController(rootView: view)
                h.sizingOptions = []
                cv.addSubview(h.view, positioned: .below, relativeTo: nil)   // under the cells
                headerHost = h
            }
            layoutHeader()
        }

        /// Sizes the header to the grid's width; the posters start below it.
        func layoutHeader() {
            guard let h = headerHost, let cv else { return }
            // The header is moved in by the posters' centering margin, so its title lines up with the first column
            let side: CGFloat
            if let layout = cv.collectionViewLayout as? NSCollectionViewFlowLayout {
                side = PosterGrid.centering(width: cv.bounds.width - insets.left - insets.right,
                                            item: layout.itemSize.width, spacing: layout.minimumInteritemSpacing)
            } else { side = 0 }
            let w = max(0, cv.bounds.width - 2 * side)
            let height = ceil(h.sizeThatFits(in: CGSize(width: w, height: 10_000)).height)
            h.view.frame = CGRect(x: side, y: 0, width: w, height: height)   // the collection view is flipped: y 0 is the top
            if abs(height - headerH) > 0.5 { headerH = height; applyLayout() }
        }
        /// The settings the posters are drawn with, to redraw them only when one of these changes
        private var looks = ""

        override init() {
            super.init()
            // Your Trakt rating, and Settings (poster labels, font, accent): redraw the posters on screen
            watchers.append(Trakt.shared.objectWillChange.receive(on: DispatchQueue.main)
                .sink { [weak self] _ in self?.refreshVisible() })
            watchers.append(NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification)
                .receive(on: DispatchQueue.main)
                .sink { [weak self] _ in self?.settingsChanged() })
            looks = Self.currentLooks
        }

        private static var currentLooks: String {
            let d = UserDefaults.standard
            return ["posterShowTitle", "posterShowYear", PosterCaption.ratingsKey, "posterLabelAlign", "classicFont", "accent", WatchedDim.key,
                    PosterHoverStyle.key]
                .map { "\(d.object(forKey: $0) ?? "")" }.joined(separator: "|")
        }

        private func settingsChanged() {
            let now = Self.currentLooks
            guard now != looks else { return }
            looks = now
            applyLayout()
            refreshVisible()
        }

        /// Cell size: the poster, plus room for the labels that are shown.
        func applyLayout() {
            let d = UserDefaults.standard
            let showTitle = d.object(forKey: "posterShowTitle") as? Bool ?? true
            let showYear = (d.object(forKey: "posterShowYear") as? Bool ?? true)
                || (d.object(forKey: PosterCaption.ratingsKey) as? Bool ?? true)
            let labelH: CGFloat = (showTitle || showYear)
                ? 6 + (showTitle ? PosterLook.titleH : 0) + (showYear ? PosterLook.yearH : 0) : 0
            guard let cv, let layout = cv.collectionViewLayout as? NSCollectionViewFlowLayout else { return }
            let size = CGSize(width: look.size.width, height: look.size.height + labelH)
            if layout.itemSize != size { layout.itemSize = size }
            // As LazyVGrid's adaptive columns: the spare width is shared out, so each poster sits centered in
            // its column (the flow layout alone would put the first poster at the very edge)
            let side = PosterGrid.centering(width: cv.bounds.width - insets.left - insets.right,
                                            item: size.width, spacing: layout.minimumInteritemSpacing)
            var inset = insets
            inset.left += side; inset.right += side
            if headerH > 0 { inset.top += headerH + 18 }
            if !NSEdgeInsetsEqual(layout.sectionInset, inset) { layout.sectionInset = inset }
        }

        var willShow: (Int) -> Void = { _ in }
        var open: (Item) -> Void = { _ in }
        /// The poster under the pointer
        private var hoverIndex: Int?
        /// The hover shine: ONE layer for the whole grid, moved onto the hovered poster (UI polish round 2)
        let shine = PosterShineLayer()

        func collectionView(_ cv: NSCollectionView, numberOfItemsInSection section: Int) -> Int { items.count }

        func collectionView(_ cv: NSCollectionView, itemForRepresentedObjectAt ip: IndexPath) -> NSCollectionViewItem {
            guard let cell = cv.makeItem(withIdentifier: PosterGridCell.id, for: ip) as? PosterGridCell else {
                fatalError("PosterGrid: item for \(PosterGridCell.id) is not \(PosterGridCell.self); check the registration")
            }
            if let emby { cell.show(items[ip.item], emby: emby, look: look, noHeart: inFavorites, scale: scale) }
            cell.setHover(ip.item == hoverIndex, animated: false)   // a reused cell may come zoomed
            cell.setDimmed(dims(ip.item), animated: false)
            return cell
        }

        func collectionView(_ cv: NSCollectionView, willDisplay item: NSCollectionViewItem,
                            forRepresentedObjectAt ip: IndexPath) { willShow(ip.item) }

        /// A ✓ changed anywhere (a collection following its films, playback, sync): redraw the posters on screen
        private var playedWatch: AnyCancellable?
        func watchPlayed(_ emby: Emby) {
            guard playedWatch == nil else { return }
            playedWatch = emby.$played.dropFirst().removeDuplicates()
                .debounce(for: .milliseconds(30), scheduler: DispatchQueue.main)
                .sink { [weak self] _ in self?.refreshVisible() }
            // A playback just stopped: its progress line / Resume ring is drawn again from the new position
            positionsWatch = emby.$positions.dropFirst()
                .debounce(for: .milliseconds(30), scheduler: DispatchQueue.main)
                .sink { [weak self] _ in self?.refreshVisible() }
        }
        private var positionsWatch: AnyCancellable?

        func refreshVisible() {
            guard let cv, let emby else { return }
            for ip in cv.indexPathsForVisibleItems() where ip.item < items.count {
                (cv.item(at: ip) as? PosterGridCell)?.show(items[ip.item], emby: emby, look: look, noHeart: inFavorites, scale: scale)
            }
        }

        /// The zoom would stay on a poster sliding away under the pointer. Only a real scroll: the bounds also
        /// change when the next page of posters loads.
        @objc func scrolled() {
            guard ScrollActivity.scrolling else { return }
            hover(nil)
            // When the scrolling stops, the poster now under a resting pointer lights up (no mouse move comes)
            settle?.cancel()
            let w = DispatchWorkItem { [weak self] in self?.pointerCheck() }
            settle = w
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: w)
        }
        private var settle: DispatchWorkItem?

        /// Hover and pointer for wherever the mouse is now; waits while the page still scrolls.
        func pointerCheck() {
            guard let cv, let window = cv.window, window.isVisible else { return }
            if ScrollActivity.scrolling {
                let w = DispatchWorkItem { [weak self] in self?.pointerCheck() }
                settle = w
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.1, execute: w)
                return
            }
            let p = cv.convert(window.mouseLocationOutsideOfEventStream, from: nil)
            guard cv.visibleRect.contains(p) else { return }
            let i = item(at: p)
            hover(i)
            if i != nil { NSCursor.pointingHand.set() }
        }

        /// The pointer is over poster `i` (nil: none): that poster zooms in, the previous one zooms out.
        func hover(_ i: Int?) {
            guard i != hoverIndex else { return }
            if let old = hoverIndex { cell(old)?.setHover(false) }
            hoverIndex = i
            shine.removeFromSuperlayer()   // off while scrolling too: a scroll ends the hover
            if let i, let c = cell(i) { c.setHover(true); c.attachShine(shine) }
            applyDim()
        }

        /// Living card (Settings → General → Poster hover): the poster `i` steps back while another one of this
        /// grid is hovered. The grid's ONE hovered index decides it; never with Standard.
        func dims(_ i: Int) -> Bool {
            guard let h = hoverIndex, h != i else { return false }
            return PosterHoverStyle.current == .living
        }
        /// Whether any poster on screen may be dimmed now (nothing to undo while none is)
        private var dimmedAny = false
        private func applyDim() {
            guard let cv else { return }
            let living = hoverIndex != nil && PosterHoverStyle.current == .living
            guard living || dimmedAny else { return }
            dimmedAny = living
            for ip in cv.indexPathsForVisibleItems() { (cv.item(at: ip) as? PosterGridCell)?.setDimmed(dims(ip.item)) }
        }

        /// Moves the shine with the pointer (`p` in the grid's coordinates): only its points change.
        func moveShine(_ p: NSPoint) {
            guard let i = hoverIndex, let c = cell(i), let cv else { return }
            c.placeShine(shine, at: c.view.convert(p, from: cv))
        }

        func cell(_ i: Int) -> PosterGridCell? { cv?.item(at: IndexPath(item: i, section: 0)) as? PosterGridCell }

        func item(at p: NSPoint) -> Int? {
            // From the layout, not the views: indexPathForItem(at:) hit-tests views (a zoomed neighbour, a button)
            let hit = cv?.collectionViewLayout?.layoutAttributesForElements(in: NSRect(origin: p, size: NSSize(width: 1, height: 1)))
                .first { $0.representedElementCategory == .item && $0.frame.contains(p) }
            guard let i = hit?.indexPath?.item, i < items.count else { return nil }
            return i
        }
    }
}

/// Follows the pointer to zoom the poster under it; a click on a poster opens it.
final class PosterCollectionView: NSCollectionView {
    weak var coordinator: PosterGrid.Coordinator?
    private var tracking: NSTrackingArea?

    /// A new width: the columns' spare space is shared out again (see applyLayout)
    override func setFrameSize(_ newSize: NSSize) {
        let changed = newSize.width != frame.width
        super.setFrameSize(newSize)
        if changed { coordinator?.layoutHeader(); coordinator?.applyLayout() }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let t = NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .cursorUpdate, .activeInActiveApp, .inVisibleRect],
                               owner: self, userInfo: nil)
        addTrackingArea(t); tracking = t
    }

    override func mouseMoved(with e: NSEvent) {
        super.mouseMoved(with: e)
        guard !ScrollActivity.scrolling, let c = coordinator else { return }
        let p = convert(e.locationInWindow, from: nil)
        let i = c.item(at: p)
        c.hover(i)
        c.moveShine(p)
        if i != nil { NSCursor.pointingHand.set() }
    }

    /// AppKit also sends this when views change under a resting pointer: only a pointer really outside the grid
    /// ends the hover
    override func mouseExited(with e: NSEvent) {
        super.mouseExited(with: e)
        if !visibleRect.contains(convert(e.locationInWindow, from: nil)) { coordinator?.hover(nil) }
    }

    /// The hand pointer over a poster
    override func cursorUpdate(with e: NSEvent) {
        if coordinator?.item(at: convert(e.locationInWindow, from: nil)) != nil { NSCursor.pointingHand.set() }
        else { super.cursorUpdate(with: e) }
    }

    /// NSCollectionView's own mouseDown tracks a selection and keeps the mouse-up: a poster click is taken here
    private var downAt: Int?
    /// Glass3D: a click on a poster's ♡ / ★ / ✓ (hit-tested on the baked badges, see PosterBadgeHit): toggles,
    /// never opens the item
    private var downBadge: (Int, PosterBadgeHit)?
    private func badge(_ e: NSEvent) -> (Int, PosterBadgeHit)? {
        guard let c = coordinator, let i = c.item(at: convert(e.locationInWindow, from: nil)), let cell = c.cell(i),
              let b = cell.badge(at: cell.view.convert(e.locationInWindow, from: nil)) else { return nil }
        return (i, b)
    }
    override func mouseDown(with e: NSEvent) {
        downBadge = badge(e)
        if downBadge != nil { downAt = nil; return }
        downAt = coordinator?.item(at: convert(e.locationInWindow, from: nil))
        if downAt == nil { super.mouseDown(with: e) }
    }

    override func mouseUp(with e: NSEvent) {
        defer { downAt = nil; downBadge = nil }
        if let (i, b) = downBadge {
            if let now = badge(e), now.0 == i, now.1 == b { coordinator?.cell(i)?.toggle(b) }
            return
        }
        guard let c = coordinator, let i = c.item(at: convert(e.locationInWindow, from: nil)), i == downAt
        else { return super.mouseUp(with: e) }
        c.hover(nil)
        c.open(c.items[i])
    }

    /// Leaving the page (a movie opened over it): no poster left zoomed for when it comes back
    override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); coordinator?.hover(nil) }
    override func viewDidHide() { super.viewDidHide(); coordinator?.hover(nil) }
}

/// The strip under the posters: the next page's spinner, or Try Again.
final class PosterGridFooter: NSView, NSCollectionViewElement {
    static let id = NSUserInterfaceItemIdentifier("PosterGridFooter")
    private var host: NSHostingView<AnyView>?

    func show(_ content: AnyView?) {
        let view = AnyView(content.frame(maxWidth: .infinity, maxHeight: .infinity))
        if let host { host.rootView = view; return }
        let h = NSHostingView(rootView: view)
        h.sizingOptions = []
        h.frame = bounds
        h.autoresizingMask = [.width, .height]
        addSubview(h)
        host = h
    }
}

/// One poster drawn with layers: picture, badges picture, edge pictures, title and year. On hover the poster part
/// (`card`) zooms 6 %, its edge brightens and the watched/favorite buttons fade in.
final class PosterGridCell: NSCollectionViewItem {
    static let id = NSUserInterfaceItemIdentifier("PosterGridCell")
    /// The poster part, zoomed on hover: picture, badges and edge (the labels under it move down with its edge)
    private let card = CALayer()
    private let poster = CALayer()
    private let decor = CALayer()
    private let edge = CALayer()
    private let edgeLit = CALayer()     // the brighter hover edge, faded in over `edge`
    /// Glass3D: the accent glow behind the hovered poster, a blurred shadow faded in with the zoom
    private let glow = CALayer()
    /// The two resting shadows under the poster (Glass3DTokens.PosterShadow): tight contact + wide ambient
    private let contactShadow = CALayer()
    private let ambientShadow = CALayer()
    /// Glass3D: the sizes of the badge groups baked into `decor` (♡ + ★ left, ✓ right), for clicks and tooltips.
    /// The badges are never swapped for live views (v1.19.x, owner): they stay in `decor` and zoom with the poster.
    private var leftSize = CGSize.zero
    private var rightSize = CGSize.zero
    /// Holes in the hover edge over the badges, so the brighter edge never shows through their glass
    private let litMask = CAShapeLayer()
    private var lastScale: CGFloat = 2
    private var noHeart = false
    private var item: Item?
    private weak var emby: Emby?
    private(set) var hovered = false
    /// Settings → General → Poster hover is Living card (read in `show`)
    private var living = false
    /// Living card: stepped back while another poster of the grid is hovered
    private var dimmed = false
    /// Living card: a slight desaturation over the poster while dimmed (a grey layer in saturation blend mode)
    private let veil = CALayer()
    private let nameLabel = CALayer()
    private let year = CALayer()
    /// Which labels the cell shows now, so a label drawn late for an earlier poster is dropped
    private var labelToken = 0
    private var url: URL?
    private var load: Task<Void, Never>?
    private var look = PosterLook()

    override func loadView() {
        let v = NSView()
        v.wantsLayer = true
        poster.cornerCurve = .circular
        poster.masksToBounds = true
        poster.contentsGravity = .resizeAspectFill
        poster.backgroundColor = NSColor(white: 0.15, alpha: 1).cgColor
        glow.shadowOffset = .zero
        glow.shadowRadius = 14
        glow.shadowOpacity = 0.45
        for (l, s) in [(ambientShadow, Glass3DTokens.PosterShadow.ambient), (contactShadow, Glass3DTokens.PosterShadow.contact)] {
            l.shadowColor = NSColor.black.cgColor
            l.shadowRadius = s.radius
            l.shadowOpacity = Float(s.opacity)
            l.shadowOffset = CGSize(width: 0, height: -s.y)   // layers aren't flipped: down is negative
            card.addSublayer(l)   // behind the poster
        }
        card.addSublayer(glow)   // behind the poster, over the resting shadows
        for l in [poster, veil, decor, edge, edgeLit] { card.addSublayer(l) }
        veil.backgroundColor = NSColor(white: 0.5, alpha: 1).cgColor
        veil.compositingFilter = "saturationBlendMode"
        veil.masksToBounds = true
        veil.opacity = 0
        edgeLit.opacity = 0; glow.opacity = 0
        litMask.fillRule = .evenOdd
        litMask.actions = ["path": NSNull(), "bounds": NSNull(), "position": NSNull()]
        v.layer?.addSublayer(card)
        for t in [nameLabel, year] {
            t.contentsGravity = .topLeft
            t.actions = ["contents": NSNull(), "position": NSNull(), "bounds": NSNull(), "hidden": NSNull()]
            v.layer?.addSublayer(t)
        }
        view = v
    }

    override func viewDidLayout() {
        super.viewDidLayout()
        // Flipped coordinates aren't used: the poster sits at the top of the cell
        let h = view.bounds.height, ps = look.size
        CATransaction.begin(); CATransaction.setDisableActions(true)
        // bounds and position, not frame: the card may be zoomed
        card.bounds = CGRect(origin: .zero, size: ps)
        card.position = CGPoint(x: ps.width / 2, y: h - ps.height / 2)
        for l in [poster, veil, decor, edge, edgeLit, glow, contactShadow, ambientShadow] { l.frame = card.bounds }
        let outline = CGPath(roundedRect: card.bounds, cornerWidth: look.radius, cornerHeight: look.radius, transform: nil)
        // Only outside the card: a watched poster is see-through, and a shadow under it tinted it
        for l in [glow, contactShadow, ambientShadow] {
            l.shadowPath = outline   // the rounded rect: no offscreen pass to find the shape
            let hole = CAShapeLayer()
            let p = CGMutablePath(); p.addRect(card.bounds.insetBy(dx: -60, dy: -60)); p.addPath(outline)
            hole.path = p; hole.fillRule = .evenOdd
            l.mask = hole
        }
        var y = h - ps.height - 6
        if !nameLabel.isHidden { y -= PosterLook.titleH; place(nameLabel, CGRect(x: 0, y: y, width: ps.width, height: PosterLook.titleH)) }
        if !year.isHidden { y -= PosterLook.yearH; place(year, CGRect(x: 0, y: y, width: ps.width, height: PosterLook.yearH)) }
        CATransaction.commit()
        placeBadges()
    }

    // MARK: Glass3D badges: baked into `decor`, clicked by hit-testing (no live views, no swap)

    /// The badge under `p` (cell view coordinates), at the current zoom
    func badge(at p: CGPoint) -> PosterBadgeHit? {
        guard item != nil else { return nil }
        return PosterBadgeHit.hit(p, poster: look.size, viewHeight: view.bounds.height, left: leftSize, right: rightSize,
                                  zoom: zoomNow)
    }

    /// The same calls as PosterFavBadge / PosterWatchBadge (grid posters have no children); the decor picture is
    /// drawn again with the new state
    func toggle(_ b: PosterBadgeHit) {
        guard let item, let emby else { return }
        switch b {
        case .fav:
            let fav = emby.isFav(item)
            Task { @MainActor [weak self] in await emby.setFavChecked(item.id, !fav, name: item.Name); self?.redrawSame(item) }
        case .watched:
            let played = emby.isPlayed(item)
            Task { @MainActor [weak self] in await emby.setItemPlayed(item, !played, name: item.Name); self?.redrawSame(item) }
        case .rating: return   // not a toggle (as PosterRatingBadge)
        }
        // The state flips at once (before the server answers): show it now
        Task { @MainActor [weak self] in await Task.yield(); self?.redrawSame(item) }
    }

    private func redrawSame(_ it: Item) {
        guard let item, item.id == it.id, let emby else { return }
        show(item, emby: emby, look: look, noHeart: noHeart, scale: lastScale)
    }

    /// Measured once per content (fittingSize of the very views baked into `decor`)
    private static var sizes: [String: CGSize] = [:]
    private func measureBadges(_ item: Item, emby: Emby) {
        let played = emby.isPlayed(item)
        let n = item.isSeries && !played ? (item.UserData?.UnplayedItemCount ?? 0) : 0
        let w = PosterBadges.watchedContent(played: played, unwatched: n, hover: false)?.text ?? ""
        let kl = "L|\(Trakt.shared.rating(item).map(String.init) ?? "-")", kr = "R|\(n > 0 ? w : "c")"
        func size<V: View>(_ k: String, _ v: V) -> CGSize {
            if let s = Self.sizes[k] { return s }
            let h = NSHostingView(rootView: AnyView(v.environmentObject(emby).environment(\.classicGlass, true).fixedSize()))
            let s = h.fittingSize
            Self.sizes[k] = s
            return s
        }
        leftSize = size(kl, PosterBadgesLeading(item: item, hover: false))
        rightSize = size(kr, PosterWatchBadge(item: item, hover: false))
    }

    /// Tooltips over the badges and the holes in the hover edge, after a layout, zoom or state change
    private func placeBadges() {
        guard item != nil else { edgeLit.mask = nil; view.removeAllToolTips(); return }
        let ps = look.size
        let (l, r) = PosterBadgeHit.cardRects(poster: ps, left: leftSize, right: rightSize)
        CATransaction.begin(); CATransaction.setDisableActions(true)
        litMask.frame = CGRect(origin: .zero, size: ps)
        let path = CGMutablePath()
        path.addRect(litMask.bounds.insetBy(dx: -2, dy: -2))
        for b in [l, r] where b.width > 0 {
            let o = b.insetBy(dx: -3, dy: -3)   // and their small shadow
            path.addRoundedRect(in: o, cornerWidth: o.height / 2, cornerHeight: o.height / 2)
        }
        litMask.path = path
        edgeLit.mask = litMask
        CATransaction.commit()
        view.removeAllToolTips()
        let z = zoomNow, h = view.bounds.height
        for b in [l, r] where b.width > 0 {
            view.addToolTip(PosterBadgeHit.toView(b, poster: ps, viewHeight: h, zoom: z), owner: self, userData: nil)
        }
    }

    @MainActor func show(_ item: Item, emby: Emby, look: PosterLook, noHeart: Bool, scale: CGFloat) {
        if look != self.look { self.look = look; view.needsLayout = true }
        self.item = item; self.emby = emby; self.noHeart = noHeart; self.lastScale = scale
        emby.ensureCollectionWatched(item)
        let played = emby.isPlayed(item)
        // The ♡ is a button, so it shows on Favorites too (click to remove)
        let fav = emby.isFav(item)
        let rating = Trakt.shared.rating(item)
        let pct = Int(emby.progressFraction(item) * 100)
        let progress = emby.showsResume(item) ? max(1, min(99, pct)) : 0   // the Resume button's rule (owner)
        let accent = UserDefaults.standard.string(forKey: "accent") ?? "red"
        let unwatched = item.isSeries && !played ? (item.UserData?.UnplayedItemCount ?? 0) : 0
        CATransaction.begin(); CATransaction.setDisableActions(true)
        poster.opacity = Float(WatchedDim.opacity(played: played))
        poster.cornerRadius = look.radius
        // The badges are always in this picture, at rest and on hover (no swap: the same pixels, zoomed)
        let key = PosterGridCell.decorKey(played: played, unwatched: unwatched, fav: fav,
                                          rating: rating, progress: progress, accent: accent,
                                          discs: CollectionDiscs.count(item, emby: emby))
        decor.contents = Raster.image(key, scale: scale, pad: 0) {
            PosterDecor(item: item, played: played, fav: fav, progress: progress, accent: Theme.accent(accent), look: look,
                        badges: true)
                .environmentObject(emby).environment(\.classicGlass, true)
        }
        let wasLiving = living
        living = PosterHoverStyle.current == .living
        for (l, lit) in [(edge, false), (edgeLit, true)] {
            if living {
                // Living card: the 1 pt specular rim, at rest and lit
                l.contents = Raster.image("gridLivingRim|\(look.radius)|\(lit)", scale: scale, pad: 0) {
                    LivingRim(radius: look.radius, lit: lit).frame(width: look.size.width, height: look.size.height)
                }
            } else {
                l.contents = Raster.image("gridEdge|true|\(lit)", scale: scale, pad: 0) {
                    Color.clear.frame(width: look.size.width, height: look.size.height).modifier(PosterDecor.Edge(look: look, lit: lit))
                }
            }
        }
        for l in [poster, decor, edge, edgeLit] { l.contentsScale = scale }
        veil.cornerRadius = look.radius
        if living {
            glow.shadowRadius = Glass3DTokens.LivingCard.glowRadius
            glow.shadowOpacity = Float(Glass3DTokens.LivingCard.glowOpacity)
            // The poster's own colour once sampled, the accent until then
            let known = LivingCardAccent.shared.cached(item.id).flatMap { $0 }
            glow.shadowColor = LivingCardMath.glow(sampled: known,
                                                   fallback: LivingCardMath.RGB(NSColor(Theme.accent(accent))) ?? LivingCardMath.RGB(r: 1, g: 1, b: 1)).nsColor.cgColor
        } else {
            glow.shadowRadius = 14
            glow.shadowOpacity = 0.45
            // Follows the Settings accent
            glow.shadowColor = NSColor(Theme.accent(accent)).cgColor
        }
        if wasLiving != living && !living { setDimmed(false, animated: false) }
        ambientShadow.opacity = PosterGridCell.ambientOpacity(living: living, hovered: hovered)
        CATransaction.commit()
        measureBadges(item, emby: emby)

        let d = UserDefaults.standard
        let showTitle = d.object(forKey: "posterShowTitle") as? Bool ?? true
        let showYear = d.object(forKey: "posterShowYear") as? Bool ?? true
        let showRatings = d.object(forKey: PosterCaption.ratingsKey) as? Bool ?? true
        let caption = PosterCaption.parts(item, showYear: showYear, showRatings: showRatings)
        let align: NSTextAlignment = (d.string(forKey: "posterLabelAlign") ?? "center") == "center" ? .center : .left
        CATransaction.begin(); CATransaction.setDisableActions(true)
        // Labels are drawn into pictures on another core (CATextLayer loses the chosen font)
        labelToken += 1
        let token = labelToken
        for (t, parts, font, color, h) in [(nameLabel, [PosterCaption.Part.text(item.Name)], look.titleFont, NSColor.white, PosterLook.titleH),
                                          (year, caption, look.yearFont,
                                           NSColor.white.withAlphaComponent(0.55), PosterLook.yearH)] {
            t.contentsScale = scale
            if let img = LabelPicture.cached(parts, font, align, scale) { t.contents = img; continue }
            t.contents = nil
            LabelPicture.draw(parts, font, color, align, CGSize(width: look.size.width, height: h), scale) { [weak self, weak t] img in
                guard let self, self.labelToken == token else { return }
                t?.contents = img
            }
        }
        nameLabel.isHidden = !showTitle; year.isHidden = !(showYear || showRatings)
        CATransaction.commit()
        view.needsLayout = true

        let u = emby.image(item.posterId, width: 360)
        guard u != url else { return }
        url = u; load?.cancel()
        guard let u else { setPicture(nil); return }
        if let img = ImageCache.shared.cached(u) { setPicture(img); return }
        setPicture(BlurHash.preview(for: u))
        load = Task { [weak self] in
            guard let img = await ImageCache.shared.image(u), !Task.isCancelled, let self, self.url == u else { return }
            self.setPicture(img, fade: true)
        }
    }

    /// Takes the grid's single shine layer: over the picture, under the badges and the edge; fades in.
    func attachShine(_ s: PosterShineLayer) {
        CATransaction.begin(); CATransaction.setDisableActions(true)
        card.insertSublayer(s, above: poster)
        s.frame = card.bounds
        s.cornerRadius = look.radius
        s.tint()
        s.place(Glass3DTokens.Shine.rest)
        CATransaction.commit()
        let f = CABasicAnimation(keyPath: "opacity")
        f.fromValue = NSNumber(value: 0); f.toValue = NSNumber(value: 1)
        f.duration = Glass3DTokens.Motion.duration(.fast, reduceMotion: PosterShineLayer.reduceMotion)
        s.add(f, forKey: "in")
    }

    /// Puts the shine under the pointer (`p` in this cell's view; the card may be zoomed about its centre).
    func placeShine(_ s: PosterShineLayer, at p: NSPoint) {
        guard s.superlayer === card else { return }
        let ps = look.size
        let q = CGPoint(x: p.x - (card.position.x - ps.width / 2), y: p.y - (card.position.y - ps.height / 2))
        CATransaction.begin(); CATransaction.setDisableActions(true)
        s.place(PosterShineMath.unit(cardPoint: q, size: ps, zoom: zoomNow,
                                     reduceMotion: PosterShineLayer.reduceMotion))
        CATransaction.commit()
    }

    /// The ambient shadow: always on in Standard; in Living card the hovered poster's colour glow replaces it.
    static func ambientOpacity(living: Bool, hovered: Bool) -> Float { living && hovered ? 0 : 1 }

    /// bounds and position, not frame: the label may be moved down (moveCaption)
    private func place(_ l: CALayer, _ r: CGRect) {
        l.bounds = CGRect(origin: .zero, size: r.size)
        l.position = CGPoint(x: r.midX, y: r.midY)
    }

    /// The title and the year / ratings line move down with the raised poster's lower edge, with its motion (`like`;
    /// nil: at once), so it never covers them (CaptionLift.swift).
    private func moveCaption(zoom: CGFloat, like: CABasicAnimation?) {
        let to = CATransform3DMakeTranslation(0, -CaptionLift.drop(height: look.size.height, zoom: zoom), 0)
        CATransaction.begin(); CATransaction.setDisableActions(true)
        for l in [nameLabel, year] {
            if let a = like?.copy() as? CABasicAnimation {
                a.fromValue = NSValue(caTransform3D: l.presentation()?.transform ?? l.transform)
                a.toValue = NSValue(caTransform3D: to)
                l.add(a, forKey: "drop")
            } else {
                l.removeAnimation(forKey: "drop")
            }
            l.transform = to
        }
        CATransaction.commit()
    }

    /// Zooms the poster in or out over 0.2 s; going the other way mid-way continues from where it is.
    func setHover(_ on: Bool, animated: Bool = true) {
        if !on { card.sublayers?.first { $0 is PosterShineLayer }?.removeFromSuperlayer() }   // a reused cell keeps no shine
        if on == hovered && animated { return }
        hovered = on
        view.layer?.zPosition = on ? 1 : 0   // over its neighbours while zoomed
        if living { setLivingHover(on, animated: animated); return }
        let zoom = on ? CATransform3DMakeScale(1.06, 1.06, 1) : CATransform3DIdentity
        let lit: Float = on ? 1 : 0
        if animated {
            let ease = CAMediaTimingFunction(name: .easeOut)
            let z = CABasicAnimation(keyPath: "transform")
            // As NSValue: a bare CATransform3D is ignored by Core Animation, and the zoom then jumped
            z.fromValue = NSValue(caTransform3D: card.presentation()?.transform ?? card.transform)
            z.toValue = NSValue(caTransform3D: zoom)
            let o = CABasicAnimation(keyPath: "opacity")
            o.fromValue = NSNumber(value: edgeLit.presentation()?.opacity ?? edgeLit.opacity); o.toValue = NSNumber(value: lit)
            for a in [z, o] { a.duration = 0.2; a.timingFunction = ease }
            let g = o.copy() as! CABasicAnimation
            g.fromValue = NSNumber(value: glow.presentation()?.opacity ?? glow.opacity)
            card.add(z, forKey: "zoom"); edgeLit.add(o, forKey: "lit"); glow.add(g, forKey: "lit")
            moveCaption(zoom: zoomNow, like: z)
        } else {
            card.removeAnimation(forKey: "zoom"); edgeLit.removeAnimation(forKey: "lit"); glow.removeAnimation(forKey: "lit")
            moveCaption(zoom: zoomNow, like: nil)
        }
        CATransaction.begin(); CATransaction.setDisableActions(true)
        card.transform = zoom; edgeLit.opacity = lit; glow.opacity = lit
        CATransaction.commit()
        placeBadges()
    }

    /// The hovered poster's zoom now (badge clicks, tooltips, the shine): Standard 1.06, Living card 1.08
    private var zoomNow: CGFloat {
        PosterHoverStyle.zoom(living ? .living : .standard, hover: hovered, reduceMotion: PosterShineLayer.reduceMotion)
    }

    /// Living card: rises to 1.08× on a spring (none with Reduce Motion), the rim brightens and the glow in the
    /// poster's own colour fades in. The badges stay in `decor` and zoom with it (no swap, nothing jumps).
    private func setLivingHover(_ on: Bool, animated: Bool) {
        let s = PosterHoverStyle.zoom(.living, hover: on, reduceMotion: PosterShineLayer.reduceMotion)
        let zoom = CATransform3DMakeScale(s, s, 1)
        let lit: Float = on ? 1 : 0
        if animated {
            let z = CASpringAnimation(keyPath: "transform")
            let k = LivingCardMath.spring(response: Glass3DTokens.Motion.livingCardResponse,
                                          damping: Glass3DTokens.Motion.livingCardDamping)
            z.mass = 1; z.stiffness = CGFloat(k.stiffness); z.damping = CGFloat(k.damping)
            z.fromValue = NSValue(caTransform3D: card.presentation()?.transform ?? card.transform)
            z.toValue = NSValue(caTransform3D: zoom)
            z.duration = z.settlingDuration
            let o = CABasicAnimation(keyPath: "opacity")
            o.fromValue = NSNumber(value: edgeLit.presentation()?.opacity ?? edgeLit.opacity); o.toValue = NSNumber(value: lit)
            o.duration = Glass3DTokens.Motion.duration(.standard)   // a fade, also with Reduce Motion
            o.timingFunction = CAMediaTimingFunction(name: .easeOut)
            let g = o.copy() as! CABasicAnimation
            g.fromValue = NSNumber(value: glow.presentation()?.opacity ?? glow.opacity)
            let a = o.copy() as! CABasicAnimation
            a.fromValue = NSNumber(value: ambientShadow.presentation()?.opacity ?? ambientShadow.opacity)
            a.toValue = NSNumber(value: PosterGridCell.ambientOpacity(living: true, hovered: on))
            card.add(z, forKey: "zoom"); edgeLit.add(o, forKey: "lit"); glow.add(g, forKey: "lit")
            moveCaption(zoom: s, like: z)
            ambientShadow.add(a, forKey: "lit")
        } else {
            card.removeAnimation(forKey: "zoom"); edgeLit.removeAnimation(forKey: "lit"); glow.removeAnimation(forKey: "lit")
            moveCaption(zoom: s, like: nil)
            ambientShadow.removeAnimation(forKey: "lit")
        }
        CATransaction.begin(); CATransaction.setDisableActions(true)
        card.transform = zoom; edgeLit.opacity = lit; glow.opacity = lit
        ambientShadow.opacity = PosterGridCell.ambientOpacity(living: true, hovered: on)
        CATransaction.commit()
        placeBadges()
        guard on, let item else { return }
        // The glow's colour: sampled once per item off the main thread, then kept
        let id = item.id
        if LivingCardAccent.shared.cached(id) != nil { return }
        let u = url
        Task { @MainActor [weak self] in
            guard let rgb = await LivingCardAccent.shared.accent(id: id, url: u),
                  let self, self.living, self.item?.id == id else { return }
            let c = LivingCardMath.saturated(rgb).nsColor.cgColor
            let a = CABasicAnimation(keyPath: "shadowColor")
            a.fromValue = self.glow.shadowColor; a.toValue = c
            a.duration = Glass3DTokens.Motion.duration(.standard)
            self.glow.add(a, forKey: "colour")
            CATransaction.begin(); CATransaction.setDisableActions(true)
            self.glow.shadowColor = c
            CATransaction.commit()
        }
    }

    /// Living card: steps back (a little dimmer and greyer) while another poster of the grid is hovered.
    func setDimmed(_ on: Bool, animated: Bool = true) {
        guard on != dimmed || !animated else { return }
        dimmed = on
        guard let layer = view.layer else { return }
        let lc = Glass3DTokens.LivingCard.self
        let alpha = Float(on ? lc.dim : 1), grey = Float(on ? 1 - lc.dimSaturation : 0)
        if animated {
            for (l, to) in [(layer, alpha), (veil, grey)] {
                let a = CABasicAnimation(keyPath: "opacity")
                a.fromValue = NSNumber(value: l.presentation()?.opacity ?? l.opacity); a.toValue = NSNumber(value: to)
                a.duration = Glass3DTokens.Motion.duration(.standard)
                a.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                l.add(a, forKey: "dim")
            }
        } else {
            layer.removeAnimation(forKey: "dim"); veil.removeAnimation(forKey: "dim")
        }
        CATransaction.begin(); CATransaction.setDisableActions(true)
        layer.opacity = alpha; veil.opacity = grey
        CATransaction.commit()
    }

    /// The decor picture's cache key: nothing about the hover in it (the badges never change on hover)
    static func decorKey(played: Bool, unwatched: Int, fav: Bool, rating: Int?, progress: Int,
                         accent: String, discs: Int = 0) -> String {
        "gridDecor|true|\(played)|\(unwatched)|\(fav)|\(rating ?? 0)|\(progress)|\(accent)|true" + (discs > 0 ? "|d\(discs)" : "")
    }

    /// A picture arriving later fades in (the layer's own implicit animation) and goes to the screen with the
    /// next frame, together with the others that arrived meanwhile: an explicit commit here sent each one
    /// to the window server on its own and made the main thread wait for it.
    private func setPicture(_ img: NSImage?, fade: Bool = false) {
        let cg = img?.cgImage(forProposedRect: nil, context: nil, hints: nil)
        if fade { poster.contents = cg; return }
        CATransaction.begin(); CATransaction.setDisableActions(true)
        poster.contents = cg
        CATransaction.commit()
    }
}

/// A poster's title or year drawn into a picture on a background queue, kept for when it scrolls by again.
enum LabelPicture {
    /// Bounded by bytes: one title per poster of a 1,000+ item library would otherwise stay until memory pressure
    // nonisolated(unsafe): immutable, and NSCache is thread-safe (it just isn't marked Sendable)
    nonisolated(unsafe) private static let cache: NSCache<NSString, CGImage> = {
        let c = NSCache<NSString, CGImage>(); c.totalCostLimit = 48 * 1024 * 1024; return c
    }()
    private static let queue = DispatchQueue(label: "cove.labels", qos: .userInitiated, attributes: .concurrent)

    private static func key(_ parts: [PosterCaption.Part], _ font: NSFont, _ align: NSTextAlignment, _ scale: CGFloat) -> NSString {
        "\(PosterCaption.plain(parts))|\(font.fontName)|\(font.pointSize)|\(align.rawValue)|\(scale)" as NSString
    }

    static func cached(_ parts: [PosterCaption.Part], _ font: NSFont, _ align: NSTextAlignment, _ scale: CGFloat) -> CGImage? {
        cache.object(forKey: key(parts, font, align, scale))
    }

    static func draw(_ parts: [PosterCaption.Part], _ font: NSFont, _ color: NSColor, _ align: NSTextAlignment, _ size: CGSize,
                     _ scale: CGFloat, done: @escaping @MainActor (CGImage?) -> Void) {
        let k = key(parts, font, align, scale)
        let bold = ClassicFont.nsFont(font.pointSize, .bold)
        queue.async {
            let w = Int(size.width * scale), h = Int(size.height * scale)
            guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return }
            ctx.scaleBy(x: scale, y: scale)
            let p = NSMutableParagraphStyle()
            p.alignment = align; p.lineBreakMode = .byTruncatingTail
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
            let line = NSMutableAttributedString()
            for part in parts {
                switch part {
                case .text(let s):
                    line.append(NSAttributedString(string: s, attributes: [.font: font, .foregroundColor: color, .paragraphStyle: p]))
                case .source(let s):
                    let tint = NSColor(s == .imdb ? Glass3DTokens.DetailText.imdb : Glass3DTokens.DetailText.tmdb)
                    line.append(NSAttributedString(string: s.title, attributes: [.font: bold, .foregroundColor: tint, .paragraphStyle: p]))
                }
            }
            line.draw(with: CGRect(origin: .zero, size: size), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
            NSGraphicsContext.restoreGraphicsState()
            let img = ctx.makeImage()
            if let img { cache.setObject(img, forKey: k, cost: img.bytesPerRow * img.height) }
            DispatchQueue.main.async { MainActor.assumeIsolated { done(img) } }
        }
    }
}

/// Everything drawn over the poster picture, without the picture or the edge: watched badge, heart, your rating and
/// progress bar. Drawn once per look and shared by every poster.
struct PosterDecor: View {
    let item: Item
    let played: Bool
    let fav: Bool
    let progress: Int
    let accent: Color
    let look: PosterLook
    /// Glass3D: off while hovered (the live badge buttons sit there instead)
    var badges = true
    var body: some View {
        let s = look.size
        // v1.18.4: the dark glass badges (the same views as the live buttons, drawn at rest)
        Color.clear.frame(width: s.width, height: s.height)
            .overlay { if badges { PosterBadgesOverlay(item: item, hover: false) } }
            // the Resume ring (owner: no bottom progress lines)
            .overlay { if progress > 0 { ResumeRingMark(fraction: Double(progress) / 100) } }
            .tint(accent)
    }

    /// The edge, at rest or lit: the light glass edge
    struct Edge: ViewModifier {
        let look: PosterLook
        let lit: Bool
        func body(content: Content) -> some View {
            content.modifier(ClassicLightCard(radius: look.radius, hover: lit, size: look.size, glow: false))
        }
    }
}

/// Set by the AppKit grid on its header: opens any page (see PageLink).
private struct PagePushKey: EnvironmentKey { static var defaultValue: ((any Hashable) -> Void)? { nil } }
extension EnvironmentValues {
    var pagePush: ((any Hashable) -> Void)? {
        get { self[PagePushKey.self] }
        set { self[PagePushKey.self] = newValue }
    }
}

/// A NavigationLink that also works in the AppKit grid's header, through `pagePush`.
struct PageLink<V: Hashable, Label: View>: View {
    let value: V
    @ViewBuilder let label: () -> Label
    @Environment(\.pagePush) private var push
    var body: some View {
        if let push { Button { push(value) } label: { label() } }
        else { NavigationLink(value: value) { label() } }
    }
}

extension PosterGridCell: NSViewToolTipOwner {
    func view(_ view: NSView, stringForToolTip tag: NSView.ToolTipTag, point: NSPoint,
              userData data: UnsafeMutableRawPointer?) -> String {
        guard let item, let emby, let b = badge(at: point) else { return "" }
        switch b {
        case .fav: return PosterBadges.favTip(emby.isFav(item))
        case .rating: return Trakt.shared.rating(item).map { "Your rating: \($0)/10" } ?? ""
        case .watched:
            let played = emby.isPlayed(item)
            let n = item.isSeries && !played ? (item.UserData?.UnplayedItemCount ?? 0) : 0
            return PosterBadges.watchedHelp(item, played: played, unwatched: n, emby: emby)
        }
    }
}

/// Glass3D grid posters: where the badges baked into the decor picture are, for clicks and tooltips. The card is
/// drawn at the top of the cell (origin bottom-left) and zooms about its centre on hover.
enum PosterBadgeHit: Equatable {
    case fav, rating, watched
    static let zoom: CGFloat = 1.06

    /// In card coordinates: the top-left group (♡ then ★) and the top-right ✓, `PosterBadges.inset` in
    static func cardRects(poster: CGSize, left: CGSize, right: CGSize) -> (left: CGRect, right: CGRect) {
        let i = PosterBadges.inset
        return (CGRect(x: i, y: poster.height - i - left.height, width: left.width, height: left.height),
                CGRect(x: poster.width - i - right.width, y: poster.height - i - right.height, width: right.width, height: right.height))
    }

    /// A card rect in the cell view, with the card zoomed by `zoom` about its centre
    static func toView(_ r: CGRect, poster: CGSize, viewHeight: CGFloat, zoom z: CGFloat) -> CGRect {
        let c = CGPoint(x: poster.width / 2, y: viewHeight - poster.height / 2)
        return CGRect(x: c.x + (r.minX - poster.width / 2) * z, y: c.y + (r.minY - poster.height / 2) * z,
                      width: r.width * z, height: r.height * z)
    }

    static func hit(_ p: CGPoint, poster: CGSize, viewHeight: CGFloat, left: CGSize, right: CGSize, zoom: CGFloat) -> PosterBadgeHit? {
        let (l, r) = cardRects(poster: poster, left: left, right: right)
        let rv = toView(r, poster: poster, viewHeight: viewHeight, zoom: zoom)
        if right.width > 0, rv.contains(p) { return .watched }
        let lv = toView(l, poster: poster, viewHeight: viewHeight, zoom: zoom)
        if left.width > 0, lv.contains(p) { return p.x < lv.minX + PosterBadges.size * zoom ? .fav : .rating }
        return nil
    }
}
