import AudioDSP
#if canImport(AudioToolbox)
import AudioToolbox
#endif
import Foundation
import Observation
import Synchronization
import Testing
@testable import PlaybackKit

/// Offline production DSP calls and the actual publisher; no media item, playback or device.
@Suite("Completed PCM identities and existing-sampler stamped publication")
@MainActor
struct VisualizationStampedTests {
    @Test func continuingIdenticalPCMBlocksHaveNewCoherentIdentitiesAndObservationTimes() throws {
        let dsp = try makeDSP()
        defer { REVEQRelease(dsp) }
        let publication = PlaybackVisualization()
        let session = publication.beginSession(playbackGenerationID: UUID(), occurrenceID: UUID())
        let first = try process(dsp, sample: 0.25)
        #expect(first.sequence > 0 && first.sequence & 1 == 0)
        #expect(first.epoch > 0)
        #expect(publication.publish(block: first, for: session, at: publication.clockOrigin))
        let firstFrame = try #require(publication.state.frame)
        let second = try process(dsp, sample: 0.25)
        #expect(second.levels == first.levels)
        #expect(second.sequence > first.sequence)
        #expect(second.epoch == first.epoch)
        #expect(publication.publish(block: second, for: session, at: publication.clockOrigin.advanced(by: .seconds(0.20))))
        let secondFrame = try #require(publication.state.frame)
        #expect(secondFrame.observedAt.seconds == 0.20)
        #expect(secondFrame.observedAt != firstFrame.observedAt)
        #expect(publication.snapshot == second.levels)
    }

    @Test func heldCompletedBlockExpiresAndCannotBeRestampedByPolling() throws {
        let dsp = try makeDSP()
        defer { REVEQRelease(dsp) }
        let block = try process(dsp, sample: 0.5)
        let publication = PlaybackVisualization()
        let session = publication.beginSession(playbackGenerationID: UUID(), occurrenceID: UUID())
        publication.publish(block: block, for: session, at: publication.clockOrigin)
        let observed = try #require(publication.state.frame?.observedAt)
        for seconds in [0.05, 0.25, 0.26, 1.0] {
            let held = try #require(PlaybackVisualizationBlock(raw: REVEQReadVisualizationLevels(dsp)))
            #expect(held == block)
            publication.publish(block: held, for: session, at: publication.clockOrigin.advanced(by: .seconds(seconds)))
            if seconds <= 0.25 {
                #expect(publication.state.frame?.observedAt == observed)
                #expect(publication.snapshot == block.levels)
            } else {
                #expect(publication.state.frame == nil)
                #expect(publication.snapshot == .unavailable)
            }
        }
        let newBlock = try process(dsp, sample: 0.5)
        publication.publish(block: newBlock, for: session, at: publication.clockOrigin.advanced(by: .seconds(1.05)))
        #expect(publication.state.frame?.observedAt.seconds == 1.05)
        #expect(publication.state.frame?.block.levels == block.levels)
    }

