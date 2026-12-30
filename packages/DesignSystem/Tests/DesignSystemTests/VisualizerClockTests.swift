import Foundation
import Testing
@testable import DesignSystem

@Suite struct VisualizerClockTests {
    @Test func visualizerStartsMotionBeforeRequestingPlaybackLevels() {
        for quality in PrismVisualizerQuality.allCases {
            var status = PrismVisualizerStatus(quality: quality)
            func activity() -> PrismVisualizerActivity {
                .init(quality: quality, status: status, canRender: true, isActivelyPlaying: true, reduceMotion: false)
            }
            #expect(activity().requestsMotion)
            #expect(!activity().requestsLevels)
            status.isAnimating = true
            #expect(activity() == .preparing)
            status.actualWidth = quality.pixelWidth
            #expect(activity() == .preparing)
            status.actualHeight = quality.pixelHeight
            #expect(activity().requestsMotion)
            #expect(activity().requestsLevels)

            status.drawableUnavailable()
            #expect(activity() == .preparing)
            #expect(activity().requestsMotion)
            #expect(!activity().requestsLevels)
            #expect(status.actualWidth == nil && status.actualHeight == nil)
            status.actualWidth = quality.pixelWidth
            status.actualHeight = quality.pixelHeight
            #expect(activity() == .sampling)

            let replacement: PrismVisualizerQuality = quality == .standard ? .fourK : .standard
            let switching = PrismVisualizerActivity(quality: replacement, status: status, canRender: true,
                                                     isActivelyPlaying: true, reduceMotion: false)
            #expect(switching == .preparing)
            status.actualHeight = replacement.pixelHeight
            #expect(activity() == .preparing)
            status.actualHeight = quality.pixelHeight
            status.requestedWidth = replacement.pixelWidth
            #expect(activity() == .preparing)
        }
    }

    @Test func visualizerReleasesLevelsEvenBeforeTheLastAnimationReportChanges() {
        var status = PrismVisualizerStatus(quality: .standard)
        status.actualWidth = status.requestedWidth
        status.actualHeight = status.requestedHeight
        status.isAnimating = true
        func activity(quality: PrismVisualizerQuality? = .standard, canRender: Bool = true,
                      playing: Bool = true, reduceMotion: Bool = false) -> PrismVisualizerActivity {
            .init(quality: quality, status: status, canRender: canRender,
                  isActivelyPlaying: playing, reduceMotion: reduceMotion)
        }
        #expect(activity() == .sampling)
        for suspended in [activity(quality: nil), activity(canRender: false),
                          activity(playing: false), activity(reduceMotion: true)] {
            #expect(!suspended.requestsMotion)
            #expect(!suspended.requestsLevels)
        }
        status.isAnimating = false
        #expect(activity() == .preparing)
        status.isAnimating = true
        status.failure = "Renderer unavailable"
        #expect(activity() == .still)
    }

    @Test(arguments: [0.0, -0.1, -Double.infinity, Double.nan, Double.infinity])
    func invalidElapsedDeltaPreservesEveryExistingClockComponent(_ delta: Double) {
        var clock = PrismBoundedClock()
        clock.advance(delta: 0.05)
        let before = snapshot(clock)
        clock.advance(delta: delta)
        #expect(snapshot(clock) == before)
    }

    @Test(arguments: [0.1, 1.0, 1_000.0, Double.greatestFiniteMagnitude])
    func largeElapsedDeltaAdvancesOnlyOneAdmittedFrame(_ delta: Double) {
        var expected = PrismBoundedClock()
        expected.advance(delta: 0.1)
        var actual = PrismBoundedClock()
        actual.advance(delta: delta)
        #expect(snapshot(actual) == snapshot(expected))
    }

    @Test func signedAndSimultaneousCarriesRetainExactModuloIntegerCells() {
        var positive = PrismNoiseTranslation(fraction: SIMD2(0.75, 0.25), origin: SIMD2(4, 7))
        positive.advance(by: SIMD2(0.5, 0.5))
        #expect(positive.origin == SIMD2<UInt32>(5, 7))
        #expect(positive.fraction == SIMD2<Double>(0.25, 0.75))

        var negative = PrismNoiseTranslation()
        negative.advance(by: SIMD2(-0.25, 0.25))
        #expect(negative.origin == SIMD2<UInt32>(UInt32.max, 0))
        #expect(negative.fraction == SIMD2<Double>(0.75, 0.25))

        var simultaneous = PrismNoiseTranslation(fraction: SIMD2(0.75, 0.25),
                                                 origin: SIMD2(UInt32.max, 0))
        simultaneous.advance(by: SIMD2(0.5, -0.5))
        #expect(simultaneous.origin == SIMD2<UInt32>(0, UInt32.max))
        #expect(simultaneous.fraction == SIMD2<Double>(0.25, 0.75))

        var exactBoundary = PrismNoiseTranslation(fraction: SIMD2(0.5, 0), origin: SIMD2(8, 9))
        exactBoundary.advance(by: SIMD2(0.5, -1))
        #expect(exactBoundary.origin == SIMD2<UInt32>(9, 8))
        #expect(exactBoundary.fraction == .zero)
    }

