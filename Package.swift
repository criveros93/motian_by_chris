// swift-tools-version: 6.2
import PackageDescription

let swift5: [SwiftSetting] = [.swiftLanguageMode(.v5)]

let package = Package(
    name: "Motian",
    platforms: [.macOS(.v26)],
    targets: [
        .target(name: "MotianCore", swiftSettings: swift5),
        .executableTarget(name: "MotianApp", dependencies: ["MotianCore"], swiftSettings: swift5),
        .executableTarget(name: "MotianCLI", dependencies: ["MotianCore"], swiftSettings: swift5),
        .testTarget(name: "MotianCoreTests", dependencies: ["MotianCore"], swiftSettings: swift5),
        .testTarget(name: "MotianAppTests", dependencies: ["MotianApp", "MotianCore"], swiftSettings: swift5),
    ]
)
