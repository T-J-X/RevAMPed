import AudioDSP
#if canImport(AudioToolbox)
import AudioToolbox
#endif
import Foundation
import Testing
#if REVPCM_ALLOCATION_GUARD
import PCMAllocationGuard
#endif

// Generated PCM only: no decoder, native tap, controller, player, device or output route.
@Suite("Pure two-span transition PCM", .serialized)
struct PCMTransitionRenderTests {
    @Test(arguments: PCMTestFormat.examples, [0, 1, 2])
    func partitionedSamplesMatchIndependentReference(spec: PCMTestFormat, curve: Int) throws {
        let fixture = try PCMFixture(spec: spec, a: 12_007, b: 12_011, overlap: 6_001, curve: curve)
        let a = PCMStorage(spec: spec, frames: 12_007) { frame, channel in signal(frame, channel, salt: 3) }
        let b = PCMStorage(spec: spec, frames: 12_011) { frame, channel in signal(frame, channel, salt: 11) }
        let output = PCMStorage(spec: spec, frames: 1_024) { _, _ in 9 }
        var clock: UInt64 = 0
        var iteration = 0
        var maximumError = 0.0
        var singleVoiceBitsMatch = true
        let blocks = [1, 64, 257, 1_024]
        while clock < fixture.plan.totalFrames {
            let start = Int(clock)
            let receipt = fixture.render(clock: &clock, a: a, b: b, output: output, frames: blocks[iteration % blocks.count])
            #expect(receipt.status == REVPCMOK)
            #expect(receipt.renderedFrames > 0)
            guard receipt.status == REVPCMOK, receipt.renderedFrames > 0 else { break }
            #expect(receipt.nextOutputFrame == UInt64(start) + UInt64(receipt.renderedFrames))
            #expect(receipt.outgoingNextFrame == min(clock, 12_007))
            #expect(receipt.incomingNextFrame == UInt64(max(0, Int(clock) - 6_006)))
            for frame in 0..<Int(receipt.renderedFrames) {
                let position = start + frame
                let weights = referenceWeights(position: position, a: 12_007, overlap: 6_001, curve: curve)
                for channel in 0..<spec.channels {
                    let av = weights.0 != 0 ? a.sample(position, channel) : 0
                    let bv = weights.1 != 0 ? b.sample(position - 6_006, channel) : 0
                    let expected = weights.0 == 1 ? av : weights.1 == 1 ? bv : av * weights.0 + bv * weights.1
                    maximumError = max(maximumError, abs(output.sample(frame, channel) - spec.quantized(expected)))
                    if weights.0 == 1 { singleVoiceBitsMatch = singleVoiceBitsMatch && output.bits(frame, channel) == a.bits(position, channel) }
                    if weights.1 == 1 { singleVoiceBitsMatch = singleVoiceBitsMatch && output.bits(frame, channel) == b.bits(position - 6_006, channel) }
                }
            }
            iteration += 1
        }
        #expect(clock == 18_017)
        #expect(maximumError < (spec.bits == 32 ? 0.000_002 : 0.000_000_000_002))
        #expect(singleVoiceBitsMatch)
        #expect(a.guardsIntact && b.guardsIntact && output.guardsIntact)
        #expect(fixture.render(clock: &clock, a: nil, b: nil, output: output, frames: 1).status == REVPCMEnd)
    }

    @Test(arguments: [0, 1, 2])
    func zeroOneAndTwoFrameBoundariesPreserveAuthoredSilence(overlap: Int) throws {
        let fixture = try PCMFixture(a: 4_093, b: 7, overlap: overlap)
        let a = PCMStorage(frames: 4_093) { frame, _ in frame == 4_092 ? 0.75 : frame == 19 ? -0.0 : 0 }
        let b = PCMStorage(frames: 7) { frame, _ in frame == 0 ? -0.5 : frame == 2 ? -0.0 : 0 }
        let output = PCMStorage(frames: 4_100) { _, _ in 9 }
        var clock: UInt64 = 0
        let receipt = fixture.render(clock: &clock, a: a, b: b, output: output, frames: 4_100)
        let effective = overlap < 2 ? 0 : 2
        #expect(receipt.status == REVPCMOK)
        #expect(clock == UInt64(4_100 - effective))
        #expect(output.bits(19, 0) == UInt64(Float(-0.0).bitPattern))
        #expect(output.bits(4_095 - effective, 0) == UInt64(Float(-0.0).bitPattern))
        if effective == 0 {
            #expect(output.sample(4_092, 0) == 0.75)
            #expect(output.sample(4_093, 0) == -0.5)
        } else {
            #expect(output.sample(4_091, 0) == 0)
            #expect(output.sample(4_092, 0) == 0)
        }
        #expect(a.guardsIntact && b.guardsIntact && output.guardsIntact)
    }

