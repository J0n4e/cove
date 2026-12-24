import AVFoundation
import XCTest
@testable import Cove

// While a jump opens the stream again: the still in place of the old player, and what a group's move does to the
// loading. Also where tooltips in popovers and the Watch together panel go.
final class HeldPictureTests: XCTestCase {
    private func source(_ f: String) throws -> String {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        return try String(contentsOf: root.appendingPathComponent(f), encoding: .utf8)
    }

    // MARK: The still

    func testTheStillIsShownAtOnce() throws {
        var b: CVPixelBuffer?
        XCTAssertEqual(CVPixelBufferCreate(kCFAllocatorDefault, 64, 36, kCVPixelFormatType_32BGRA, nil, &b), kCVReturnSuccess)
        let s = try XCTUnwrap(HeldPicture.sample(try XCTUnwrap(b)))
        let f = try XCTUnwrap(CMSampleBufferGetFormatDescription(s))
        XCTAssertEqual(CMVideoFormatDescriptionGetDimensions(f).width, 64)
        let list = CMSampleBufferGetSampleAttachmentsArray(s, createIfNecessary: false) as? [[String: Any]]
        XCTAssertEqual(list?.first?[kCMSampleAttachmentKey_DisplayImmediately as String] as? Bool, true)
    }

    /// The old player made the server prepare the old stream again next to the new one: nothing keeps it
    func testTheOldPlayerIsNotKept() throws {
        let p = try source("Sources/PlayerModel.swift")
        XCTAssertFalse(p.contains("heldPlayer"))
        XCTAssertTrue(p.contains("releaseAirPlayPlayer(p, why: \"player stopped\")"))
        XCTAssertTrue(try source("Sources/Classic/ClassicPlayer.swift").contains("HeldPictureView(picture: h)"))
    }

    func testAFailureDuringAJumpIsAnotherJump() {
        XCTAssertTrue(PlayerModel.retryAsJump(airPlay: false, ready: true, jumping: false))
        XCTAssertTrue(PlayerModel.retryAsJump(airPlay: false, ready: false, jumping: true))
        XCTAssertFalse(PlayerModel.retryAsJump(airPlay: false, ready: false, jumping: false))
        XCTAssertFalse(PlayerModel.retryAsJump(airPlay: true, ready: true, jumping: true))
    }

    // MARK: The group moves while the stream opens

    func testAPauseALittleFurtherOnKeepsTheLoading() {
        // Owner's log: opening at 5103.34 s, the group paused at 5125.58 s
        XCTAssertTrue(PlayerModel.keepsOpening(at: 5103.34, target: 5125.58))
        XCTAssertTrue(PlayerModel.keepsOpening(at: 5103.34, target: 5103.0))
        XCTAssertFalse(PlayerModel.keepsOpening(at: 5103.34, target: 5095), "before the stream's start")
        XCTAssertFalse(PlayerModel.keepsOpening(at: 5103.34, target: 5170), "too far ahead")
    }

    func testACopiedStreamIsOnlySoughtWhereItIsLoaded() {
        func step(_ t: Double, copied: Bool = true, loaded: [ClosedRange<Double>], waited: Double = 0) -> PlayerModel.SettleStep {
            PlayerModel.settleStep(openedAt: 100, target: t, copied: copied, loaded: loaded, waited: waited)
        }
        XCTAssertEqual(step(100.3, loaded: []), .there)
        XCTAssertEqual(step(120, loaded: [99...110]), .wait)
        XCTAssertEqual(step(120, loaded: [99...121]), .seek)
        XCTAssertEqual(step(120, loaded: [99...110], waited: PlayerModel.settleWait), .reopen)
        XCTAssertEqual(step(120, copied: false, loaded: []), .seek)
    }

    func testAStreamMayOpenAsLongAsTheGroupWaits() {
        XCTAssertEqual(PlayerModel.openLimit(group: true), SyncPlayGroup.seekTimeout)
        XCTAssertEqual(PlayerModel.openLimit(group: false), 60)
    }

    // MARK: Nothing left to play

    func testAnEmptyBufferIsNoticedWithoutFlapping() {
        func dry(_ was: Bool, _ ahead: Double, playing: Bool = true, remaining: Double = 3000, heavy: Bool = true) -> Bool {
            PlayerModel.ranDry(was: was, playing: playing, ahead: ahead, remaining: remaining, heavy: heavy)
        }
        XCTAssertFalse(dry(false, 1)); XCTAssertTrue(dry(false, 0))
        XCTAssertFalse(dry(false, 0, playing: false), "paused")
        XCTAssertTrue(dry(true, 3)); XCTAssertTrue(dry(true, 3, playing: false)); XCTAssertFalse(dry(true, 8))
        XCTAssertFalse(dry(true, 2, heavy: false))
        XCTAssertFalse(dry(false, 0, remaining: 2), "the end of the film")
        XCTAssertFalse(dry(true, 4, remaining: 5), "all that is left is loaded")
    }

    // MARK: Tooltips in popovers

    func testATipWithoutRoomInAPopoverIsNotShown() {
        let box = CGSize(width: 300, height: 200)
        let button = CGRect(x: 16, y: 80, width: 150, height: 34)
        XCTAssertTrue(TipPlacement.fits(anchor: button, bubble: CGSize(width: 240, height: 28), container: box))
        XCTAssertFalse(TipPlacement.fits(anchor: button, bubble: CGSize(width: 290, height: 28), container: box), "too wide")
        XCTAssertFalse(TipPlacement.fits(anchor: CGRect(x: 0, y: 10, width: 60, height: 40), bubble: CGSize(width: 90, height: 28),
                                         container: CGSize(width: 200, height: 60)), "neither above nor below")
    }

    func testEveryPopoverHasItsOwnTips() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Sources")
        let files = try XCTUnwrap(FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil))
        var popovers = 0
        for case let u as URL in files where u.pathExtension == "swift" {
            // (comments may mention both)
            let code = try String(contentsOf: u, encoding: .utf8).components(separatedBy: "\n")
                .filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }.joined(separator: "\n")
            let n = code.components(separatedBy: ".popover(").count - 1
            popovers += n
            XCTAssertEqual(code.components(separatedBy: ".popoverTips()").count - 1, n,
                           "\(u.lastPathComponent): the content of .popover( needs .popoverTips()")
        }
        XCTAssertGreaterThan(popovers, 0)
    }

    // MARK: The Watch together panel above its button

    func testThePanelStaysInsideTheWindow() {
        XCTAssertEqual(PanelPlacement.x(buttonMinX: 500, panel: 320, container: 1200, edge: 16), 500)
        XCTAssertEqual(PanelPlacement.x(buttonMinX: 1100, panel: 320, container: 1200, edge: 16), 864)
        XCTAssertEqual(PanelPlacement.x(buttonMinX: 2, panel: 320, container: 1200, edge: 16), 16)
        XCTAssertEqual(PanelPlacement.x(buttonMinX: 100, panel: 320, container: 300, edge: 16), 16)
        XCTAssertLessThan(PanelPlacement.bottom(buttonMinY: 700), 700)
        let room = PanelPlacement.room(buttonMinY: 700)
        XCTAssertEqual(PanelPlacement.bottom(buttonMinY: 700) - room, PanelPlacement.topStrip)
        XCTAssertEqual(PanelPlacement.room(buttonMinY: 100), PanelPlacement.minHeight)
    }
}
