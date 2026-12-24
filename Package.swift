// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "Zaber",
    defaultLocalization: "en",
    platforms: [.macOS(.v15)],
    targets: [
        .target(name: "ZaberCore"),
        .executableTarget(
            name: "Zaber",
            dependencies: ["ZaberCore"],
            swiftSettings: [.defaultIsolation(MainActor.self)]
        ),
        .testTarget(name: "ZaberCoreTests", dependencies: ["ZaberCore"]),
        .testTarget(
            name: "ZaberTests",
            dependencies: ["Zaber", "ZaberCore"],
            swiftSettings: [.defaultIsolation(MainActor.self)]
        ),
    ],
    swiftLanguageModes: [.v6]
)
