#if os(macOS) || os(Linux)
import Foundation
import RevAMPedDomain
import Testing
@testable import PlaybackKit

@MainActor
private final class InertAirPlayPicker {
    var isBound = false
    var writes: [Bool] = []
}

@MainActor
private func ledger(bindings: Int = 8, observations: Int = 16) -> SystemAirPlayPickerLedger {
    SystemAirPlayPickerLedger(bindingLimit: bindings, observationLimit: observations) { object, attach in
        guard let picker = object as? InertAirPlayPicker else { Issue.record("Unexpected property object"); return }
        picker.isBound = attach; picker.writes.append(attach)
    }
}

@MainActor
private func install(_ ledger: SystemAirPlayPickerLedger, context: OutputRoutingContext,
                     route: UUID, available: Bool = true, preference: OutputDevicePreference? = .systemDefault) {
    ledger.updateLifetime(context: context, routeGeneration: route, available: available, preference: preference)
}

@MainActor
private func attached(_ ledger: SystemAirPlayPickerLedger, picker: InertAirPlayPicker,
                      context: OutputRoutingContext, mount: UUID = UUID(), generation: UUID = UUID(),
                      occurrence: UUID? = nil, recording: MediaID? = nil) throws -> SystemAirPlayPickerReceipt {
    let result = ledger.attach(picker, expectedContext: context, mountID: mount,
        sourceGeneration: generation, occurrenceID: occurrence, recordingID: recording)
    guard case let .attached(receipt) = result else { throw AirPlayFixtureFailure.refused }
    return receipt
}

private enum AirPlayFixtureFailure: Error { case refused }
private func fixtureTrack(_ name: String) -> Track {
    .init(id: .init(account: "synthetic", server: "synthetic", library: "music", key: name),
          title: name, artist: "Synthetic fixture", album: "Album", duration: 1)
}

@Suite("Actual System AirPlay receipt ledger, inert property boundary")
@MainActor
struct SystemAirPlayPickerBindingTests {
    @Test func emptyItemAttachmentUsesOnlyInjectedExistingProperty() throws {
        let state = ledger(), picker = InertAirPlayPicker(), context = OutputRoutingContext(epoch: UUID()), route = UUID()
        install(state, context: context, route: route)
        let receipt = try attached(state, picker: picker, context: context)
        #expect(receipt.occurrenceID == nil && receipt.recordingID == nil)
        #expect(picker.writes == [true] && state.presentationState == .idle)
        state.detach(picker, receipt: receipt)
        #expect(picker.writes == [true, false])
        // The production ledger has no resolver, player factory, transport, media or queue seam.
    }

    @Test(arguments: ["missing-context", "unavailable", "pinned"])
    func refusingAttachmentNeverWritesTheProperty(reason: String) {
        let state = ledger(), picker = InertAirPlayPicker(), context = OutputRoutingContext(epoch: UUID()), route = UUID()
        if reason != "missing-context" {
            install(state, context: context, route: route, available: reason != "unavailable",
                    preference: reason == "pinned" ? .device(OutputDeviceUID("synthetic-private-id")!) : .systemDefault)
        }
        let result = state.attach(picker, expectedContext: context, mountID: UUID(),
                                  sourceGeneration: UUID(), occurrenceID: nil, recordingID: nil)
        if case .attached = result { Issue.record("Ineligible output attached") }
        #expect(picker.writes.isEmpty && state.presentationState == .idle)
    }

