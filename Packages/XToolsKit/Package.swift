// swift-tools-version:5.9
import PackageDescription

// XToolsKit: the shared look of the XTools apps (Spazju, Direttur, Folja).
// Tokens live in tokens/tokens.json; run scripts/generate.py after editing them.
let package = Package(
    name: "XToolsKit",
    platforms: [.macOS(.v13)],
    products: [
        .library(name: "XToolsKit", targets: ["XToolsKit"]),
    ],
    targets: [
        .target(name: "XToolsKit", path: "Sources/XToolsKit"),
        .testTarget(name: "XToolsKitTests", dependencies: ["XToolsKit"], path: "Tests/XToolsKitTests"),
    ]
)
