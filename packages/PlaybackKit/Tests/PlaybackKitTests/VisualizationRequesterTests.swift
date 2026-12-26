import Foundation
import RevAMPedDomain
import Testing
@testable import PlaybackKit

@Suite("Shared visualization surface requests")
@MainActor
struct VisualizationRequesterTests {
    @Test func startsWithNoRequestsOrPublishedLevels() {
        let controller = PlaybackController()
        #expect(!controller.isVisualizationRequested)
        #expect(controller.visualization.snapshot == .unavailable)
        #expect(controller.phase == .idle)
    }

    @Test func releasingOneOfTwoConsumersRetainsTheOther() {
        let controller = PlaybackController()
        let inlinePlayer = UUID(), auxiliaryWindow = UUID()
        controller.setVisualizationEnabled(true, requester: inlinePlayer)
        controller.setVisualizationEnabled(true, requester: auxiliaryWindow)
        #expect(controller.isVisualizationRequested)
        controller.setVisualizationEnabled(false, requester: inlinePlayer)
        #expect(controller.isVisualizationRequested)
        controller.setVisualizationEnabled(false, requester: auxiliaryWindow)
        #expect(!controller.isVisualizationRequested)
        #expect(controller.visualization.snapshot == .unavailable)
    }

    @Test func aRequesterIsIdempotentAndUnknownReleaseDoesNotRemoveIt() {
        let controller = PlaybackController()
        let requester = UUID()
        controller.setVisualizationEnabled(true, requester: requester)
        controller.setVisualizationEnabled(true, requester: requester)
        controller.setVisualizationEnabled(false, requester: UUID())
        #expect(controller.isVisualizationRequested)
        controller.setVisualizationEnabled(false, requester: requester)
        #expect(!controller.isVisualizationRequested)
        controller.setVisualizationEnabled(false, requester: requester)
        #expect(!controller.isVisualizationRequested)
    }

    @Test func legacyAndIdentifiedRequestsCannotDisableEachOther() {
        let controller = PlaybackController()
        let requester = UUID()
        controller.setVisualizationEnabled(true, requester: requester)
        controller.setVisualizationEnabled(true)
        controller.setVisualizationEnabled(false)
        #expect(controller.isVisualizationRequested)
        controller.setVisualizationEnabled(true)
        controller.setVisualizationEnabled(false, requester: requester)
        #expect(controller.isVisualizationRequested)
        controller.setVisualizationEnabled(false)
        #expect(!controller.isVisualizationRequested)
    }

    @Test func accountClearRemovesEveryRequestAndAllowsAnExplicitNewRequest() {
        let controller = PlaybackController()
        let first = UUID(), second = UUID()
        controller.setVisualizationEnabled(true, requester: first)
        controller.setVisualizationEnabled(true, requester: second)
        controller.setVisualizationEnabled(true)
        controller.clear()
        #expect(!controller.isVisualizationRequested)
        #expect(controller.visualization.snapshot == .unavailable)
        controller.clear()
        #expect(!controller.isVisualizationRequested)
        controller.setVisualizationEnabled(true, requester: first)
        #expect(controller.isVisualizationRequested)
        controller.setVisualizationEnabled(false, requester: first)
        #expect(!controller.isVisualizationRequested)
        controller.setVisualizationEnabled(true)
        #expect(controller.isVisualizationRequested)
        controller.clear()
        #expect(!controller.isVisualizationRequested)
    }

    @Test func ordinaryTransportAndQueueRestorationRetainSurfaceOwnership() {
        let controller = PlaybackController()
        let requester = UUID()
        controller.setVisualizationEnabled(true, requester: requester)
        controller.setVisualizationEnabled(true)
        controller.stop()
        controller.restore(QueueSnapshot(entries: [], currentID: nil, position: 0)) { _ in
            throw UnexpectedResolution.called
        }
        #expect(controller.isVisualizationRequested)
        #expect(controller.phase == .idle)
        #expect(controller.visualization.snapshot == .unavailable)
        controller.setVisualizationEnabled(false)
        #expect(controller.isVisualizationRequested)
        controller.setVisualizationEnabled(false, requester: requester)
        #expect(!controller.isVisualizationRequested)
    }

    @Test func releasingDemandAndClearingSynchronouslyInvalidatePriorPublication() {
        let controller = PlaybackController()
        let requester = UUID()
        // Seed only the existing internal publication to represent a stale prior observation.
        // No PCM, tap, player item, playback or public test meter is created.
        let stale = PlaybackVisualizationSnapshot(rms: 0, peak: 0, isAvailable: true,
                                                  sampleRate: 48_000, channelCount: 2)
        controller.setVisualizationEnabled(true, requester: requester)
        controller.visualization.snapshot = stale
        controller.setVisualizationEnabled(false, requester: requester)
        #expect(controller.visualization.snapshot == .unavailable)

        controller.setVisualizationEnabled(true)
        controller.visualization.snapshot = stale
        controller.setVisualizationEnabled(false)
        #expect(controller.visualization.snapshot == .unavailable)

        controller.setVisualizationEnabled(true, requester: requester)
        controller.setVisualizationEnabled(true)
        controller.visualization.snapshot = stale
        controller.clear()
        #expect(!controller.isVisualizationRequested)
        #expect(controller.visualization.snapshot == .unavailable)
    }

    private enum UnexpectedResolution: Error { case called }
}
