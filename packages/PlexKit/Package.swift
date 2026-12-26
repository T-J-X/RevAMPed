// swift-tools-version: 6.2
import PackageDescription
let package = Package(name: "PlexKit", platforms: [.iOS("27.0"), .macOS("27.0")], products: [.library(name: "PlexKit", targets: ["PlexKit"])], dependencies: [.package(path: "../RevAMPedDomain")], targets: [.target(name: "PlexKit", dependencies: ["RevAMPedDomain"]), .testTarget(name: "PlexKitTests", dependencies: ["PlexKit"])], swiftLanguageModes: [.v6])
