// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "CueDesk",
    platforms: [.macOS("14.2")],
    products: [.executable(name: "CueDesk", targets: ["CueDesk"])],
    targets: [
        .executableTarget(name: "CueDesk"),
        .testTarget(name: "CueDeskTests", dependencies: ["CueDesk"])
    ]
)
