import Foundation
import RevAMPedDomain
import Testing
@testable import ArtworkKit

@Suite("Artwork palette from premultiplied sRGB samples")
struct ArtworkPalettePixelTests {
    private let source = MediaID(account: "fixture", server: "server", library: "music", key: "one")
    private let red = ArtworkColor(red: 1, green: 0, blue: 0)
    private let green = ArtworkColor(red: 0, green: 1, blue: 0)
    private let blue = ArtworkColor(red: 0, green: 0, blue: 1)

    private func palette(_ rgba: [UInt8], width: Int, height: Int = 1,
                         data: Data = Data("abc".utf8)) -> ArtworkPalette? {
        ArtworkPaletteExtractor.extract(premultipliedRGBA: rgba, width: width, height: height,
                                        artworkData: data, source: source)
    }

    @Test func invisiblePixelsAreIgnoredAndTheFirstVisibleAlphaIsUnpremultiplied() throws {
        let hidden: [UInt8] = [0, 0, 0, 0, 0, 0, 31, 31]
        #expect(palette(hidden, width: 2) == nil)
        let result = try #require(palette(hidden + [32, 16, 0, 32], width: 3))
        #expect(result.primary == ArtworkColor(red: 1, green: 0.5, blue: 0))
        #expect(result.secondary == result.primary)
        #expect(result.accent == result.primary)
    }

    @Test func coverageOutweighsPixelCount() throws {
        let result = try #require(palette([0, 64, 0, 64, 255, 0, 0, 255, 0, 64, 0, 64], width: 3))
        #expect(result.primary == red)
        #expect(result.secondary == green)
        #expect(result.accent == red)
    }

    @Test func saturatedTiesUseStableColorOrder() throws {
        let r: [UInt8] = [255, 0, 0, 255]
        let g: [UInt8] = [0, 255, 0, 255]
        let b: [UInt8] = [0, 0, 255, 255]
        let result = try #require(palette(r + g + b, width: 3))
        #expect(result.primary == blue)
        #expect(result.secondary == green)
        #expect(result.accent == red)
        #expect(palette(b + r + g, width: 3) == result)
        #expect(palette(g + b + r, width: 1, height: 3) == result)
    }

    @Test func equalAlphaSumsKeepTheSameDominantColorInAnyOrder() throws {
        // Each color covers exactly 104 alpha units. Check all accumulation orders per bin.
        let orders: [[UInt8]] = [[32, 35, 37], [32, 37, 35], [35, 32, 37],
                                 [35, 37, 32], [37, 32, 35], [37, 35, 32]]
        for reds in orders {
            for blues in orders {
                let samples: [UInt8] = reds.flatMap { [$0, 0, 0, $0] } + blues.flatMap { [0, 0, $0, $0] }
                let result = try #require(palette(samples, width: 6))
                #expect(result.primary == blue)
                #expect(result.secondary == red)
            }
        }
    }

    @Test func twoPercentCoverageIsInclusiveAtEveryVisibleOpacity() throws {
        for alpha in UInt8(32)...255 {
            let background: [UInt8] = [alpha, 0, 0, alpha]
            let highlight: [UInt8] = [0, 0, alpha, alpha]
            let samples = Array(repeating: background, count: 98).flatMap { $0 } + highlight + highlight
            let result = try #require(palette(samples, width: 10, height: 10))
            #expect(result.primary == red)
            #expect(result.secondary == blue, "opacity \(alpha)")
        }
    }

    @Test func oneAlphaUnitSeparatesHighlightsFromSpecks() throws {
        let background: [UInt8] = [128, 0, 0, 128]
        let samples: [UInt8] = Array(repeating: background, count: 98).flatMap { $0 } + [0, 0, 128, 128]
        let below = try #require(palette(samples + [0, 0, 127, 127], width: 10, height: 10))
        let above = try #require(palette(samples + [0, 0, 129, 129], width: 10, height: 10))
        #expect(below.secondary == red)
        #expect(below.accent == red)
        #expect(above.secondary == blue)
    }

    @Test func fullSizeGrayscaleRampRemainsNeutralAfterClustering() throws {
        var rgba: [UInt8] = []
        for index in 0..<1024 {
            let level = UInt8(index % 256)
            rgba += [level, level, level, 255]
        }
        let result = try #require(palette(rgba, width: 32, height: 32))
        #expect(result.primary != result.secondary)
        for color in [result.primary, result.secondary, result.accent] {
            #expect(color.red == color.green)
            #expect(color.green == color.blue)
        }
        #expect(palette(rgba, width: 32, height: 32) == result)
    }

    @Test func revisionUsesOriginalBytesAndSourceRemainsAccountScoped() throws {
        let pixel: [UInt8] = [255, 0, 0, 255]
        let original = try #require(palette(pixel, width: 1))
        #expect(original.source == source)
        #expect(original.artworkRevision == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
        let changed = try #require(palette(pixel, width: 1, data: Data("abcd".utf8)))
        #expect(changed.primary == original.primary)
        #expect(changed.artworkRevision != original.artworkRevision)
        let other = MediaID(account: "another", server: source.server, library: source.library, key: source.key)
        let rebound = try #require(ArtworkPaletteExtractor.extract(
            premultipliedRGBA: pixel, width: 1, height: 1, artworkData: Data("abc".utf8), source: other))
        #expect(rebound.source == other)
        #expect(rebound.artworkRevision == original.artworkRevision)
        #expect(rebound != original)
    }

    @Test func invalidDimensionsAndByteCountsAreRejectedBeforeSampling() {
        let pixel: [UInt8] = [255, 0, 0, 255]
        for (width, height) in [(0, 1), (1, 0), (-1, -1), (Int.min, 1), (Int.max, Int.max)] {
            #expect(palette(pixel, width: width, height: height) == nil)
        }
        let strip = Array(repeating: pixel, count: 33).flatMap { $0 }
        #expect(palette(strip, width: 33) == nil)
        #expect(palette(strip, width: 1, height: 33) == nil)
        #expect(palette([], width: 1) == nil)
        #expect(palette([255, 0, 0], width: 1) == nil)
        #expect(palette(pixel + [0], width: 1) == nil)
        #expect(palette(pixel, width: 1, height: 2) == nil)
        #expect(palette(pixel, width: 1, data: Data()) == nil)
        let oversized = Data(repeating: 0, count: 12 * 1024 * 1024 + 1)
        #expect(palette(pixel, width: 1, data: oversized) == nil)
    }

    @Test func cancelledWorkReturnsNoPalette() async {
        let source = self.source
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return ArtworkPaletteExtractor.extract(premultipliedRGBA: [255, 0, 0, 255], width: 1, height: 1,
                                                  artworkData: Data("abc".utf8), source: source)
        }
        #expect(await task.value == nil)
    }
}