    @Test func smartIntensityAndTwelveSecondMaximumAreRealFrameAmounts() {
        var format = PCMTestFormat().format
        var request = REVPCMOverlapRequest(outgoingFrames: 2_000_000, incomingFrames: 2_000_000,
            preparedOutgoingFrames: 1_000_000, preparedIncomingFrames: 1_000_000,
            seconds: 6, mode: REVPCMSmart, intensity: REVPCMGentle, analysisValid: true, incomingReady: true)
        var observed: [UInt64] = []
        for intensity in [REVPCMGentle, REVPCMBalanced, REVPCMPronounced] {
            request.intensity = intensity
            var amount: UInt64 = 999
            #expect(REVPCMChooseOverlap(&format, &request, &amount) == REVPCMOK)
            observed.append(amount)
        }
        #expect(observed == [96_000, 192_000, 288_000])
        request.seconds = 12
        var amount: UInt64 = 999
        #expect(REVPCMChooseOverlap(&format, &request, &amount) == REVPCMOK)
        #expect(amount == 576_000)
        // Intensity scales the genuine eligible window, even with a higher user maximum.
        request.preparedIncomingFrames = 288_000
        observed.removeAll(keepingCapacity: true)
        for intensity in [REVPCMGentle, REVPCMBalanced, REVPCMPronounced] {
            request.intensity = intensity
            #expect(REVPCMChooseOverlap(&format, &request, &amount) == REVPCMOK)
            observed.append(amount)
        }
        #expect(observed == [96_000, 192_000, 288_000])
        request.preparedOutgoingFrames = 576_000
        request.preparedIncomingFrames = 576_000
        request.outgoingFrames = 576_000
        request.incomingFrames = 576_000
        observed.removeAll(keepingCapacity: true)
        for intensity in [REVPCMGentle, REVPCMBalanced, REVPCMPronounced] {
            request.intensity = intensity
            #expect(REVPCMChooseOverlap(&format, &request, &amount) == REVPCMOK)
            observed.append(amount)
        }
        #expect(observed == [96_000, 192_000, 288_000])
        request.outgoingFrames = 2_000_000
        request.incomingFrames = 2_000_000
        request.preparedOutgoingFrames = 1_000_000
        request.preparedIncomingFrames = 1_000_000
        request.preparedIncomingFrames = 123
        #expect(REVPCMChooseOverlap(&format, &request, &amount) == REVPCMOK)
        #expect(amount == 123)
        request.preparedIncomingFrames = 1
        #expect(REVPCMChooseOverlap(&format, &request, &amount) == REVPCMOK && amount == 0)
        request.preparedIncomingFrames = 1_000_000
        request.analysisValid = false
        #expect(REVPCMChooseOverlap(&format, &request, &amount) == REVPCMOK && amount == 0)
        request.analysisValid = true
        request.incomingReady = false
        #expect(REVPCMChooseOverlap(&format, &request, &amount) == REVPCMOK && amount == 0)
        request.incomingReady = true
        request.seconds = .nan
        #expect(REVPCMChooseOverlap(&format, &request, &amount) == REVPCMOK && amount == 0)
        request.mode = REVPCMManual
        amount = 777
        #expect(REVPCMChooseOverlap(&format, &request, &amount) == REVPCMInvalidArgument)
        #expect(amount == 777)
        for seconds in [1.0, 4.0, 12.0] {
            request.seconds = seconds
            #expect(REVPCMChooseOverlap(&format, &request, &amount) == REVPCMOK)
            #expect(amount == UInt64(48_000 * seconds))
        }
        request.seconds = 12
        request.outgoingFrames = 999
        request.preparedOutgoingFrames = 999
        #expect(REVPCMChooseOverlap(&format, &request, &amount) == REVPCMOK && amount == 499)
    }

