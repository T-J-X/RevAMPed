import AudioDSP
#if canImport(AudioToolbox)
import AudioToolbox
#endif
#if canImport(AVFoundation)
import AVFoundation
#endif
import Foundation
import Testing
@testable import PlaybackKit

@Suite("Opt-in post-mix PCM visualization meter")
struct VisualizationMeterTests {
    @Test func offByDefaultDoesNotPublishLevels() throws {
        let state = try #require(REVEQCreate())
        defer { REVEQRelease(state) }
        try prepare(state)
        var samples = Array(repeating: Float(0.75), count: 1_024)
        #expect(process(state, &samples))
        let levels = REVEQReadVisualizationLevels(state)
        #expect(!levels.isAvailable)
        #expect(levels.rms == 0 && levels.peak == 0 && levels.sampleRate == 0 && levels.channelCount == 0)
    }

    @Test func bypassedToneMeasuresActualPCMWithoutChangingSamples() throws {
        let state = try #require(REVEQCreate())
        defer { REVEQRelease(state) }
        try prepare(state)
        REVEQSetVisualizationEnabled(state, true)
        var samples = (0..<4_800).map { Float(0.8 * sin(2 * .pi * Double($0) / 48)) }
        let original = samples.map(\.bitPattern)
        #expect(process(state, &samples))
        #expect(samples.map(\.bitPattern) == original)
        let levels = REVEQReadVisualizationLevels(state)
        #expect(levels.isAvailable)
        #expect(abs(levels.rms - 0.8 / sqrt(2)) < 0.000001)
        #expect(abs(levels.peak - 0.8) < 0.000001)
        #expect(levels.sampleRate == 48_000 && levels.channelCount == 1)
        #expect(!REVEQIsProcessing(state))
    }

    @Test func silenceIsAvailableAndReplacesPreviousBlock() throws {
        let state = try #require(REVEQCreate())
        defer { REVEQRelease(state) }
        try prepare(state)
        REVEQSetVisualizationEnabled(state, true)
        var samples = Array(repeating: Float(0.8), count: 256)
        #expect(process(state, &samples))
        #expect(REVEQReadVisualizationLevels(state).peak > 0)
        samples = Array(repeating: 0, count: 256)
        #expect(process(state, &samples))
        let levels = REVEQReadVisualizationLevels(state)
        #expect(levels.isAvailable)
        #expect(levels.rms == 0 && levels.peak == 0)
    }

    @Test func disableAndReenableCannotResurrectOldBlock() throws {
        let state = try #require(REVEQCreate())
        defer { REVEQRelease(state) }
        try prepare(state)
        REVEQSetVisualizationEnabled(state, true)
        var samples = Array(repeating: Float(0.5), count: 256)
        #expect(process(state, &samples))
        #expect(REVEQReadVisualizationLevels(state).isAvailable)
        REVEQSetVisualizationEnabled(state, true)
        #expect(REVEQReadVisualizationLevels(state).isAvailable)
        #expect(REVEQReadVisualizationLevels(state).peak == 0.5)
        REVEQSetVisualizationEnabled(state, false)
        #expect(!REVEQReadVisualizationLevels(state).isAvailable)
        #expect(process(state, &samples))
        REVEQSetVisualizationEnabled(state, true)
        #expect(!REVEQReadVisualizationLevels(state).isAvailable)
        #expect(process(state, &samples))
        #expect(REVEQReadVisualizationLevels(state).isAvailable)
    }

