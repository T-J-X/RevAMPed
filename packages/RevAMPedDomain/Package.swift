// swift-tools-version: 6.2
import PackageDescription
let package = Package(name: "RevAMPedDomain", platforms: [.iOS("27.0"), .macOS("27.0")], products: [.library(name: "RevAMPedDomain", targets: ["RevAMPedDomain"])], targets: [.target(name: "RevAMPedDomain"), .testTarget(name: "RevAMPedDomainTests", dependencies: ["RevAMPedDomain"])], swiftLanguageModes: [.v6])
