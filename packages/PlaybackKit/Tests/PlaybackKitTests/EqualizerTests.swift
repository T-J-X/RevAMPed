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

    @Test func basicAdjustsOnlyTheSelectedZoneAndKeepsTheFullCurve() throws {
        var settings = EqualizerSettings(gains: [2, 5, -1, -4, 0, 2, 6, 4, -1, 2],
                                         preampDB: -2.5, autoHeadroom: false)
        let original = settings
        let bass = try #require(settings.zoneControl(.bass, sampleRate: nil))
        #expect(bass.activeFrequencies == [31, 63, 125])
        #expect(bass.gainDB == 2)
        #expect(bass.rangeDB == -9...9)
        let bands = EqualizerZone.allCases.flatMap { settings.zoneControl($0, sampleRate: nil)?.activeFrequencies ?? [] }
        #expect(bands == EqualizerSettings.centerFrequencies)
        #expect(settings == original)
        settings.setZoneGain(4.5, for: .bass, sampleRate: nil)
        #expect(settings.gains == [4.5, 7.5, 1.5, -4, 0, 2, 6, 4, -1, 2])
        settings.setZoneGain(20, for: .midrange, sampleRate: 48_000)
        #expect(settings.gains == [4.5, 7.5, 1.5, 2, 6, 8, 12, 4, -1, 2])
        settings.setZoneGain(-50, for: .midrange, sampleRate: 48_000)
        #expect(settings.gains == [4.5, 7.5, 1.5, -12, -8, -6, -2, 4, -1, 2])
        #expect(!settings.enabled && !settings.autoHeadroom && settings.preampDB == -2.5)
        settings.setZoneGain(1, for: .midrange, sampleRate: 48_000)
        settings.setZoneGain(2, for: .bass, sampleRate: nil)
        #expect(settings == original)
    }

    @Test func basicPreservesDormantBandsAndRefusesInvalidOrLockedEdits() throws {
        var settings = EqualizerSettings(enabled: true, gains: [-12, 0.375, 12, 0, 0, 0, 0, 1, 3, 7])
        let original = settings
        let locked = try #require(settings.zoneControl(.bass, sampleRate: 48_000))
        #expect(locked.rangeDB == 0.125...0.125)
        settings.setZoneGain(5, for: .bass, sampleRate: 48_000)
        for rate in [Double.nan, .infinity, 7_999, 8_000, 768_001] {
            #expect(settings.zoneControl(.treble, sampleRate: rate) == nil)
            settings.setZoneGain(-8, for: .treble, sampleRate: rate)
        }
        settings.setZoneGain(.nan, for: .treble, sampleRate: nil)
        settings.setZoneGain(.infinity, for: .treble, sampleRate: nil)
        #expect(original == settings)
        let treble = try #require(settings.zoneControl(.treble, sampleRate: 32_000))
        #expect(treble.activeFrequencies == [4_000, 8_000])
        #expect(treble.gainDB == 2)
        settings.setZoneGain(5, for: .treble, sampleRate: 32_000)
        #expect(settings.gains.suffix(3).elementsEqual([4, 6, 7]))
        settings.setZoneGain(0, for: .treble, sampleRate: 16_000)
        #expect(settings.gains.suffix(3).elementsEqual([0, 6, 7]))
        #expect(settings.zoneControl(.treble, sampleRate: 44_100)?.activeFrequencies == [4_000, 8_000, 16_000])
    }

    @Test(arguments: [8_000.0, 11_025, 12_000, 16_000, 22_050, 24_000, 32_000, 44_100, 48_000,
                      64_000, 88_200, 96_000, 128_000, 176_400, 192_000, 352_800, 384_000, 705_600, 768_000])
    func basicAndFullProduceIdenticalSamplesAcrossRenderSplits(rate: Double) throws {
        var basic = EqualizerSettings(enabled: true, preampDB: -1)
        basic.setZoneGain(3.5, for: .bass, sampleRate: rate)
        basic.setZoneGain(-2.25, for: .midrange, sampleRate: rate)
        basic.setZoneGain(1, for: .treble, sampleRate: rate)
        let full = EqualizerSettings(enabled: true, gains: [3.5, 3.5, 3.5, -2.25, -2.25, -2.25, -2.25, 1, 1, 1],
                                     preampDB: -1)
        let frames = Int(rate * 0.020) + 427
        var samples = [Float](repeating: 0, count: frames * 2)
        for i in stride(from: 0, to: frames, by: 53) {
            samples[i * 2] = 0.35
            samples[i * 2 + 1] = -0.125
        }

        func render(_ settings: EqualizerSettings, blocks: [Int]) throws -> [Float] {
            let state = try #require(REVEQCreate())
            defer { REVEQRelease(state) }
            var format = floatFormat(sampleRate: rate, channels: 2)
            try #require(REVEQPrepare(state, &format))
            var configuration = settings.configuration(sampleRate: rate)
            try #require(REVEQPublish(state, &configuration))
            var output: [Float] = []
            for size in blocks {
                let end = output.count + 2 * size
                var block = Array(samples[output.count..<end])
                try #require(process(state, samples: &block, channels: 2))
                output.append(contentsOf: block)
            }
            return output
        }

        let first = frames - 427
        let split = try render(basic, blocks: [1, first - 2, 1, 1, 127, 299])
        let whole = try render(full, blocks: [frames])
        #expect(split.count == samples.count)
        #expect(split != samples)
        #expect(split.allSatisfy { $0.isFinite })
        #expect(split.elementsEqual(whole, by: { $0.bitPattern == $1.bitPattern }))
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

    @Test(arguments: [4_000.0, 8_000, 16_000])
    func highBandHeadroomIncludesNarrowCenters(_ center: Double) throws {
        let band = try #require(EqualizerSettings.centerFrequencies.firstIndex(of: center))
        var gains = Array(repeating: 0.0, count: 10)
        gains[band] = 12
        for gap in [0.1, 0.5, 1, 4, 10, 20, 40, 60, 100, 1_000] {
            let rate = 2 * center + gap
            var settings = EqualizerSettings(enabled: true, gains: gains)
            #expect(settings.activeBandIndices(sampleRate: rate).contains(band))
            for trim in [0.0, -6] {
                settings.preampDB = trim
                let response = try #require(settings.response(at: center, sampleRate: rate))
                #expect(abs(response + 1) < 0.0005)
                #expect(abs(settings.headroomAttenuationDB(sampleRate: rate) + 13 + trim) < 0.0005)
            }
            settings.preampDB = -15
            #expect(settings.headroomAttenuationDB(sampleRate: rate) == 0)
            settings.preampDB = -6
            settings.autoHeadroom = false
            #expect(abs(try #require(settings.response(at: center, sampleRate: rate)) - 6) < 0.0005)
            settings.autoHeadroom = true
            settings.gains[band] = -12
            #expect(settings.headroomAttenuationDB(sampleRate: rate) == 0)
        }
    }

    @Test(arguments: [4_000.0, 8_000, 16_000])
    func unresolvedPolesKeepTheirStoredGainWithoutAttenuation(_ center: Double) throws {
        let band = try #require(EqualizerSettings.centerFrequencies.firstIndex(of: center))
        var gains = Array(repeating: 0.0, count: 10)
        gains[band] = 12
        let settings = EqualizerSettings(enabled: true, gains: gains)
        let boundary = 2 * center
        let threshold = boundary / (1 - 0x1p-20)
        for rate in [boundary, boundary.nextUp, threshold.nextDown] {
            #expect(!settings.activeBandIndices(sampleRate: rate).contains(band))
            #expect(settings.zoneControl(.treble, sampleRate: rate)?.activeFrequencies.contains(center) != true)
            #expect(settings.headroomAttenuationDB(sampleRate: rate) == 0)
            #expect(settings.response(at: (rate / 2).nextDown, sampleRate: rate) == 0)
            var edit = settings
            edit.setZoneGain(-3, for: .treble, sampleRate: rate)
            #expect(edit.gains[band] == 12)
        }
        let resolved = threshold.nextUp
        #expect(settings.activeBandIndices(sampleRate: resolved).contains(band))
        #expect(settings.zoneControl(.treble, sampleRate: resolved)?.activeFrequencies.contains(center) == true)
        #expect(abs(try #require(settings.response(at: center, sampleRate: resolved)) + 1) < 0.001)
        #expect(settings.gains == gains)
    }

    @Test(arguments: [8_000.0, 8_001, 11_025, 16_001, 22_050, 32_001, 44_100, 48_000, 96_000, 192_000, 768_000])
    func displayedCurveSamplesEveryActiveCenter(_ rate: Double) throws {
        let settings = EqualizerSettings(enabled: true, gains: [-3, 12, 7, 0, -5, -3, 10, 12, -8, 12])
        let centers = settings.activeBandIndices(sampleRate: rate).map { EqualizerSettings.centerFrequencies[$0] }
        for count in [2, 17, 32, 128, 160] {
            let curve = settings.responseCurve(sampleRate: rate, pointCount: count)
            #expect(curve.count == count)
            #expect(curve.first?.frequency == 20)
            #expect(curve.allSatisfy { $0.decibels.isFinite && $0.frequency < rate / 2 && $0.frequency <= 20_000 })
            #expect(zip(curve, curve.dropFirst()).allSatisfy { $0.frequency < $1.frequency })
            if count < 32 { continue }
            for center in centers {
                let row = try #require(curve.first { $0.frequency == center })
                #expect(row.decibels == settings.response(at: center, sampleRate: rate))
            }
        }
    }

    @Test(arguments: [8_001.0, 16_001, 32_001])
    func graphKeepsANarrowPeakLocal(_ rate: Double) throws {
        let center = (rate - 1) / 2
        let band = try #require(EqualizerSettings.centerFrequencies.firstIndex(of: center))
        for gain in [-12.0, 12] {
            var settings = EqualizerSettings.flat
            settings.gains[band] = gain
            for count in [32, 128, 160] {
                let curve = settings.responseCurve(sampleRate: rate, pointCount: count)
                let frequency = center * 0.95
                let right = try #require(curve.firstIndex { $0.frequency >= frequency })
                let lower = curve[right - 1], upper = curve[right]
                // Both canvases join samples by straight lines on a log axis.
                let position = log(frequency / lower.frequency) / log(upper.frequency / lower.frequency)
                let plottedDB = lower.decibels + position * (upper.decibels - lower.decibels)
                let actualDB = try #require(settings.response(at: frequency, sampleRate: rate))
                #expect(abs(plottedDB - actualDB) < 0.1)
            }
        }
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

    @Test func bypassedProfileEditsNeverTouchSamplesOrStartProcessing() throws {
        let state = try #require(REVEQCreate())
        defer { REVEQRelease(state) }
        var format = floatFormat(sampleRate: 48_000, channels: 1)
        try #require(REVEQPrepare(state, &format))
        REVEQSetVisualizationEnabled(state, true)
        var profile = EqualizerSettings(enabled: false, preampDB: -6)
        for bass in [0.0, 6.75, -1.5] {
            profile.setZoneGain(bass, for: .bass, sampleRate: 48_000)
            var configuration = profile.configuration(sampleRate: 48_000)
            try #require(REVEQPublish(state, &configuration))
            var finite: [Float] = [-0.0, -1.25, 0, 0.125]
            let original = finite.map(\.bitPattern)
            try #require(process(state, samples: &finite))
            #expect(finite.map(\.bitPattern) == original)
            #expect(!REVEQIsProcessing(state))
            #expect(REVEQOverloadCount(state) == 0)
            #expect(REVEQReadVisualizationLevels(state).peak == 1.25)
            var invalid: [Float] = [.nan, .infinity, -.infinity, -0.0]
            let bits = invalid.map(\.bitPattern)
            try #require(process(state, samples: &invalid))
            #expect(invalid.map(\.bitPattern) == bits)
            #expect(!REVEQReadVisualizationLevels(state).isAvailable)
        }
    }

    @Test func reapplyingTheSameCurveKeepsEveryFilterTailSample() throws {
        func tail(republish: Bool) throws -> [UInt32] {
            let state = try #require(REVEQCreate())
            defer { REVEQRelease(state) }
            var format = floatFormat(sampleRate: 48_000, channels: 1)
            try #require(REVEQPrepare(state, &format))
            var configuration = EqualizerSettings(enabled: true, gains: [12], autoHeadroom: false)
                .configuration(sampleRate: 48_000)
            try #require(REVEQPublish(state, &configuration))
            var warmup = [Float](repeating: 0, count: 960) + [0.5]
            try #require(process(state, samples: &warmup))
            if republish { try #require(REVEQPublish(state, &configuration)) }
            var decay = [Float](repeating: 0, count: 1_024)
            try #require(process(state, samples: &decay))
            #expect(decay.contains { $0 != 0 })
            return decay.map(\.bitPattern)
        }
        let reference = try tail(republish: false)
        let repeated = try tail(republish: true)
        #expect(repeated.elementsEqual(reference))
    }

    @Test func queuedGainFollowsTheLastRampSampleAcrossCallbackSizes() throws {
        func changes(_ sizes: [Int]) throws -> [Float] {
            let state = try #require(REVEQCreate())
            defer { REVEQRelease(state) }
            var format = floatFormat(sampleRate: 48_000, channels: 1)
            try #require(REVEQPrepare(state, &format))
            var output: [Float] = []
            for (index, size) in ([480] + sizes).enumerated() {
                if index < 2 {
                    var configuration = EqualizerSettings(enabled: true, preampDB: index == 0 ? -6 : -12,
                                                          autoHeadroom: false).configuration(sampleRate: 48_000)
                    try #require(REVEQPublish(state, &configuration))
                }
                var block = [Float](repeating: 0.5, count: size)
                try #require(process(state, samples: &block))
                output.append(contentsOf: block)
            }
            return output
        }
        let whole = try changes([1_440])
        let split = try changes([480, 960])
        let odd = try changes([479, 3, 1, 957])
        #expect(whole.elementsEqual(split))
        #expect(whole.elementsEqual(odd))
        let mid = 0.5 * pow(10.0, -6.0 / 20), end = 0.5 * pow(10.0, -12.0 / 20)
        let maxError = whole.enumerated().map { index, value in
            let t = Double(index % 960 + 1) / 960
            let expected = index < 960 ? 0.5 + t * (mid - 0.5) : mid + t * (end - mid)
            return abs(Double(value) - expected)
        }.max() ?? .infinity
        #expect(maxError < 0.0000001)
    }

    @Test func newerBypassAtLastRampFrameSupersedesAnUnheardEdit() throws {
        let state = try #require(REVEQCreate())
        defer { REVEQRelease(state) }
        var format = floatFormat(sampleRate: 48_000, channels: 1)
        try #require(REVEQPrepare(state, &format))
        func publish(_ enabled: Bool, _ gain: Double) throws {
            var control = EqualizerSettings(enabled: enabled, preampDB: gain, autoHeadroom: false)
                .configuration(sampleRate: 48_000)
            try #require(REVEQPublish(state, &control))
        }
        try publish(true, -3)
        var warmup = [Float](repeating: 0, count: 960)
        try #require(process(state, samples: &warmup))
        var half = [Float](repeating: 0, count: 480)
        try publish(false, -3)
        try #require(process(state, samples: &half))
        try publish(true, -12)
        try #require(process(state, samples: &half))
        #expect(!REVEQIsProcessing(state))
        try publish(false, -3)
        var dry: [Float] = (0..<960).map { $0.isMultiple(of: 2) ? 0.5 : -0.0 }
        let expected = dry.map(\.bitPattern)
        try #require(process(state, samples: &dry))
        #expect(dry.map(\.bitPattern) == expected)
        #expect(!REVEQIsProcessing(state))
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
