// swift-tools-version: 6.2
import PackageDescription
let package = Package(name: "PlaybackKit", platforms: [.iOS("27.0"), .macOS("27.0")], products: [.library(name: "PlaybackKit", targets: ["PlaybackKit"])], dependencies: [.package(path: "../RevAMPedDomain")], targets: [
    .target(name: "AudioDSP", publicHeadersPath: "include", linkerSettings: [.linkedFramework("MediaToolbox"), .linkedFramework("CoreMedia"), .linkedFramework("AudioToolbox")]),
    .target(name: "PlaybackKit", dependencies: ["RevAMPedDomain", "AudioDSP"]),
    .testTarget(name: "PlaybackKitTests", dependencies: ["PlaybackKit", "AudioDSP"])
], swiftLanguageModes: [.v6])