    @Test func nextEOFOccurrencePreparationSeekAndPauseFactsAreAuditOnly() throws {
        let state = ledger(), picker = InertAirPlayPicker(), context = OutputRoutingContext(epoch: UUID()), route = UUID(), mount = UUID()
        var queue = PlaybackQueue()
        queue.replace(tracks: [fixtureTrack("A"), fixtureTrack("B"), fixtureTrack("A")], startingAt: nil)
        install(state, context: context, route: route)
        let old = try attached(state, picker: picker, context: context, mount: mount,
                               occurrence: queue.current?.id, recording: queue.current?.track.id)
        let presentation = state.begin(picker, receipt: old)
        #expect(presentation.admission == .admitted)
        for automatic in [false, true] {
            let next = try #require(queue.following(repeatMode: .off, automatic: automatic))
            queue.select(next); queue.setPosition(0.5)
            install(state, context: context, route: route)
            let refreshed = try attached(state, picker: picker, context: context, mount: mount,
                                         generation: UUID(), occurrence: queue.current?.id, recording: queue.current?.track.id)
            #expect(refreshed == old && state.presentationState == .presenting)
        }
        #expect(queue.snapshot.entries.map(\.track.title) == ["A", "B", "A"])
        #expect(picker.writes == [true])
        let ended = state.end(picker, receipt: old, presentation: presentation)
        #expect(ended && state.presentationState == .idle && picker.isBound)
        // This proves actual queue + ledger continuity. AVPlayer/EOF/seek execution is NOT RUN.
    }

    @Test func oldDetachCannotClearNewerAssociationOnSameObject() throws {
        let state = ledger(), picker = InertAirPlayPicker(), context = OutputRoutingContext(epoch: UUID()), route = UUID()
        install(state, context: context, route: route)
        let old = try attached(state, picker: picker, context: context)
        state.detach(picker, receipt: old)
        let fresh = try attached(state, picker: picker, context: context)
        #expect(old != fresh)
        state.detach(picker, receipt: old)
        #expect(picker.writes == [true, false, true] && picker.isBound)
        state.detach(picker, receipt: fresh)
        #expect(picker.writes == [true, false, true, false])
    }

    @Test func sourcePersonABAKeepsLateRejectedObservationUntilExactEnd() throws {
        let state = ledger(), picker = InertAirPlayPicker(), a = OutputRoutingContext(epoch: UUID()), b = OutputRoutingContext(epoch: UUID()), route = UUID()
        install(state, context: a, route: route)
        let old = try attached(state, picker: picker, context: a)
        state.retireSource()
        install(state, context: b, route: UUID())
        install(state, context: a, route: UUID())
        let late = state.begin(picker, receipt: old)
        #expect(late.admission == .rejected(.staleContext))
        #expect(state.presentationState == .retiredAwaitingEnd && !picker.isBound)
        let denied = state.attach(InertAirPlayPicker(), expectedContext: a, mountID: UUID(),
                                  sourceGeneration: UUID(), occurrenceID: nil, recordingID: nil)
        if case .attached = denied { Issue.record("Retired popover authorized new mount") }
        let ended = state.end(picker, receipt: old, presentation: late)
        #expect(!ended && state.presentationState == .idle)
        let duplicate = state.end(picker, receipt: old, presentation: late)
        #expect(!duplicate && state.presentationState == .idle)
    }

    @Test func retirementClearsStrongAssociationAndBlocksDifferentScopeUntilGenuineEnd() throws {
        let state = ledger(), picker = InertAirPlayPicker(), oldContext = OutputRoutingContext(epoch: UUID()), newContext = OutputRoutingContext(epoch: UUID())
        install(state, context: oldContext, route: UUID())
        let old = try attached(state, picker: picker, context: oldContext)
        let open = state.begin(picker, receipt: old)
        state.retireSource()
        install(state, context: newContext, route: UUID())
        #expect(picker.writes == [true, false] && state.presentationState == .retiredAwaitingEnd)
        var configured = 0
        let result = state.configureIfIdle(reason: .userSelection) { configured += 1; return .configured(readback: .systemDefault) }
        if case .configured = result { Issue.record("Retired native presentation permitted configuration") }
        #expect(configured == 0)
        let end = state.end(picker, receipt: old, presentation: open)
        #expect(!end && state.permitsExplicitOutputChange)
        let nextPicker = InertAirPlayPicker()
        _ = try attached(state, picker: nextPicker, context: newContext)
        #expect(nextPicker.isBound)
    }

