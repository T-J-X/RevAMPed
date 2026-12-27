import Foundation
import RevAMPedDomain
#if canImport(SwiftUI)
import SwiftUI
#endif
import Testing
@testable import DesignSystem

@Suite struct VisualizerStyleTests {
    private let expectedIDs = [
        "luminousSilk", "chromaticEstuary", "orbitLoom", "prismTide", "velvetVortex",
        "auroraLattice", "liquidPetals", "neonDelta", "haloDrift", "moltenTopography",
        "ribbonNebula", "glassCurrent", "colorKintsugi", "sonarBloom", "gravityInk",
        "chromaTesseract", "satinDunes", "pulseMosaic", "polarFlame", "iridescentWake"
    ]

    private func palette() -> ArtworkPalette {
        ArtworkPalette(primary: ArtworkColor(red: 0.2, green: 0.4, blue: 0.6),
                       secondary: ArtworkColor(red: 0.6, green: 0.3, blue: 0.1),
                       accent: ArtworkColor(red: 0.4, green: 0.8, blue: 0.2),
                       source: MediaID(account: "fixture-person", server: "fixture-server", library: "music", key: "album"),
                       artworkRevision: "fixture-artwork-revision")
    }

    @Test func exactlyTwentyStableNamedDesignsHaveDistinctPickerDescriptions() {
        let styles = PrismVisualizerStyle.allCases
        #expect(styles.count == 20)
        #expect(styles.map(\.rawValue) == expectedIDs)
        #expect(styles.map(\.id) == expectedIDs)
        #expect(Set(styles.map(\.displayName)).count == 20)
        #expect(Set(styles.map(\.shortDescription)).count == 20)
        #expect(styles.allSatisfy { !$0.displayName.isEmpty && !$0.shortDescription.isEmpty })
    }