    @Test func invalidNoiseDeltaRejectsBothLanesWithoutPartialAdvance() {
        let original = PrismNoiseTranslation(fraction: SIMD2(0.25, 0.75), origin: SIMD2(3, 5))
        for delta in [SIMD2<Double>(.nan, 0.5), SIMD2<Double>(0.5, .infinity),
                      SIMD2<Double>(-1.01, 0.5), SIMD2<Double>(0.5, 1.01)] {
            var value = original
            value.advance(by: delta)
            #expect(value.fraction == original.fraction)
            #expect(value.origin == original.origin)
        }
    }

    @Test func floatRoundingToOneCarriesThePackedCellWithoutMutatingStoredState() {
        let almostOne = Double(Float(1).nextDown) + 0.75 * Double(Float(1).ulp / 2)
        #expect(Float(almostOne) == 1)
        let translation = PrismNoiseTranslation(fraction: SIMD2(almostOne, 0.25),
                                                origin: SIMD2(UInt32.max, 7))
        let packed = translation.packed
        #expect(packed.fraction == SIMD2<Float>(0, 0.25))
        #expect(packed.origin == SIMD2<UInt32>(0, 7))
        #expect(translation.fraction == SIMD2<Double>(almostOne, 0.25))
        #expect(translation.origin == SIMD2<UInt32>(UInt32.max, 7))
        #expect(PrismBoundedClock.packedUnit(almostOne) == 0)
        #expect(PrismBoundedClock.packedUnit(-0.25) == 0.75)
        #expect(PrismBoundedClock.packedUnit(1.25) == 0.25)
    }

    @Test func crossing4096SecondsPreservesTheAdmittedElapsedPosition() {
        var clock = PrismBoundedClock()
        for _ in 0..<40_960 { clock.advance(delta: 0.1) }
        expectPhasePosition(clock, seconds: 4_096)
        let before = clock.angularTurns
        clock.advance(delta: 0.1)
        expectPhasePosition(clock, seconds: 4_096.1)
        #expect(clock.angularTurns > before)
        #expect(clock.angularPhase > 0.2)
        #expect(clock.colorPhase > 0.7)
    }

    @Test func longAdmittedRunKeepsEveryStreamBoundedAndEveryPhaseSeamAtItsReferencePosition() {
        var clock = PrismBoundedClock()
        var angularWraps = 0
        var colorWraps = 0
        var allBounded = true
        for step in 1...120_000 {
            let previousAngular = clock.angularTurns
            let previousColor = clock.colorTurns
            clock.advance(delta: 0.1)
            allBounded = allBounded && clock.angularPhase.isFinite && clock.angularPhase >= 0 && clock.angularPhase < 1
                && clock.colorPhase.isFinite && clock.colorPhase >= 0 && clock.colorPhase < 1
            for translation in translations(clock) {
                let packed = translation.packed
                allBounded = allBounded && packed.fraction.x.isFinite && packed.fraction.y.isFinite
                    && packed.fraction.x >= 0 && packed.fraction.x < 1
                    && packed.fraction.y >= 0 && packed.fraction.y < 1
            }
            if clock.angularTurns < previousAngular {
                angularWraps += 1
                expectPhasePosition(clock, seconds: Double(step) * 0.1)
                expectPeriodicProjection(clock, seconds: Double(step) * 0.1)
            }
            if clock.colorTurns < previousColor {
                colorWraps += 1
                expectPhasePosition(clock, seconds: Double(step) * 0.1)
                expectPeriodicProjection(clock, seconds: Double(step) * 0.1)
            }
        }
        #expect(allBounded)
        #expect(angularWraps == 3)
        #expect(colorWraps == 2)
        expectPhasePosition(clock, seconds: 12_000)
        expectPeriodicProjection(clock, seconds: 12_000)

        let referenceFractions: [SIMD2<Double>] = [
            SIMD2(0.4, 0), SIMD2(0.6, 0.6), SIMD2(0.6, 0),
            SIMD2(0.8, 0), SIMD2(0, 0.6), SIMD2(0, 0.8)
        ]
        let referenceOrigins: [SIMD2<UInt32>] = [
            SIMD2(182, 0), SIMD2(273, UInt32(truncatingIfNeeded: -183)),
            SIMD2(UInt32(truncatingIfNeeded: -411), 0), SIMD2(364, 0),
            SIMD2(0, UInt32(truncatingIfNeeded: -297)), SIMD2(0, 592)
        ]
        for (index, translation) in translations(clock).enumerated() {
            #expect(translation.origin == referenceOrigins[index])
            #expect(abs(translation.fraction.x - referenceFractions[index].x) < 1e-9)
            #expect(abs(translation.fraction.y - referenceFractions[index].y) < 1e-9)
        }
    }

