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

@Suite("Equalizer PCM and coefficient behavior")
struct EqualizerTests {
    @Test func controlsNormalizeInvalidPersistedValues() {
        let settings = EqualizerSettings(gains: [.nan, 20, -30], preampDB: .infinity)
        #expect(settings.gains == [0, 12, -12, 0, 0, 0, 0, 0, 0, 0])
        #expect(settings.preampDB == 0)
        #expect(!settings.enabled)
        #expect(settings.autoHeadroom)
    }

    @Test func responseUsesActualCentersAndPreamp() throws {
        var gains = Array(repeating: 0.0, count: 10)
        gains[5] = 6
        let boosted = EqualizerSettings(enabled: true, gains: gains, preampDB: -2, autoHeadroom: false)
        #expect(abs(try #require(boosted.response(at: 1_000, sampleRate: 48_000)) - 4) < 0.00001)
        #expect(boosted.response(at: 24_000, sampleRate: 48_000) == nil)
        #expect(boosted.response(at: 1_000, sampleRate: .nan) == nil)
        #expect(boosted.responseCurve(sampleRate: 48_000).count == 128)
    }

    @Test func nyquistBandsAreIdentityWithoutArtificialUpsampling() throws {
        var gains = Array(repeating: 0.0, count: 10)
        gains[9] = 12
        let settings = EqualizerSettings(enabled: true, gains: gains, autoHeadroom: false)
        #expect(!settings.activeBandIndices(sampleRate: 32_000).contains(9))
        #expect(abs(try #require(settings.response(at: 10_000, sampleRate: 32_000))) < 0.000001)
    }

    @Test func automaticHeadroomIncludesCombinedBandResponse() {
        let settings = EqualizerSettings(enabled: true, gains: Array(repeating: 12, count: 10))
        let curve = settings.responseCurve(sampleRate: 48_000, pointCount: 1_024)
        #expect(settings.headroomAttenuationDB(sampleRate: 48_000) < -12)
        #expect(curve.allSatisfy { $0.decibels <= -0.99 })
        var bypassed = settings
        bypassed.enabled = false
        #expect(bypassed.headroomAttenuationDB(sampleRate: 48_000) == 0)
        #expect(bypassed.responseCurve(sampleRate: 48_000).allSatisfy { $0.decibels == 0 })
    }

    @Test(arguments: [31.0, 63.0, 1_000.0, 16_000.0])
    func renderedSineMatchesCoefficientResponse(frequency: Double) throws {
        let state = try #require(REVEQCreate())
        defer { REVEQRelease(state) }
        var format = floatFormat(sampleRate: 48_000, channels: 1)
        #expect(REVEQPrepare(state, &format))
        var gains = Array(repeating: 0.0, count: 10)
        let band = try #require(EqualizerSettings.centerFrequencies.firstIndex(of: frequency))
        gains[band] = 6
        let settings = EqualizerSettings(enabled: true, gains: gains, autoHeadroom: false)
        var configuration = settings.configuration(sampleRate: 48_000)
        #expect(REVEQPublish(state, &configuration))
        var samples = (0..<48_000).map { Float(0.1 * sin(2 * .pi * frequency * Double($0) / 48_000)) }
        let inputPower = samples.suffix(24_000).reduce(0.0) { $0 + Double($1) * Double($1) }
        #expect(process(state, samples: &samples))
        let outputPower = samples.suffix(24_000).reduce(0.0) { $0 + Double($1) * Double($1) }
        let measuredDB = 10 * log10(outputPower / inputPower)
        let responseDB = try #require(settings.response(at: frequency, sampleRate: 48_000))
        #expect(abs(measuredDB - responseDB) < 0.08)
        #expect(REVEQIsProcessing(state))
    }