    @Test func twelveSecondPreparationPreservesEQAndRejectsBoundsWithoutPartialTableWrite() throws {
        let fixture = try PCMFixture(a: 1_152_000, b: 1_152_000, overlap: 576_000, curve: 1)
        #expect(fixture.plan.overlapFrames == 576_000 && fixture.plan.totalFrames == 1_728_000)
        let generation = REVEQFormatGeneration(fixture.state)
        var format = fixture.spec.format
        var sentinel = REVPCMTransitionGain(outgoing: 9, incoming: 9)
        var rejected = REVPCMTransitionPlan()
        rejected.generation = 999
        #expect(REVPCMPrepareTransition(fixture.state, &format, 10, 10, 6, 78, 257,
            REVPCMLinear, false, &sentinel, 1, &rejected) == REVPCMInvalidArgument)
        #expect(sentinel.outgoing == 9 && sentinel.incoming == 9 && rejected.generation == 999)
        #expect(REVPCMPrepareTransition(fixture.state, &format, UInt64.max, UInt64.max, 0, 78, 257,
            REVPCMLinear, false, nil, 0, &rejected) == REVPCMInvalidArgument)
        format.mFormatFlags = kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked
        #expect(REVPCMPrepareTransition(fixture.state, &format, 10, 10, 0, 78, 257,
            REVPCMLinear, false, nil, 0, &rejected) == REVPCMInvalidFormat)
        #expect(REVEQFormatGeneration(fixture.state) == generation && rejected.generation == 999)
    }

    @Test(arguments: [0, 1, 2])
    func genuineTablesHaveExactEndpointsAndDistinctInteriorShapes(curve: Int) throws {
        let fixture = try PCMFixture(a: 14, b: 14, overlap: 7, curve: curve)
        #expect(fixture.table[0].outgoing == 1 && fixture.table[0].incoming == 0)
        #expect(fixture.table[6].outgoing == 0 && fixture.table[6].incoming == 1)
        let expected = referenceWeights(position: 8, a: 14, overlap: 7, curve: curve)
        #expect(abs(fixture.table[1].outgoing - expected.0) < 0.000_000_000_001)
        #expect(abs(fixture.table[1].incoming - expected.1) < 0.000_000_000_001)
    }

    @Test func inactiveNullVoicesAndZeroWeightNaNAreNeverRead() throws {
        let fixture = try PCMFixture(a: 8, b: 8, overlap: 4)
        let a = PCMStorage(frames: 8) { _, _ in 0.25 }
        let b = PCMStorage(frames: 8) { frame, _ in frame == 0 ? .nan : 0.75 }
        let output = PCMStorage(frames: 8) { _, _ in 9 }
        var clock: UInt64 = 0
        #expect(fixture.render(clock: &clock, a: a, b: nil, output: output, frames: 5).status == REVPCMOK)
        #expect(clock == 5)
        clock = 4
        #expect(fixture.render(clock: &clock, a: a, b: b, output: output, frames: 1).status == REVPCMOK)
        #expect(output.sample(0, 0) == 0.25)
        clock = 7
        #expect(fixture.render(clock: &clock, a: nil, b: b, output: output, frames: 1).status == REVPCMOK)
        #expect(output.sample(0, 0) == 0.75)
    }

    @Test func needInputPauseAndRecoveryPreserveActualClockAndMeter() throws {
        let fixture = try PCMFixture(a: 8, b: 8, overlap: 4)
        REVEQSetVisualizationEnabled(fixture.state, true)
        let a = PCMStorage(frames: 8) { _, _ in 0.25 }
        let b = PCMStorage(frames: 8) { _, _ in 0.75 }
        let output = PCMStorage(frames: 8) { _, _ in 9 }
        var clock: UInt64 = 0
        #expect(fixture.render(clock: &clock, a: a, b: nil, output: output, frames: 2).status == REVPCMOK)
        let previous = REVEQReadVisualizationLevels(fixture.state)
        #expect(previous.isAvailable && previous.peak == 0.25)
        output.fill { _, _ in 9 }
        #expect(fixture.render(clock: &clock, a: a, b: nil, output: output, frames: 0).status == REVPCMNoFrames)
        #expect(clock == 2)
        let unavailable = fixture.render(clock: &clock, a: a, b: nil, output: output, frames: 6)
        #expect(unavailable.status == REVPCMNeedInput && unavailable.renderedFrames == 0)
        #expect(clock == 2 && output.sample(0, 0) == 9)
        #expect(REVEQReadVisualizationLevels(fixture.state).sequence == previous.sequence)
        #expect(fixture.render(clock: &clock, a: a, b: b, output: output, frames: 6).status == REVPCMOK)
        #expect(clock == 8 && REVEQReadVisualizationLevels(fixture.state).sequence > previous.sequence)
    }

    @Test func callerAndActualPreparedFormatGenerationsRejectABA() throws {
        let fixture = try PCMFixture(a: 8, b: 8, overlap: 0)
        let a = PCMStorage(frames: 8) { _, _ in 0.25 }
        let output = PCMStorage(frames: 8) { _, _ in 9 }
        var clock: UInt64 = 0
        #expect(fixture.render(clock: &clock, a: a, b: nil, output: output, frames: 1, expected: 78).status == REVPCMStaleGeneration)
        var changed = PCMTestFormat(rate: 96_000).format
        #expect(REVEQPrepare(fixture.state, &changed))
        var restored = fixture.spec.format
        #expect(REVEQPrepare(fixture.state, &restored))
        #expect(REVEQFormatGeneration(fixture.state) != fixture.plan.eqFormatGeneration)
        #expect(fixture.render(clock: &clock, a: a, b: nil, output: output, frames: 1).status == REVPCMStaleGeneration)
        #expect(clock == 0 && output.sample(0, 0) == 9)
    }

    @Test(arguments: [Double.nan, Double.infinity, -Double.infinity])
    func activeNonfiniteInputRejectsWholeBlockWithoutPublication(bad: Double) throws {
        let fixture = try PCMFixture(a: 8, b: 8, overlap: 4)
        REVEQSetVisualizationEnabled(fixture.state, true)
        let a = PCMStorage(frames: 8) { frame, _ in frame == 6 ? bad : 0.25 }
        let b = PCMStorage(frames: 8) { _, _ in 0.75 }
        let output = PCMStorage(frames: 8) { _, _ in 9 }
        var clock: UInt64 = 0
        #expect(fixture.render(clock: &clock, a: a, b: b, output: output, frames: 7).status == REVPCMInvalidSamples)
        #expect(clock == 0 && output.sample(0, 0) == 9 && output.sample(6, 0) == 9)
        #expect(!REVEQReadVisualizationLevels(fixture.state).isAvailable)
        #expect(a.guardsIntact && b.guardsIntact && output.guardsIntact)
    }

    @Test func metadataCapacityFormatTrimAndLateWindowsAreValidatedBeforeWrite() throws {
        let fixture = try PCMFixture(a: 8, b: 8, overlap: 4)
        let a = PCMStorage(frames: 8) { _, _ in 0.25 }
        let b = PCMStorage(frames: 8) { _, _ in 0.75 }
        let output = PCMStorage(frames: 8) { _, _ in 9 }
        var clock: UInt64 = 0
        var span = a.span()
        span.bufferListBytes = 4
        #expect(fixture.renderSpan(clock: &clock, a: &span, output: output, frames: 1).status == REVPCMInvalidBuffer)
        span = a.span(); span.format.mSampleRate = 96_000
        #expect(fixture.renderSpan(clock: &clock, a: &span, output: output, frames: 1).status == REVPCMInvalidFormat)
        span = a.span(); span.trimAlreadyApplied = false
        #expect(fixture.renderSpan(clock: &clock, a: &span, output: output, frames: 1).status == REVPCMInvalidBuffer)
        span = a.span(); span.generation = 78
        #expect(fixture.renderSpan(clock: &clock, a: &span, output: output, frames: 1).status == REVPCMStaleGeneration)
        span = a.span(); span.windowFrames = 1
        #expect(fixture.renderSpan(clock: &clock, a: &span, output: output, frames: 2).status == REVPCMNeedInput)
        #expect(fixture.render(clock: &clock, a: a, b: b, output: output, frames: 1, outputMetadataBytes: 4).status == REVPCMInvalidBuffer)
        output.buffers[0].mDataByteSize = 3
        #expect(fixture.render(clock: &clock, a: a, b: b, output: output, frames: 1).status == REVPCMInvalidBuffer)
        #expect(clock == 0 && output.sample(0, 0) == 9)
        #expect(output.guardsIntact)
    }

    @Test func sourceOutputPlaneGainMetadataAndClockAliasesAreRejected() throws {
        let spec = PCMTestFormat(channels: 2, planar: true)
        let fixture = try PCMFixture(spec: spec, a: 8, b: 8, overlap: 4)
        let a = PCMStorage(spec: spec, frames: 8) { _, _ in 0 }
        let b = PCMStorage(spec: spec, frames: 8) { _, _ in 0.75 }
        let output = PCMStorage(spec: spec, frames: 8) { _, _ in 9 }
        var clock: UInt64 = 0
        let genuine = output.buffers[0].mData
        output.buffers[0].mData = a.buffers[0].mData
        #expect(fixture.render(clock: &clock, a: a, b: b, output: output, frames: 1).status == REVPCMUnsupportedAlias)
        output.buffers[0].mData = output.buffers[1].mData
        #expect(fixture.render(clock: &clock, a: a, b: b, output: output, frames: 1).status == REVPCMUnsupportedAlias)
        output.buffers[0].mData = UnsafeMutableRawPointer(fixture.table)
        #expect(fixture.render(clock: &clock, a: a, b: b, output: output, frames: 1).status == REVPCMUnsupportedAlias)
        output.buffers[0].mData = UnsafeMutableRawPointer(output.list)
        #expect(fixture.render(clock: &clock, a: a, b: b, output: output, frames: 1).status == REVPCMUnsupportedAlias)
        output.buffers[0].mData = genuine
        let aliasedClock = try #require(a.buffers[0].mData).assumingMemoryBound(to: UInt64.self)
        var span = a.span()
        let result = REVPCMRenderTransition(&fixture.plan, 77, fixture.state, aliasedClock, &span, nil,
            output.list, output.metadataBytes, 1)
        #expect(result.status == REVPCMUnsupportedAlias)
        #expect(clock == 0 && a.sample(0, 0) == 0 && output.sample(0, 0) == 9)
        #expect(a.guardsIntact && b.guardsIntact && output.guardsIntact)
    }

    @Test func genuineOpaqueEQStorageCannotBeUsedAsRenderMetadataOrSamples() throws {
        let fixture = try PCMFixture(a: 8, b: 8, overlap: 0)
        let a = PCMStorage(frames: 8) { _, _ in 0.25 }
        let output = PCMStorage(frames: 8) { _, _ in 9 }
        var clock: UInt64 = 0
        var span = a.span()
        let eqAddress = UnsafeMutableRawPointer(fixture.state)
        let eqMetadata = eqAddress.assumingMemoryBound(to: AudioBufferList.self)
        // One owned byte is enough for the address-alias guard; no ABL or private EQ field
        // is fabricated, modified or dereferenced through this rejected metadata pointer.
        let metadataResult = REVPCMRenderTransition(&fixture.plan, 77, fixture.state, &clock, &span, nil,
            eqMetadata, 1, 1)
        #expect(metadataResult.status == REVPCMUnsupportedAlias)
        span.buffers = UnsafePointer(eqMetadata); span.bufferListBytes = 1
        #expect(fixture.renderSpan(clock: &clock, a: &span, output: output, frames: 1).status == REVPCMUnsupportedAlias)
        span = a.span(); span.windowFrames = 1
        a.buffers[0].mData = eqAddress
        a.buffers[0].mDataByteSize = 4
        #expect(fixture.renderSpan(clock: &clock, a: &span, output: output, frames: 1).status == REVPCMUnsupportedAlias)
        let originalOutput = output.buffers[0]
        output.buffers[0].mData = eqAddress; output.buffers[0].mDataByteSize = 4
        #expect(fixture.render(clock: &clock, a: nil, b: nil, output: output, frames: 1).status == REVPCMUnsupportedAlias)
        output.buffers[0] = originalOutput
        #expect(clock == 0 && output.sample(0, 0) == 9)
        #expect(REVEQSampleRate(fixture.state) == 48_000 && REVEQFormatSupported(fixture.state))
        #expect(REVEQFormatGeneration(fixture.state) == fixture.plan.eqFormatGeneration)
        #expect(output.guardsIntact)
    }

    @Test func forgedClockAndPlanOverflowCannotAdvanceOrWrite() throws {
        let fixture = try PCMFixture(a: 8, b: 8, overlap: 0)
        let output = PCMStorage(frames: 8) { _, _ in 9 }
        var clock = UInt64.max
        #expect(fixture.render(clock: &clock, a: nil, b: nil, output: output, frames: 1).status == REVPCMInvalidArgument)
        #expect(clock == UInt64.max && output.sample(0, 0) == 9)
        clock = 0
        fixture.plan.incomingFrames = UInt64.max
        #expect(fixture.render(clock: &clock, a: nil, b: nil, output: output, frames: 1).status == REVPCMInvalidPlan)
        #expect(clock == 0 && output.sample(0, 0) == 9)
    }

    @Test func conservativeEnvelopeAndUnprotectedOverloadAreMeasuredSamples() throws {
        let a = PCMStorage(frames: 10) { _, _ in 1 }
        let b = PCMStorage(frames: 10) { _, _ in 1 }
        let output = PCMStorage(frames: 15) { _, _ in 9 }
        let unprotected = try PCMFixture(a: 10, b: 10, overlap: 5, curve: 1)
        var flat = REVEQConfiguration()
        let zeroGains = Array(repeating: 0.0, count: 10)
        zeroGains.withUnsafeBufferPointer { REVEQMakeConfiguration(48_000, $0.baseAddress, 0, false, true, &flat) }
        #expect(REVEQPublish(unprotected.state, &flat))
        REVEQSetVisualizationEnabled(unprotected.state, true)
        var clock: UInt64 = 0
        #expect(unprotected.render(clock: &clock, a: a, b: b, output: output, frames: 15).status == REVPCMOK)
        #expect(abs(output.sample(7, 0) - sqrt(2)) < 0.000_002)
        #expect(REVEQOverloadCount(unprotected.state) > 0)
        #expect(REVEQReadVisualizationLevels(unprotected.state).peak > 1.4)
        let protected = try PCMFixture(a: 10, b: 10, overlap: 5, curve: 1, protect: true)
        #expect(REVEQPublish(protected.state, &flat))
        clock = 0
        #expect(protected.render(clock: &clock, a: a, b: b, output: output, frames: 15).status == REVPCMOK)
        #expect((0..<15).allSatisfy { abs(output.sample($0, 0) - 1) < 0.000_002 })
        #expect(REVEQOverloadCount(protected.state) == 0)
    }

    @Test func mixedFloatOverflowAndInvalidAccessedGainAreAtomicFailures() throws {
        let fixture = try PCMFixture(a: 10, b: 10, overlap: 5, curve: 1)
        let a = PCMStorage(frames: 10) { _, _ in Double(Float.greatestFiniteMagnitude) }
        let b = PCMStorage(frames: 10) { _, _ in Double(Float.greatestFiniteMagnitude) }
        let output = PCMStorage(frames: 15) { _, _ in 9 }
        var clock: UInt64 = 0
        #expect(fixture.render(clock: &clock, a: a, b: b, output: output, frames: 15).status == REVPCMInvalidSamples)
        #expect(clock == 0 && output.sample(0, 0) == 9)
        fixture.table[2].incoming = .nan
        let normal = PCMStorage(frames: 10) { _, _ in 0.25 }
        #expect(fixture.render(clock: &clock, a: normal, b: normal, output: output, frames: 15).status == REVPCMInvalidSamples)
        #expect(clock == 0 && output.sample(0, 0) == 9)
        // Corruption outside this block must not trigger a full-table callback scan.
        #expect(fixture.render(clock: &clock, a: normal, b: nil, output: output, frames: 1).status == REVPCMOK)
    }

    @Test func persistentTenBandEQMatchesIndependentMixProcessedExactlyOnce() throws {
        let fixture = try PCMFixture(a: 4_093, b: 4_109, overlap: 997, curve: 2)
        let referenceState = try #require(REVEQCreate())
        defer { REVEQRelease(referenceState) }
        var format = fixture.spec.format
        #expect(REVEQPrepare(referenceState, &format))
        let gains = [3.0, -2, 4, -3, 2, -4, 3, -2, 1, -1]
        var configuration = REVEQConfiguration()
        gains.withUnsafeBufferPointer { REVEQMakeConfiguration(48_000, $0.baseAddress, -3, false, true, &configuration) }
        #expect(REVEQPublish(fixture.state, &configuration))
        #expect(REVEQPublish(referenceState, &configuration))
        let a = PCMStorage(frames: 4_093) { frame, _ in signal(frame, 0, salt: 3) }
        let b = PCMStorage(frames: 4_109) { frame, _ in signal(frame, 0, salt: 11) }
        let output = PCMStorage(frames: 257) { _, _ in 9 }
        let reference = PCMStorage(frames: 257) { _, _ in 9 }
        var clock: UInt64 = 0
        var maximumError = 0.0
        while clock < fixture.plan.totalFrames {
            let start = Int(clock)
            let count = min(257, Int(fixture.plan.totalFrames - clock))
            reference.fill { frame, _ in
                guard frame < count else { return 0 }
                let position = start + frame
                let weights = referenceWeights(position: position, a: 4_093, overlap: 997, curve: 2)
                let av = weights.0 != 0 ? a.sample(position, 0) : 0
                let bv = weights.1 != 0 ? b.sample(position - 3_096, 0) : 0
                return weights.0 == 1 ? av : weights.1 == 1 ? bv : av * weights.0 + bv * weights.1
            }
            #expect(REVEQProcess(referenceState, reference.list, UInt32(count), false))
            let receipt = fixture.render(clock: &clock, a: a, b: b, output: output, frames: count)
            #expect(receipt.status == REVPCMOK)
            guard receipt.status == REVPCMOK else { break }
            for frame in 0..<count { maximumError = max(maximumError, abs(output.sample(frame, 0) - reference.sample(frame, 0))) }
        }
        #expect(maximumError < 0.000_002)
        #expect(clock == 7_205)
        #expect(REVEQIsProcessing(fixture.state))
        #expect(a.guardsIntact && b.guardsIntact && output.guardsIntact && reference.guardsIntact)
    }

    #if REVPCM_ALLOCATION_GUARD
    @Test func actualAudioDSPRenderIntervalCallsNoAllocator() throws {
        let fixture = try PCMFixture(a: 4_093, b: 4_109, overlap: 997, curve: 1)
        let a = PCMStorage(frames: 4_093) { _, _ in 0.25 }
        let b = PCMStorage(frames: 4_109) { _, _ in -0.5 }
        let output = PCMStorage(frames: 257) { _, _ in 9 }
        var clock: UInt64 = 0
        var allOK = true
        // Deliberate guard calibration, separate from the actual render-only interval.
        REVPCMFixtureArm()
        REVPCMFixtureProbeAllocation()
        let calibration = REVPCMFixtureDisarm()
        #expect(calibration == 2)
        REVPCMFixtureArm()
        while clock < fixture.plan.totalFrames {
            let receipt = fixture.render(clock: &clock, a: a, b: b, output: output, frames: 257)
            if receipt.status != REVPCMOK { allOK = false; break }
        }
        let calls = REVPCMFixtureDisarm()
        #expect(allOK && clock == 7_205)
        #expect(calls == 0)
    }
    #endif
}

