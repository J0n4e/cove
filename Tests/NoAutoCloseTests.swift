import XCTest

/// Owner: side windows never close by themselves — only ✕, Esc or ⌘W.
final class NoAutoCloseTests: XCTestCase {
    private let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()

    func testNoAutoCloseLogicLeft() throws {
        let base = root.appendingPathComponent("Sources")
        let e = FileManager.default.enumerator(at: base, includingPropertiesForKeys: nil)
        while let u = e?.nextObject() as? URL {
            guard u.pathExtension == "swift" else { continue }
            let t = try String(contentsOf: u, encoding: .utf8)
            for bad in ["AutoCloseMonitor", "shouldClose(", "AutoClose:", "didResignActiveNotification", "override func resignKey"] {
                XCTAssertFalse(t.contains(bad), "\(u.lastPathComponent): \(bad)")
            }
        }
    }

    func testPanelWindowClosesOnEscAndCommandW() throws {
        let t = try String(contentsOf: root.appendingPathComponent("Sources/AboutWindow.swift"), encoding: .utf8)
        XCTAssertTrue(t.contains("override func cancelOperation(_ sender: Any?) { performClose(sender) }"))
        XCTAssertTrue(t.contains("charactersIgnoringModifiers?.lowercased() == \"w\""))
    }

    func testReopeningBringsTheWindowToTheFront() throws {
        let t = try String(contentsOf: root.appendingPathComponent("Sources/UpdateWindow.swift"), encoding: .utf8)
        XCTAssertFalse(t.contains("windows[id]?.close()\n        let accent"), "reopen must not close and recreate")
        XCTAssertTrue(t.contains("if let w = windows[id], w.isVisible"))
    }
}
