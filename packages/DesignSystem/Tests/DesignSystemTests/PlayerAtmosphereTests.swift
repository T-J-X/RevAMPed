import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif
import RevAMPedDomain
import Testing
@testable import DesignSystem

struct PlayerAtmosphereTests {
    @Test(arguments: [8_000, 44_100, 48_000, 96_000, 192_000, 768_000])
    func sliderMidpointPreservesFractionalSeconds(sampleRate: Int) throws {
        for frames in [1, 7, 8_184, 8_191, sampleRate - 1, sampleRate, sampleRate + 1] {
            let duration = Double(frames) / Double(sampleRate)
            let timeline = PlayerScrubRange(duration: duration)
            #expect(timeline.isAvailable && timeline.bounds == 0...duration)
            let midpoint = (timeline.bounds.lowerBound + timeline.bounds.upperBound) / 2
            let target = try #require(timeline.seekTarget(midpoint))
            #expect(target == duration / 2 && target > 0 && target < duration)
            #expect(abs(target * Double(sampleRate) - Double(frames) / 2) < 1e-9)
            #expect(timeline.position(target) == target)
            #expect(timeline.seekTarget(duration.nextDown) == duration.nextDown)
            #expect(timeline.seekTarget(duration.nextUp) == duration)
        }
    }

    @Test func durationGapsNeverAuthorizePlaceholderSeeks() {
        for rate: Double in [0, -48_000, .nan, .infinity, -.infinity, .leastNonzeroMagnitude] {
            let gap = PlayerScrubRange(duration: 8_191 / rate)
            #expect(!gap.isAvailable && gap.duration == 0)
            #expect(gap.bounds == 0...1)
            #expect(gap.seekTarget(0.5) == nil && gap.position(0.5) == 0)
            #expect(gap.timeLabel(0, clock: { _ in "clock" }) == "–:––")
        }
        let short = PlayerScrubRange(duration: 8_191 / 48_000.0)
        #expect(short.bounds.upperBound < 1)
        for invalid: Double in [.nan, .infinity, -.infinity] {
            #expect(short.seekTarget(invalid) == nil && short.position(invalid) == 0)
            #expect(short.timeLabel(invalid, clock: { _ in "clock" }) == "–:––")
        }
        #expect(short.seekTarget(-1) == 0)
        #expect(short.position(.greatestFiniteMagnitude) == short.duration)
        #expect(PlayerScrubRange(duration: .leastNonzeroMagnitude).bounds.upperBound == .leastNonzeroMagnitude)
    }

    @Test func shortTimeLabelsDoNotQuantizeSliderTargets() {
        func clock(_ value: Double) -> String { "clock \(value)" }
        let short = PlayerScrubRange(duration: 8_191 / 48_000.0)
        let halfway = short.duration / 2
        #expect(short.timeLabel(halfway, clock: clock) == "85 ms")
        #expect(short.timeLabel(short.duration, clock: clock) == "171 ms")
        #expect(short.seekTarget(halfway) == halfway)
        let tiny = PlayerScrubRange(duration: 1 / 768_000.0)
        #expect(tiny.timeLabel(0, clock: clock) == "0 ms")
        #expect(tiny.timeLabel(tiny.duration, clock: clock) == "<1 ms")
        #expect(PlayerScrubRange(duration: 90).timeLabel(100, clock: clock) == "clock 90.0")
        let huge = PlayerScrubRange(duration: .greatestFiniteMagnitude)
        #expect(huge.timeLabel(huge.duration, clock: clock) == "–:––")
    }

