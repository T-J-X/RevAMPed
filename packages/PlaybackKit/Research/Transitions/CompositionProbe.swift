import AudioDSP
import AVFoundation
import CryptoKit
import Foundation
import MediaToolbox

// Isolated research executable. No production dependency or behavior is changed.
// The reader's deprecated synchronous pull API is intentionally contained here.
enum CompositionProbeError: Error { case invalid(String) }

struct CompositionCase: Codable {
    let name: String
    let expectedFrames: Int
    let capturedFrames: Int
    let maximumAbsoluteError: Double
    let firstDifferentFrame: Int?
    let differingSamples: Int
    let timestampDiscontinuities: Int
    let referenceSHA256: String
    let capturedSHA256: String
    let tolerance: Double
    let passed: Bool
}

struct CompositionReport: Codable {
    let generatedAt: String
    let os: String
    let sampleRate: Int
    let splitFrame: Int
    let overlapFrames: Int
    let cases: [CompositionCase]
    let mutedPlayerTap: [String: String]
    let limitations: [String]
}

@main @MainActor
struct CompositionProbe {
    static let rate: Int32 = 48_000
    static let split = 53_123
    static let total = 121_037
    static let overlap = 12_347

    static func time(_ frame: Int) -> CMTime { CMTime(value: Int64(frame), timescale: rate) }
    static func hash(_ pcm: [Float]) -> String {
        pcm.withUnsafeBytes { SHA256.hash(data: Data($0)).map { String(format: "%02x", $0) }.joined() }
    }