struct PCMTestFormat: Sendable {
    var bits = 32
    var channels = 1
    var planar = false
    var rate = 48_000.0
    static let examples = [PCMTestFormat(rate: 44_100), PCMTestFormat(channels: 2, planar: true),
        PCMTestFormat(bits: 64, channels: 2, rate: 96_000), PCMTestFormat(bits: 64, channels: 8, planar: true, rate: 192_000)]
    var format: AudioStreamBasicDescription {
        let bytes = UInt32(bits / 8 * (planar ? 1 : channels))
        return AudioStreamBasicDescription(mSampleRate: rate, mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked | (planar ? kAudioFormatFlagIsNonInterleaved : 0),
            mBytesPerPacket: bytes, mFramesPerPacket: 1, mBytesPerFrame: bytes,
            mChannelsPerFrame: UInt32(channels), mBitsPerChannel: UInt32(bits), mReserved: 0)
    }
    func quantized(_ value: Double) -> Double { bits == 32 ? Double(Float(value)) : value }
}

private enum PCMFixtureError: Error { case rejectedPreparation }

private final class PCMFixture {
    let spec: PCMTestFormat
    let state: OpaquePointer
    let table: UnsafeMutablePointer<REVPCMTransitionGain>
    var plan = REVPCMTransitionPlan()
    init(spec: PCMTestFormat = PCMTestFormat(), a: Int, b: Int, overlap: Int, curve: Int = 0, protect: Bool = false) throws {
        self.spec = spec
        state = try #require(REVEQCreate())
        table = .allocate(capacity: max(1, overlap))
        table.initialize(repeating: REVPCMTransitionGain(), count: max(1, overlap))
        var format = spec.format
        let cCurve = curve == 1 ? REVPCMEqualPower : curve == 2 ? REVPCMSmoothEqualGain : REVPCMLinear
        guard REVEQPrepare(state, &format), REVPCMPrepareTransition(state, &format, UInt64(a), UInt64(b),
            UInt64(overlap), 77, UInt32(REVPCMMaximumRenderFrames), cCurve, protect, table, UInt64(max(1, overlap)), &plan) == REVPCMOK
        else { throw PCMFixtureError.rejectedPreparation }
    }
    deinit { table.deallocate(); REVEQRelease(state) }
    func render(clock: inout UInt64, a: PCMStorage?, b: PCMStorage?, output: PCMStorage, frames: Int,
                expected: UInt64 = 77, outputMetadataBytes: UInt32? = nil) -> REVPCMTransitionReceipt {
        withSpan(a) { aPointer in
            withSpan(b) { bPointer in
                REVPCMRenderTransition(&plan, expected, state, &clock, aPointer, bPointer, output.list,
                    outputMetadataBytes ?? output.metadataBytes, UInt32(frames))
            }
        }
    }
    func renderSpan(clock: inout UInt64, a: inout REVPCMSpan, output: PCMStorage, frames: Int) -> REVPCMTransitionReceipt {
        REVPCMRenderTransition(&plan, 77, state, &clock, &a, nil, output.list, output.metadataBytes, UInt32(frames))
    }
}