    @Test func explicitSavedVisualizerSwatchesOverrideDecorativeColorsWithoutForgingArtworkProvenance() throws {
        let cover = palette(.init(red: 1, green: 0, blue: 0))
        let saved = PrismVisualizerColors(primary: .init(red: 0, green: 1, blue: 0),
            secondary: .init(red: 0, green: 0, blue: 1), accent: .init(red: 1, green: 1, blue: 0))
        let restored = try JSONDecoder().decode(PrismVisualizerColors.self, from: JSONEncoder().encode(saved))
        let explicit = PlayerAtmosphereStyle(palette: cover, dark: false, increasedContrast: false, colors: restored)
        #expect(explicit == PlayerAtmosphereStyle(palette: nil, dark: false, increasedContrast: false, colors: saved))
        #expect(explicit != PlayerAtmosphereStyle(palette: cover, dark: false, increasedContrast: false))
        #expect(explicit.swatches[0].green > explicit.swatches[0].red)
        #expect(cover.primary.red == 1 && cover.primary.green == 0 && cover.artworkRevision == "fixture")
    }
    private func palette(_ primary: ArtworkColor, _ secondary: ArtworkColor? = nil, _ accent: ArtworkColor? = nil) -> ArtworkPalette {
        .init(primary: primary, secondary: secondary ?? primary, accent: accent ?? primary,
              source: .init(account: "fixture", server: "fixture", library: "fixture", key: "fixture"), artworkRevision: "fixture")
    }
    // Independent reference calculation for displayed sRGB and foreground contrast.
    private func luminance(_ color: ArtworkColor) -> Double {
        func decode(_ component: Double) -> Double { component <= 0.04045 ? component / 12.92 : pow((component + 0.055) / 1.055, 2.4) }
        return 0.2126 * decode(color.red) + 0.7152 * decode(color.green) + 0.0722 * decode(color.blue)
    }
    @Test(arguments: [false, true], [false, true])
    func artworkTintCanBeDisabledWithoutDiscardingExplicitVisualizerColors(dark: Bool, contrast: Bool) {
        let selected = palette(.init(red: 0, green: 1, blue: 0))
        let seed = PlayerAtmosphereStyle(palette: nil, dark: dark, increasedContrast: contrast)
        let tinted = PlayerAtmosphereStyle(palette: selected, dark: dark, increasedContrast: contrast)
        let off = PlayerAtmosphereStyle(palette: selected, dark: dark, increasedContrast: contrast, useArtworkColors: false)
        let explicit = PlayerAtmosphereStyle(palette: nil, dark: dark, increasedContrast: contrast,
                                              colors: PrismVisualizerColors(artworkPalette: selected), useArtworkColors: false)
        #expect(off == seed)
        #expect(tinted != seed)
        #expect(explicit == tinted)
    }

    @Test func missingArtworkHasVisibleDistinctAzureOrchidAmberInBothAppearances() {
        for dark in [false, true] {
            let field = PlayerAtmosphereStyle(palette: nil, dark: dark, increasedContrast: false)
            #expect(field.swatches.count == 9)
            let azure = field.swatches[0]; let amber = field.swatches[2]; let orchid = field.swatches[6]
            #expect(azure.blue > azure.green && azure.green > azure.red)
            #expect(orchid.red > orchid.blue && orchid.blue > orchid.green)
            #expect(amber.red > amber.green && amber.green > amber.blue)
            // Actual chroma survives the contrast mapping; an amber channel is not
            // raised to the old grey pedestal merely to brighten the background.
            #expect(amber.red - amber.blue > (dark ? 0.20 : 0.70))
            #expect(azure.blue - azure.red > 0.40)
            #expect(Set(field.swatches).count > 3)
            #expect(field.swatches.allSatisfy { luminance($0) < 0.91 })
        }
    }
    @Test func blackWhiteMonochromeAndVividArtworkCannotInvertExpectedTextContrast() {
        let swatches: [ArtworkColor] = [.init(red: 0, green: 0, blue: 0), .init(red: 1, green: 1, blue: 1),
            .init(red: 0.4, green: 0.4, blue: 0.4), .init(red: 1, green: 0, blue: 0),
            .init(red: 0, green: 1, blue: 0), .init(red: 0, green: 0, blue: 1),
            .init(red: 1, green: 0.95, blue: 0.02), .init(red: 0.003, green: 0.001, blue: 0.005)]
        for primary in swatches {
            for accent in swatches {
                for dark in [false, true] {
                    for increased in [false, true] {
                        let field = PlayerAtmosphereStyle(palette: palette(primary, accent, primary), dark: dark, increasedContrast: increased)
                        for a in field.swatches {
                            for b in field.swatches {
                                // Samples device-space interpolation independently, including
                                // midpoints between radically different saturated covers.
                                for fraction in [0.0, 0.25, 0.5, 0.75, 1.0] {
                                    let color = ArtworkColor(red: a.red * (1 - fraction) + b.red * fraction,
                                        green: a.green * (1 - fraction) + b.green * fraction, blue: a.blue * (1 - fraction) + b.blue * fraction)
                                    let lightness = luminance(color)
                                    let contrast = dark ? 1.05 / (lightness + 0.05) : (lightness + 0.05) / 0.08
                                    #expect(contrast >= (increased ? 8 : 4.5))
                                }
                            }
                        }
                    }
                }
            }
        }
    }
    #if os(macOS) || os(Linux)
    // Host-side source test. The installed app still needs measurements of
    // resolved foregrounds on composited materials at intermediate frames.
    private struct TintAsset: Decodable {
        struct Variant: Decodable {
            struct Appearance: Decodable { let value: String }
            struct Color: Decodable { let components: [String: String] }
            let appearances: [Appearance]?
            let color: Color
        }
        let colors: [Variant]
    }