    @Test func EQBoostMeterIsPostProcessingAndPreservesOverFullScalePeak() throws {
        let state = try #require(REVEQCreate())
        defer { REVEQRelease(state) }
        try prepare(state)
        REVEQSetVisualizationEnabled(state, true)
        var gains = Array(repeating: 0.0, count: 10)
        gains[5] = 12
        var configuration = EqualizerSettings(enabled: true, gains: gains, autoHeadroom: false).configuration(sampleRate: 48_000)
        #expect(REVEQPublish(state, &configuration))
        var warmup = (0..<4_800).map { Float(0.4 * sin(2 * .pi * Double($0) / 48)) }
        #expect(process(state, &warmup))
        var samples = (0..<4_800).map { Float(0.4 * sin(2 * .pi * Double($0) / 48)) }
        #expect(process(state, &samples))
        let levels = REVEQReadVisualizationLevels(state)
        let expectedRMS = sqrt(samples.reduce(0.0) { $0 + Double($1) * Double($1) } / Double(samples.count))
        let expectedPeak = samples.map { abs(Double($0)) }.max() ?? 0
        #expect(levels.isAvailable)
        #expect(abs(levels.rms - expectedRMS) < 0.000001)
        #expect(abs(levels.peak - expectedPeak) < 0.000001)
        #expect(levels.peak > 1.5)
    }

    @Test func energyAveragesAllChannelsRatherThanOnlyFirstChannel() throws {
        let state = try #require(REVEQCreate())
        defer { REVEQRelease(state) }
        try prepare(state, channels: 2)
        REVEQSetVisualizationEnabled(state, true)
        var samples = (0..<1_024).flatMap { _ in [Float(0), Float(0.8)] }
        #expect(process(state, &samples, channels: 2))
        let levels = REVEQReadVisualizationLevels(state)
        #expect(levels.isAvailable && levels.channelCount == 2)
        #expect(abs(levels.rms - 0.8 / sqrt(2)) < 0.000001)
        #expect(abs(levels.peak - 0.8) < 0.000001)
    }

    @Test func formatResetEmptyOrInvalidBufferClearTheObservation() throws {
        let state = try #require(REVEQCreate())
        defer { REVEQRelease(state) }
        try prepare(state)
        REVEQSetVisualizationEnabled(state, true)
        var samples = Array(repeating: Float(0.25), count: 256)
        #expect(process(state, &samples))
        try prepare(state, sampleRate: 96_000)
        #expect(!REVEQReadVisualizationLevels(state).isAvailable)
        #expect(process(state, &samples))
        #expect(REVEQReadVisualizationLevels(state).sampleRate == 96_000)
        var empty = AudioBufferList(mNumberBuffers: 0, mBuffers: AudioBuffer())
        #expect(REVEQProcess(state, &empty, 0, false))
        #expect(!REVEQReadVisualizationLevels(state).isAvailable)
        #expect(process(state, &samples))
        #expect(!REVEQProcess(state, &empty, 256, false))
        #expect(!REVEQReadVisualizationLevels(state).isAvailable)
    }

    @Test func nonfiniteBypassedPCMIsUnavailableAndUnmodified() throws {
        let state = try #require(REVEQCreate())
        defer { REVEQRelease(state) }
        try prepare(state)
        REVEQSetVisualizationEnabled(state, true)
        var samples: [Float] = [0.4, .infinity, .nan]
        let original = samples.map(\.bitPattern)
        #expect(process(state, &samples))
        #expect(samples.map(\.bitPattern) == original)
        let levels = REVEQReadVisualizationLevels(state)
        #expect(!levels.isAvailable)
        #expect(levels.rms.isFinite && levels.peak.isFinite)
    }

    @Test func largeFiniteFloat64AmplitudesDoNotOverflowMeterEnergy() throws {
        let state = try #require(REVEQCreate())
        defer { REVEQRelease(state) }
        var format = AudioStreamBasicDescription(mSampleRate: 48_000, mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked | kAudioFormatFlagsNativeEndian,
            mBytesPerPacket: 8, mFramesPerPacket: 1, mBytesPerFrame: 8,
            mChannelsPerFrame: 1, mBitsPerChannel: 64, mReserved: 0)
        #expect(REVEQPrepare(state, &format))
        REVEQSetVisualizationEnabled(state, true)
        var samples: [Double] = [1e300, -1e300, 0, 0]
        let processed = samples.withUnsafeMutableBufferPointer { storage in
            var buffers = AudioBufferList(mNumberBuffers: 1,
                mBuffers: AudioBuffer(mNumberChannels: 1, mDataByteSize: UInt32(storage.count * 8), mData: storage.baseAddress))
            return REVEQProcess(state, &buffers, UInt32(storage.count), false)
        }
        #expect(processed)
        let levels = REVEQReadVisualizationLevels(state)
        #expect(levels.isAvailable && levels.rms.isFinite && levels.peak.isFinite)
        #expect(abs(levels.rms / 1e300 - 1 / sqrt(2)) < 0.000001)
        #expect(levels.peak == 1e300)
    }