    static func writeCAF(_ pcm: [Float], to url: URL) throws {
        let format = AVAudioFormat(standardFormatWithSampleRate: Double(rate), channels: 2)!
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(pcm.count / 2))!
        buffer.frameLength = buffer.frameCapacity
        for frame in 0..<Int(buffer.frameLength) {
            buffer.floatChannelData![0][frame] = pcm[frame * 2]
            buffer.floatChannelData![1][frame] = pcm[frame * 2 + 1]
        }
        var fileSettings = format.settings
        fileSettings[AVLinearPCMIsNonInterleaved] = false
        let file = try AVAudioFile(forWriting: url, settings: fileSettings)
        try file.write(from: buffer)
    }

    // Deterministic, independently generated rights-free material. Continuous through split.
    static func reference() -> [Float] {
        var result = [Float](); result.reserveCapacity(total * 2)
        for frame in 0..<total {
            let t = Double(frame) / Double(rate)
            result.append(Float(0.22 * sin(2 * .pi * 431 * t) + 0.03 * cos(2 * .pi * 1327 * t)))
            result.append(Float(0.19 * sin(2 * .pi * 719 * t) - 0.04 * cos(2 * .pi * 1981 * t)))
        }
        return result
    }

    static func asset(_ url: URL) async throws -> AVURLAsset {
        let asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        guard try await asset.load(.isComposable) else { throw CompositionProbeError.invalid("Local PCM asset not composable") }
        let tracks = try await asset.loadTracks(withMediaType: .audio)
        guard tracks.count == 1 else { throw CompositionProbeError.invalid("Expected one PCM track") }
        _ = try await tracks[0].load(.formatDescriptions)
        return asset
    }

    static func composition(a: AVURLAsset, b: AVURLAsset, overlapFrames: Int) async throws -> (AVComposition, AVAudioMix?) {
        let composition = AVMutableComposition()
        let aLength = CMTimeRange(start: .zero, duration: time(split))
        let bLength = CMTimeRange(start: .zero, duration: time(total - split))
        if overlapFrames == 0 {
            try await composition.insertTimeRange(aLength, of: a, at: .zero)
            try await composition.insertTimeRange(bLength, of: b, at: time(split))
            return (composition.copy() as! AVComposition, nil)
        }
        let aSource = try await a.loadTracks(withMediaType: .audio)[0]
        let bSource = try await b.loadTracks(withMediaType: .audio)[0]
        let aTrack = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid)!
        let bTrack = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid)!
        try aTrack.insertTimeRange(aLength, of: aSource, at: .zero)
        try bTrack.insertTimeRange(bLength, of: bSource, at: time(split - overlapFrames))
        let fadeRange = CMTimeRange(start: time(split - overlapFrames), duration: time(overlapFrames))
        let aParameters = AVMutableAudioMixInputParameters(track: aTrack)
        let bParameters = AVMutableAudioMixInputParameters(track: bTrack)
        aParameters.setVolume(1, at: .zero)
        aParameters.setVolumeRamp(fromStartVolume: 1, toEndVolume: 0, timeRange: fadeRange)
        bParameters.setVolume(0, at: .zero)
        bParameters.setVolumeRamp(fromStartVolume: 0, toEndVolume: 1, timeRange: fadeRange)
        let mix = AVMutableAudioMix(); mix.inputParameters = [aParameters, bParameters]
        return (composition.copy() as! AVComposition, mix)
    }

    static func capture(_ composition: AVComposition, mix: AVAudioMix?) async throws -> ([Float], Int) {
        let reader = try AVAssetReader(asset: composition)
        let tracks = try await reader.asset.loadTracks(withMediaType: .audio)
        let settings: [String: Any] = [AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: Double(rate), AVNumberOfChannelsKey: 2,
            AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsNonInterleaved: false, AVLinearPCMIsBigEndianKey: false]
        let output = AVAssetReaderAudioMixOutput(audioTracks: tracks, audioSettings: settings)
        output.audioMix = mix
        guard reader.canAdd(output) else { throw CompositionProbeError.invalid("Reader rejected mix output") }
        reader.add(output)
        guard reader.startReading() else { throw reader.error ?? CompositionProbeError.invalid("Reader did not start") }
        var pcm = [Float](); var discontinuities = 0; var nextFrame: Int64 = 0
        while let sample = output.copyNextSampleBuffer() {
            let frames = CMSampleBufferGetNumSamples(sample)
            if frames == 0 { continue }
            let start = CMTimeConvertScale(CMSampleBufferGetPresentationTimeStamp(sample), timescale: rate, method: .roundHalfAwayFromZero).value
            if start != nextFrame { discontinuities += 1 }
            nextFrame = start + Int64(frames)
            guard let format = CMSampleBufferGetFormatDescription(sample),
                  let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(format),
                  asbd.pointee.mSampleRate == Double(rate), asbd.pointee.mChannelsPerFrame == 2,
                  asbd.pointee.mBitsPerChannel == 32,
                  asbd.pointee.mFormatFlags & kAudioFormatFlagIsFloat != 0,
                  asbd.pointee.mFormatFlags & kAudioFormatFlagIsNonInterleaved == 0,
                  let block = CMSampleBufferGetDataBuffer(sample) else {
                throw CompositionProbeError.invalid("Reader returned unexpected PCM layout")
            }
            var chunk = [Float](repeating: 0, count: frames * 2)
            let status = chunk.withUnsafeMutableBytes {
                CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: $0.count, destination: $0.baseAddress!)
            }
            guard status == noErr else { throw CompositionProbeError.invalid("PCM copy failed") }
            pcm.append(contentsOf: chunk)
        }
        guard reader.status == .completed else { throw reader.error ?? CompositionProbeError.invalid("Reader did not complete") }
        return (pcm, discontinuities)
    }

    static func compare(name: String, expected: [Float], actual: [Float], discontinuities: Int, tolerance: Double) -> CompositionCase {
        var maximum = 0.0; var differing = 0; var first: Int?
        for index in 0..<min(expected.count, actual.count) {
            let error = abs(Double(expected[index]) - Double(actual[index]))
            maximum = max(maximum, error)
            if error > tolerance { differing += 1; if first == nil { first = index / 2 } }
        }
        return .init(name: name, expectedFrames: expected.count / 2, capturedFrames: actual.count / 2,
            maximumAbsoluteError: maximum, firstDifferentFrame: first, differingSamples: differing,
            timestampDiscontinuities: discontinuities, referenceSHA256: hash(expected), capturedSHA256: hash(actual),
            tolerance: tolerance, passed: expected.count == actual.count && differing == 0 && discontinuities == 0)
    }

    static func mutedTap(_ composition: AVComposition, mix: AVAudioMix?) async throws -> [String: String] {
        guard let state = REVEQCreate() else { throw CompositionProbeError.invalid("EQ allocation failed") }
        defer { REVEQRelease(state) }
        var rawTap: Unmanaged<MTAudioProcessingTap>?
        guard REVEQCreateTap(state, &rawTap) == noErr, let rawTap else { throw CompositionProbeError.invalid("Tap creation failed") }
        let tap = rawTap.takeRetainedValue()
        let parameters = AVMutableAudioMixInputParameters()
        parameters.trackID = AVAudioMixInputParametersTrackID.mixID.rawValue
        parameters.audioTapProcessor = tap
        let tappedMix = AVMutableAudioMix()
        tappedMix.inputParameters = (mix?.inputParameters ?? []) + [parameters]
        let item = AVPlayerItem(asset: composition); item.audioMix = tappedMix
        let player = AVPlayer(playerItem: item); player.isMuted = true
        player.automaticallyWaitsToMinimizeStalling = false
        player.play()
        defer { player.pause(); player.replaceCurrentItem(with: nil) }
        for _ in 0..<100 {
            try await Task.sleep(for: .milliseconds(25))
            if item.status == .failed { throw item.error ?? CompositionProbeError.invalid("Muted player failed") }
            let sampleRate = REVEQSampleRate(state)
            if sampleRate > 0 {
                var gains = [Double](repeating: 0, count: 10); gains[5] = 3
                var configuration = REVEQConfiguration()
                gains.withUnsafeBufferPointer { REVEQMakeConfiguration(sampleRate, $0.baseAddress!, -6, true, true, &configuration) }
                _ = REVEQPublish(state, &configuration)
                if REVEQIsProcessing(state) {
                    return ["status": "PASS", "scope": "Muted AVPlayer composition with a single postmix EQ tap; no output capture",
                        "sampleRate": String(sampleRate), "channels": String(REVEQChannelCount(state)),
                        "formatSupported": String(REVEQFormatSupported(state)), "processing": "true",
                        "sourceError": String(REVEQLastSourceError(state)), "overloads": String(REVEQOverloadCount(state))]
                }
            }
        }
        return ["status": "FAILED", "reason": "No processing observed before deadline", "sampleRate": String(REVEQSampleRate(state))]
    }

    static func main() async throws {
        let directory = URL(fileURLWithPath: CommandLine.arguments.dropFirst().first ?? ".build/composition-evidence", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let expected = reference()
        let aURL = directory.appendingPathComponent("split-a.caf")
        let bURL = directory.appendingPathComponent("split-b.caf")
        try writeCAF(expected, to: directory.appendingPathComponent("continuous-reference.caf"))
        try writeCAF(Array(expected[..<(split * 2)]), to: aURL)
        try writeCAF(Array(expected[(split * 2)...]), to: bURL)
        let a = try await asset(aURL); let b = try await asset(bURL)
        let adjacent = try await composition(a: a, b: b, overlapFrames: 0)
        let adjacencyCapture = try await capture(adjacent.0, mix: adjacent.1)
        try writeCAF(adjacencyCapture.0, to: directory.appendingPathComponent("adjacent-capture.caf"))
        let adjacentEvidence = compare(name: "adjacent PCM split", expected: expected, actual: adjacencyCapture.0, discontinuities: adjacencyCapture.1, tolerance: 0)
        let overlapComposition = try await composition(a: a, b: b, overlapFrames: overlap)
        let overlapCapture = try await capture(overlapComposition.0, mix: overlapComposition.1)
        var overlapExpected = [Float](repeating: 0, count: (total - overlap) * 2)
        var shiftedRampExpected = overlapExpected
        for frame in 0..<(total - overlap) {
            let phase = Double(frame - (split - overlap)) / Double(overlap)
            let aGain = Float(max(0, min(1, 1 - phase)))
            let bGain = Float(max(0, min(1, phase)))
            // Diagnostic hypothesis from the first capture; not an SDK guarantee.
            let shiftedPhase = Double(frame - (split - overlap) - 1) / Double(overlap - 1)
            let shiftedBGain = Float(max(0, min(1, shiftedPhase)))
            let shiftedAGain = 1 - shiftedBGain
            for channel in 0..<2 {
                if frame < split { overlapExpected[frame * 2 + channel] += expected[frame * 2 + channel] * aGain }
                if frame >= split - overlap { overlapExpected[frame * 2 + channel] += expected[(frame + overlap) * 2 + channel] * bGain }
                if frame < split { shiftedRampExpected[frame * 2 + channel] += expected[frame * 2 + channel] * shiftedAGain }
                if frame >= split - overlap { shiftedRampExpected[frame * 2 + channel] += expected[(frame + overlap) * 2 + channel] * shiftedBGain }
            }
        }
        try writeCAF(overlapExpected, to: directory.appendingPathComponent("linear-overlap-reference.caf"))
        try writeCAF(overlapCapture.0, to: directory.appendingPathComponent("linear-overlap-capture.caf"))
        let overlapEvidence = compare(name: "two-track linear overlap", expected: overlapExpected, actual: overlapCapture.0, discontinuities: overlapCapture.1, tolerance: 0.000002)
        let shiftedRampEvidence = compare(name: "diagnostic inferred one-frame-offset ramp, not public contract", expected: shiftedRampExpected, actual: overlapCapture.0, discontinuities: overlapCapture.1, tolerance: 0.000002)
        let tapEvidence: [String: String]
        do { tapEvidence = try await mutedTap(overlapComposition.0, mix: overlapComposition.1) }
        catch { tapEvidence = ["status": "FAILED", "error": String(describing: error)] }
        let report = CompositionReport(generatedAt: ISO8601DateFormatter().string(from: Date()),
            os: ProcessInfo.processInfo.operatingSystemVersionString, sampleRate: Int(rate), splitFrame: split, overlapFrames: overlap,
            cases: [adjacentEvidence, overlapEvidence, shiftedRampEvidence], mutedPlayerTap: tapEvidence,
            limitations: ["Prepared local Float32 stereo CAF only; no authenticated HTTP, compressed trim, mixed rates, or dynamic queue edits tested.",
                "Offline AVAssetReader PCM proves composition timeline output; it does not capture hardware output or live AVPlayer boundary continuity.",
                "Linear public AVAudioMix ramps are measured; this is not the product's proposed equal-power fade or Smart analysis.",
                "The strict ideal linear-ramp comparison is retained even when it fails. A separate post-hoc diagnostic compares clamp((n-1)/(N-1)) at the overlap, and cannot establish a documented or portable interpolation rule.",
                "Synchronous reader add/startReading/copyNextSampleBuffer APIs are deprecated by SDK27; isolated research only. Asset preparation and adjacent composition insertion are async.",
                "Muted AVPlayer tap observation establishes a source hookup only, not measured EQ response during overlap or end-to-end fidelity.",
                "iOS27.2, physical routes, complete app release qualification, cancellation, stalls, queue commands and network resource-loader lifetime remain NOT RUN. The reported macOS host did execute this isolated probe."])
        let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(report)
        try data.write(to: directory.appendingPathComponent("composition-report.json"), options: .atomic)
        print(String(decoding: data, as: UTF8.self))
    }
}
