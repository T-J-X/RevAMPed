import CoreGraphics
import CryptoKit
import Foundation
import ImageIO
import RevAMPedDomain
import Testing
import UniformTypeIdentifiers
@testable import ArtworkKit

@Suite("Artwork palette extraction and isolation")
struct ArtworkPaletteTests {
    private let source = MediaID(account: "palette-fixture", server: "fixture-server", library: "music", key: "one")

    private func track(key: String = "one", path: String = "/library/metadata/one/thumb") -> Track {
        Track(id: MediaID(account: source.account, server: source.server, library: source.library, key: key),
              title: "Palette fixture", artist: "Fixture", album: "Fixture", artworkPath: path)
    }

    private func request(path: String = "/library/metadata/one/thumb") -> AuthorizedRequest {
        AuthorizedRequest(url: URL(string: "https://fixture.invalid" + path)!, headers: [:])
    }

    private func image(_ draw: (CGContext) -> Void) throws -> Data {
        let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        let context = try #require(CGContext(data: nil, width: 32, height: 32, bitsPerComponent: 8,
                                           bytesPerRow: 32 * 4, space: space,
                                           bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        draw(context)
        let image = try #require(context.makeImage())
        let output = NSMutableData()
        let destination = try #require(CGImageDestinationCreateWithData(output, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        #expect(CGImageDestinationFinalize(destination))
        return output as Data
    }

    private func solid(red: CGFloat, green: CGFloat, blue: CGFloat, alpha: CGFloat = 1) throws -> Data {
        try image { context in
            context.setFillColor(sRGB(red: red, green: green, blue: blue, alpha: alpha))
            context.fill(CGRect(x: 0, y: 0, width: 32, height: 32))
        }
    }

    private func sRGB(red: CGFloat, green: CGFloat, blue: CGFloat, alpha: CGFloat = 1) -> CGColor {
        CGColor(colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!, components: [red, green, blue, alpha])!
    }

    private func root() -> URL {
        FileManager.default.temporaryDirectory.appending(path: "palette-tests-" + UUID().uuidString)
    }

    @Test func solidArtworkPreservesItsVisibleColorAndExactRevision() async throws {
        let data = try solid(red: 1, green: 0, blue: 0)
        let palette = try #require(await ArtworkPaletteExtractor.extract(from: data, source: source))
        #expect(palette.primary == ArtworkColor(red: 1, green: 0, blue: 0))
        #expect(palette.secondary == palette.primary)
        #expect(palette.accent == palette.primary)
        #expect(palette.source == source)
        #expect(palette.artworkRevision == SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined())
    }