    #if canImport(AVFoundation)
    @Test @MainActor func publicTapStartsDisabledWithEmptyLevels() throws {
        let tap = try EqualizerTap()
        #expect(tap.visualizationLevels == .unavailable)
        tap.setVisualizationEnabled(true)
        #expect(tap.visualizationLevels == .unavailable)
        tap.setVisualizationEnabled(false)
        #expect(tap.visualizationLevels == .unavailable)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["REVAMPED_RUN_PLAYER_TAP_TEST"] == "1"))
    @MainActor func mutedNativePlayerPublishesFinitePCMObservation() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("revamped-meter-\(UUID().uuidString).caf")
        defer { try? FileManager.default.removeItem(at: url) }
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2))
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 48_000))
        buffer.frameLength = 48_000
        let channels = try #require(buffer.floatChannelData)
        for channel in 0..<2 {
            for frame in 0..<48_000 {
                channels[channel][frame] = Float(0.2 * sin(2 * .pi * Double(frame) / 48))
            }
        }
        do {
            var settings = format.settings
            settings[AVLinearPCMIsNonInterleaved] = false
            let file = try AVAudioFile(forWriting: url, settings: settings)
            try file.write(from: buffer)
        }
        let tap = try EqualizerTap()
        tap.setVisualizationEnabled(true)
        let item = AVPlayerItem(url: url)
        item.audioMix = tap.makeAudioMix()
        let player = AVPlayer(playerItem: item)
        player.isMuted = true
        defer { player.pause(); player.replaceCurrentItem(with: nil) }
        player.play()
        var levels = PlaybackVisualizationLevels.unavailable
        for _ in 0..<250 {
            levels = tap.visualizationLevels
            if levels.isAvailable { break }
            if item.status == .failed { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(item.status != .failed)
        #expect(levels.isAvailable)
        // AVPlayer mute may already silence source data at this tap on a given OS.
        // Finite silence is truthful; do not synthesize activity from track progress.
        #expect(levels.peak.isFinite && levels.peak >= 0 && levels.peak < 0.21)
        #expect(levels.rms.isFinite && levels.rms >= 0 && levels.rms <= levels.peak)
        #expect(levels.sampleRate == 48_000 && levels.channelCount == 2)
        tap.setVisualizationEnabled(false)
        #expect(tap.visualizationLevels == .unavailable)
        print("Native PCM meter: RMS \(levels.rms); sample peak \(levels.peak); \(levels.sampleRate ?? 0) Hz; \(levels.channelCount) channels. Player muted; this is pre-output PCM.")
    }

    #endif

    private func prepare(_ state: OpaquePointer, sampleRate: Double = 48_000, channels: UInt32 = 1) throws {
        var format = AudioStreamBasicDescription(mSampleRate: sampleRate, mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked | kAudioFormatFlagsNativeEndian,
            mBytesPerPacket: channels * 4, mFramesPerPacket: 1, mBytesPerFrame: channels * 4,
            mChannelsPerFrame: channels, mBitsPerChannel: 32, mReserved: 0)
        try #require(REVEQPrepare(state, &format))
    }

    private func process(_ state: OpaquePointer, _ samples: inout [Float], channels: UInt32 = 1) -> Bool {
        samples.withUnsafeMutableBufferPointer { storage in
            var buffers = AudioBufferList(mNumberBuffers: 1,
                mBuffers: AudioBuffer(mNumberChannels: channels,
                    mDataByteSize: UInt32(storage.count * MemoryLayout<Float>.stride), mData: storage.baseAddress))
            return REVEQProcess(state, &buffers, UInt32(storage.count) / channels, false)
        }
    }
}