    @Test func persistedDesignsRoundTripTheirStableRawIdentifiers() throws {
        for style in PrismVisualizerStyle.allCases {
            let data = try JSONEncoder().encode(style)
            #expect(try JSONDecoder().decode(PrismVisualizerStyle.self, from: data) == style)
            #expect(String(data: data, encoding: .utf8) == "\"\(style.rawValue)\"")
        }
        #expect(throws: DecodingError.self) {
            _ = try JSONDecoder().decode(PrismVisualizerStyle.self, from: Data("\"unrecognized-design\"".utf8))
        }
    }

    @Test func colorValuesRoundTripWithoutArtworkProvenance() throws {
        let colors = PrismVisualizerColors(primary: ArtworkColor(red: 0.1, green: 0.2, blue: 0.3),
                                           secondary: ArtworkColor(red: 0.4, green: 0.5, blue: 0.6),
                                           accent: ArtworkColor(red: 0.7, green: 0.8, blue: 0.9))
        let data = try JSONEncoder().encode(colors)
        #expect(try JSONDecoder().decode(PrismVisualizerColors.self, from: data) == colors)
        #expect(Set([colors, colors]).count == 1)
        let object = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(Set(object.keys) == Set(["primary", "secondary", "accent"]))
    }

    @Test func artworkCopyPreservesEverySwatchAndDoesNotInventAnIdentity() throws {
        let artwork = palette()
        let colors = PrismVisualizerColors(artworkPalette: artwork)
        #expect(colors.primary == artwork.primary)
        #expect(colors.secondary == artwork.secondary)
        #expect(colors.accent == artwork.accent)
        let data = try JSONEncoder().encode(colors)
        let object = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(object["source"] == nil)
        #expect(object["artworkRevision"] == nil)
    }

    @Test func customColorsOverrideArtworkOnlyAtUniformSelection() {
        let artwork = palette()
        let colors = PrismVisualizerColors(primary: ArtworkColor(red: 1, green: 0, blue: 0),
                                           secondary: ArtworkColor(red: 0, green: 1, blue: 0),
                                           accent: ArtworkColor(red: 0, green: 0, blue: 1))
        let uniforms = PrismVisualizerUniforms(palette: artwork, style: .colorKintsugi, colors: colors,
                                               width: 3_840, height: 2_160)
        #expect(uniforms.primary == SIMD4<Float>(1, 0, 0, 1))
        #expect(uniforms.secondary == SIMD4<Float>(0, 1, 0, 1))
        #expect(uniforms.accent == SIMD4<Float>(0, 0, 1, 1))
        #expect(uniforms.viewport == SIMD4<Float>(3_840, 2_160, 12, 0))
        #expect(artwork.primary.red == 0.2)
        #expect(artwork.source.account == "fixture-person")
    }

    @Test func artworkAndExplicitCopyResolveIdenticalUniformColors() {
        let artwork = palette()
        let extracted = PrismVisualizerUniforms(palette: artwork, width: 1_920, height: 1_080)
        let explicit = PrismVisualizerUniforms(palette: nil, colors: PrismVisualizerColors(artworkPalette: artwork),
                                               width: 1_920, height: 1_080)
        #expect(extracted.primary == explicit.primary)
        #expect(extracted.secondary == explicit.secondary)
        #expect(extracted.accent == explicit.accent)
    }

    @Test func colorsRemainFiniteNormalizedAndLinearConversionHasKnownCalibration() {
        let colors = PrismVisualizerColors(primary: ArtworkColor(red: 0.5, green: 0.04045, blue: 1),
                                           secondary: ArtworkColor(red: -.infinity, green: .nan, blue: 2),
                                           accent: ArtworkColor(red: -1, green: 0, blue: 0))
        let uniforms = PrismVisualizerUniforms(palette: nil, colors: colors, width: 1_920, height: 1_080)
        #expect(abs(uniforms.primary.x - 0.21404114) < 0.000001)
        #expect(abs(uniforms.primary.y - 0.003130805) < 0.000001)
        #expect(uniforms.primary.z == 1)
        #expect(uniforms.secondary == SIMD4<Float>(0, 0, 1, 1))
        #expect(uniforms.accent == SIMD4<Float>(0, 0, 0, 1))
    }

    @Test func everyDesignHasAFixedUniqueUniformIndexAndExactRequestedDimensions() {
        for (index, style) in PrismVisualizerStyle.allCases.enumerated() {
            #expect(style.rawValue == expectedIDs[index])
            #expect(style.shaderIndex == index)
            for quality in PrismVisualizerQuality.allCases {
                let uniforms = PrismVisualizerUniforms(palette: palette(), style: style,
                                                       width: quality.pixelWidth, height: quality.pixelHeight)
                #expect(uniforms.viewport == SIMD4<Float>(Float(quality.pixelWidth), Float(quality.pixelHeight), Float(index), 0))
                #expect(uniforms.motion == .zero)
            }
        }
    }

    @Test func mixedClockUniformsHaveTheExpectedOneHundredSeventySixByteSwiftLayout() {
        #expect(MemoryLayout<PrismVisualizerUniforms>.size == 176)
        #expect(MemoryLayout<PrismVisualizerUniforms>.stride == 176)
        #expect(MemoryLayout<PrismVisualizerUniforms>.alignment == 16)
        #expect(MemoryLayout<PrismVisualizerUniforms>.offset(of: \.primary) == 0)
        #expect(MemoryLayout<PrismVisualizerUniforms>.offset(of: \.secondary) == 16)
        #expect(MemoryLayout<PrismVisualizerUniforms>.offset(of: \.accent) == 32)
        #expect(MemoryLayout<PrismVisualizerUniforms>.offset(of: \.motion) == 48)
        #expect(MemoryLayout<PrismVisualizerUniforms>.offset(of: \.viewport) == 64)
        #expect(MemoryLayout<PrismVisualizerUniforms>.offset(of: \.vortex) == 80)
        #expect(MemoryLayout<PrismVisualizerUniforms>.offset(of: \.topography) == 96)
        #expect(MemoryLayout<PrismVisualizerUniforms>.offset(of: \.nebula) == 112)
        #expect(MemoryLayout<PrismVisualizerUniforms>.offset(of: \.glassX) == 128)
        #expect(MemoryLayout<PrismVisualizerUniforms>.offset(of: \.glassY) == 144)
        #expect(MemoryLayout<PrismVisualizerUniforms>.offset(of: \.ink) == 160)
        #expect(MemoryLayout<PrismNoiseUniform>.size == 16)
        #expect(MemoryLayout<PrismNoiseUniform>.stride == 16)
        #expect(MemoryLayout<PrismNoiseUniform>.alignment == 8)
        #expect(MemoryLayout<PrismNoiseUniform>.offset(of: \.fraction) == 0)
        #expect(MemoryLayout<PrismNoiseUniform>.offset(of: \.origin) == 8)
    }

    @Test func defaultInputAndStyledInputRetainActualLevelAdmission() {
        let legacy = PrismVisualizerInput(palette: nil, rms: 0, peak: 0, quality: .standard,
                                          animates: true, allowsStill: true, pauseReason: nil)
        #expect(legacy.style == .luminousSilk)
        #expect(legacy.colors == nil)
        #expect(legacy.hasAudioLevels)
        let colors = PrismVisualizerColors(artworkPalette: palette())
        for (rms, peak) in [(nil, 0.0), (0.0, nil), (Double.nan, 0.0), (0.0, Double.infinity)] as [(Double?, Double?)] {
            let input = PrismVisualizerInput(palette: palette(), rms: rms, peak: peak, quality: .fourK,
                                             style: .iridescentWake, colors: colors,
                                             animates: false, allowsStill: true, pauseReason: "Still artwork")
            #expect(input.style == .iridescentWake)
            #expect(input.colors == colors)
            #expect(!input.hasAudioLevels)
            #expect(!input.animates && input.allowsStill)
        }
    }

    #if canImport(SwiftUI) && canImport(MetalKit)
    @Test @MainActor func existingAndStyledViewInitializersCompileWithoutCreatingARenderer() {
        _ = PrismVisualizerView(palette: nil, rms: nil, peak: nil, quality: .standard,
                                isActive: false, status: .constant(PrismVisualizerStatus()))
        _ = PrismVisualizerView(palette: palette(), rms: 0, peak: 0, quality: .fourK,
                                style: .polarFlame, colors: PrismVisualizerColors(artworkPalette: palette()),
                                isActive: false, status: .constant(PrismVisualizerStatus(quality: .fourK)))
    }
    #endif
}