    @Test func oneAdmittedAndSeveralObservedPopoversAllHaveEndProofs() throws {
        let state = ledger(), a = InertAirPlayPicker(), b = InertAirPlayPicker(), c = InertAirPlayPicker(), context = OutputRoutingContext(epoch: UUID())
        install(state, context: context, route: UUID())
        let ar = try attached(state, picker: a, context: context), br = try attached(state, picker: b, context: context), cr = try attached(state, picker: c, context: context)
        let ap = state.begin(a, receipt: ar), bp = state.begin(b, receipt: br), cp = state.begin(c, receipt: cr)
        #expect(ap.admission == .admitted && bp.admission == .rejected(.anotherPresentationOpen))
        #expect(cp.admission == .rejected(.retiredPresentationAwaitingEnd))
        #expect(state.trackedObservationCount == 3 && !state.permitsExplicitOutputChange)
        _ = state.end(b, receipt: br, presentation: bp)
        _ = state.end(a, receipt: ar, presentation: ap)
        #expect(state.presentationState == .retiredAwaitingEnd)
        let rejectedEnd = state.end(c, receipt: cr, presentation: cp)
        #expect(!rejectedEnd && state.presentationState == .idle)
    }

    @Test func overflowIsFiniteButGenuineRejectedEndCannotBeDropped() throws {
        let state = ledger(bindings: 3, observations: 1), a = InertAirPlayPicker(), b = InertAirPlayPicker(), c = InertAirPlayPicker(), context = OutputRoutingContext(epoch: UUID())
        install(state, context: context, route: UUID())
        let ar = try attached(state, picker: a, context: context), br = try attached(state, picker: b, context: context), cr = try attached(state, picker: c, context: context)
        let ap = state.begin(a, receipt: ar), bp = state.begin(b, receipt: br), cp = state.begin(c, receipt: cr)
        #expect(bp.admission == .rejected(.bindingCapacityReached) && cp.admission == .rejected(.bindingCapacityReached))
        #expect(state.trackedObservationCount == 1 && state.untrackedObservationCount == 2)
        state.retireSource()
        _ = state.end(a, receipt: ar, presentation: ap)
        _ = state.end(b, receipt: br, presentation: bp)
        _ = state.end(b, receipt: br, presentation: bp)
        #expect(state.untrackedObservationCount == 1 && state.presentationState == .retiredAwaitingEnd)
        _ = state.end(c, receipt: cr, presentation: cp)
        #expect(state.trackedObservationCount == 0 && state.untrackedObservationCount == 0 && state.presentationState == .idle)
    }

    @Test func duplicateBeginAndWrongEndDoNotMultiplyOrConsumeObservations() throws {
        let state = ledger(), a = InertAirPlayPicker(), b = InertAirPlayPicker(), context = OutputRoutingContext(epoch: UUID())
        install(state, context: context, route: UUID())
        let ar = try attached(state, picker: a, context: context), br = try attached(state, picker: b, context: context)
        let event = state.begin(a, receipt: ar), duplicate = state.begin(a, receipt: ar)
        #expect(event == duplicate && state.trackedObservationCount == 1)
        let wrongObject = state.end(b, receipt: ar, presentation: event)
        let wrongAttachment = state.end(a, receipt: br, presentation: event)
        #expect(!wrongObject && !wrongAttachment && state.trackedObservationCount == 1)
        _ = state.end(a, receipt: ar, presentation: event)
        #expect(state.presentationState == .idle)
    }

    @Test func foreignAuthorityOrUnrecognizedPairCannotDrainOverflow() throws {
        let state = ledger(bindings: 2, observations: 1), foreign = ledger(), a = InertAirPlayPicker(), b = InertAirPlayPicker(), other = InertAirPlayPicker(), context = OutputRoutingContext(epoch: UUID())
        install(state, context: context, route: UUID()); install(foreign, context: context, route: UUID())
        let ar = try attached(state, picker: a, context: context), br = try attached(state, picker: b, context: context), foreignReceipt = try attached(foreign, picker: other, context: context)
        let ap = state.begin(a, receipt: ar), bp = state.begin(b, receipt: br)
        let invalid = state.begin(other, receipt: foreignReceipt)
        #expect(invalid.admission == .rejected(.staleContext))
        let ignored = state.end(other, receipt: foreignReceipt, presentation: invalid)
        let foreignEnd = foreign.end(a, receipt: ar, presentation: ap)
        #expect(!ignored && !foreignEnd && state.untrackedObservationCount == 1 && state.trackedObservationCount == 1)
        _ = state.end(b, receipt: br, presentation: bp); _ = state.end(a, receipt: ar, presentation: ap)
    }

