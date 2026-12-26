// swift-tools-version: 6.2
import PackageDescription
let package = Package(name: "ArtworkKit", platforms: [.iOS("27.0"), .macOS("27.0")], products: [.library(name: "ArtworkKit", targets: ["ArtworkKit"])], dependencies: [.package(path: "../RevAMPedDomain")], targets: [.target(name: "ArtworkKit", dependencies: ["RevAMPedDomain"]), .testTarget(name: "ArtworkKitTests", dependencies: ["ArtworkKit"])], swiftLanguageModes: [.v6])
