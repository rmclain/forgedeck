// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "ForgeDeck",
    platforms: [.macOS(.v26)],
    targets: [
        // Rules and data logic with no SwiftUI, so tests run without the app.
        .target(name: "ForgeDeckKit"),
        .executableTarget(
            name: "ForgeDeck",
            dependencies: ["ForgeDeckKit"],
            // App code runs on the main thread unless you say otherwise.
            swiftSettings: [.defaultIsolation(MainActor.self)]
        ),
        .testTarget(name: "ForgeDeckKitTests", dependencies: ["ForgeDeckKit"]),
    ]
)