    @Test func attachmentCapacityAndWeakIdentityAreEnforced() throws {
        let state = ledger(bindings: 1), context = OutputRoutingContext(epoch: UUID())
        install(state, context: context, route: UUID())
        var original: InertAirPlayPicker? = InertAirPlayPicker()
        weak let weakOriginal = original
        let old = try attached(state, picker: original!, context: context)
        let other = InertAirPlayPicker()
        let refused = state.attach(other, expectedContext: context, mountID: UUID(), sourceGeneration: UUID(), occurrenceID: nil, recordingID: nil)
        if case .attached = refused { Issue.record("Exceeded binding capacity") }
        original = nil
        #expect(weakOriginal == nil)
        _ = try attached(state, picker: other, context: context)
        state.detach(other, receipt: old)
        #expect(other.writes == [true] && state.trackedBindingCount == 1)
    }

    @Test func lostEndNeverTurnsIntoTimeoutDismissalOrNewScopeAdmission() throws {
        let state = ledger(), picker = InertAirPlayPicker(), context = OutputRoutingContext(epoch: UUID())
        install(state, context: context, route: UUID())
        let old = try attached(state, picker: picker, context: context)
        _ = state.begin(picker, receipt: old)
        state.retireSource()
        for _ in 0..<100 { install(state, context: .init(epoch: UUID()), route: UUID()) }
        #expect(state.presentationState == .retiredAwaitingEnd && !state.permitsExplicitOutputChange)
        #expect(state.trackedObservationCount == 1 && !picker.isBound)
    }

    @Test func configurationConflictIsRejectedBeforeInjectedNativeMutation() throws {
        let state = ledger(), picker = InertAirPlayPicker(), context = OutputRoutingContext(epoch: UUID())
        install(state, context: context, route: UUID())
        let receipt = try attached(state, picker: picker, context: context), event = state.begin(picker, receipt: receipt)
        var nativeWrites = 0
        let blocked = state.configureIfIdle(reason: .userSelection) { nativeWrites += 1; return .configured(readback: .systemDefault) }
        if case .configured = blocked { Issue.record("Open native picker configured explicit route") }
        #expect(nativeWrites == 0)
        _ = state.end(picker, receipt: receipt, presentation: event)
        let accepted = state.configureIfIdle(reason: .userSelection) { nativeWrites += 1; return .configured(readback: .systemDefault) }
        if case .failed = accepted { Issue.record("Genuine end did not release configuration gate") }
        #expect(nativeWrites == 1)
    }

    @Test func systemAudioUncertaintySurvivesEndPollAndFailedOrAutomaticConfiguration() throws {
        let state = ledger(), picker = InertAirPlayPicker(), context = OutputRoutingContext(epoch: UUID()), route = UUID()
        install(state, context: context, route: route)
        let receipt = try attached(state, picker: picker, context: context), event = state.begin(picker, receipt: receipt)
        #expect(state.audioDestinationUnverified)
        _ = state.end(picker, receipt: receipt, presentation: event)
        install(state, context: context, route: route)
        _ = state.configureIfIdle(reason: .retry) { .configured(readback: .systemDefault) }
        _ = state.configureIfIdle(reason: .userSelection) { .failed }
        #expect(state.audioDestinationUnverified)
        _ = state.configureIfIdle(reason: .userSelection) { .configured(readback: .systemDefault) }
        #expect(!state.audioDestinationUnverified)
        // This clears picker uncertainty only; accepted config is still not physical output proof.
    }

    @Test func clearRetiresAdmissionEvenWhenOldOutputContextIsReusedWithoutInstall() throws {
        let state = ledger(), picker = InertAirPlayPicker(), context = OutputRoutingContext(epoch: UUID())
        install(state, context: context, route: UUID())
        _ = try attached(state, picker: picker, context: context)
        state.retireSource()
        let result = state.attach(picker, expectedContext: context, mountID: UUID(), sourceGeneration: UUID(), occurrenceID: nil, recordingID: nil)
        if case .attached = result { Issue.record("Cleared authorization was restamped") }
        #expect(!picker.isBound && picker.writes == [true, false])
    }

