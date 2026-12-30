// swift-tools-version: 6.2
// Cloud qualification only. The native applications still build via their
// Xcode project and platform packages. This manifest compiles the listed
// production files in place, keeping unavailable Apple adapters out of scope.
import Foundation
import PackageDescription

let rootURL = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
let domain: Target.Dependency = .product(name: "RevAMPedDomain", package: "RevAMPedDomain")
let crypto: Target.Dependency = .product(name: "Crypto", package: "swift-crypto")
func files(_ names: String) -> [String] {
    names.split(whereSeparator: { $0.isWhitespace }).map { String($0) + ".swift" }
}
func selection(_ name: String, _ directory: String, _ sources: [String],
               _ dependencies: [Target.Dependency], tests: Bool = false) -> Target {
    let location = rootURL.appendingPathComponent(directory)
    let excluded = (FileManager.default.enumerator(atPath: location.path)?.allObjects as? [String] ?? [])
        .filter { relative in
            !sources.contains(relative) && !sources.contains { $0.hasPrefix(relative + "/") }
                && !relative.contains("/.") && relative.hasSuffix(".swift")
        }
    var omissions = excluded
    if name == "DesignSystem" { omissions.append("Resources") }
    if name == "WindowRouting" { omissions.append("Tests") }
    if name == "ListeningBridge" { omissions += ["Tests", "README.md"] }
    if name == "DailyListening" || name == "MacListening" {
        omissions += (try? FileManager.default.contentsOfDirectory(atPath: location.path))?
            .filter { !$0.hasSuffix(".swift") && !$0.hasPrefix(".") } ?? []
    }
    if tests {
        return .testTarget(name: name, dependencies: dependencies, path: directory,
                           exclude: omissions, sources: sources)
    }
    return .target(name: name, dependencies: dependencies, path: directory,
                   exclude: omissions, sources: sources)
}

#if os(macOS)
let paletteSources = files("ArtworkPaletteExtractor ArtworkDecoder")
#else
let paletteSources = files("ArtworkPaletteExtractor")
#endif

