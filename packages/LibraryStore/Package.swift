// swift-tools-version: 6.2
import PackageDescription
let package = Package(name: "LibraryStore", platforms: [.iOS("27.0"), .macOS("27.0")], products: [.library(name: "LibraryStore", targets: ["LibraryStore"])], dependencies: [.package(path: "../RevAMPedDomain"), .package(path: "../PlexKit")], targets: [.target(name: "LibraryStore", dependencies: ["RevAMPedDomain", "PlexKit"]), .testTarget(name: "LibraryStoreTests", dependencies: ["LibraryStore", "PlexKit"])], swiftLanguageModes: [.v6])