    @Test func routeRetirementKeepsObservedDebtAndNoNewPropertyAssociation() throws {
        let state = ledger(), picker = InertAirPlayPicker(), context = OutputRoutingContext(epoch: UUID())
        install(state, context: context, route: UUID())
        let receipt = try attached(state, picker: picker, context: context), event = state.begin(picker, receipt: receipt)
        state.retireRoute()
        install(state, context: context, route: UUID())
        #expect(state.presentationState == .retiredAwaitingEnd && picker.writes == [true, false])
        _ = state.end(picker, receipt: receipt, presentation: event)
        #expect(state.presentationState == .idle && state.audioDestinationUnverified)
    }

    // PRIVATE insertion into the existing production-ledger suite; no native player/picker construction.
    @Test(arguments: ["configured", "confirmed"], [false, true])
    func successfulConfigurationKeepsReentrantChooserUncertainty(kind: String, endsInside: Bool) throws {
        let state = ledger(), picker = InertAirPlayPicker(), context = OutputRoutingContext(epoch: UUID())
        let uid = try #require(OutputDeviceUID("synthetic-observed-output"))
        install(state, context: context, route: UUID())
        let receipt = try attached(state, picker: picker, context: context)
        var event: SystemAirPlayPickerPresentationReceipt?
        var nativeCalls = 0
        let result = state.configureIfIdle(reason: .userSelection) {
            nativeCalls += 1
            let began = state.begin(picker, receipt: receipt)
            event = began
            #expect(began.admission == .admitted && state.audioDestinationUnverified)
            if endsInside {
                #expect(state.end(picker, receipt: receipt, presentation: began))
                #expect(state.presentationState == .idle)
            }
            return kind == "configured" ? .configured(readback: .systemDefault)
                : .deviceConfirmed(readback: .systemDefault, observedUID: uid)
        }
        expectNativeConfigurationReturn(result, kind: kind, uid: uid)
        #expect(nativeCalls == 1 && state.audioDestinationUnverified)
        #expect(state.presentationState == (endsInside ? .idle : .presenting))
        if !endsInside {
            let original = try #require(event)
            #expect(state.end(picker, receipt: receipt, presentation: original))
        }
        #expect(state.presentationState == .idle && state.audioDestinationUnverified)
        #expect(picker.writes == [true])
    }

    @Test(arguments: ["source", "route"], ["configured", "confirmed"])
    func successfulConfigurationKeepsRejectedOriginalObservationUncertainty(retirement: String, kind: String) throws {
        let state = ledger(), picker = InertAirPlayPicker(), context = OutputRoutingContext(epoch: UUID())
        let uid = try #require(OutputDeviceUID("synthetic-observed-output"))
        install(state, context: context, route: UUID())
        let original = try attached(state, picker: picker, context: context)
        var nativeCalls = 0
        let result = state.configureIfIdle(reason: .userSelection) {
            nativeCalls += 1
            if retirement == "source" { state.retireSource() }
            else { state.retireRoute() }
            let observed = state.begin(picker, receipt: original)
            #expect(observed.admission == .rejected(.staleContext))
            #expect(state.presentationState == .retiredAwaitingEnd && state.audioDestinationUnverified)
            #expect(!state.end(picker, receipt: original, presentation: observed))
            #expect(state.presentationState == .idle)
            return kind == "configured" ? .configured(readback: .systemDefault)
                : .deviceConfirmed(readback: .systemDefault, observedUID: uid)
        }
        expectNativeConfigurationReturn(result, kind: kind, uid: uid)
        #expect(nativeCalls == 1 && state.audioDestinationUnverified)
        #expect(state.trackedObservationCount == 0 && state.untrackedObservationCount == 0)
        #expect(picker.writes == [true, false])
    }