    private func tint(_ name: String, dark: Bool, high: Bool) throws -> ArtworkColor {
        let package = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let path = package.appendingPathComponent("Sources/DesignSystem/Resources/Prism.xcassets")
            .appendingPathComponent("\(name).colorset/Contents.json")
        let variants = try JSONDecoder().decode(TintAsset.self, from: Data(contentsOf: path)).colors
        let matches = variants.filter { variant in
            let values = variant.appearances?.map(\.value) ?? []
            return values.contains("dark") == dark && values.contains("high") == high
        }
        try #require(matches.count == 1)
        let components = try #require(matches.first?.color.components)
        func channel(_ key: String) throws -> Double {
            try #require(components[key].flatMap(Double.init))
        }
        return try ArtworkColor(red: channel("red"), green: channel("green"), blue: channel("blue"))
    }

    @Test(arguments: [false, true], [false, true])
    func actionContrastOnLibraryAndPlayerFields(dark: Bool, high: Bool) throws {
        let library = luminance(try tint("ActionTint", dark: dark, high: high))
        let player = luminance(try tint("PlayerActionTint", dark: dark, high: high))
        func ratio(_ ink: Double, _ field: Double) -> Double {
            (max(ink, field) + 0.05) / (min(ink, field) + 0.05)
        }
        let extremes = (0..<8).map { code in
            ArtworkColor(red: Double((code >> 2) & 1), green: Double((code >> 1) & 1), blue: Double(code & 1))
        }
        var minLibrary = 21.0
        var minPlayer = 21.0
        for color in extremes {
            for source in [nil, high ? nil : palette(color)] {
                for stop in PrismAtmosphere.backgroundSwatches(source, dark: dark) {
                    minLibrary = min(minLibrary, ratio(library, luminance(stop)))
                }
            }
        }
        // All 512 RGB-corner palettes. Compare the 9 actual stops and each
        // pairwise gradient, including the ribbon across complementary hues.
        for a in extremes {
            for b in extremes {
                for c in extremes {
                    let field = PlayerAtmosphereStyle(palette: palette(a, b, c), dark: dark, increasedContrast: high)
                    let stops = high ? [field.swatches[0]] : field.swatches
                    for (i, start) in stops.enumerated() {
                        minPlayer = min(minPlayer, ratio(player, luminance(start)))
                        for end in stops.dropFirst(i + 1) {
                            for step in 1..<100 {
                                let t = Double(step) / 100
                                let point = ArtworkColor(red: start.red + (end.red - start.red) * t,
                                    green: start.green + (end.green - start.green) * t,
                                    blue: start.blue + (end.blue - start.blue) * t)
                                minPlayer = min(minPlayer, ratio(player, luminance(point)))
                            }
                        }
                    }
                }
            }
        }
        #expect(minLibrary >= (high ? 7 : 4.5))
        #expect(minPlayer >= (high ? 7 : 4.5))
    }
    #endif

