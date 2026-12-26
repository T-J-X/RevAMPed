import AVFoundation
import Foundation
import Testing
@testable import PlaybackKit

private func writeSequencePCM(_ samples: [Float], rate: Double, url: URL) throws {
    let format = try #require(AVAudioFormat(standardFormatWithSampleRate: rate, channels: 2))
    let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count / 2)))
    buffer.frameLength = buffer.frameCapacity
    let channels = try #require(buffer.floatChannelData)
    for frame in 0..<Int(buffer.frameLength) { channels[0][frame] = samples[frame * 2]; channels[1][frame] = samples[frame * 2 + 1] }
    var settings = format.settings; settings[AVLinearPCMIsNonInterleaved] = false
    let file = try AVAudioFile(forWriting: url, settings: settings)
    try file.write(from: buffer)
}

@Test @MainActor func preparedPCMBuilderReconstructsEverySampleAcrossNonAlignedBoundary() async throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: "revamped-sequence-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let frameCount = 12_137; let split = 5_123
    let reference: [Float] = (0..<frameCount).flatMap { frame -> [Float] in
        [Float(sin(Double(frame) * 0.1) * 0.2), Float(cos(Double(frame) * 0.03) * 0.3)]
    }
    let first = directory.appending(path: "a.caf"); let second = directory.appending(path: "b.caf")
    try writeSequencePCM(Array(reference[..<(split * 2)]), rate: 48_000, url: first)
    try writeSequencePCM(Array(reference[(split * 2)...]), rate: 48_000, url: second)
    let sequence = try await PreparedPCMSequence.prepare(files: [first, second])
    #expect(sequence.totalFrames == Int64(frameCount))
    #expect(sequence.segment(at: CMTime(value: -1, timescale: 96_000)) == nil)
    #expect(sequence.segment(at: CMTime(value: Int64(split - 1), timescale: 48_000))?.id == 0)
    #expect(sequence.segment(at: CMTime(value: Int64(split), timescale: 48_000))?.id == 1)
    #expect(sequence.segment(at: CMTime(value: Int64(frameCount), timescale: 48_000)) == nil)
    let reader = try AVAssetReader(asset: sequence.asset)
    let tracks = try await reader.asset.loadTracks(withMediaType: .audio)
    let output = AVAssetReaderAudioMixOutput(audioTracks: tracks, audioSettings: [
        AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 48_000, AVNumberOfChannelsKey: 2,
        AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true,
        AVLinearPCMIsNonInterleaved: false, AVLinearPCMIsBigEndianKey: false
    ])
    let provider = reader.outputProvider(for: output)
    try reader.start()
    var actual: [Float] = []; var nextFrame: Int64 = 0
    while let sample = try await provider.next() {
        let chunk: ([Float], Int64) = try sample.withUnsafeSampleBuffer { buffer in
            let count = CMSampleBufferGetNumSamples(buffer)
            guard count > 0 else { return ([], nextFrame) }
            let block = try #require(CMSampleBufferGetDataBuffer(buffer))
            var pcm = [Float](repeating: 0, count: count * 2)
            let status = pcm.withUnsafeMutableBytes { CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: $0.count, destination: $0.baseAddress!) }
            #expect(status == noErr)
            let frame = CMTimeConvertScale(CMSampleBufferGetPresentationTimeStamp(buffer), timescale: 48_000, method: .roundHalfAwayFromZero).value
            return (pcm, frame)
        }
        #expect(chunk.1 == nextFrame)
        actual.append(contentsOf: chunk.0); nextFrame += Int64(chunk.0.count / 2)
    }
    #expect(reader.status == .completed)
    #expect(actual == reference)
}

@Test @MainActor func preparedPCMBuilderRejectsRemoteAndMismatchedFormats() async throws {
    await #expect(throws: PreparedPCMSequenceError.invalidCount) { try await PreparedPCMSequence.prepare(files: []) }
    await #expect(throws: PreparedPCMSequenceError.notLocal) {
        try await PreparedPCMSequence.prepare(files: [URL(string: "https://fixture.invalid/a")!, URL(string: "https://fixture.invalid/b")!])
    }
    let directory = FileManager.default.temporaryDirectory.appending(path: "revamped-sequence-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let first = directory.appending(path: "a.caf"); let second = directory.appending(path: "b.caf")
    let samples = [Float](repeating: 0.125, count: 2048)
    try writeSequencePCM(samples, rate: 44_100, url: first)
    try writeSequencePCM(samples, rate: 48_000, url: second)
    await #expect(throws: PreparedPCMSequenceError.mismatchedFormat) { try await PreparedPCMSequence.prepare(files: [first, second]) }
}