    @Test func bypassBecomesSampleExactAndRetainsControls() throws {
        let state = try #require(REVEQCreate())
        defer { REVEQRelease(state) }
        var format = floatFormat(sampleRate: 48_000, channels: 1)
        #expect(REVEQPrepare(state, &format))
        var settings = EqualizerSettings.bassBoost
        var configuration = settings.configuration(sampleRate: 48_000)
        #expect(REVEQPublish(state, &configuration))
        var warmup = Array(repeating: Float(0.25), count: 2_048)
        #expect(process(state, samples: &warmup))
        settings.enabled = false
        configuration = settings.configuration(sampleRate: 48_000)
        #expect(REVEQPublish(state, &configuration))
        #expect(process(state, samples: &warmup))
        var samples: [Float] = [-0.7, 0.125, 0, 0.9, -0.0]
        let originalBits = samples.map(\.bitPattern)
        #expect(process(state, samples: &samples))
        #expect(samples.map(\.bitPattern) == originalBits)
        #expect(!REVEQIsProcessing(state))
        #expect(settings.gains == EqualizerSettings.bassBoost.gains)
    }

    @Test func flatPreampAttenuatesAndStereoChannelsStayIndependent() throws {
        let state = try #require(REVEQCreate())
        defer { REVEQRelease(state) }
        var format = floatFormat(sampleRate: 48_000, channels: 2)
        #expect(REVEQPrepare(state, &format))
        let settings = EqualizerSettings(enabled: true, preampDB: -12, autoHeadroom: false)
        var configuration = settings.configuration(sampleRate: 48_000)
        #expect(REVEQPublish(state, &configuration))
        var samples = (0..<4_096).flatMap { _ in [Float(0.5), Float(0)] }
        #expect(process(state, samples: &samples, channels: 2))
        #expect(abs(Double(samples[samples.count - 2]) - 0.5 * pow(10, -12.0 / 20)) < 0.000001)
        #expect(stride(from: 1, to: samples.count, by: 2).allSatisfy { samples[$0] == 0 })
    }

    @Test func malformedBuffersAreRejectedBeforeAnySampleIsTouched() throws {
        let state = try #require(REVEQCreate())
        defer { REVEQRelease(state) }
        var format = floatFormat(sampleRate: 48_000, channels: 1)
        #expect(REVEQPrepare(state, &format))
        let storage = UnsafeMutableRawPointer.allocate(byteCount: 32, alignment: 8)
        storage.initializeMemory(as: UInt8.self, repeating: 123, count: 32)
        defer { storage.deallocate() }
        var misaligned = AudioBufferList(mNumberBuffers: 1, mBuffers: .init(mNumberChannels: 1,
            mDataByteSize: 16, mData: storage.advanced(by: 1)))
        #expect(!REVEQProcess(state, &misaligned, 4, false))
        #expect(!REVEQProcess(state, nil, 4, false))
        #expect(!REVEQProcess(nil, &misaligned, 4, false))
        #expect(!REVEQPrepare(state, nil))
        #expect((0..<32).allSatisfy { storage.load(fromByteOffset: $0, as: UInt8.self) == 123 })
    }

    @Test func unsupportedIntegerPCMBypassesUntouched() throws {
        let state = try #require(REVEQCreate())
        defer { REVEQRelease(state) }
        var format = floatFormat(sampleRate: 48_000, channels: 1)
        format.mFormatFlags = kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked
        #expect(!REVEQPrepare(state, &format))
        var samples: [Float] = [0.25, -0.5]
        let original = samples
        #expect(!process(state, samples: &samples))
        #expect(samples == original)
        #expect(!REVEQFormatSupported(state))
    }

    @Test func sampleRateReprepareRequiresMatchingConfiguration() throws {
        let state = try #require(REVEQCreate())
        defer { REVEQRelease(state) }
        var format = floatFormat(sampleRate: 48_000, channels: 1)
        #expect(REVEQPrepare(state, &format))
        let firstGeneration = REVEQFormatGeneration(state)
        var configuration = EqualizerSettings.bright.configuration(sampleRate: 48_000)
        #expect(REVEQPublish(state, &configuration))
        format.mSampleRate = 44_100
        #expect(REVEQPrepare(state, &format))
        var samples = Array(repeating: Float(0.25), count: 2_048)
        #expect(process(state, samples: &samples))
        #expect(!REVEQIsProcessing(state))
        #expect(REVEQFormatGeneration(state) > firstGeneration)
        configuration = EqualizerSettings.bright.configuration(sampleRate: 44_100)
        #expect(REVEQPublish(state, &configuration))
        #expect(process(state, samples: &samples))
        #expect(REVEQIsProcessing(state))
        #expect(samples.allSatisfy { $0.isFinite })
    }

