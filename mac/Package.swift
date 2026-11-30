// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "WmuxRemote",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "WmuxCore", targets: ["WmuxCore"]),
        .executable(name: "WmuxSelfTest", targets: ["WmuxSelfTest"]),
        .executable(name: "WmuxRemote", targets: ["WmuxRemote"]),
    ],
    targets: [
        .target(name: "WmuxCore", path: "Sources/WmuxCore"),
        .executableTarget(
            name: "WmuxSelfTest",
            dependencies: ["WmuxCore"],
            path: "Sources/WmuxSelfTest"
        ),
        .executableTarget(
            name: "WmuxRemote",
            dependencies: ["WmuxCore"],
            path: "Sources/WmuxRemote",
            resources: [.copy("Resources/terminal"), .copy("Resources/icons")]
        ),
    ],
    swiftLanguageVersions: [.v5]
)
