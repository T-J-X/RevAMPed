// swift-tools-version: 6.2
import PackageDescription
let package = Package(name: "DesignSystem", platforms: [.iOS("27.0"), .macOS("27.0")], products: [.library(name: "DesignSystem", targets: ["DesignSystem"])], dependencies: [.package(path: "../RevAMPedDomain")], targets: [.target(name: "DesignSystem", dependencies: ["RevAMPedDomain"], resources: [.process("Resources")]), .testTarget(name: "DesignSystemTests", dependencies: ["DesignSystem"])], swiftLanguageModes: [.v6])