    #if canImport(AVFoundation)
    @Test @MainActor func createsTrackMixTapWithoutClaimingObservedProcessing() throws {
        let tap = try EqualizerTap(settings: .bassBoost)
        let mix = tap.makeAudioMix()
        #expect(mix.inputParameters.count == 1)
        #expect(mix.inputParameters.first?.trackID == 0)
        #expect(mix.inputParameters.first?.audioTapProcessor != nil)
        #expect(tap.status.sampleRate == nil)
        #expect(!tap.status.isProcessing)
    }

    #endif

    @Test func planarFloat64RetainsChannelMapping() throws {
        let state = try #require(REVEQCreate())
        defer { REVEQRelease(state) }
        var format = floatFormat(sampleRate: 96_000, channels: 2)
        format.mBitsPerChannel = 64
        format.mBytesPerFrame = 8
        format.mBytesPerPacket = 8
        format.mFormatFlags |= kAudioFormatFlagIsNonInterleaved
        #expect(REVEQPrepare(state, &format))
        let settings = EqualizerSettings(enabled: true, preampDB: -6, autoHeadroom: false)
        var configuration = settings.configuration(sampleRate: 96_000)
        #expect(REVEQPublish(state, &configuration))
        var left = Array(repeating: 0.5, count: 4_096)
        var right = Array(repeating: -0.25, count: 4_096)
        let buffers = AudioBufferList.allocate(maximumBuffers: 2)
        defer { buffers.unsafeMutablePointer.deallocate() }
        let processed = left.withUnsafeMutableBufferPointer { leftStorage in
            right.withUnsafeMutableBufferPointer { rightStorage in
                buffers.unsafeMutablePointer.pointee.mNumberBuffers = 2
                buffers[0] = AudioBuffer(mNumberChannels: 1, mDataByteSize: UInt32(leftStorage.count * 8), mData: leftStorage.baseAddress)
                buffers[1] = AudioBuffer(mNumberChannels: 1, mDataByteSize: UInt32(rightStorage.count * 8), mData: rightStorage.baseAddress)
                return REVEQProcess(state, buffers.unsafeMutablePointer, 4_096, false)
            }
        }
        #expect(processed)
        #expect(abs(left[4_095] - 0.5 * pow(10, -6.0 / 20)) < 0.000001)
        #expect(abs(right[4_095] + 0.25 * pow(10, -6.0 / 20)) < 0.000001)
    }

    @Test func rapidUpdatesRemainFiniteAndBypassRampIsBounded() throws {
        let state = try #require(REVEQCreate())
        defer { REVEQRelease(state) }
        var format = floatFormat(sampleRate: 48_000, channels: 1)
        #expect(REVEQPrepare(state, &format))
        for update in 0..<30 {
            let gain = update.isMultiple(of: 2) ? 12.0 : -12.0
            let settings = EqualizerSettings(enabled: true, gains: Array(repeating: gain, count: 10))
            var configuration = settings.configuration(sampleRate: 48_000)
            #expect(REVEQPublish(state, &configuration))
            var samples = (0..<64).map { Float(0.1 * sin(2 * .pi * Double($0 + update * 64) / 48)) }
            #expect(process(state, samples: &samples))
            #expect(samples.allSatisfy { $0.isFinite && abs($0) < 1 })
        }
        var configuration = EqualizerSettings(enabled: true, preampDB: -24).configuration(sampleRate: 48_000)
        #expect(REVEQPublish(state, &configuration))
        var settling = Array(repeating: Float(0.5), count: 4_096)
        #expect(process(state, samples: &settling))
        #expect(process(state, samples: &settling))
        configuration = EqualizerSettings().configuration(sampleRate: 48_000)
        #expect(REVEQPublish(state, &configuration))
        var ramp = Array(repeating: Float(0.5), count: 2_048)
        #expect(process(state, samples: &ramp))
        let largestStep = zip(ramp, ramp.dropFirst()).map { abs($0 - $1) }.max() ?? 0
        #expect(largestStep < 0.002)
        #expect(ramp[2_047] == 0.5)
        #expect(!REVEQIsProcessing(state))
    }

