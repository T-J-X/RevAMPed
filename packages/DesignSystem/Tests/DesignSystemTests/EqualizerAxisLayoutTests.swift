import Foundation
import Testing
@testable import DesignSystem

@Suite("Measured equalizer axes")
struct EqualizerAxisLayoutTests {
    typealias Tick = EqualizerAxisLayout.Tick
    typealias Scale = EqualizerAxisLayout.Scale

    @Test func compactAndSpokenValuesPreserveTheActualEndpoint() {
        let locale = Locale(identifier: "en_US")
        #expect(Scale.label(3_996, locale: locale) == "3,996 Hz")
        #expect(Scale.label(4_000.45, locale: locale) == "4,000.45 Hz")
        #expect(Scale.label(9_999, locale: locale) == "9,999 Hz")
        #expect(Scale.label(10_000, locale: locale) == "10 kHz")
        #expect(Scale.hertz(10_000, locale: locale) == "10,000")
        #expect(Scale.hertz(16_000.45, locale: Locale(identifier: "de_DE")) == "16.000,45")
    }

    @Test func invalidLimitsCannotProduceAChart() {
        for value in [Double.nan, .infinity, -.infinity, 0] {
            #expect(Scale(lowerDB: -24, upperDB: 12, upperFrequency: value) == nil)
            #expect(Scale(lowerDB: value, upperDB: 12, upperFrequency: 20_000) == nil)
            #expect(Scale(lowerDB: -24, upperDB: value, upperFrequency: 20_000) == nil)
        }
        #expect(Scale(lowerDB: -24, upperDB: 12, upperFrequency: 20) == nil)
        #expect(Scale(lowerDB: -.greatestFiniteMagnitude, upperDB: .greatestFiniteMagnitude,
                      upperFrequency: 20_000) == nil)
    }

    @Test(arguments: [3_996.0, 4_000.45, 7_992, 8_000.45, 9_999, 10_000, 10_000.01, 16_000.45, 20_000])
    func bothPlayersUseMeasuredCurveLimits(_ top: Double) throws {
        let scale = try #require(Scale(lowerDB: -48, upperDB: 12, upperFrequency: top))
        #expect(Array(scale.levels.prefix(3)) == [12, -48, 0])
        #expect(Array(scale.frequencies.prefix(2)) == [20, top])
        #expect(Set(scale.levels).count == scale.levels.count)
        #expect(Set(scale.frequencies).count == scale.frequencies.count)
        #expect(scale.levelFraction(-48) == 1 && scale.levelFraction(12) == 0)
        #expect(scale.frequencyFraction(20) == 0 && scale.frequencyFraction(top) == 1)
        #expect(abs(scale.frequencyFraction(sqrt(20 * top)) - 0.5) < 0.000001)

        for multiplier in [CGFloat(1), 1.75, 3.25] {
            let levels = scale.levels.map {
                Tick(fraction: scale.levelFraction($0), size: CGSize(width: 45 * multiplier, height: 14 * multiplier))
            }
            let frequencies = scale.frequencies.map {
                Tick(fraction: scale.frequencyFraction($0), size: CGSize(width: 61 * multiplier, height: 14 * multiplier))
            }
            for size in [CGSize(width: 268, height: 116), CGSize(width: 490, height: 116),
                         CGSize(width: 292, height: 190), CGSize(width: 760, height: 290)] {
                let result = try #require(EqualizerAxisLayout(size: size, levels: levels, frequencies: frequencies))
                if size.width == 760 {
                    #expect(result.levels.prefix(2).compactMap { $0 }.count == 2)
                    #expect(result.frequencies.prefix(2).compactMap { $0 }.count == 2)
                }
                let occupied = (result.levels + result.frequencies).compactMap { $0 }
                for (index, rect) in occupied.enumerated() {
                    #expect(CGRect(origin: .zero, size: size).contains(rect))
                    #expect(!result.plot.intersects(rect))
                    #expect(!occupied.dropFirst(index + 1).contains { rect.intersects($0) })
                }
            }
        }
    }

    private func layout(_ size: CGSize, scale: CGFloat = 1) throws -> EqualizerAxisLayout {
        let levels = [CGFloat(0), 1, 1 / 3].map {
            Tick(fraction: $0, size: CGSize(width: 42 * scale, height: 14 * scale))
        }
        let labels: [(CGFloat, CGFloat)] = [(0, 33), (1, 59), (0.233, 24), (0.566, 22), (0.9, 28)]
        let frequencies = labels.map {
            Tick(fraction: $0.0, size: CGSize(width: $0.1 * scale, height: 14 * scale))
        }
        return try #require(EqualizerAxisLayout(size: size, levels: levels, frequencies: frequencies))
    }

    @Test func prioritizesEndpointsOverCrowdedIntermediateTicks() throws {
        let regular = try layout(CGSize(width: 292, height: 190))
        #expect(regular.frequencies.map { $0 != nil } == [true, true, true, true, false])
        #expect(regular.levels.compactMap { $0 }.count == 3)
        let first = try #require(regular.frequencies[0])
        let last = try #require(regular.frequencies[1])
        #expect(first.minX == regular.plot.minX)
        #expect(last.maxX == regular.plot.maxX)
        let wide = try layout(CGSize(width: 880, height: 260))
        #expect(wide.frequencies.allSatisfy { $0 != nil })
        let narrow = try layout(CGSize(width: 200, height: 290), scale: 2.5)
        #expect(narrow.frequencies.filter { $0 != nil }.count < 2)
        #expect(narrow.plot.width >= 64)
    }

    @Test func scaledLabelsStayWithinTheCanvasAndClearOfEachOtherAndTheCurve() throws {
        for width in [CGFloat(32), 72, 103.5, 160, 218, 310.75, 448, 840] {
            for height in [CGFloat(32), 71, 190, 290] {
                for scale in [CGFloat(0.8), 1, 1.5, 2.75, 4, 6] {
                    let size = CGSize(width: width, height: height)
                    let result = try layout(size, scale: scale)
                    let bounds = CGRect(origin: .zero, size: size)
                    #expect(!result.plot.isEmpty && bounds.contains(result.plot))
                    let labels = (result.frequencies + result.levels).compactMap { $0 }
                    for (index, label) in labels.enumerated() {
                        #expect(bounds.contains(label))
                        #expect(!result.plot.intersects(label))
                        #expect(!labels.dropFirst(index + 1).contains { label.intersects($0) })
                    }
                }
            }
        }
    }

    @Test func nonfiniteClippedOrDuplicateLabelsNeverTakeSpaceFromValidEndpoints() throws {
        let size = CGSize(width: 280, height: 180)
        let label = CGSize(width: 28, height: 14)
        let invalid = [CGFloat.nan, .infinity, -.infinity, 1.1, -1].map { Tick(fraction: $0, size: label) }
            + [Tick(fraction: 0, size: .zero), Tick(fraction: 1, size: CGSize(width: 5, height: CGFloat.nan)),
               Tick(fraction: 0, size: CGSize(width: 300, height: 15))]
        let endpoints = [Tick(fraction: 0, size: label), Tick(fraction: 1, size: label)]
        let ticks = invalid + endpoints + endpoints
        let result = try #require(EqualizerAxisLayout(size: size, levels: ticks, frequencies: ticks))
        let expected = try #require(EqualizerAxisLayout(size: size, levels: endpoints, frequencies: endpoints))
        #expect(result.plot == expected.plot)
        for axis in [result.levels, result.frequencies] {
            #expect(axis.count == ticks.count)
            #expect(axis.prefix(invalid.count).allSatisfy { $0 == nil })
            #expect(axis.dropFirst(invalid.count).map { $0 != nil } == [true, true, false, false])
        }
        for value in [CGFloat.nan, .infinity, -.infinity, -1, 0, 31.99] {
            #expect(EqualizerAxisLayout(size: CGSize(width: value, height: 88), levels: [], frequencies: []) == nil)
            #expect(EqualizerAxisLayout(size: CGSize(width: 88, height: value), levels: [], frequencies: []) == nil)
        }
    }
}
