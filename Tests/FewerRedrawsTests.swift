import XCTest
import Combine
@testable import Cove

/// Fewer app-wide redraws: toasts and open-page requests live outside Emby, hover lives in the poster card's
/// child, CachedImage decodes blurhash previews off the main thread, spinners pause while no window is visible.
final class FewerRedrawsTests: XCTestCase {
    private func source(_ f: String) throws -> String {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        return try String(contentsOf: root.appendingPathComponent(f), encoding: .utf8)
    }

    // MARK: Toast / open requests moved out of Emby

    @MainActor func testToastForwardsToToastCenter() {
        let e = Emby()
        XCTAssertNil(e.toast)
        e.toast = Emby.Toast(text: "Hi", icon: "bell")
        XCTAssertEqual(e.toasts.toast?.text, "Hi")
        e.toasts.toast = nil
        XCTAssertNil(e.toast)
    }

    @MainActor func testOpenRequestForwardsToNavRequests() {
        let e = Emby()
        e.openSeason = 3
        XCTAssertEqual(e.nav.openSeason, 3)
        e.nav.openSeason = nil
        XCTAssertNil(e.openSeason)
        XCTAssertNil(e.openRequest)
    }

    @MainActor func testToastDoesNotPublishOnEmby() {
        let e = Emby()
        var fired = 0
        let c = e.objectWillChange.sink { fired += 1 }
        e.toast = Emby.Toast(text: "x", icon: "bell")
        e.toast = nil
        e.openSeason = 2
        XCTAssertEqual(fired, 0)
        c.cancel()
    }

    func testEmbyNoLongerPublishesToastOrOpenRequest() throws {
        let s = try source("Sources/Emby.swift").components(separatedBy: "final class Emby: ObservableObject {")[1]
        XCTAssertFalse(s.contains("@Published var toast"))
        XCTAssertFalse(s.contains("@Published var openRequest"))
        XCTAssertFalse(s.contains("@Published var openSeason"))
    }

    func testToastOverlayObservesOnlyToastCenter() throws {
        let s = try source("Sources/Shared/MainKeys.swift")
        XCTAssertTrue(s.contains("ToastOverlayContent(center: emby.toasts"))
        XCTAssertTrue(s.contains("@ObservedObject var center: ToastCenter"))
        XCTAssertFalse(s.contains("if let t = emby.toast"))
    }

    func testRootRoutesOpenRequestsViaNavRequests() throws {
        let s = try source("Sources/Classic/ClassicRoot.swift")
        XCTAssertTrue(s.contains(".modifier(OpenRequestRoute(requests: emby.nav, path: $path))"))
        XCTAssertFalse(s.contains("onChange(of: emby.openRequest)"))
    }

    // MARK: Poster card hover

    func testPosterCardHoverLivesInChild() throws {
        let s = try source("Sources/Classic/ClassicComponents.swift")
        let card = s.components(separatedBy: "struct ClassicPosterCard: View {")[1]
            .components(separatedBy: "struct ClassicPosterCardFace")[0]
        XCTAssertFalse(card.contains("@State private var hover"))
        XCTAssertFalse(card.contains("hover: hover"))
        let face = s.components(separatedBy: "struct ClassicPosterCardFace: View {")[1]
        XCTAssertTrue(face.contains("@State private var hover = false"))
        XCTAssertFalse(face.contains("EnvironmentObject var emby"))
    }

    // MARK: Spinner

    func testSpinnerPausesWhenHidden() throws {
        let s = try source("Sources/Shared/Components.swift")
        XCTAssertTrue(s.contains("TimelineView(.animation(minimumInterval: nil, paused: !visibility.visible))"))
    }

    // MARK: BlurHash helpers

    func testBlurHashKey() {
        XCTAssertEqual(BlurHash.key(for: URL(string: "https://s/Items/abc/Images/Primary?maxWidth=360")!), "abc|Primary")
        XCTAssertEqual(BlurHash.key(for: URL(string: "https://s/emby/Items/abc/Images/Backdrop/0")!), "abc|Backdrop")
        XCTAssertNil(BlurHash.key(for: URL(string: "https://s/Items/abc/Images/Logo")!))
        XCTAssertNil(BlurHash.key(for: URL(string: "https://s/Users/abc")!))
    }

    func testCachedPreviewNeverDecodes() {
        let u = URL(string: "https://s/Items/fr-test-1/Images/Primary")!
        BlurHash.remember("fr-test-1", "Primary", "LEHV6nWB2yk8pyo0adR*.7kCMdnj")
        BlurHash.cache.removeAllObjects()
        XCTAssertNil(BlurHash.cachedPreview(for: u))
        XCTAssertNotNil(BlurHash.preview(for: u))
        XCTAssertNotNil(BlurHash.cachedPreview(for: u))
    }

    func testCachedImageDecodesOffMain() throws {
        let s = try source("Sources/ImageCache.swift")
        XCTAssertTrue(s.contains("Task.detached(priority: .userInitiated) { BlurHash.preview(for: url) }"))
    }
}