    @Test func actualPaletteHueInfluencesAtmosphereWithoutReplacingCoverOrSemanticColor() {
        let green = ArtworkColor(red: 0.1, green: 0.9, blue: 0.2)
        let field = PlayerAtmosphereStyle(palette: palette(green), dark: false, increasedContrast: false)
        #expect(field.swatches[0].green > field.swatches[0].blue && field.swatches[0].blue > field.swatches[0].red)
        #expect(field != PlayerAtmosphereStyle(palette: nil, dark: false, increasedContrast: false))
        #expect(field != PlayerAtmosphereStyle(palette: palette(green), dark: true, increasedContrast: false))
    }
    @Test func luminanceMappingPreservesSourceHueDirectionAndGenuineMonochrome() {
        let sources: [ArtworkColor] = [.init(red: 0.2, green: 0.02, blue: 0.01), .init(red: 0, green: 0.8, blue: 0.1),
            .init(red: 0.03, green: 0.1, blue: 0.7), .init(red: 1, green: 0.71, blue: 0.18)]
        func direction(_ color: ArtworkColor) -> [Double] {
            func linear(_ value: Double) -> Double { value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4) }
            let values = [color.red, color.green, color.blue].map(linear)
            let smallest = values.min()!, extent = values.max()! - smallest
            return values.map { ($0 - smallest) / extent }
        }
        for source in sources {
            for dark in [false, true] {
                for increased in [false, true] {
                    let field = PlayerAtmosphereStyle(palette: palette(source), dark: dark, increasedContrast: increased)
                    for index in [0, 2, 6] {
                        #expect(zip(direction(source), direction(field.swatches[index])).allSatisfy { abs($0 - $1) < 0.000_001 })
                    }
                }
            }
        }
        for grey in [0.0, 0.4, 1.0] {
            for dark in [false, true] {
                let field = PlayerAtmosphereStyle(palette: palette(.init(red: grey, green: grey, blue: grey)), dark: dark, increasedContrast: false)
                #expect(field.swatches.allSatisfy { abs($0.red - $0.green) < 0.000_001 && abs($0.green - $0.blue) < 0.000_001 })
            }
        }
    }
    @Test func neutralAccentCannotWashOutRealPrimarySecondaryFlow() {
        let orange = ArtworkColor(red: 1, green: 0.3, blue: 0.01)
        let red = ArtworkColor(red: 0.9, green: 0.08, blue: 0.02)
        let white = ArtworkColor(red: 1, green: 1, blue: 1)
        let original = palette(orange, red, white)
        for dark in [false, true] {
            let field = PlayerAtmosphereStyle(palette: original, dark: dark, increasedContrast: false)
            let highlight = field.swatches[2]
            #expect(abs(highlight.red - highlight.blue) < 0.000_001)
            for index in [0, 1, 3, 4, 5, 6, 7, 8] {
                let color = field.swatches[index]
                let chroma = (max(color.red, color.green, color.blue) - min(color.red, color.green, color.blue)) / max(color.red, color.green, color.blue)
                // Light's frozen luminance target needs some white for a red hue
                // outside that gamut. Require substantial displayed chroma without
                // asking the field to violate its genuine hue/contrast constraint.
                #expect(chroma > (dark ? 0.70 : 0.35))
                #expect(color.red > color.green && color.green > color.blue)
            }
            #expect(field.ribbonSwatches == [field.swatches[0], field.swatches[6]])
            #expect(field != PlayerAtmosphereStyle(palette: palette(white), dark: dark, increasedContrast: false))
        }
        #expect(original.primary == orange && original.secondary == red && original.accent == white && original.artworkRevision == "fixture")
    }
    @Test func multiColorInterpolationProtectsPrimaryWhileNativeSecondaryLimitIsExplicit() {
        let red = ArtworkColor(red: 1, green: 0, blue: 0), green = ArtworkColor(red: 0, green: 1, blue: 0), blue = ArtworkColor(red: 0, green: 0, blue: 1)
        for dark in [false, true] {
            for increased in [false, true] {
                let field = PlayerAtmosphereStyle(palette: palette(red, green, blue), dark: dark, increasedContrast: increased)
                for a in 0...8 {
                    for b in 0...(8 - a) {
                        let weights = [Double(a) / 8, Double(b) / 8, Double(8 - a - b) / 8]
                        let nodes = [field.swatches[0], field.swatches[6], field.swatches[2]]
                        let color = ArtworkColor(red: zip(weights, nodes).reduce(0) { $0 + $1.0 * $1.1.red },
                            green: zip(weights, nodes).reduce(0) { $0 + $1.0 * $1.1.green }, blue: zip(weights, nodes).reduce(0) { $0 + $1.0 * $1.1.blue })
                        let y = luminance(color)
                        let primary = dark ? 1.05 / (y + 0.05) : (y + 0.05) / 0.08
                        #expect(primary >= (increased ? 8 : 4.5))
                        let primaryAlpha = 216.0 / 255
                        let nativePrimary = ArtworkColor(red: color.red * (1 - primaryAlpha) + (dark ? primaryAlpha : 0),
                            green: color.green * (1 - primaryAlpha) + (dark ? primaryAlpha : 0), blue: color.blue * (1 - primaryAlpha) + (dark ? primaryAlpha : 0))
                        let py = luminance(nativePrimary)
                        #expect((max(y, py) + 0.05) / (min(y, py) + 0.05) >= (increased ? 8 : 4.5))
                        // Bounded host AppKit observation (Aqua/darkAqua), not a promise
                        // about every native platform/foreground material or accessibility PASS.
                        let alpha = dark ? 140.0 / 255 : 127.0 / 255
                        let foreground = ArtworkColor(red: color.red * (1 - alpha) + (dark ? alpha : 0),
                            green: color.green * (1 - alpha) + (dark ? alpha : 0), blue: color.blue * (1 - alpha) + (dark ? alpha : 0))
                        let fy = luminance(foreground)
                        #expect((max(y, fy) + 0.05) / (min(y, fy) + 0.05) >= 3)
                    }
                }
            }
        }
        let lightSecondaryOverWhite = ArtworkColor(red: 128.0 / 255, green: 128.0 / 255, blue: 128.0 / 255)
        #expect(1.05 / (luminance(lightSecondaryOverWhite) + 0.05) < 4.5)
    }
    @Test func everyVisibilityAccessibilityAndEnergyGateStopsOptionalMotion() {
        func permits(active: Bool = true, visible: Bool = true, scene: Bool = true, reduceMotion: Bool = false,
                     reduceTransparency: Bool = false, contrast: Bool = false, enabled: Bool = true, energy: Bool = true) -> Bool {
            PlayerAtmosphereMotion.permits(isActive: active, isVisible: visible, sceneActive: scene, reduceMotion: reduceMotion,
                reduceTransparency: reduceTransparency, increasedContrast: contrast, animationEnabled: enabled, energyPermits: energy)
        }
        #expect(permits())
        #expect(!permits(active: false)); #expect(!permits(visible: false)); #expect(!permits(scene: false))
        #expect(!permits(reduceMotion: true)); #expect(!permits(reduceTransparency: true))
        #expect(!permits(contrast: true)); #expect(!permits(energy: false))
        #expect(!permits(enabled: false))
        #expect(PlayerAtmosphereMotion.refreshInterval >= 1.0 / 12)
    }
    @Test func staticArtworkFieldPreservesSubnormalHueAndWhiteTextContrast() throws {
        let tiny = try #require(Double("1e-310"))
        #expect(tiny.isSubnormal)
        let black = ArtworkColor(red: 0, green: 0, blue: 0)
        for target in [0.008, 0.025, 0.085, 0.075, 0.095, 0.035] {
            let zero = ArtworkFieldMapping.rgb(black, luminance: target)
            #expect(zero.red == 0 && zero.green == 0 && zero.blue == 0)
            for unit in [Double.leastNonzeroMagnitude, tiny, Double.leastNormalMagnitude, 0.01] {
                let mixed = ArtworkColor(red: unit, green: unit * 2, blue: unit * 4)
                let rgb = ArtworkFieldMapping.rgb(mixed, luminance: target)
                // Check the raw rendering components before ArtworkColor can sanitize them.
                #expect([rgb.red, rgb.green, rgb.blue].allSatisfy { $0.isFinite && (0...1).contains($0) })
                let linear = [rgb.red, rgb.green, rgb.blue].map { $0 <= 0.04045 ? $0 / 12.92 : pow(($0 + 0.055) / 1.055, 2.4) }
                #expect(abs(linear[0] * 4 - linear[2]) < 1e-12)
                #expect(abs(linear[1] * 2 - linear[2]) < 1e-12)
                let y = luminance(.init(red: rgb.red, green: rgb.green, blue: rgb.blue))
                #expect(abs(y - target) < 1e-12)
                #expect(1.05 / (y + 0.05) >= 7)

                // Saturated blue cannot reach the brighter targets without losing hue.
                let blue = ArtworkFieldMapping.rgb(.init(red: 0, green: 0, blue: unit), luminance: target)
                #expect(blue.red == 0 && blue.green == 0 && (0...1).contains(blue.blue))
                #expect(abs(luminance(.init(red: 0, green: 0, blue: blue.blue)) - min(0.0722, target)) < 1e-12)
            }
        }
        let ordinary = ArtworkColor(red: 0.4, green: 0.2, blue: 0.01)
        let unchanged = ArtworkFieldMapping.rgb(ordinary, luminance: luminance(ordinary))
        #expect(abs(unchanged.red - ordinary.red) < 1e-12 && abs(unchanged.green - ordinary.green) < 1e-12
                && abs(unchanged.blue - ordinary.blue) < 1e-12)
    }
    @Test func finiteSubnormalArtworkChannelsCannotOverflowOrBreakContrast() throws {
        let tiny = try #require(Double("1e-310"))
        #expect(tiny.isSubnormal)
        let sources: [ArtworkColor] = [.init(red: 0, green: tiny, blue: 0), .init(red: tiny, green: 0, blue: 0),
            .init(red: 0, green: 0, blue: tiny), .init(red: tiny, green: tiny * 2, blue: tiny * 3),
            .init(red: Double.leastNonzeroMagnitude, green: 0, blue: 0), .init(red: Double.leastNormalMagnitude, green: 0, blue: 0)]
        for source in sources {
            for dark in [false, true] {
                for increased in [false, true] {
                    let field = PlayerAtmosphereStyle(palette: palette(source), dark: dark, increasedContrast: increased)
                    #expect(field.swatches.allSatisfy { $0.red.isFinite && $0.green.isFinite && $0.blue.isFinite })
                    for color in field.swatches {
                        let y = luminance(color)
                        let primary = dark ? 1.05 / (y + 0.05) : (y + 0.05) / 0.08
                        #expect(primary >= (increased ? 8 : 4.5))
                    }
                    let expected = dark ? (increased ? 0.008 : 0.032) : (increased ? 0.72 : 0.42)
                    #expect(abs(luminance(field.swatches[0]) - expected) < 0.000_001)
                }
            }
        }
    }
    @Test func flowingMeshStaysOrderedWithinBoundsAndClosesItsSlowCycle() {
        for elapsed in stride(from: 0.0, through: 336.0, by: 0.5) {
            let points = PlayerAtmosphereMotion.points(elapsed: elapsed)
            #expect(points.count == 9)
            #expect(points.allSatisfy { $0.x.isFinite && $0.y.isFinite && (0...1).contains($0.x) && (0...1).contains($0.y) })
            #expect(points[0] == .init(0, 0) && points[2] == .init(1, 0) && points[6] == .init(0, 1) && points[8] == .init(1, 1))
            #expect(points[1].x > 0.3 && points[1].x < 0.7 && points[7].x > 0.3 && points[7].x < 0.7)
            #expect(points[4].x > 0.3 && points[4].x < 0.7 && points[4].y > 0.3 && points[4].y < 0.7)
        }
        #expect(PlayerAtmosphereMotion.points(elapsed: 0) == PlayerAtmosphereMotion.points(elapsed: PlayerAtmosphereMotion.cycleDuration))
        #expect(PlayerAtmosphereMotion.points(elapsed: .infinity) == PlayerAtmosphereMotion.points(elapsed: 0))
        #expect(PlayerAtmosphereMotion.points(elapsed: -1) == PlayerAtmosphereMotion.points(elapsed: 0))
    }
    @Test func pauseFreezesPhaseAndResumeExcludesHiddenTimeWithoutResettingCurrentState() {
        let start = Date(timeIntervalSinceReferenceDate: 1_000)
        var clock = PlayerAtmosphereClock()
        #expect(clock.elapsed(at: start) == 0)
        clock.setRunning(true, at: start)
        clock.setRunning(true, at: start.addingTimeInterval(5))
        #expect(clock.elapsed(at: start.addingTimeInterval(15)) == 15)
        clock.setRunning(false, at: start.addingTimeInterval(15))
        #expect(clock.elapsed(at: start.addingTimeInterval(200)) == 15)
        #expect(PlayerAtmosphereMotion.ribbon(elapsed: clock.elapsed(at: start.addingTimeInterval(200)))
            == PlayerAtmosphereMotion.ribbon(elapsed: 15))
        clock.setRunning(false, at: start.addingTimeInterval(200))
        clock.setRunning(true, at: start.addingTimeInterval(300))
        #expect(clock.elapsed(at: start.addingTimeInterval(302)) == 17)
    }

    @Test func curvedBandHasFiniteOrderedEdgesAndSubstantialViewportCoverage() throws {
        func cubic(_ points: [SIMD2<Double>], at t: Double) -> SIMD2<Double> {
            let u = 1 - t
            return points[0] * (u * u * u) + points[1] * (3 * u * u * t)
                + points[2] * (3 * u * t * t) + points[3] * (t * t * t)
        }
        let sizes = [CGSize(width: 320, height: 700), CGSize(width: 900, height: 650),
                     CGSize(width: 1400, height: 500), CGSize(width: 900, height: 1400)]
        for elapsed in stride(from: 0.0, through: PlayerAtmosphereMotion.cycleDuration, by: 0.5) {
            let geometry = PlayerAtmosphereMotion.ribbon(elapsed: elapsed)
            #expect(geometry.upper.count == 4 && geometry.lower.count == 4)
            #expect((geometry.upper + geometry.lower).allSatisfy { $0.x.isFinite && $0.y.isFinite && (-0.2...1.3).contains($0.x) && (-0.2...1.3).contains($0.y) })
            for edge in [geometry.upper, geometry.lower] {
                #expect(zip(edge, edge.dropFirst()).allSatisfy { $0.x < $1.x })
            }
            for t in stride(from: 0.0, through: 1.0, by: 0.025) {
                let upper = cubic(geometry.upper, at: t), lower = cubic(geometry.lower, at: t)
                #expect(abs(upper.x - lower.x) < 0.000_001)
                #expect((0.28...0.35).contains(lower.y - upper.y))
            }
            for size in sizes {
                let vertices = try #require(geometry.vertices(in: size))
                #expect(vertices.upper[0].x < 0 && vertices.lower[3].x > size.width)
                #expect(zip(vertices.upper, vertices.lower).allSatisfy { $0.x == $1.x && $0.y < $1.y })
                #if canImport(SwiftUI)
                let path = try #require(geometry.path(in: size))
                let bounds = path.boundingRect
                #expect(bounds.minX.isFinite && bounds.maxX.isFinite && bounds.minY.isFinite && bounds.maxY.isFinite)
                #expect(bounds.minX < 0 && bounds.maxX > size.width)
                #expect(path.contains(CGPoint(x: size.width * 0.5, y: size.height * 0.5)))
                #endif
            }
        }
    }

    @Test func ribbonMotionIsContinuousAtBoundedCadenceAndRejectsUnrenderableSizes() {
        let interval = PlayerAtmosphereMotion.refreshInterval
        for elapsed in stride(from: 0.0, through: PlayerAtmosphereMotion.cycleDuration, by: interval) {
            let before = PlayerAtmosphereMotion.ribbon(elapsed: elapsed)
            let after = PlayerAtmosphereMotion.ribbon(elapsed: elapsed + interval)
            for (a, b) in zip(before.upper + before.lower, after.upper + after.lower) {
                #expect(abs(a.x - b.x) < 0.002 && abs(a.y - b.y) < 0.002)
            }
        }
        let start = PlayerAtmosphereMotion.ribbon(elapsed: 0)
        #expect(start == PlayerAtmosphereMotion.ribbon(elapsed: PlayerAtmosphereMotion.cycleDuration))
        #expect(start != PlayerAtmosphereMotion.ribbon(elapsed: PlayerAtmosphereMotion.cycleDuration / 4))
        for elapsed: Double in [-1, .nan, .infinity, -.infinity] { #expect(start == PlayerAtmosphereMotion.ribbon(elapsed: elapsed)) }
        for size in [CGSize.zero, CGSize(width: -1, height: 2), CGSize(width: CGFloat.nan, height: 2),
                     CGSize(width: 2, height: CGFloat.infinity), CGSize(width: CGFloat.greatestFiniteMagnitude, height: 2)] {
            #expect(start.vertices(in: size) == nil)
            #if canImport(SwiftUI)
            #expect(start.path(in: size) == nil)
            #endif
        }
    }
}
