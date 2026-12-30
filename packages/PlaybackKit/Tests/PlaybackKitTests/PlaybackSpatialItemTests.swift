#if canImport(AVFoundation)
import AVFoundation
import Foundation
import Testing
@testable import PlaybackKit

/// Uses only local synthetic samples. The metadata test deliberately injects
/// format evidence and makes no claim of a Dolby decoder or physical output.
@Suite("Native spatial item handoff")
@MainActor
struct PlaybackSpatialItemTests {
    @Test func stereoThenReservedThenStereoNeverReusesAMix() async throws {
        let fixture = try PCMDecodeFile()
        defer { fixture.remove() }
        let url = fixture.url
        let asset = AVURLAsset(url: url)
        let stereo = try await PlaybackSpatialProbe.inspect(asset) { true }
        #expect(stereo == .ordinary(channels: 2))
        let first = PlaybackSpatialItem(asset: asset, path: stereo, preference: .systemDefault, settings: .flat)
        #expect(first.item.asset === asset)
        #expect(first.tap != nil && first.item.audioMix != nil && !first.tapFailed)
        #expect(first.item.allowedAudioSpatializationFormats == first.systemFormats)
        PlaybackSpatialItem.apply(.includeStereo, path: stereo, to: first.item, systemFormats: first.systemFormats)
        #expect(first.item.allowedAudioSpatializationFormats == .monoStereoAndMultichannel)
        PlaybackSpatialItem.apply(.off, path: stereo, to: first.item, systemFormats: first.systemFormats)
        #expect(first.item.allowedAudioSpatializationFormats.isEmpty)
        PlaybackSpatialItem.apply(.systemDefault, path: stereo, to: first.item, systemFormats: first.systemFormats)
        #expect(first.item.allowedAudioSpatializationFormats == first.systemFormats)

        for path in [PlaybackSignalPath.joc(decoder: .core), .multichannel(channels: 6),
                     .protectedContent, .binaural, .unverified] {
            let reserved = PlaybackSpatialItem(asset: asset, path: path, preference: .includeStereo, settings: .bassBoost)
            #expect(reserved.item.asset === asset)
            #expect(reserved.tap == nil && reserved.item.audioMix == nil && !reserved.tapFailed)
            #expect(reserved.item.allowedAudioSpatializationFormats == (path == .binaural ? [] : reserved.systemFormats))
        }
        let next = PlaybackSpatialItem(asset: asset, path: stereo, preference: .includeStereo, settings: .vocal)
        #expect(next.tap != nil && next.item.audioMix != nil && next.tap !== first.tap)
        #expect(next.item !== first.item)
    }

    @Test func retirementBetweenMetadataReadsDiscardsTheResult() async throws {
        let fixture = try PCMDecodeFile()
        defer { fixture.remove() }
        let url = fixture.url
        for limit in [0, 1, 2, 3] {
            let asset = AVURLAsset(url: url)
            var checks = 0
            do {
                _ = try await PlaybackSpatialProbe.inspect(asset) {
                    checks += 1
                    return checks <= limit
                }
                Issue.record("A retired asset published format evidence")
            } catch is CancellationError {
                #expect(checks > limit)
            } catch {
                Issue.record("Metadata cancellation was reported as a decoder error")
            }
        }
    }
}
#endif
