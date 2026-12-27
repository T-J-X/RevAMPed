import Foundation
import RevAMPedDomain
import Testing
@testable import LibraryStore

/// Constant and impulse PCM only. No library, service, device or audio output.
@Suite("Packed high resolution originals")
struct HighResolutionImportTests {
    private func fixture(rate: Int, depth: Int) -> Data {
        let frames = 4_100, channels = 2, stride = channels * (depth / 8)
        var data = Data()
        func bytes(_ text: String) { data.append(contentsOf: text.utf8) }
        func value(_ n: Int, count: Int) {
            for k in 0..<count { data.append(UInt8(truncatingIfNeeded: n >> (8 * k))) }
        }
        bytes("RIFF"); value(36 + frames * stride, count: 4); bytes("WAVEfmt "); value(16, count: 4)
        value(1, count: 2); value(channels, count: 2); value(rate, count: 4); value(rate * stride, count: 4)
        value(stride, count: 2); value(depth, count: 2); bytes("data"); value(frames * stride, count: 4)
        let maximum = (1 << (depth - 1)) - 1
        for index in 0..<frames {
            value(index == 5 ? maximum : -1, count: depth / 8)
            value(index == 7 ? -maximum - 1 : 1, count: depth / 8)
        }
        return data
    }

    @Test(arguments: [44_100, 48_000, 96_000, 192_000], [16, 24, 32])
    func selectedOriginalSurvivesColdReopenAndIndependentPins(rate: Int, depth: Int) async throws {
        let folder = try LocalMusicFixtures.directory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let original = fixture(rate: rate, depth: depth)
        let file = folder.appendingPathComponent("generated-impulse.wav")
        try original.write(to: file)
        let store = try LibraryStore(root: folder)
        let library = try await store.deviceLibrary()
        let batch = try await store.importLocalMusic([file], into: library, batchID: UUID(), policy: LocalMusicFixtures.policy)
        try #require(batch.outcomes.first?.disposition == .imported)
        let reopened = try LibraryStore(root: folder)
        let record = try #require(await reopened.localMusic(in: library).first)
        #expect(record.sourceFormat.sampleRate == Double(rate))
        #expect(record.sourceFormat.bitDepth == depth && record.sourceFormat.channels == 2)
        #expect(record.originalSHA256 == LocalMusicFixtures.hash(original))
        #expect(record.decoder.decodedFrames > 0 && record.decoder.decodedFrames <= 4_096)
        let first = try #require(await reopened.acquireLocalMusicPlaybackLease(for: record.id, in: library))
        let second = try #require(await reopened.acquireLocalMusicPlaybackLease(for: record.id, in: library))
        try await reopened.releasePlaybackLease(first.id)
        #expect(try Data(contentsOf: second.url) == original)
        try await reopened.releasePlaybackLease(second.id)
        #expect(try Data(contentsOf: file) == original)
    }

    #if os(Linux)
    @Test(arguments: [16, 24, 32])
    func portablePackedSampleSignAndLeastSignificantBits(depth: Int) {
        let bytes = depth / 8, data = fixture(rate: 96_000, depth: depth)
        let unit = 1.0 / Double(1 << (depth - 1))
        func sample(_ frame: Int, _ channel: Int) -> Double {
            PortableWaveInspector.sample(data, at: 44 + (frame * 2 + channel) * bytes, bytes: bytes)
        }
        #expect(sample(0, 0) == -unit && sample(0, 1) == unit)
        #expect(sample(5, 0) == 1 - unit)
        #expect(sample(7, 1) == -1)
    }
    #endif
}