    @Test func manualBoostReportsOverloadsWithoutHiddenClipping() throws {
        let state = try #require(REVEQCreate())
        defer { REVEQRelease(state) }
        var format = floatFormat(sampleRate: 48_000, channels: 1)
        #expect(REVEQPrepare(state, &format))
        var gains = Array(repeating: 0.0, count: 10)
        gains[5] = 12
        var configuration = EqualizerSettings(enabled: true, gains: gains, autoHeadroom: false).configuration(sampleRate: 48_000)
        #expect(REVEQPublish(state, &configuration))
        var samples = (0..<4_096).map { Float(0.75 * sin(2 * .pi * Double($0) / 48)) }
        #expect(process(state, samples: &samples))
        #expect(REVEQOverloadCount(state) > 0)
        #expect(samples.contains { abs($0) > 1 })
    }

    #if canImport(AVFoundation)
    @Test(.enabled(if: ProcessInfo.processInfo.environment["REVAMPED_RUN_PLAYER_TAP_TEST"] == "1"))
    @MainActor func mutedAVPlayerInvokesNativeTrackMixTap() async throws {
        // An explicitly requested host qualification; this does not capture physical output.
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("revamped-eq-\(UUID().uuidString).caf")
        defer { try? FileManager.default.removeItem(at: url) }
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2))
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 48_000))
        buffer.frameLength = 48_000
        let channels = try #require(buffer.floatChannelData)
        for channel in 0..<2 {
            for frame in 0..<48_000 {
                channels[channel][frame] = Float(0.1 * sin(2 * .pi * Double(frame) / 48))
            }
        }
        do {
            var fileSettings = format.settings
            fileSettings[AVLinearPCMIsNonInterleaved] = false
            let file = try AVAudioFile(forWriting: url, settings: fileSettings)
            try file.write(from: buffer)
        }
        let tap = try EqualizerTap(settings: .bassBoost)
        let item = AVPlayerItem(url: url)
        item.audioMix = tap.makeAudioMix()
        let player = AVPlayer(playerItem: item)
        player.isMuted = true
        defer { player.pause(); player.replaceCurrentItem(with: nil) }
        player.play()
        var observed = tap.status
        for _ in 0..<250 {
            observed = tap.status
            if observed.sampleRate != nil && observed.isProcessing { break }
            if item.status == .failed { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(item.status != .failed)
        #expect(observed.sampleRate != nil)
        #expect(observed.formatSupported)
        #expect(observed.isProcessing)
        #expect(observed.sourceError == 0)
        print("Native EQ tap: sample rate \(observed.sampleRate ?? 0) Hz; \(observed.channelCount) channels; overload samples \(observed.overloadSampleCount); source status \(observed.sourceError).")
    }

    #endif

    private func floatFormat(sampleRate: Double, channels: UInt32) -> AudioStreamBasicDescription {
        AudioStreamBasicDescription(mSampleRate: sampleRate, mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked | kAudioFormatFlagsNativeEndian,
            mBytesPerPacket: channels * 4, mFramesPerPacket: 1, mBytesPerFrame: channels * 4,
            mChannelsPerFrame: channels, mBitsPerChannel: 32, mReserved: 0)
    }

    private func process(_ state: OpaquePointer, samples: inout [Float], channels: UInt32 = 1) -> Bool {
        samples.withUnsafeMutableBufferPointer { storage in
            var buffer = AudioBufferList(mNumberBuffers: 1,
                mBuffers: AudioBuffer(mNumberChannels: channels,
                    mDataByteSize: UInt32(storage.count * MemoryLayout<Float>.stride), mData: storage.baseAddress))
            return REVEQProcess(state, &buffer, UInt32(storage.count) / channels, false)
        }
    }
}