private func withSpan<R>(_ storage: PCMStorage?, _ body: (UnsafePointer<REVPCMSpan>?) -> R) -> R {
    guard let storage else { return body(nil) }
    var span = storage.span()
    return withUnsafePointer(to: &span) { body($0) }
}

private final class PCMStorage {
    let spec: PCMTestFormat
    let frames: Int
    let metadataBytes: UInt32
    let list: UnsafeMutablePointer<AudioBufferList>
    private let metadata: UnsafeMutableRawPointer
    private let backing: [UnsafeMutableRawPointer]
    private let planeBytes: Int
    var buffers: UnsafeMutableAudioBufferListPointer { UnsafeMutableAudioBufferListPointer(list) }
    init(spec: PCMTestFormat = PCMTestFormat(), frames: Int, samples: (Int, Int) -> Double) {
        self.spec = spec; self.frames = frames
        let count = spec.planar ? spec.channels : 1
        let bytes = MemoryLayout<AudioBufferList>.size + (count - 1) * MemoryLayout<AudioBuffer>.stride
        metadataBytes = UInt32(bytes)
        metadata = .allocate(byteCount: bytes, alignment: MemoryLayout<AudioBufferList>.alignment)
        metadata.initializeMemory(as: UInt8.self, repeating: 0, count: bytes)
        list = metadata.bindMemory(to: AudioBufferList.self, capacity: 1)
        list.pointee.mNumberBuffers = UInt32(count)
        let dataBytes = frames * spec.bits / 8 * (spec.planar ? 1 : spec.channels)
        planeBytes = dataBytes
        backing = (0..<count).map { _ in
            let pointer = UnsafeMutableRawPointer.allocate(byteCount: dataBytes + 128, alignment: 16)
            pointer.initializeMemory(as: UInt8.self, repeating: 0xCD, count: dataBytes + 128)
            return pointer
        }
        for i in 0..<count {
            buffers[i] = AudioBuffer(mNumberChannels: UInt32(spec.planar ? 1 : spec.channels),
                mDataByteSize: UInt32(planeBytes), mData: backing[i].advanced(by: 64))
        }
        fill(samples)
    }
    deinit { for pointer in backing { pointer.deallocate() }; metadata.deallocate() }
    func fill(_ samples: (Int, Int) -> Double) {
        for frame in 0..<frames {
            for channel in 0..<spec.channels {
                let pointer = address(frame, channel)
                if spec.bits == 32 { pointer.storeBytes(of: Float(samples(frame, channel)), as: Float.self) }
                else { pointer.storeBytes(of: samples(frame, channel), as: Double.self) }
            }
        }
    }
    func address(_ frame: Int, _ channel: Int) -> UnsafeMutableRawPointer {
        let plane = spec.planar ? channel : 0
        let index = spec.planar ? frame : frame * spec.channels + channel
        return backing[plane].advanced(by: 64 + index * spec.bits / 8)
    }
    func sample(_ frame: Int, _ channel: Int) -> Double {
        spec.bits == 32 ? Double(address(frame, channel).load(as: Float.self)) : address(frame, channel).load(as: Double.self)
    }
    func bits(_ frame: Int, _ channel: Int) -> UInt64 {
        spec.bits == 32 ? UInt64(address(frame, channel).load(as: UInt32.self)) : address(frame, channel).load(as: UInt64.self)
    }
    func span() -> REVPCMSpan {
        REVPCMSpan(format: spec.format, generation: 77, sourceFrames: UInt64(frames), windowStartFrame: 0,
            windowFrames: UInt32(frames), bufferListBytes: metadataBytes, buffers: UnsafePointer(list), trimAlreadyApplied: true)
    }
    var guardsIntact: Bool {
        backing.allSatisfy { pointer in
            (0..<64).allSatisfy { pointer.load(fromByteOffset: $0, as: UInt8.self) == 0xCD }
                && (0..<64).allSatisfy { pointer.load(fromByteOffset: 64 + planeBytes + $0, as: UInt8.self) == 0xCD }
        }
    }
}

private func referenceWeights(position: Int, a: Int, overlap: Int, curve: Int) -> (Double, Double) {
    let effective = overlap < 2 ? 0 : overlap
    if position < a - effective { return (1, 0) }
    if position >= a { return (0, 1) }
    let j = position - (a - effective)
    if j == 0 { return (1, 0) }
    if j == effective - 1 { return (0, 1) }
    let x = Double(j) / Double(effective - 1)
    if curve == 1 { return (cos(.pi * x / 2), sin(.pi * x / 2)) }
    let incoming = curve == 2 ? 3 * x * x - 2 * x * x * x : x
    return (1 - incoming, incoming)
}

private func signal(_ frame: Int, _ channel: Int, salt: Int) -> Double {
    if frame % 79 == 0 { return -0.0 }
    if frame % 113 == 0 { return 0 }
    if frame == 997 + salt { return channel % 2 == 0 ? 0.8 : -0.8 }
    return Double((frame * (salt + 7) + channel * 37) % 101 - 50) / 128
}
