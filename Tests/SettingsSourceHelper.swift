import Foundation

/// Settings' source text for the tests that read it: Sources/Settings.swift (window, building blocks) plus every
/// tab file in Sources/Settings/, joined.
enum SettingsSource {
    static func all() throws -> String {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        var text = try String(contentsOf: root.appendingPathComponent("Sources/Settings.swift"), encoding: .utf8)
        let dir = root.appendingPathComponent("Sources/Settings")
        for f in try FileManager.default.contentsOfDirectory(atPath: dir.path).sorted() where f.hasSuffix(".swift") {
            text += "\n" + (try String(contentsOf: dir.appendingPathComponent(f), encoding: .utf8))
        }
        return text
    }
}