    @Test func actualPublisherEvaluationInvalidatesObservableConsumerForHeldAndExpiredFrames() throws {
        let dsp = try makeDSP()
        defer { REVEQRelease(dsp) }
        let block = try process(dsp, sample: 0.25)
        let publication = PlaybackVisualization()
        let session = publication.beginSession(playbackGenerationID: UUID(), occurrenceID: UUID())
        publication.publish(block: block, for: session, at: publication.clockOrigin)
        let first = try #require(publication.state.frame)
        let invalidations = Mutex(0)
        for (index, seconds) in [0.05, 0.10, 0.25, 0.30].enumerated() {
            _ = withObservationTracking { publication.state } onChange: { invalidations.withLock { $0 += 1 } }
            publication.publish(block: block, for: session, at: publication.clockOrigin.advanced(by: .seconds(seconds)))
            #expect(invalidations.withLock { $0 } == index + 1)
            #expect(publication.state.evaluationTime?.seconds == seconds)
            if seconds <= 0.25 { #expect(publication.state.frame == first) }
            else { #expect(publication.state.frame == nil) }
        }
        #expect(publication.snapshot == .unavailable)
    }

    @Test func disableReenableEpochFencesOldPCMUntilANewBlockActuallyCompletes() throws {
        let dsp = try makeDSP()
        defer { REVEQRelease(dsp) }
        let before = try process(dsp, sample: 0.25)
        REVEQSetVisualizationEnabled(dsp, true)
        #expect(PlaybackVisualizationBlock(raw: REVEQReadVisualizationLevels(dsp)) == before)
        REVEQSetVisualizationEnabled(dsp, false)
        let disabled = REVEQReadVisualizationLevels(dsp)
        #expect(!disabled.isAvailable && disabled.sequence == 0 && disabled.epoch == 0)
        REVEQSetVisualizationEnabled(dsp, true)
        #expect(PlaybackVisualizationBlock(raw: REVEQReadVisualizationLevels(dsp)) == nil)
        let after = try process(dsp, sample: 0.25)
        #expect(after.epoch > before.epoch)
        #expect(after.sequence > before.sequence)
        #expect(after.levels == before.levels)
    }

    @Test func sourceAndOccurrenceSessionChangesRejectLatePublicationWithoutTouchingNewState() throws {
        let dsp = try makeDSP()
        defer { REVEQRelease(dsp) }
        let block = try process(dsp, sample: 0.25)
        let publication = PlaybackVisualization()
        let generation = UUID(), occurrence = UUID()
        let first = publication.beginSession(playbackGenerationID: generation, occurrenceID: occurrence)
        publication.publish(block: block, for: first, at: publication.clockOrigin)
        #expect(publication.beginSession(playbackGenerationID: generation, occurrenceID: occurrence) == first)
        for context in [(UUID(), occurrence), (UUID(), UUID())] {
            let replacement = publication.beginSession(playbackGenerationID: context.0, occurrenceID: context.1)
            #expect(publication.state == .unavailable)
            let newBlock = try process(dsp, sample: 0.5)
            publication.publish(block: newBlock, for: replacement, at: publication.clockOrigin.advanced(by: .seconds(0.1)))
            let current = publication.state
            #expect(!publication.publish(block: block, for: first, at: publication.clockOrigin.advanced(by: .seconds(0.2))))
            #expect(publication.state == current)
            #expect(publication.state.playbackGenerationID == context.0)
            #expect(publication.state.occurrenceID == context.1)
        }
    }

    @Test func clearingAndResumingSameSourceUsesANewFenceAndCannotRevivePreviousTask() throws {
        let dsp = try makeDSP()
        defer { REVEQRelease(dsp) }
        let block = try process(dsp, sample: 0.25)
        let publication = PlaybackVisualization()
        let generation = UUID(), occurrence = UUID()
        let old = publication.beginSession(playbackGenerationID: generation, occurrenceID: occurrence)
        publication.publish(block: block, for: old, at: publication.clockOrigin)
        publication.clear()
        #expect(publication.state == .unavailable && publication.snapshot == .unavailable)
        #expect(!publication.publish(block: block, for: old, at: publication.clockOrigin))
        let resumed = publication.beginSession(playbackGenerationID: generation, occurrenceID: occurrence)
        #expect(resumed != old)
        #expect(!publication.publish(block: block, for: old, at: publication.clockOrigin))
        #expect(publication.state == .unavailable)
        REVEQSetVisualizationEnabled(dsp, false)
        REVEQSetVisualizationEnabled(dsp, true)
        let completed = try process(dsp, sample: 0.5)
        publication.publish(block: completed, for: resumed, at: publication.clockOrigin.advanced(by: .seconds(0.1)))
        #expect(publication.state.frame?.block == completed)
    }

    @Test func unavailableReadCannotEraseIdentityWatermarkAndRestampHeldData() throws {
        let dsp = try makeDSP()
        defer { REVEQRelease(dsp) }
        let block = try process(dsp, sample: 0.25)
        let publication = PlaybackVisualization()
        let session = publication.beginSession(playbackGenerationID: UUID(), occurrenceID: UUID())
        publication.publish(block: block, for: session, at: publication.clockOrigin)
        publication.publish(block: nil, for: session, at: publication.clockOrigin.advanced(by: .seconds(0.1)))
        #expect(publication.state.frame == nil && publication.snapshot == .unavailable)
        publication.publish(block: block, for: session, at: publication.clockOrigin.advanced(by: .seconds(0.2)))
        #expect(publication.state.frame?.observedAt.seconds == 0)
        publication.publish(block: nil, for: session, at: publication.clockOrigin.advanced(by: .seconds(0.3)))
        publication.publish(block: block, for: session, at: publication.clockOrigin.advanced(by: .seconds(0.4)))
        #expect(publication.state.frame == nil && publication.snapshot == .unavailable)
    }

    @Test func regressedSequenceEpochOrConflictingPayloadCannotRefreshTheIdentity() throws {
        let dsp = try makeDSP()
        defer { REVEQRelease(dsp) }
        let old = try process(dsp, sample: 0.25)
        let current = try process(dsp, sample: 0.5)
        let publication = PlaybackVisualization()
        let session = publication.beginSession(playbackGenerationID: UUID(), occurrenceID: UUID())
        publication.publish(block: current, for: session, at: publication.clockOrigin)
        publication.publish(block: old, for: session, at: publication.clockOrigin.advanced(by: .seconds(0.1)))
        #expect(publication.state.frame == nil)
        var corrupt = REVEQReadVisualizationLevels(dsp)
        corrupt.rms = 0.125; corrupt.peak = 0.125 // Explicit invalid identity/payload fixture.
        let changed = try #require(PlaybackVisualizationBlock(raw: corrupt))
        publication.publish(block: changed, for: session, at: publication.clockOrigin.advanced(by: .seconds(0.2)))
        #expect(publication.state.frame == nil)
        publication.publish(block: current, for: session, at: publication.clockOrigin.advanced(by: .seconds(0.21)))
        #expect(publication.state.frame?.observedAt.seconds == 0)
        REVEQSetVisualizationEnabled(dsp, false); REVEQSetVisualizationEnabled(dsp, true)
        let newEpoch = try process(dsp, sample: 0.5)
        publication.publish(block: newEpoch, for: session, at: publication.clockOrigin.advanced(by: .seconds(0.22)))
        publication.publish(block: current, for: session, at: publication.clockOrigin.advanced(by: .seconds(0.23)))
        #expect(publication.state.frame == nil)
        publication.publish(block: newEpoch, for: session, at: publication.clockOrigin.advanced(by: .seconds(0.24)))
        #expect(publication.state.frame?.observedAt.seconds == 0.22)
    }

    @Test func availableActualSilenceAndOverFullScalePCMStayTruthful() throws {
        let dsp = try makeDSP()
        defer { REVEQRelease(dsp) }
        let publication = PlaybackVisualization()
        let session = publication.beginSession(playbackGenerationID: UUID(), occurrenceID: UUID())
        let silence = try process(dsp, sample: 0)
        publication.publish(block: silence, for: session, at: publication.clockOrigin)
        #expect(publication.snapshot.isAvailable && publication.snapshot.rms == 0 && publication.snapshot.peak == 0)
        let overload = try process(dsp, sample: 2)
        publication.publish(block: overload, for: session, at: publication.clockOrigin.advanced(by: .seconds(0.1)))
        #expect(publication.snapshot.rms == 2 && publication.snapshot.peak == 2)
        #expect(publication.state.frame?.block == overload)
    }

    @Test func blockMappingRejectsInvalidPayloadOrIncompleteSequence() throws {
        let dsp = try makeDSP()
        defer { REVEQRelease(dsp) }
        _ = try process(dsp, sample: 0.25)
        let original = REVEQReadVisualizationLevels(dsp)
        var invalid = original
        invalid.sequence |= 1
        #expect(PlaybackVisualizationBlock(raw: invalid) == nil)
        for value in [Double.nan, .infinity, -1] {
            invalid = original; invalid.rms = value
            #expect(PlaybackVisualizationBlock(raw: invalid) == nil)
            invalid = original; invalid.peak = value
            #expect(PlaybackVisualizationBlock(raw: invalid) == nil)
            invalid = original; invalid.sampleRate = value
            #expect(PlaybackVisualizationBlock(raw: invalid) == nil)
        }
        for channels: UInt32 in [0, 9, .max] {
            invalid = original; invalid.channelCount = channels
            #expect(PlaybackVisualizationBlock(raw: invalid) == nil)
        }
    }

    @Test func explicitIntegerWrapFixtureCannotBecomeFreshUntilSessionIsReplaced() throws {
        let dsp = try makeDSP()
        defer { REVEQRelease(dsp) }
        _ = try process(dsp, sample: 0.25)
        // Explicit boundary metadata fixture; no claim that this many real blocks were rendered.
        var raw = REVEQReadVisualizationLevels(dsp)
        raw.sequence = UInt64.max - 1; raw.epoch = .max
        let boundary = try #require(PlaybackVisualizationBlock(raw: raw))
        let publication = PlaybackVisualization()
        let source = UUID(), occurrence = UUID()
        let session = publication.beginSession(playbackGenerationID: source, occurrenceID: occurrence)
        publication.publish(block: boundary, for: session, at: publication.clockOrigin)
        raw.sequence = 0
        let wrappedSequence = try #require(PlaybackVisualizationBlock(raw: raw))
        publication.publish(block: wrappedSequence, for: session, at: publication.clockOrigin.advanced(by: .seconds(0.1)))
        #expect(publication.state.frame == nil)
        raw.sequence = 2; raw.epoch = 0
        let wrappedEpoch = try #require(PlaybackVisualizationBlock(raw: raw))
        publication.publish(block: wrappedEpoch, for: session, at: publication.clockOrigin.advanced(by: .seconds(0.2)))
        #expect(publication.state.frame == nil)
        publication.clear()
        let replacement = publication.beginSession(playbackGenerationID: source, occurrenceID: occurrence)
        #expect(!publication.publish(block: wrappedEpoch, for: session, at: publication.clockOrigin))
        publication.publish(block: wrappedEpoch, for: replacement, at: publication.clockOrigin.advanced(by: .seconds(0.3)))
        #expect(publication.state.frame?.observedAt.seconds == 0.3)
    }

    @Test func clockDomainPersistsAcrossClearAndInvalidTimeCannotRestampAnOldFrame() throws {
        let dsp = try makeDSP()
        defer { REVEQRelease(dsp) }
        let block = try process(dsp, sample: 0.25)
        let publication = PlaybackVisualization()
        let session = publication.beginSession(playbackGenerationID: UUID(), occurrenceID: UUID())
        publication.publish(block: block, for: session, at: publication.clockOrigin)
        let first = try #require(publication.state.frame)
        #expect(first.observedAt.clockDomainID == publication.state.evaluationTime?.clockDomainID)
        publication.publish(block: block, for: session, at: publication.clockOrigin.advanced(by: .seconds(-1)))
        #expect(publication.state == .unavailable && publication.snapshot == .unavailable)
        publication.publish(block: block, for: session, at: publication.clockOrigin.advanced(by: .seconds(0.3)))
        #expect(publication.state.frame == nil)
        publication.clear()
        let next = publication.beginSession(playbackGenerationID: UUID(), occurrenceID: UUID())
        let completed = try process(dsp, sample: 0.5)
        publication.publish(block: completed, for: next, at: publication.clockOrigin.advanced(by: .seconds(0.4)))
        #expect(publication.state.frame?.observedAt.clockDomainID == first.observedAt.clockDomainID)
    }

    #if canImport(AVFoundation)
    @Test func accountClearAndLastRequestReleaseClearStampedPublicationAndFenceItsSession() throws {
        let dsp = try makeDSP()
        defer { REVEQRelease(dsp) }
        let block = try process(dsp, sample: 0.25)
        let controller = PlaybackController() // Empty engine only; no AVPlayerItem or playback.
        let requester = UUID()
        for clearAccount in [false, true] {
            controller.setVisualizationEnabled(true, requester: requester)
            let publication = controller.visualization
            let session = publication.beginSession(playbackGenerationID: UUID(), occurrenceID: UUID())
            publication.publish(block: block, for: session, at: publication.clockOrigin)
            #expect(publication.state.frame != nil)
            if clearAccount { controller.clear() }
            else { controller.setVisualizationEnabled(false, requester: requester) }
            #expect(publication.state == .unavailable && publication.snapshot == .unavailable)
            #expect(!publication.publish(block: block, for: session, at: publication.clockOrigin))
        }
    }

    #endif

    private func makeDSP() throws -> OpaquePointer {
        let state = try #require(REVEQCreate())
        var format = AudioStreamBasicDescription(mSampleRate: 48_000, mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked | kAudioFormatFlagsNativeEndian,
            mBytesPerPacket: 4, mFramesPerPacket: 1, mBytesPerFrame: 4, mChannelsPerFrame: 1,
            mBitsPerChannel: 32, mReserved: 0)
        guard REVEQPrepare(state, &format) else { REVEQRelease(state); throw FixtureError.prepareFailed }
        REVEQSetVisualizationEnabled(state, true)
        return state
    }

    private func process(_ dsp: OpaquePointer, sample: Float) throws -> PlaybackVisualizationBlock {
        var samples = Array(repeating: sample, count: 64)
        let processed = samples.withUnsafeMutableBytes { bytes in
            var buffers = AudioBufferList(mNumberBuffers: 1, mBuffers: AudioBuffer(mNumberChannels: 1,
                mDataByteSize: UInt32(bytes.count), mData: bytes.baseAddress))
            return REVEQProcess(dsp, &buffers, 64, false)
        }
        try #require(processed)
        #expect(samples.allSatisfy { $0 == sample }) // Bypassed production DSP leaves generated PCM exact.
        return try #require(PlaybackVisualizationBlock(raw: REVEQReadVisualizationLevels(dsp)))
    }

    private enum FixtureError: Error { case prepareFailed }
}
