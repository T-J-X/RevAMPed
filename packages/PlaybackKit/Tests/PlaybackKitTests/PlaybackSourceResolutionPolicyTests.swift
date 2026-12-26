import Foundation
import RevAMPedDomain
import Testing
@testable import PlaybackKit

/// Pure production admission/queue studies. No controller, player, source file or transport is opened.
@Suite(.serialized)
struct PlaybackSourceResolutionPolicyTests {
    @Test func downloadedOnlyNeverInvokesLegacyAuthorizationOrAutomaticResolver() async throws {
        let probe = ResolutionProbe(source: remoteFixture())
        let entry = QueueEntry(track: resolutionTrack(), playbackPolicy: .downloadedOnly)
        do {
            _ = try await PlaybackSourceResolutionPolicy.resolve(entry, using: .legacyTrack { try await probe.legacy($0) })
            Issue.record("Downloaded-only occurrence reached a legacy resolver")
        } catch { #expect(error as? PlaybackSourceResolutionError == .downloadedOnlyRequiresEntryResolver) }
        #expect(await probe.tracks.isEmpty)
        #expect(await probe.entries.isEmpty)
    }

    @Test func duplicateTrackOccurrencesDispatchTheirOwnPolicy() async throws {
        let probe = ResolutionProbe(source: remoteFixture())
        let track = resolutionTrack()
        let automatic = QueueEntry(track: track), downloaded = QueueEntry(track: track, playbackPolicy: .downloadedOnly)
        let source = try await PlaybackSourceResolutionPolicy.resolve(automatic, using: .legacyTrack { try await probe.legacy($0) })
        #expect(isRemote(source))
        do {
            _ = try await PlaybackSourceResolutionPolicy.resolve(downloaded, using: .legacyTrack { try await probe.legacy($0) })
            Issue.record("Repeated track lost downloaded-only intent")
        } catch { #expect(error as? PlaybackSourceResolutionError == .downloadedOnlyRequiresEntryResolver) }
        #expect(await probe.tracks == [track])
    }

    @Test func entryResolverReceivesFullOccurrenceAndAcceptsOnlyLocalDownloadedResult() async throws {
        let url = URL(fileURLWithPath: "/tmp/revamped-policy-fixture-original.flac")
        let probe = ResolutionProbe(source: .local(url))
        let entry = QueueEntry(track: resolutionTrack(), playbackPolicy: .downloadedOnly)
        let source = try await PlaybackSourceResolutionPolicy.resolve(entry, using: .queueEntry { try await probe.entry($0) })
        #expect(localURL(source) == url)
        #expect(await probe.entries == [entry])
        #expect(await probe.tracks.isEmpty)
        // URL structure only: this test does not create/verify a protected original or decode it.
    }

    @Test func remoteAndNonFileEntryResultsCannotSatisfyDownloadedOnly() async {
        for source in [remoteFixture(), PlaybackSource.local(URL(string: "https://fixture.example/original.flac")!)] {
            let probe = ResolutionProbe(source: source)
            let entry = QueueEntry(track: resolutionTrack(), playbackPolicy: .downloadedOnly)
            do {
                _ = try await PlaybackSourceResolutionPolicy.resolve(entry, using: .queueEntry { try await probe.entry($0) })
                Issue.record("Downloaded-only occurrence accepted a network representation")
            } catch { #expect(error as? PlaybackSourceResolutionError == .downloadedOnlyRequiresLocalFile) }
            #expect(await probe.entries == [entry])
            #expect(await probe.tracks.isEmpty)
        }
    }

    @Test func missingOriginalFailureDoesNotFallBackToLegacyResolver() async {
        let probe = ResolutionProbe(source: remoteFixture(), failure: .noOriginal)
        let entry = QueueEntry(track: resolutionTrack(), playbackPolicy: .downloadedOnly)
        do {
            _ = try await PlaybackSourceResolutionPolicy.resolve(entry, using: .queueEntry { try await probe.entry($0) })
            Issue.record("Missing protected original unexpectedly resolved")
        } catch { #expect(error as? ResolutionFixtureError == .noOriginal) }
        #expect(await probe.entries == [entry])
        #expect(await probe.tracks.isEmpty)
    }

    @Test func automaticEntryAwareResolverMayChooseLocalOrRemote() async throws {
        let entry = QueueEntry(track: resolutionTrack())
        for source in [remoteFixture(), PlaybackSource.local(URL(fileURLWithPath: "/tmp/policy-original.flac"))] {
            let probe = ResolutionProbe(source: source)
            let resolved = try await PlaybackSourceResolutionPolicy.resolve(entry, using: .queueEntry { try await probe.entry($0) })
            #expect(isRemote(resolved) == isRemote(source))
            #expect(await probe.entries == [entry])
        }
    }

    @Test func cancelledBeforeAdmissionInvokesNeitherResolver() async {
        for downloaded in [false, true] {
            let entry = QueueEntry(track: resolutionTrack(), playbackPolicy: downloaded ? .downloadedOnly : .automatic)
            let probe = ResolutionProbe(source: remoteFixture())
            let task = Task {
                withUnsafeCurrentTask { $0?.cancel() }
                return try await PlaybackSourceResolutionPolicy.resolve(entry, using: .legacyTrack { try await probe.legacy($0) })
            }
            do { _ = try await task.value; Issue.record("Cancelled admission resolved") }
            catch { #expect(error is CancellationError) }
            #expect(await probe.tracks.isEmpty)
            #expect(await probe.entries.isEmpty)
        }
    }

    @Test func cancellationDuringHeldSuccessOrFailureWinsClassification() async throws {
        for fails in [false, true] {
            let held = HeldResolutionProbe()
            let entry = QueueEntry(track: resolutionTrack(), playbackPolicy: .downloadedOnly)
            let task = Task {
                try await PlaybackSourceResolutionPolicy.resolve(entry, using: .queueEntry { try await held.resolve($0) })
            }
            let admitted = await held.waitForCall()
            if !admitted {
                task.cancel(); await held.finish(.failure(.noOriginal))
                _ = await task.result
                Issue.record("Held production resolver was not reached"); continue
            }
            task.cancel()
            await held.finish(fails ? .failure(.noOriginal) : .success(remoteFixture()))
            do { _ = try await task.value; Issue.record("Cancelled held resolver published a source") }
            catch { #expect(error is CancellationError) }
            #expect(await held.calls == [entry])
        }
    }

    @Test func exactMixedOccurrencesSurviveReplaceSelectMoveRemoveAndUndo() throws {
        let entries = mixedEntries()
        var queue = PlaybackQueue()
        let replaced = queue.replace(entries: entries, startingAt: entries[2].id)
        #expect(replaced)
        queue.setPosition(19)
        let original = queue.snapshot
        queue.move(entries[2].id, before: entries[0].id)
        #expect(queue.current == entries[2])
        #expect(queue.current?.playbackPolicy == .downloadedOnly)
        queue.remove(entries[0].id)
        #expect(queue.snapshot.entries == [entries[2], entries[1], entries[3]])
        queue.undo(); queue.undo()
        #expect(queue.snapshot == original)
        #expect(try JSONDecoder().decode(QueueSnapshot.self, from: JSONEncoder().encode(queue.snapshot)) == original)
    }

    @Test func appendNextAndShuffleUndoRetainIndependentDuplicatePolicies() {
        let entries = mixedEntries()
        var queue = PlaybackQueue()
        let replaced = queue.replace(entries: entries, startingAt: entries[2].id)
        #expect(replaced)
        queue.setPosition(8)
        let original = queue.snapshot
        queue.setShuffled(true)
        let shuffled = queue.snapshot
        let added = entries[0].repeatedOccurrence()
        let appendedShuffled = queue.append(entries: [added], next: true)
        #expect(appendedShuffled)
        #expect(queue.snapshot.entries.first == entries[2])
        #expect(queue.snapshot.entries[1] == added)
        #expect(Set(queue.snapshot.entries) == Set(entries + [added]))
        queue.undo()
        #expect(queue.snapshot == shuffled && queue.isShuffled)
        queue.setShuffled(false)
        #expect(queue.snapshot == original)
        let appendedCanonical = queue.append(entries: [added], next: true)
        #expect(appendedCanonical)
        #expect(queue.snapshot.entries == [entries[0], entries[1], entries[2], added, entries[3]])
        queue.undo()
        #expect(queue.snapshot == original)
    }

    @Test func repeatAndHistoryKeepCurrentPolicyWithoutReusingHistoryIdentity() {
        let entries = mixedEntries()
        var queue = PlaybackQueue()
        let replaced = queue.replace(entries: entries, startingAt: entries[2].id)
        #expect(replaced)
        #expect(queue.following(repeatMode: .one, automatic: true) == entries[2].id)
        let history = queue.current?.repeatedOccurrence()
        #expect(history?.track == entries[2].track && history?.playbackPolicy == .downloadedOnly)
        #expect(history?.id != entries[2].id)
        queue.select(entries[3].id)
        #expect(queue.following(repeatMode: .all, automatic: true) == entries[0].id)
        queue.select(entries[0].id)
        #expect(queue.current?.playbackPolicy == .automatic)
    }

    @Test func invalidEntryEditsAreAtomicAndDoNotConsumeUndoOrPosition() {
        let entries = mixedEntries()
        let original = QueueSnapshot(entries: entries, currentID: entries[2].id, position: 24)
        var queue = PlaybackQueue(snapshot: original)
        let collidingChangedPolicy = QueueEntry(id: entries[0].id, track: entries[0].track, playbackPolicy: .downloadedOnly)
        let appendedCollision = queue.append(entries: [collidingChangedPolicy], next: true)
        #expect(!appendedCollision)
        let new = entries[1].repeatedOccurrence()
        let appendedDuplicates = queue.append(entries: [new, new])
        let appendedEmpty = queue.append(entries: [])
        let replacedDuplicates = queue.replace(entries: [entries[0], entries[0]])
        let replacedUnknownStart = queue.replace(entries: entries, startingAt: UUID())
        #expect(!appendedDuplicates && !appendedEmpty && !replacedDuplicates && !replacedUnknownStart)
        #expect(queue.snapshot == original && !queue.canUndo)
        queue.remove(entries[1].id)
        let edited = queue.snapshot
        let appendedAfterEdit = queue.append(entries: [entries[0]])
        #expect(!appendedAfterEdit)
        #expect(queue.snapshot == edited)
        queue.undo()
        #expect(queue.snapshot == original && !queue.canUndo)
    }

    @Test func savedRestoredHistoryQueueAndLegacyTrackAdditionsRetainPolicy() throws {
        let entries = mixedEntries()
        let history = entries[2].repeatedOccurrence()
        let snapshot = QueueSnapshot(entries: [history] + entries, currentID: entries[2].id, position: 12)
        var restored = PlaybackQueue(snapshot: try JSONDecoder().decode(QueueSnapshot.self, from: JSONEncoder().encode(snapshot)))
        #expect(restored.snapshot == snapshot)
        restored.append([resolutionTrack("legacy")], next: true)
        #expect(restored.snapshot.entries[4].playbackPolicy == .automatic)
        #expect(restored.snapshot.entries.filter { $0.track.id == entries[0].track.id }.map(\.playbackPolicy)
                == [.downloadedOnly, .automatic, .downloadedOnly])
        restored.undo()
        #expect(restored.snapshot == snapshot)
        restored.replace(tracks: [resolutionTrack(), resolutionTrack()], startingAt: nil)
        #expect(restored.snapshot.entries.allSatisfy { $0.playbackPolicy == .automatic })
        restored.undo()
        #expect(restored.snapshot == snapshot)
    }

    @Test func sameUUIDPolicyOrRecordingUndoRequiresSourceRetirement() {
        let original = QueueEntry(track: resolutionTrack(), playbackPolicy: .downloadedOnly)
        let changedTitle = Track(id: original.track.id, title: "Changed metadata", artist: "Fixture", album: "Album", duration: 30)
        let changedAccount = Track(id: .init(account: "other-fixture", server: "fixture", library: "music", key: "A"),
                                   title: "A", artist: "Fixture", album: "Album", duration: 30)
        let replacements = [
            QueueEntry(id: original.id, track: original.track, playbackPolicy: .automatic),
            QueueEntry(id: original.id, track: changedTitle, playbackPolicy: .downloadedOnly),
            QueueEntry(id: original.id, track: changedAccount, playbackPolicy: .downloadedOnly)
        ]
        for replacement in replacements {
            let snapshot = QueueSnapshot(entries: [original], currentID: original.id, position: 21)
            var queue = PlaybackQueue(snapshot: snapshot)
            let replaced = queue.replace(entries: [replacement], startingAt: original.id)
            #expect(replaced && queue.current == replacement && queue.current?.id == original.id)
            // This is the exact mutating undo/retirement operation the controller calls.
            let retire = queue.undoRequiringSourceRetirement()
            #expect(retire)
            #expect(queue.snapshot == snapshot && !queue.canUndo)
        }
    }

    @Test func unchangedCurrentOrderUndoDoesNotRetireSource() {
        let entries = mixedEntries()
        let original = QueueSnapshot(entries: entries, currentID: entries[2].id, position: 17)
        var queue = PlaybackQueue(snapshot: original)
        queue.move(entries[0].id, before: nil)
        #expect(queue.current == entries[2])
        let retireOrder = queue.undoRequiringSourceRetirement()
        #expect(!retireOrder && queue.snapshot == original)
        let appended = queue.append(entries: [entries[1].repeatedOccurrence()])
        #expect(appended)
        let retireAppend = queue.undoRequiringSourceRetirement()
        let retireNoOp = queue.undoRequiringSourceRetirement()
        #expect(!retireAppend && !retireNoOp && queue.snapshot == original)
    }

    @Test func changedOrRemovedCurrentUndoRequiresSourceRetirement() {
        let entry = QueueEntry(track: resolutionTrack(), playbackPolicy: .downloadedOnly)
        let original = QueueSnapshot(entries: [entry], currentID: entry.id, position: 31)
        var queue = PlaybackQueue(snapshot: original)
        let replacement = entry.repeatedOccurrence()
        let replaced = queue.replace(entries: [replacement], startingAt: replacement.id)
        #expect(replaced && queue.current?.id != entry.id)
        let retireReplacement = queue.undoRequiringSourceRetirement()
        #expect(retireReplacement && queue.snapshot == original)
        queue.remove(entry.id)
        #expect(queue.current == nil)
        let retireRemoved = queue.undoRequiringSourceRetirement()
        #expect(retireRemoved && queue.snapshot == original)
    }

    @Test @MainActor func heldAutomaticResolutionCannotPublishAfterSameUUIDDownloadedUndo() async {
        for fails in [false, true] {
            let downloaded = QueueEntry(track: resolutionTrack(), playbackPolicy: .downloadedOnly)
            let automatic = QueueEntry(id: downloaded.id, track: downloaded.track)
            let original = QueueSnapshot(entries: [downloaded], currentID: downloaded.id, position: 23)
            var queue = PlaybackQueue(snapshot: original)
            let replaced = queue.replace(entries: [automatic], startingAt: automatic.id)
            #expect(replaced)
            let generation = UUID()
            let ticket = PlaybackSourceResolutionTicket(generation: generation, entry: automatic)
            let held = HeldResolutionProbe()
            let task = Task { @MainActor in
                try await PlaybackSourceResolutionPolicy.resolve(ticket: ticket, using: .queueEntry { try await held.resolve($0) }) {
                    queue.current.map { PlaybackSourceResolutionTicket(generation: generation, entry: $0) }
                }
            }
            guard await held.waitForCall() else {
                task.cancel(); await held.finish(.failure(.noOriginal)); _ = await task.result
                Issue.record("Held production ticket resolver was not reached"); continue
            }
            let retire = queue.undoRequiringSourceRetirement()
            #expect(retire && queue.current?.id == automatic.id && queue.current?.playbackPolicy == .downloadedOnly)
            // Full-value admission independently rejects even if a caller failed to rotate its
            // generation. The actual controller also unloads/rotates through loadCurrent.
            await held.finish(fails ? .failure(.noOriginal) : .success(remoteFixture()))
            do { _ = try await task.value; Issue.record("Automatic source survived same-UUID downloaded-only undo") }
            catch { #expect(error is CancellationError) }
            #expect(queue.snapshot == original)
            #expect(await held.calls == [automatic])
        }
    }

    @Test @MainActor func heldResolutionCannotSurviveSameEntryGenerationABA() async {
        let automatic = QueueEntry(track: resolutionTrack())
        let downloaded = QueueEntry(id: automatic.id, track: automatic.track, playbackPolicy: .downloadedOnly)
        let original = QueueSnapshot(entries: [automatic], currentID: automatic.id, position: 9)
        var queue = PlaybackQueue(snapshot: original)
        var generation = UUID()
        let ticket = PlaybackSourceResolutionTicket(generation: generation, entry: automatic)
        let held = HeldResolutionProbe()
        let task = Task { @MainActor in
            try await PlaybackSourceResolutionPolicy.resolve(ticket: ticket, using: .queueEntry { try await held.resolve($0) }) {
                queue.current.map { PlaybackSourceResolutionTicket(generation: generation, entry: $0) }
            }
        }
        guard await held.waitForCall() else {
            task.cancel(); await held.finish(.failure(.noOriginal)); _ = await task.result
            Issue.record("Held production ticket resolver was not reached"); return
        }
        let replaced = queue.replace(entries: [downloaded], startingAt: downloaded.id)
        #expect(replaced)
        generation = UUID()
        let retire = queue.undoRequiringSourceRetirement()
        #expect(retire)
        generation = UUID()
        #expect(queue.snapshot == original && queue.current == ticket.entry)
        await held.finish(.success(remoteFixture()))
        do { _ = try await task.value; Issue.record("Obsolete source survived same-entry ABA") }
        catch { #expect(error is CancellationError) }
        #expect(!ticket.isCurrent(generation: generation, entry: queue.current))
    }

    @Test @MainActor func ticketAdmissionRejectsBeforeDispatchAndAdmitsCurrentSource() async throws {
        let entry = QueueEntry(track: resolutionTrack(), playbackPolicy: .downloadedOnly)
        let ticket = PlaybackSourceResolutionTicket(generation: UUID(), entry: entry)
        let probe = ResolutionProbe(source: .local(URL(fileURLWithPath: "/tmp/policy-ticket-original.flac")))
        do {
            _ = try await PlaybackSourceResolutionPolicy.resolve(ticket: ticket, using: .queueEntry { try await probe.entry($0) }) { nil }
            Issue.record("Retired ticket reached provider")
        } catch { #expect(error is CancellationError) }
        #expect(await probe.entries.isEmpty)
        let source = try await PlaybackSourceResolutionPolicy.resolve(ticket: ticket, using: .queueEntry { try await probe.entry($0) }) { ticket }
        #expect(localURL(source)?.isFileURL == true)
        #expect(await probe.entries == [entry])
        #expect(ticket.isCurrent(generation: ticket.generation, entry: entry))
    }

    @Test @MainActor func currentTicketPreservesHeldSuccessAndProviderFailure() async {
        let entry = QueueEntry(track: resolutionTrack())
        let ticket = PlaybackSourceResolutionTicket(generation: UUID(), entry: entry)
        for fails in [false, true] {
            let held = HeldResolutionProbe()
            let task = Task { @MainActor in
                try await PlaybackSourceResolutionPolicy.resolve(ticket: ticket, using: .queueEntry { try await held.resolve($0) }) { ticket }
            }
            guard await held.waitForCall() else {
                task.cancel(); await held.finish(.failure(.noOriginal)); _ = await task.result
                Issue.record("Held current ticket resolver was not reached"); continue
            }
            await held.finish(fails ? .failure(.noOriginal) : .success(remoteFixture()))
            do {
                let source = try await task.value
                #expect(!fails && isRemote(source))
            } catch {
                #expect(fails && error as? ResolutionFixtureError == .noOriginal)
            }
            #expect(await held.calls == [entry])
        }
    }
}

private enum ResolutionFixtureError: Error { case noOriginal }
private actor ResolutionProbe {
    let source: PlaybackSource
    let failure: ResolutionFixtureError?
    private(set) var tracks: [Track] = []
    private(set) var entries: [QueueEntry] = []
    init(source: PlaybackSource, failure: ResolutionFixtureError? = nil) { self.source = source; self.failure = failure }
    func legacy(_ track: Track) throws -> PlaybackSource { tracks.append(track); return try result() }
    func entry(_ entry: QueueEntry) throws -> PlaybackSource { entries.append(entry); return try result() }
    private func result() throws -> PlaybackSource { if let failure { throw failure }; return source }
}

private actor HeldResolutionProbe {
    private(set) var calls: [QueueEntry] = []
    private var pending: CheckedContinuation<PlaybackSource, any Error>?
    private var waiter: CheckedContinuation<Bool, Never>?
    private var deadline: Task<Void, Never>?
    private var terminal: Result<PlaybackSource, ResolutionFixtureError>?
    func resolve(_ entry: QueueEntry) async throws -> PlaybackSource {
        calls.append(entry)
        return try await withCheckedThrowingContinuation { continuation in
            if let terminal { continuation.resume(with: terminal.mapError { $0 as any Error }) }
            else { pending = continuation }
            deadline?.cancel(); deadline = nil
            waiter?.resume(returning: true); waiter = nil
        }
    }
    func waitForCall() async -> Bool {
        if !calls.isEmpty { return true }
        return await withCheckedContinuation { continuation in
            waiter = continuation
            deadline = Task { [weak self] in
                do { try await Task.sleep(for: .seconds(3)) } catch { return }
                await self?.expire()
            }
        }
    }
    private func expire() { waiter?.resume(returning: false); waiter = nil; deadline = nil }
    func finish(_ result: Result<PlaybackSource, ResolutionFixtureError>) {
        terminal = result
        pending?.resume(with: result.mapError { $0 as any Error }); pending = nil
        deadline?.cancel(); deadline = nil
        waiter?.resume(returning: false); waiter = nil
    }
}

private func resolutionTrack(_ key: String = "A") -> Track {
    .init(id: .init(account: "resolution-fixture", server: "fixture", library: "music", key: key),
          title: key, artist: "Fixture", album: "Album", duration: 30)
}
private func mixedEntries() -> [QueueEntry] {
    [QueueEntry(track: resolutionTrack()), QueueEntry(track: resolutionTrack("B"), playbackPolicy: .downloadedOnly),
     QueueEntry(track: resolutionTrack(), playbackPolicy: .downloadedOnly), QueueEntry(track: resolutionTrack("C"))]
}
private func remoteFixture() -> PlaybackSource {
    .remote(.init(url: URL(string: "https://fixture.example/audio")!, headers: [:]))
}
private func isRemote(_ source: PlaybackSource) -> Bool { if case .remote = source { return true }; return false }
private func localURL(_ source: PlaybackSource) -> URL? { if case .local(let url) = source { return url }; return nil }