    @Test func actualUniformStoragePreservesAllFortyFourMixedWords() {
        var uniforms = PrismVisualizerUniforms(palette: nil, width: 1_920, height: 1_080)
        uniforms.primary = SIMD4(1, 2, 3, 4)
        uniforms.secondary = SIMD4(5, 6, 7, 8)
        uniforms.accent = SIMD4(9, 10, 11, 12)
        uniforms.motion = SIMD4(13, 14, 15, 16)
        uniforms.viewport = SIMD4(17, 18, 19, 20)
        uniforms.vortex = PrismNoiseUniform(fraction: SIMD2(21, 22), origin: SIMD2(23, 24))
        uniforms.topography = PrismNoiseUniform(fraction: SIMD2(25, 26), origin: SIMD2(27, 28))
        uniforms.nebula = PrismNoiseUniform(fraction: SIMD2(29, 30), origin: SIMD2(31, 32))
        uniforms.glassX = PrismNoiseUniform(fraction: SIMD2(33, 34), origin: SIMD2(35, 36))
        uniforms.glassY = PrismNoiseUniform(fraction: SIMD2(37, 38), origin: SIMD2(39, 40))
        uniforms.ink = PrismNoiseUniform(fraction: SIMD2(41, 42), origin: SIMD2(43, 44))
        let actual = withUnsafeBytes(of: uniforms) { Array($0.bindMemory(to: UInt32.self)) }
        var expected = (1...20).map { Float($0).bitPattern }
        for first in stride(from: 21, through: 41, by: 4) {
            expected += [Float(first).bitPattern, Float(first + 1).bitPattern,
                         UInt32(first + 2), UInt32(first + 3)]
        }
        #expect(actual.count == 44)
        #expect(actual == expected)
    }

    private func translations(_ clock: PrismBoundedClock) -> [PrismNoiseTranslation] {
        [clock.vortex, clock.topography, clock.nebula, clock.glassX, clock.glassY, clock.ink]
    }

    private func snapshot(_ clock: PrismBoundedClock) -> [Double] {
        [clock.angularTurns, clock.colorTurns] + translations(clock).flatMap {
            [$0.fraction.x, $0.fraction.y, Double($0.origin.x), Double($0.origin.y)]
        }
    }

    private func expectPhasePosition(_ clock: PrismBoundedClock, seconds: Double) {
        let angular = seconds * 0.19 / (200 * Double.pi)
        let color = seconds * 0.19 / 1_000
        #expect(circularDistance(clock.angularTurns, angular) < 1e-9)
        #expect(circularDistance(clock.colorTurns, color) < 1e-9)
        #expect(circularDistance(Double(clock.angularPhase), angular) < Double(Float(1).ulp))
        #expect(circularDistance(Double(clock.colorPhase), color) < Double(Float(1).ulp))
    }

    private func expectPeriodicProjection(_ clock: PrismBoundedClock, seconds: Double) {
        // Closed-form references check the real clock; no shader or GPU is invoked here.
        let angular = seconds * 0.19 / (200 * Double.pi)
        let color = seconds * 0.19 / 1_000
        let angularRates = [8, 10, 12, 13, 14, 16, 18, 19, 20, 21, 22, 23, 24, 27, 29, 30,
                            31, 32, 34, 40, 42, 43, 48, 50, 55, 58, 60, 65, 67, 70, 100, 130]
        for rate in angularRates {
            let expected = angular * Double(rate) * 2 * Double.pi
            let actual = Double(clock.angularPhase) * Double(rate) * 2 * Double.pi
            let bound = Double(Float(1).ulp) * Double(rate) * Double.pi + 1e-8
            #expect(abs(sin(actual) - sin(expected)) < bound)
            #expect(abs(cos(actual) - cos(expected)) < bound)
        }
        for rate in [10, 15, 18, 20, 25, 50] {
            #expect(circularDistance(Double(clock.colorPhase) * Double(rate), color * Double(rate))
                    < Double(Float(1).ulp) * Double(rate) / 2 + 1e-9)
        }
    }

    private func circularDistance(_ first: Double, _ second: Double) -> Double {
        let difference = abs(first - second)
        let fraction = difference - floor(difference)
        return min(fraction, 1 - fraction)
    }
}
