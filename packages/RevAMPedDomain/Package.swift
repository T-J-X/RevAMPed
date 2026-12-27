// swift-tools-version: 6.2
import PackageDescription

// Apple keeps the original system CryptoKit path with no network dependencies.
// Linux uses Apple's open-source implementation of the same digest operations.
var requirements: [Package.Dependency] = []
var domain: [Target.Dependency] = ["PrismCore"]
#if os(Linux)
requirements.append(.package(url: "https://github.com/apple/swift-crypto.git", exact: "4.5.2"))
domain.append(.product(name: "Crypto", package: "swift-crypto"))
#endif

let package = Package(
    name: "RevAMPedDomain",
    platforms: [.iOS("27.0"), .macOS("27.0")],
    products: [.library(name: "RevAMPedDomain", targets: ["RevAMPedDomain"])],
    dependencies: requirements,
    targets: [
        .target(name: "PrismCore"),
        .target(name: "RevAMPedDomain", dependencies: domain),
        .testTarget(name: "RevAMPedDomainTests", dependencies: ["RevAMPedDomain", "PrismCore"])
    ],
    swiftLanguageModes: [.v6]
)