let package = Package(
    name: "RevAMPedPortableChecks",
    platforms: [.macOS("27.0")],
    dependencies: [
        .package(path: "packages/RevAMPedDomain"),
        .package(url: "https://github.com/apple/swift-crypto.git", exact: "4.5.2")
    ],
    targets: [
        selection("WindowRouting", "apps/ios/Composition", files("MusicWindow"), []),
        selection("ListeningBridge", "apps/ios/Integrations",
                  files("IntegrationBridge AppIntents/MusicIntentCatalog"), [domain, "PlaybackKit", "LibraryStore", crypto]),
        .testTarget(name: "ServerAccessTests", dependencies: ["PlexKit", domain, "PlaybackKit"],
                    path: "tests/ServerAccessTests"),
        .testTarget(name: "ListeningBridgeTests", dependencies: ["ListeningBridge", "WindowRouting", domain, "PlaybackKit", "LibraryStore"],
                    path: "tests/ListeningBridgeTests"),
        selection("MacListening", "apps/macos/Sources/App", files("MacDailyListening MacServicePolicy MacPrivateListening MacPlaybackPresentation MacMusicSearch MacMusicStorage MacDeviceCollectionModel"), [domain, "LibraryStore"]),
        selection("MacEQPolicy", "apps/macos/Sources/Views", files("EQReactivePolicy"), []),
        .testTarget(name: "MacListeningTests", dependencies: ["MacListening", domain, "LibraryStore", "MacEQPolicy"],
                    path: "apps/macos/Tests/Portable"),
        selection("DailyListening", "apps/ios/Features", files("DailyListening"), [domain]),
        .testTarget(name: "DailyListeningTests", dependencies: ["DailyListening", domain],
                    path: "tests/DailyListeningTests"),
        .target(name: "PlexKit", dependencies: [domain, crypto], path: "packages/PlexKit/Sources/PlexKit"),
        .testTarget(name: "PlexKitTests", dependencies: ["PlexKit", domain, crypto],
                    path: "packages/PlexKit/Tests/PlexKitTests"),
        .target(name: "AudioDSP", path: "packages/PlaybackKit/Sources/AudioDSP",
                linkerSettings: [.linkedLibrary("m")]),
        selection("PlaybackKit", "packages/PlaybackKit/Sources/PlaybackKit", files("""
            QueuePolicy PlaybackSleepTimer PCMFrameReader PreparedPCMWindow PreparedBoundaryMeasurement PCMPlaybackTransport Equalizer EqualizerProfiles PlaybackSourceResolutionPolicy
            EqualizerTap PlaybackSpatialAudio PlaybackVisualization SystemAirPlayPickerBinding MacOutputRouting MacOutputRouteTransaction CoreAudioOutputInventory
            NetworkReceiverAdmission NetworkReceiverProducer PlaybackSourceAcquisition
            PlaybackOriginalByteReader ManagedLocalMediaLoader ReceiverMediaDeliveryAdmission AuthorizedMediaLoader
            """), [domain, crypto, "AudioDSP"]),
        selection("PlaybackKitTests", "packages/PlaybackKit/Tests/PlaybackKitTests", files("""
            CanonicalQueueRevisionTests QueuePolicyTests ListeningQueueTests PlaybackSleepTimerTests PCMFrameReaderTests PreparedBoundaryMeasurementTests FinitePCMFixture PCMPlaybackTransportTests EqualizerProfileTests PlaybackSourceAcquisitionTests
            PlaybackSourceResolutionPolicyTests NetworkReceiverAdmissionTests NetworkReceiverProducerTests AuthorizedMediaLoaderTests
            PortableDSPFixtures EqualizerTests PlaybackSpatialAudioTests PCMTransitionRenderTests VisualizationStampedTests VisualizationMeterTests
            PlaybackOriginalByteReaderTests ReceiverMediaDeliveryAdmissionTests OutputRoutingPendingResolutionRetirementTests
            OutputRoutingSelectionAdmissionTests SystemAirPlayPickerBindingTests
            """), [domain, crypto, "PlaybackKit", "AudioDSP", "LibraryStore"], tests: true),
        .target(name: "LibraryStore", dependencies: [domain, "PlexKit", crypto],
                path: "packages/LibraryStore/Sources/LibraryStore"),
        .testTarget(name: "LibraryStoreTests", dependencies: [domain, "PlexKit", "LibraryStore", crypto],
                    path: "packages/LibraryStore/Tests/LibraryStoreTests"),
        selection("ArtworkKit", "packages/ArtworkKit/Sources/ArtworkKit", paletteSources, [domain, crypto]),
        selection("ArtworkKitTests", "packages/ArtworkKit/Tests/ArtworkKitTests",
                  files("ArtworkPalettePixelTests"), [domain, "ArtworkKit"], tests: true),
        selection("DesignSystem", "packages/DesignSystem/Sources/DesignSystem", files("""
            PlayerPresentation PrismAppIconChoice PrismPalette PrismPlayerAtmosphere PrismArtworkField EqualizerAxisLayout Visualizer/PrismVisualizerColors
            Visualizer/PrismVisualizer Visualizer/PrismMetalRenderer Visualizer/PrismVisualizerShader
            Visualizer/PrismVisualizerPreferences Visualizer/PrismVisualizerStyle
            """), [domain, crypto]),
        selection("DesignSystemTests", "packages/DesignSystem/Tests/DesignSystemTests",
                  files("EqualizerAxisLayoutTests PlayerAtmosphereTests VisualizerClockTests VisualizerPreferencesTests VisualizerStyleTests"),
                  [domain, "DesignSystem"], tests: true)
    ],
    swiftLanguageModes: [.v6]
)