    @Test func multicolorArtworkSelectsActualDistinctColorsDeterministically() async throws {
        let data = try image { context in
            context.setFillColor(sRGB(red: 1, green: 0, blue: 0))
            context.fill(CGRect(x: 0, y: 0, width: 32, height: 16))
            context.setFillColor(sRGB(red: 0, green: 1, blue: 0))
            context.fill(CGRect(x: 0, y: 16, width: 16, height: 16))
            context.setFillColor(sRGB(red: 0, green: 0, blue: 1))
            context.fill(CGRect(x: 16, y: 16, width: 16, height: 16))
        }
        let first = try #require(await ArtworkPaletteExtractor.extract(from: data, source: source))
        let second = try #require(await ArtworkPaletteExtractor.extract(from: data, source: source))
        #expect(first == second)
        #expect(first.primary == ArtworkColor(red: 1, green: 0, blue: 0))
        #expect(Set([first.primary, first.secondary, first.accent]) == Set([
            ArtworkColor(red: 1, green: 0, blue: 0), ArtworkColor(red: 0, green: 1, blue: 0), ArtworkColor(red: 0, green: 0, blue: 1)
        ]))
    }

    @Test func monochromeDoesNotInventColoredArtwork() async throws {
        let data = try image { context in
            for x in 0..<32 {
                let gray = CGFloat(x) / 31
                context.setFillColor(sRGB(red: gray, green: gray, blue: gray))
                context.fill(CGRect(x: x, y: 0, width: 1, height: 32))
            }
        }
        let palette = try #require(await ArtworkPaletteExtractor.extract(from: data, source: source))
        for color in [palette.primary, palette.secondary, palette.accent] {
            #expect(abs(color.red - color.green) < 0.001)
            #expect(abs(color.green - color.blue) < 0.001)
        }
    }

    @Test func continuousColorRegionsSurviveBesideAFlatDarkBackground() async throws {
        let data = try image { context in
            context.setFillColor(sRGB(red: 0.04, green: 0.06, blue: 0.15))
            context.fill(CGRect(x: 0, y: 0, width: 32, height: 32))
            // A continuous violet-to-coral region covers 37.5% of this sleeve. Its individual
            // RGB histogram bins each cover less than 2%; the visible region is not edge noise.
            for x in 0..<32 {
                for y in 0..<12 {
                    let position = CGFloat(x) / 31
                    let shade = 0.75 + 0.25 * CGFloat(y) / 11
                    context.setFillColor(sRGB(red: (0.3 + 0.65 * position) * shade,
                                             green: (0.12 + 0.2 * position) * shade,
                                             blue: (0.95 - 0.7 * position) * shade))
                    context.fill(CGRect(x: x, y: y, width: 1, height: 1))
                }
            }
        }
        let first = try #require(await ArtworkPaletteExtractor.extract(from: data, source: source))
        #expect(await ArtworkPaletteExtractor.extract(from: data, source: source) == first)
        #expect(first.primary.red < 0.1 && first.primary.green < 0.1 && first.primary.blue < 0.2)
        let colors = [first.secondary, first.accent]
        #expect(colors.contains { $0.red > 0.55 && $0.red > $0.blue })
        #expect(colors.contains { $0.blue > 0.55 && $0.blue > $0.red })
    }

    @Test func tinyHighContrastSpeckCannotBecomeTheAccent() async throws {
        let data = try image { context in
            context.setFillColor(sRGB(red: 0.04, green: 0.06, blue: 0.15))
            context.fill(CGRect(x: 0, y: 0, width: 32, height: 32))
            context.setFillColor(sRGB(red: 1, green: 0, blue: 0))
            context.fill(CGRect(x: 0, y: 0, width: 1, height: 1))
        }
        let palette = try #require(await ArtworkPaletteExtractor.extract(from: data, source: source))
        #expect(palette.secondary == palette.primary)
        #expect(palette.accent == palette.primary)
        #expect(palette.primary.red < 0.1)
    }

    @Test func transparencyIsIgnoredAndPartialAlphaIsUnpremultiplied() async throws {
        let clear = try solid(red: 0, green: 0, blue: 1, alpha: 0)
        #expect(await ArtworkPaletteExtractor.extract(from: clear, source: source) == nil)
        let halfRed = try solid(red: 1, green: 0, blue: 0, alpha: 0.5)
        let palette = try #require(await ArtworkPaletteExtractor.extract(from: halfRed, source: source))
        #expect(palette.primary.red > 0.99)
        #expect(palette.primary.green < 0.01)
        #expect(palette.primary.blue < 0.01)
    }

    @Test func corruptOversizedAndCancelledInputYieldNoPalette() async throws {
        #expect(await ArtworkPaletteExtractor.extract(from: Data("corrupt image".utf8), source: source) == nil)
        #expect(await ArtworkPaletteExtractor.extract(from: Data(repeating: 0, count: ArtworkDecoder.maximumInputBytes + 1), source: source) == nil)
        let data = try solid(red: 0, green: 1, blue: 0)
        let source = self.source
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return await ArtworkPaletteExtractor.extract(from: data, source: source)
        }
        #expect(await task.value == nil)
    }

    @Test func cachedPaletteRebindsSharedCoverSourceAndRefreshChangesRevision() async throws {
        let root = root()
        defer { try? FileManager.default.removeItem(at: root) }
        let red = try solid(red: 1, green: 0, blue: 0)
        let blue = try solid(red: 0, green: 0, blue: 1)
        let loader = PaletteImageLoader(data: red)
        let store = ArtworkStore(root: root, maxMemoryBytes: 1_048_576, maxDiskBytes: 0) { _, _ in await loader.load() }
        let first = try #require(await store.palette(for: track(), request: request()))
        let sibling = try #require(await store.palette(for: track(key: "two"), request: nil))
        #expect(sibling.source.key == "two")
        #expect(sibling.artworkRevision == first.artworkRevision)
        #expect(await loader.calls == 1)
        await loader.replace(with: blue)
        #expect(await store.refreshImageData(for: track(), request: request()) == blue)
        let refreshed = try #require(await store.palette(for: track(), request: nil))
        #expect(refreshed.primary.blue > 0.99)
        #expect(refreshed.artworkRevision != first.artworkRevision)
    }

    @Test func accountClearRejectsLatePaletteExtraction() async throws {
        let root = root()
        defer { try? FileManager.default.removeItem(at: root) }
        let data = try solid(red: 1, green: 0, blue: 0)
        let gate = PaletteGate()
        let store = ArtworkStore(root: root, maxMemoryBytes: 1_048_576, maxDiskBytes: 0, paletteExtractor: { data, source in
            let palette = await ArtworkPaletteExtractor.extract(from: data, source: source)
            return await gate.capture(palette)
        }, loader: { _, _ in data })
        let track = track()
        let request = request()
        let pending = Task { await store.palette(for: track, request: request) }
        await gate.waitUntilStarted()
        await store.clear(account: track.id.account)
        await gate.finish()
        #expect(await pending.value == nil)
        #expect(await store.palette(for: track, request: nil) == nil)
    }

    @Test func refreshRejectsOlderPaletteCompletion() async throws {
        let root = root()
        defer { try? FileManager.default.removeItem(at: root) }
        let red = try solid(red: 1, green: 0, blue: 0)
        let blue = try solid(red: 0, green: 0, blue: 1)
        let loader = PaletteImageLoader(data: red)
        let gate = PaletteGate()
        let store = ArtworkStore(root: root, maxMemoryBytes: 1_048_576, maxDiskBytes: 0, paletteExtractor: { data, source in
            let palette = await ArtworkPaletteExtractor.extract(from: data, source: source)
            return await gate.capture(palette)
        }, loader: { _, _ in await loader.load() })
        let track = track()
        let request = request()
        let pending = Task { await store.palette(for: track, request: request) }
        await gate.waitUntilStarted()
        await loader.replace(with: blue)
        #expect(await store.refreshImageData(for: track, request: request) == blue)
        let current = try #require(await store.palette(for: track, request: nil))
        #expect(current.primary.blue > 0.99)
        await gate.finish()
        #expect(await pending.value == nil)
        #expect(await store.palette(for: track, request: nil) == current)
    }

    @Test func paletteCacheHasAFixedBoundAndClearMemoryReleasesIt() async throws {
        let root = root()
        defer { try? FileManager.default.removeItem(at: root) }
        let data = try solid(red: 1, green: 0, blue: 0)
        let store = ArtworkStore(root: root, maxMemoryBytes: 0, maxDiskBytes: 0) { _, _ in data }
        for index in 0..<129 {
            let path = "/library/metadata/\(index)/thumb"
            #expect(await store.palette(for: track(path: path), request: request(path: path)) != nil)
        }
        #expect(await store.palette(for: track(path: "/library/metadata/0/thumb"), request: nil) == nil)
        #expect(await store.palette(for: track(path: "/library/metadata/128/thumb"), request: nil) != nil)
        await store.clearMemory()
        #expect(await store.palette(for: track(path: "/library/metadata/128/thumb"), request: nil) == nil)
    }
}

private actor PaletteImageLoader {
    private var data: Data
    private(set) var calls = 0
    init(data: Data) { self.data = data }
    func load() -> Data { calls += 1; return data }
    func replace(with data: Data) { self.data = data }
}

private actor PaletteGate {
    private var result: ArtworkPalette?
    private var completion: CheckedContinuation<ArtworkPalette?, Never>?
    private var started: [CheckedContinuation<Void, Never>] = []
    private var calls = 0

    func capture(_ palette: ArtworkPalette?) async -> ArtworkPalette? {
        calls += 1
        if calls > 1 { return palette }
        result = palette
        return await withCheckedContinuation { continuation in
            completion = continuation
            started.forEach { $0.resume() }
            started.removeAll()
        }
    }

    func waitUntilStarted() async {
        if calls > 0 { return }
        await withCheckedContinuation { started.append($0) }
    }

    func finish() { completion?.resume(returning: result); completion = nil }
}