    @Test(arguments: ["configured", "confirmed"])
    func ordinaryRouteRetirementAllowsExplicitConfigurationAfterPriorGenuineEnd(kind: String) throws {
        let state = ledger(), picker = InertAirPlayPicker(), context = OutputRoutingContext(epoch: UUID())
        let uid = try #require(OutputDeviceUID("synthetic-observed-output"))
        install(state, context: context, route: UUID())
        let original = try attached(state, picker: picker, context: context)
        let event = state.begin(picker, receipt: original)
        #expect(state.end(picker, receipt: original, presentation: event))
        #expect(state.audioDestinationUnverified && state.presentationState == .idle)
        let result = state.configureIfIdle(reason: .userSelection) {
            // Mirrors the existing controller's ordinary output-change lifetime retirement only.
            state.retireRoute()
            install(state, context: context, route: UUID())
            return kind == "configured" ? .configured(readback: .systemDefault)
                : .deviceConfirmed(readback: .systemDefault, observedUID: uid)
        }
        expectNativeConfigurationReturn(result, kind: kind, uid: uid)
        #expect(!state.audioDestinationUnverified && state.presentationState == .idle)
        #expect(picker.writes == [true, false])
        // Native configuration acceptance remains separate from physical receiver/audio evidence.
    }

    @Test func failedConfigurationDoesNotEraseReentrantBeginEndUncertainty() throws {
        let state = ledger(), picker = InertAirPlayPicker(), context = OutputRoutingContext(epoch: UUID())
        install(state, context: context, route: UUID())
        let original = try attached(state, picker: picker, context: context)
        let failed = state.configureIfIdle(reason: .userSelection) {
            let event = state.begin(picker, receipt: original)
            #expect(state.end(picker, receipt: original, presentation: event))
            return .failed
        }
        if case .failed = failed { } else { Issue.record("Failed native return was rewritten") }
        #expect(state.presentationState == .idle && state.audioDestinationUnverified)
        _ = state.configureIfIdle(reason: .retry) { .configured(readback: .systemDefault) }
        #expect(state.audioDestinationUnverified)
        _ = state.configureIfIdle(reason: .userSelection) { .configured(readback: .systemDefault) }
        #expect(!state.audioDestinationUnverified)
    }

    @Test func unmatchedAuthorityAndPickerCannotFenceLegitimateConfiguration() throws {
        let state = ledger(), foreign = ledger(), picker = InertAirPlayPicker(), other = InertAirPlayPicker()
        let context = OutputRoutingContext(epoch: UUID())
        install(state, context: context, route: UUID())
        install(foreign, context: context, route: UUID())
        let original = try attached(state, picker: picker, context: context)
        let foreignReceipt = try attached(foreign, picker: other, context: context)
        let prior = state.begin(picker, receipt: original)
        #expect(state.end(picker, receipt: original, presentation: prior))
        let result = state.configureIfIdle(reason: .userSelection) {
            let wrongPicker = state.begin(other, receipt: original)
            let wrongAuthority = state.begin(other, receipt: foreignReceipt)
            #expect(wrongPicker.admission == .rejected(.staleContext))
            #expect(wrongAuthority.admission == .rejected(.staleContext))
            #expect(!state.end(other, receipt: original, presentation: wrongPicker))
            #expect(!state.end(other, receipt: foreignReceipt, presentation: wrongAuthority))
            return .configured(readback: .systemDefault)
        }
        if case .configured = result { } else { Issue.record("Unrelated picker blocked native return") }
        #expect(!state.audioDestinationUnverified && !foreign.audioDestinationUnverified)
        #expect(state.presentationState == .idle && state.trackedObservationCount == 0)
        #expect(state.untrackedObservationCount == 0 && picker.writes == [true] && other.writes == [true])
    }

    private func expectNativeConfigurationReturn(_ result: OutputRouteApplyResult, kind: String, uid: OutputDeviceUID) {
        switch result {
        case .configured(let readback): #expect(kind == "configured" && readback == .systemDefault)
        case .deviceConfirmed(let readback, let observed):
            #expect(kind == "confirmed" && readback == .systemDefault && observed == uid)
        case .failed: Issue.record("Successful native return was rewritten")
        }
    }
}
#endif
