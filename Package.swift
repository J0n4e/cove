// swift-tools-version:5.9
import PackageDescription
let package = Package(
    name: "Cove",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(name: "Cove", path: "Sources", resources: [.copy("Resources/AppIcon.png"), .copy("Resources/AppIconClassic.png"),
                                                                         .copy("Resources/ro_diacritics.bin"), .copy("Resources/ro_plain_words.txt")],
                          // First step to Swift 6: Sendable/isolation problems show as warnings (audit D3)
                          swiftSettings: [.enableExperimentalFeature("StrictConcurrency=targeted")]),
        .testTarget(name: "CoveTests", dependencies: ["Cove"], path: "Tests",
                    swiftSettings: [.enableExperimentalFeature("StrictConcurrency=targeted")]),
    ]
)
