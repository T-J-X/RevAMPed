import Foundation
import Observation
import Synchronization
import RevAMPedDomain
import Testing
@testable import LibraryStore

private actor LyricsReadGate {
    private enum Release { case document, failure }
    private var next = 0
    private var waiting: [Int: (LyricsDocument?, CheckedContinuation<LyricsDocument?, any Error>)] = [:]
    private var earlyReleases: [Int: Release] = [:]
    private var closed = false
    private(set) var readers = 0
    var count: Int { next }
    var waitState: String { "registered=\(next), held=\(waiting.keys.sorted()), readers=\(readers), closed=\(closed)" }
    /// Reviewed held-read fixtures use this whole genuine Store-read custody.
    func read(from store: LyricsStore, recording: LyricsRecording) async throws -> LyricsDocument? {
        guard !closed else { throw CancellationError() }
        readers += 1
        defer { readers -= 1 }
        return try await hold(store.document(for: recording))
    }
    func hold(_ document: LyricsDocument?) async throws -> LyricsDocument? {
        guard !closed else { throw CancellationError() }
        let id = next
        return try await withCheckedThrowingContinuation { continuation in
            waiting[id] = (document, continuation)
            next += 1 // Entry counts only after the actual held continuation is registered.
            if let release = earlyReleases.removeValue(forKey: id) { complete(id, release: release) }
        }
    }
    private func complete(_ id: Int, release: Release) {
        guard let (document, continuation) = waiting.removeValue(forKey: id) else {
            if !closed, id >= next, earlyReleases[id] == nil { earlyReleases[id] = release }
            return
        }
        switch release {
        case .document: continuation.resume(returning: document)
        case .failure: continuation.resume(throwing: LyricsStoreError.readFailure)
        }
    }
    func release(_ id: Int) { complete(id, release: .document) }
    func fail(_ id: Int) { complete(id, release: .failure) }
    func close() {
        closed = true
        let continuations = waiting.values.map { $0.1 }
        waiting.removeAll(); earlyReleases.removeAll()
        for continuation in continuations { continuation.resume(throwing: CancellationError()) }
    }
}

/// Actual shared session, provider and UUID-temporary store; held replies exercise the production admission path.
@Suite @MainActor struct AutomaticLyricsSessionTests {
    private func directory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("RevAMPed-automatic-lyrics-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
    private func eventually(_ predicate: @MainActor () async -> Bool) async throws {
        let limit = ContinuousClock.now.advanced(by: .seconds(3))
        while !(await predicate()) {
            guard ContinuousClock.now < limit else { throw URLError(.timedOut) }
            try await Task.sleep(for: .milliseconds(2))
        }
    }
    private func eventually(stage: String, snapshot: @MainActor () async -> String,
                            _ predicate: @MainActor () async -> Bool) async throws {
        let limit = ContinuousClock.now.advanced(by: .seconds(3))
        while !(await predicate()) {
            guard ContinuousClock.now < limit else {
                throw LyricsFixtureWaitTimeout(stage: stage, observed: await snapshot())
            }
            try await Task.sleep(for: .milliseconds(2))
        }
    }
    private func prepare(_ session: LyricsSession, store: LyricsStore, provider: LRCLIBLyricsProvider,
                         descriptor: LyricsLookupDescriptor, settled: Bool = true, requester: UUID = UUID()) async throws {
        session.activate(descriptor.recording, store: store)
        let context = session.contextID
        #expect(session.configureLookup(provider: provider, enabled: true, online: true, context: context))
        #expect(session.setLookupDescriptor(descriptor, localResolutionSettled: false, context: context))
        #expect(session.setLookupInterest(true, requester: requester, context: context))
        if settled {
            try await eventually { !session.isLoading && session.localResolution != nil }
            let receipt = try #require(session.localResolution)
            #expect(receipt.contextID == context && receipt.recording == descriptor.recording)
            #expect(receipt.outcome == .savedAbsent || receipt.outcome == .document)
            #expect(session.canImport)
            #expect(session.setLookupDescriptor(descriptor, localResolutionSettled: true, context: context))
        }
    }

    @Test func explicitEmbeddedSettlementAndPresentedInterestAreBothRequired() async throws {
        let root = try directory(); defer { try? FileManager.default.removeItem(at: root) }
        let store = try LyricsStore(root: root), http = LyricsHTTPFixture(), descriptor = lyricsFixtureDescriptor()
        let provider = LRCLIBLyricsProvider(identity: lyricsFixtureIdentity(), transport: http), session = LyricsSession()
        session.activate(descriptor.recording, store: store)
        let context = session.contextID
        #expect(session.configureLookup(provider: provider, enabled: true, online: true, context: context))
        #expect(session.setLookupDescriptor(descriptor, localResolutionSettled: false, context: context))
        try await eventually { !session.isLoading }
        #expect(await http.requests.isEmpty)
        #expect(session.setLookupInterest(true, requester: UUID(), context: context))
        #expect(session.lookupState == .waitingForLocal)
        #expect(await http.requests.isEmpty)
        #expect(session.setLookupDescriptor(descriptor, localResolutionSettled: true, context: context))
        try await eventually { session.resolvedContent != nil }
        #expect(session.document == nil && !session.canRemove && session.canImport)
        #expect(session.lookupState == .available && session.resolvedContent?.provenance != .supplied(.embedded))
        #expect(try await store.document(for: descriptor.recording) == nil)
        #expect(!FileManager.default.fileExists(atPath: try await store.fileURL(for: descriptor.recording).path))
        session.activate(nil, store: nil)
    }

    @Test func heldLocalReadAndRealEmbeddedSaveWinBeforeProviderAdmission() async throws {
        let root = try directory()
        var fixtureDrained = false
        defer { if fixtureDrained { try? FileManager.default.removeItem(at: root) } }
        let store = try LyricsStore(root: root), descriptor = lyricsFixtureDescriptor(), gate = LyricsReadGate(), http = LyricsHTTPFixture()
        let provider = LRCLIBLyricsProvider(identity: lyricsFixtureIdentity(), transport: http)
        let session = LyricsSession(importReader: { try await LyricsStore.readImportData(from: $0) }, documentReader: { store, recording in
            try await gate.read(from: store, recording: recording)
        })
        let custody = LyricsFixtureTaskCustody()
        @MainActor func cleanup() async throws {
            session.activate(nil, store: nil)
            await gate.close()
            await http.close()
            await custody.cancelAndJoin()
            try await eventually(stage: "automatic.embedded.fixtureReadDrain", snapshot: { await gate.waitState }) { await gate.readers == 0 }
            fixtureDrained = true
        }
        do {
            try await prepare(session, store: store, provider: provider, descriptor: descriptor, settled: false)
            try await eventually(stage: "automatic.embedded.activationRead", snapshot: { await gate.waitState }) { await gate.count == 1 }
            #expect(session.isLoading && session.lookupState == .waitingForLocal)
            #expect(await http.requests.isEmpty)
            #expect(session.setLookupDescriptor(descriptor, localResolutionSettled: false, context: session.contextID))
            await gate.release(0)
            try await eventually(stage: "automatic.embedded.activationSettlement", snapshot: {
                "\(await gate.waitState), loading=\(session.isLoading), resolution=\(String(describing: session.localResolution?.outcome)), lookup=\(session.lookupState)"
            }) { !session.isLoading }
            _ = try await store.saveEmbedded(text: "[00:01]Synthetic embedded", recording: descriptor.recording, format: .lrc)
            let reload = custody.retain(Task { await session.reload() })
            try await eventually(stage: "automatic.embedded.reloadRead", snapshot: { await gate.waitState }) { await gate.count == 2 }
            await gate.release(1); await reload.value
            #expect(session.setLookupDescriptor(descriptor, localResolutionSettled: true, context: session.contextID))
            #expect(session.document?.source == .embedded && session.canRemove)
            #expect(session.resolvedContent?.provenance == .supplied(.embedded))
            #expect(await http.requests.isEmpty)
            session.activate(nil, store: nil)
        } catch {
            do { try await cleanup() }
            catch { Issue.record("Lyrics fixture cleanup did not drain: \(error)") }
            throw error
        }
        try await cleanup()
    }

    @Test(arguments: [false, true])
    func oldRecordingSuccessOrErrorCannotPublishAfterAToBToA(fails: Bool) async throws {
        let root = try directory(); defer { try? FileManager.default.removeItem(at: root) }
        let store = try LyricsStore(root: root), http = LyricsHTTPFixture([.held, .held])
        let provider = LRCLIBLyricsProvider(identity: lyricsFixtureIdentity(), transport: http, spacing: .zero)
        let session = LyricsSession(), a = lyricsFixtureDescriptor("a"), b = lyricsFixtureDescriptor("b")
        try await prepare(session, store: store, provider: provider, descriptor: a)
        let oldContext = session.contextID, oldRevision = session.displayRevision
        try await eventually { await http.requests.count == 1 }
        session.activate(b.recording, store: store)
        session.activate(a.recording, store: store)
        try await prepare(session, store: store, provider: provider, descriptor: a)
        #expect(!session.cancelLookup(context: oldContext, descriptor: a, displayRevision: oldRevision))
        #expect(!session.retryLookup(context: oldContext, descriptor: a, displayRevision: oldRevision))
        if fails { await http.fail(0, code: .notConnectedToInternet) } else { try await http.release(0, line: "Retired A") }
        try await eventually { await http.requests.count == 2 }
        #expect(session.resolvedContent == nil && session.lookupState == .loading)
        try await http.release(1, line: "Current A")
        try await eventually { session.resolvedContent?.rawText == "Current A" }
        #expect(session.contextID != oldContext && session.error == nil)
        session.activate(nil, store: nil)
    }

    @Test(arguments: [false, true])
    func sameRecordingMetadataABARetiresReplyAndDisplayedRetry(fails: Bool) async throws {
        let root = try directory(); defer { try? FileManager.default.removeItem(at: root) }
        let store = try LyricsStore(root: root), http = LyricsHTTPFixture([.held, .held])
        let provider = LRCLIBLyricsProvider(identity: lyricsFixtureIdentity(), transport: http, spacing: .zero)
        let session = LyricsSession(), a = lyricsFixtureDescriptor(), b = lyricsFixtureDescriptor(title: "Synthetic Song (Remastered)")
        try await prepare(session, store: store, provider: provider, descriptor: a)
        try await eventually { await http.requests.count == 1 }
        let context = session.contextID, displayed = session.displayRevision
        #expect(session.setLookupDescriptor(b, localResolutionSettled: false, context: context))
        #expect(session.setLookupDescriptor(a, localResolutionSettled: true, context: context))
        #expect(session.contextID == context && session.displayRevision != displayed)
        #expect(!session.retryLookup(context: context, descriptor: a, displayRevision: displayed))
        #expect(!session.cancelLookup(context: context, descriptor: a, displayRevision: displayed))
        if fails { await http.fail(0, code: .timedOut) } else { try await http.release(0, line: "Retired metadata") }
        try await eventually { await http.requests.count == 2 }
        #expect(session.resolvedContent == nil && session.lookupState == .loading)
        try await http.release(1, line: "Current metadata")
        try await eventually { session.resolvedContent?.rawText == "Current metadata" }
        session.activate(nil, store: nil)
    }

    @Test func importWinsHeldProviderWithoutCreatingAProviderStoreDocument() async throws {
        let root = try directory(); defer { try? FileManager.default.removeItem(at: root) }
        let store = try LyricsStore(root: root), http = LyricsHTTPFixture([.held]), descriptor = lyricsFixtureDescriptor()
        let provider = LRCLIBLyricsProvider(identity: lyricsFixtureIdentity(), transport: http, spacing: .zero), session = LyricsSession()
        try await prepare(session, store: store, provider: provider, descriptor: descriptor)
        try await eventually { await http.requests.count == 1 }
        let file = root.appendingPathComponent("synthetic.txt"); try Data("Synthetic user choice".utf8).write(to: file)
        #expect(await session.importFile(file, format: .plain, context: session.contextID))
        try await http.release(0, line: "Late provider")
        await Task.yield()
        #expect(session.document?.rawText == "Synthetic user choice" && session.resolvedContent?.provenance == .supplied(.userImport))
        #expect(try await store.document(for: descriptor.recording) == session.document)
        let stored = try await store.fileURL(for: descriptor.recording), before = try Data(contentsOf: stored)
        try Data("[00:60]Invalid fixture".utf8).write(to: file)
        #expect(!(await session.importFile(file, format: .lrc, replacingExisting: true, context: session.contextID)))
        #expect(try Data(contentsOf: stored) == before)
        #expect(session.document?.rawText == "Synthetic user choice")
        session.activate(nil, store: nil)
    }

    @Test func multipleSurfacesAndCancelLatchSurviveInterestAndPolicyChanges() async throws {
        let root = try directory(); defer { try? FileManager.default.removeItem(at: root) }
        let store = try LyricsStore(root: root), http = LyricsHTTPFixture([.held]), descriptor = lyricsFixtureDescriptor()
        let provider = LRCLIBLyricsProvider(identity: lyricsFixtureIdentity(), transport: http, spacing: .zero), session = LyricsSession()
        let first = UUID(), second = UUID()
        try await prepare(session, store: store, provider: provider, descriptor: descriptor, requester: first)
        let context = session.contextID
        #expect(session.setLookupInterest(true, requester: second, context: context))
        try await eventually { await http.requests.count == 1 }
        #expect(session.setLookupInterest(false, requester: first, context: context))
        try await http.release(0, line: "Still presented")
        try await eventually { session.resolvedContent?.rawText == "Still presented" }
        #expect(session.cancelLookup(context: context, descriptor: descriptor, displayRevision: session.displayRevision))
        #expect(session.resolvedContent == nil && session.lookupState == .cancelled)
        #expect(session.setLookupInterest(false, requester: second, context: context))
        #expect(session.setLookupInterest(true, requester: second, context: context))
        #expect(session.configureLookup(provider: provider, enabled: true, online: false, context: context))
        #expect(session.configureLookup(provider: provider, enabled: true, online: true, context: context))
        #expect(session.setLookupDescriptor(descriptor, localResolutionSettled: false, context: context))
        #expect(session.setLookupDescriptor(descriptor, localResolutionSettled: true, context: context))
        await Task.yield(); #expect(await http.requests.count == 1)
        #expect(session.lookupState == .cancelled)
        #expect(session.retryLookup(context: context, descriptor: descriptor, displayRevision: session.displayRevision))
        try await eventually { await http.requests.count == 2 && session.resolvedContent != nil }
        session.activate(nil, store: nil)
    }

    @Test func configurationOfflineDisabledAndCorruptLocalReadNeverSend() async throws {
        let root = try directory(); defer { try? FileManager.default.removeItem(at: root) }
        let store = try LyricsStore(root: root), http = LyricsHTTPFixture(), descriptor = lyricsFixtureDescriptor()
        let unconfigured = LRCLIBLyricsProvider(identity: nil, transport: http), session = LyricsSession()
        try await prepare(session, store: store, provider: unconfigured, descriptor: descriptor)
        try await eventually { session.lookupState == .notConfigured }
        #expect(await http.requests.isEmpty)
        let configured = LRCLIBLyricsProvider(identity: lyricsFixtureIdentity(), transport: http)
        #expect(session.configureLookup(provider: configured, enabled: false, online: true, context: session.contextID))
        #expect(session.lookupState == .disabled)
        #expect(session.configureLookup(provider: configured, enabled: true, online: false, context: session.contextID))
        #expect(session.lookupState == .offline && session.resolvedContent == nil)
        let file = try await store.fileURL(for: descriptor.recording), corrupt = Data("{synthetic-corrupt".utf8)
        try corrupt.write(to: file)
        await session.reload()
        #expect(session.configureLookup(provider: configured, enabled: true, online: true, context: session.contextID))
        #expect(session.error != nil && session.lookupState == .waitingForLocal)
        #expect(await http.requests.isEmpty)
        #expect(try Data(contentsOf: file) == corrupt)
        session.activate(nil, store: nil)
    }

    @Test func cancelledLocalReloadCannotAuthorizeProviderFromItsOldSettlement() async throws {
        let root = try directory()
        var fixtureDrained = false
        defer { if fixtureDrained { try? FileManager.default.removeItem(at: root) } }
        let store = try LyricsStore(root: root), gate = LyricsReadGate(), http = LyricsHTTPFixture(), descriptor = lyricsFixtureDescriptor()
        let provider = LRCLIBLyricsProvider(identity: lyricsFixtureIdentity(), transport: http)
        let session = LyricsSession(importReader: { try await LyricsStore.readImportData(from: $0) }, documentReader: { store, recording in
            try await gate.read(from: store, recording: recording)
        })
        let custody = LyricsFixtureTaskCustody()
        @MainActor func cleanup() async throws {
            session.activate(nil, store: nil)
            await gate.close()
            await http.close()
            await custody.cancelAndJoin()
            try await eventually(stage: "automatic.cancelledReload.fixtureReadDrain", snapshot: { await gate.waitState }) { await gate.readers == 0 }
            fixtureDrained = true
        }
        do {
            session.activate(descriptor.recording, store: store)
            try await eventually(stage: "automatic.cancelledReload.activationRead", snapshot: { await gate.waitState }) { await gate.count == 1 }
            #expect(session.configureLookup(provider: provider, enabled: true, online: true, context: session.contextID))
            #expect(session.setLookupDescriptor(descriptor, localResolutionSettled: true, context: session.contextID))
            let reload = custody.retain(Task { await session.reload() })
            try await eventually(stage: "automatic.cancelledReload.manualRead", snapshot: { await gate.waitState }) { await gate.count == 2 }
            reload.cancel(); await gate.release(1); await reload.value
            await gate.release(0)
            #expect(session.setLookupInterest(true, requester: UUID(), context: session.contextID))
            #expect(session.lookupState == .waitingForLocal)
            #expect(await http.requests.isEmpty)
            session.activate(nil, store: nil)
        } catch {
            do { try await cleanup() }
            catch { Issue.record("Lyrics fixture cleanup did not drain: \(error)") }
            throw error
        }
        try await cleanup()
    }

    @Test(arguments: [false, true])
    func formerlySuppliedDocumentBecomingAbsentRequiresFreshOwnerAdmission(embeddedWins: Bool) async throws {
        let root = try directory(); defer { try? FileManager.default.removeItem(at: root) }
        let store = try LyricsStore(root: root), descriptor = lyricsFixtureDescriptor(), http = LyricsHTTPFixture()
        let provider = LRCLIBLyricsProvider(identity: lyricsFixtureIdentity(), transport: http), session = LyricsSession()
        _ = try await store.importLyrics(data: Data("Previously supplied document".utf8),
                                       recording: descriptor.recording, format: .plain)
        try await prepare(session, store: store, provider: provider, descriptor: descriptor)
        let supplied = try #require(session.localResolution)
        #expect(supplied.outcome == .document && session.document?.rawText == "Previously supplied document")
        #expect(await http.requests.isEmpty)

        // A genuine successful empty read is not the previous native owner's embedded settlement.
        try await store.removeLyrics(for: descriptor.recording)
        await session.reload()
        let absent = try #require(session.localResolution)
        #expect(absent.contextID == supplied.contextID && absent.recording == supplied.recording)
        #expect(absent.outcome == .savedAbsent && absent.revision != supplied.revision)
        #expect(session.document == nil && session.error == nil && session.canImport)
        #expect(session.lookupState == .waitingForLocal)
        #expect(await http.requests.isEmpty)

        if embeddedWins {
            _ = try await store.saveEmbedded(text: "Fresh actual embedded material", recording: descriptor.recording, format: .plain)
            await session.reload()
            let embedded = try #require(session.localResolution)
            #expect(embedded.outcome == .document && embedded.revision != absent.revision)
            #expect(session.setLookupDescriptor(descriptor, localResolutionSettled: true, context: embedded.contextID))
            #expect(session.resolvedContent?.provenance == .supplied(.embedded))
            #expect(session.document?.rawText == "Fresh actual embedded material" && session.canRemove)
            #expect(await http.requests.isEmpty)
        } else {
            #expect(session.localResolution == absent)
            #expect(session.setLookupDescriptor(descriptor, localResolutionSettled: true, context: absent.contextID))
            try await eventually { session.resolvedContent != nil }
            #expect(await http.requests.count == 1)
            #expect(session.document == nil && session.lookupState == .available && session.localResolution == absent)
        }
        session.activate(nil, store: nil)
    }
}

private actor LyricsImportProbe {
    private(set) var starts = 0
    private(set) var cancellations = 0
    private var closed = false
    var waitState: String { "starts=\(starts), cancellations=\(cancellations), closed=\(closed)" }
    func close() { closed = true }
    func read(_ url: URL) async throws -> Data {
        guard !closed else { throw CancellationError() }
        starts += 1
        do {
            try await Task.sleep(for: .seconds(30))
            return try await LyricsStore.readImportData(from: url)
        } catch {
            if error is CancellationError { cancellations += 1 }
            throw error
        }
    }
}

@Suite @MainActor struct LyricsSessionTests {
    private enum FixtureError: Error { case timeout }
    private func directory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("RevAMPed-lyrics-session-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
    private func recording(_ key: String = "a") -> LyricsRecording {
        .init(mediaID: .init(account: "fixture-person", server: "server", library: "music", key: key), sourcePartID: "original-\(key)")
    }
    private func eventually(_ condition: @MainActor () async -> Bool) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(3))
        while !(await condition()) {
            guard ContinuousClock.now < deadline else { throw FixtureError.timeout }
            try await Task.sleep(for: .milliseconds(1))
        }
    }
    private func eventually(stage: String, snapshot: @MainActor () async -> String,
                            _ condition: @MainActor () async -> Bool) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(3))
        while !(await condition()) {
            guard ContinuousClock.now < deadline else {
                throw LyricsFixtureWaitTimeout(stage: stage, observed: await snapshot())
            }
            try await Task.sleep(for: .milliseconds(1))
        }
    }

    @Test(arguments: ["absent", "document", "corrupt"])
    func genuineSavedReadPublishesExactLocalOutcome(kind: String) async throws {
        let root = try directory(); defer { try? FileManager.default.removeItem(at: root) }
        let store = try LyricsStore(root: root), recording = recording(), session = LyricsSession()
        var damaged: URL?
        if kind != "absent" {
            _ = try await store.importLyrics(data: Data("Actual saved fixture".utf8), recording: recording, format: .plain)
            if kind == "corrupt" {
                let file = try await store.fileURL(for: recording)
                try Data("{malformed preserved fixture".utf8).write(to: file); damaged = file
            }
        }
        session.activate(recording, store: store)
        #expect(session.localResolution == nil)
        try await eventually { !session.isLoading && session.localResolution != nil }
        let receipt = try #require(session.localResolution)
        #expect(receipt.contextID == session.contextID && receipt.recording == recording)
        session.activate(recording, store: store)
        #expect(session.localResolution == receipt)
        switch kind {
        case "absent": #expect(receipt.outcome == .savedAbsent && session.document == nil && session.error == nil)
        case "document": #expect(receipt.outcome == .document && session.document?.rawText == "Actual saved fixture" && session.error == nil)
        default:
            #expect(receipt.outcome == .failed && session.document == nil && session.error == LyricsStoreError.corruptDocument.localizedDescription)
            let file = try #require(damaged)
            #expect(try Data(contentsOf: file) == Data("{malformed preserved fixture".utf8))
        }
        session.activate(nil, store: nil)
        #expect(session.localResolution == nil)
    }

    @Test func supersededNativeReadAndCancelledManualReadNeverBecomeSavedAbsence() async throws {
        let root = try directory(); defer { try? FileManager.default.removeItem(at: root) }
        let store = try LyricsStore(root: root), recording = recording(), gate = LyricsReadGate()
        let session = LyricsSession(importReader: { try await LyricsStore.readImportData(from: $0) }, documentReader: { store, recording in
            try await gate.hold(store.document(for: recording))
        })
        session.activate(recording, store: store)
        try await eventually { await gate.count == 1 }
        let nativeRead = Task { await session.reload() }
        try await eventually { await gate.count == 2 }
        let manualRead = Task { await session.reload() }
        try await eventually { await gate.count == 3 }
        await gate.release(1); await nativeRead.value
        #expect(session.isLoading && session.localResolution == nil)
        manualRead.cancel(); await gate.release(2); await manualRead.value
        #expect(!session.isLoading && !session.isImporting && session.canImport)
        #expect(session.document == nil && session.error == nil && session.localResolution == nil)
        await gate.release(0); await Task.yield()
        #expect(session.localResolution == nil)
        let actualRetry = Task { await session.reload() }
        try await eventually { await gate.count == 4 }
        await gate.release(3); await actualRetry.value
        #expect(session.localResolution?.outcome == .savedAbsent)
        session.activate(nil, store: nil)
    }

    @Test(arguments: [false, true])
    func olderReadSuccessOrFailureCannotReplaceNewerReceipt(failOld: Bool) async throws {
        let root = try directory(); defer { try? FileManager.default.removeItem(at: root) }
        let store = try LyricsStore(root: root), recording = recording(), gate = LyricsReadGate()
        let session = LyricsSession(importReader: { try await LyricsStore.readImportData(from: $0) }, documentReader: { store, recording in
            try await gate.hold(store.document(for: recording))
        })
        session.activate(recording, store: store)
        try await eventually { await gate.count == 1 }
        let older = Task { await session.reload() }
        try await eventually { await gate.count == 2 }
        _ = try await store.importLyrics(data: Data("Latest committed text".utf8), recording: recording, format: .plain)
        let newer = Task { await session.reload() }
        try await eventually { await gate.count == 3 }
        await gate.release(2); await newer.value
        let receipt = try #require(session.localResolution)
        #expect(receipt.outcome == .document)
        if failOld { await gate.fail(1) } else { await gate.release(1) }
        await older.value
        await gate.release(0); await Task.yield()
        #expect(session.localResolution == receipt && session.document?.rawText == "Latest committed text" && session.error == nil)
        session.activate(nil, store: nil)
    }

    @Test func activationABAAndStoreChangeRetireTheExactPreviousReceipt() async throws {
        let root = try directory(), otherRoot = try directory()
        defer { try? FileManager.default.removeItem(at: root); try? FileManager.default.removeItem(at: otherRoot) }
        let store = try LyricsStore(root: root), other = try LyricsStore(root: otherRoot), a = recording("a"), b = recording("b")
        let session = LyricsSession()
        session.activate(a, store: store)
        try await eventually { session.localResolution != nil && !session.isLoading }
        let first = try #require(session.localResolution)
        session.activate(b, store: store); #expect(session.localResolution == nil)
        session.activate(a, store: store); #expect(session.localResolution == nil)
        try await eventually { session.localResolution != nil && !session.isLoading }
        let returned = try #require(session.localResolution)
        #expect(returned.recording == a && returned.contextID != first.contextID && returned.revision != first.revision)
        session.activate(a, store: other); #expect(session.localResolution == nil)
        try await eventually { session.localResolution != nil && !session.isLoading }
        #expect(session.localResolution?.contextID != returned.contextID)
        session.activate(nil, store: nil)
    }

    @Test func providerDisplayChangesDoNotChangeTheLocalReceiptRevision() async throws {
        let root = try directory(); defer { try? FileManager.default.removeItem(at: root) }
        let store = try LyricsStore(root: root), recording = recording(), session = LyricsSession()
        session.activate(recording, store: store)
        try await eventually { session.localResolution != nil && !session.isLoading }
        let receipt = try #require(session.localResolution), display = session.displayRevision
        #expect(session.configureLookup(provider: nil, enabled: true, online: true, context: session.contextID))
        #expect(session.displayRevision != display && session.localResolution == receipt)
        await session.reload()
        #expect(session.localResolution?.outcome == .savedAbsent && session.localResolution?.revision != receipt.revision)
        session.activate(nil, store: nil)
    }

    @Test(arguments: [false, true])
    func observationReceivesOnlyGenuinelyPublishedResolution(cancelRead: Bool) async throws {
        let root = try directory()
        var fixtureDrained = false
        defer { if fixtureDrained { try? FileManager.default.removeItem(at: root) } }
        let store = try LyricsStore(root: root), recording = recording(), gate = LyricsReadGate()
        let session = LyricsSession(importReader: { try await LyricsStore.readImportData(from: $0) }, documentReader: { store, recording in
            try await gate.read(from: store, recording: recording)
        })
        let custody = LyricsFixtureTaskCustody()
        @MainActor func cleanup() async throws {
            session.activate(nil, store: nil)
            await gate.close()
            await custody.cancelAndJoin()
            try await eventually(stage: "session.observation.fixtureReadDrain.cancel=\(cancelRead)",
                                 snapshot: { await gate.waitState }) { await gate.readers == 0 }
            fixtureDrained = true
        }
        do {
            session.activate(recording, store: store)
            try await eventually(stage: "session.observation.activationRead.cancel=\(cancelRead)", snapshot: { await gate.waitState }) { await gate.count == 1 }
            let read = custody.retain(Task { await session.reload() })
            try await eventually(stage: "session.observation.manualRead.cancel=\(cancelRead)", snapshot: { await gate.waitState }) { await gate.count == 2 }
            let publications = Mutex(0)
            withObservationTracking { _ = session.localResolution } onChange: { publications.withLock { $0 += 1 } }
            if cancelRead { read.cancel() }
            await gate.release(1); await read.value
            if cancelRead {
                #expect(session.localResolution == nil && publications.withLock { $0 } == 0)
                let fresh = custody.retain(Task { await session.reload() })
                try await eventually(stage: "session.observation.freshRead.cancel=\(cancelRead)", snapshot: { await gate.waitState }) { await gate.count == 3 }
                await gate.release(2); await fresh.value
            }
            let receipt = try #require(session.localResolution)
            #expect(receipt.outcome == .savedAbsent && publications.withLock { $0 } == 1)
            await gate.release(0); await Task.yield()
            #expect(session.localResolution == receipt && publications.withLock { $0 } == 1)
            session.activate(nil, store: nil)
        } catch {
            do { try await cleanup() }
            catch { Issue.record("Lyrics fixture cleanup did not drain: \(error)") }
            throw error
        }
        try await cleanup()
    }

    @Test(arguments: [false, true])
    func removalAdmissionIsObservableWhenBothBusyFlagsAreFalse(cancelRemoval: Bool) async throws {
        let root = try directory(); defer { try? FileManager.default.removeItem(at: root) }
        let store = try LyricsStore(root: root), recording = recording(), session = LyricsSession()
        _ = try await store.importLyrics(data: Data("Removal fixture".utf8), recording: recording, format: .plain)
        session.activate(recording, store: store)
        try await eventually { session.localResolution?.outcome == .document && !session.isLoading }
        let before = try #require(session.localResolution), probe = LyricsRemovalAdmissionProbe()
        let removal = Task {
            withObservationTracking { _ = session.displayRevision } onChange: {
                MainActor.assumeIsolated {
                    probe.record(session)
                    if cancelRemoval { withUnsafeCurrentTask { $0?.cancel() } }
                }
            }
            return await session.removeLyrics(context: session.contextID)
        }
        let result = await removal.value
        #expect(probe.count == 1 && probe.idleFlags && probe.mutationUnavailable && probe.receiptInvalidated)
        #expect(!session.isLoading && !session.isImporting && session.canImport)
        if cancelRemoval {
            #expect(!result && session.localResolution == nil && session.document?.rawText == "Removal fixture")
            #expect(try await store.document(for: recording)?.rawText == "Removal fixture")
        } else {
            let removed = try #require(session.localResolution)
            #expect(result && removed.outcome == .removed && removed.revision != before.revision)
            #expect(try await store.document(for: recording) == nil)
            #expect(!(await session.removeLyrics(context: UUID())))
            #expect(!(await session.importFile(root.appendingPathComponent("stale-never-read.txt"), format: .plain, context: UUID())))
            #expect(session.localResolution == removed)
            await session.reload()
            #expect(session.localResolution?.outcome == .removed && session.localResolution?.revision != removed.revision)
            _ = try await store.saveEmbedded(text: "Actual newly supplied text", recording: recording)
            await session.reload()
            #expect(session.localResolution?.outcome == .document)
            try await store.removeLyrics(for: recording)
            await session.reload()
            #expect(session.localResolution?.outcome == .savedAbsent)
        }
        session.activate(nil, store: nil)
    }

    @Test func committedImportAndFailedReplacementPublishOnlyActualOutcomes() async throws {
        let root = try directory(); defer { try? FileManager.default.removeItem(at: root) }
        let store = try LyricsStore(root: root), recording = recording(), session = LyricsSession()
        session.activate(recording, store: store)
        try await eventually { session.localResolution?.outcome == .savedAbsent && !session.isLoading }
        let file = root.appendingPathComponent("receipt-import.txt")
        try Data("Genuine committed import".utf8).write(to: file)
        #expect(await session.importFile(file, format: .plain, context: session.contextID))
        #expect(session.localResolution?.outcome == .document && session.document?.rawText == "Genuine committed import")
        #expect(try await store.document(for: recording) == session.document)
        #expect(!(await session.importFile(file, format: .plain, context: session.contextID)))
        #expect(session.localResolution?.outcome == .failed && session.error == LyricsStoreError.alreadyExists.localizedDescription)
        #expect(session.document?.rawText == "Genuine committed import")
        session.activate(nil, store: nil)
    }

    @Test func cancelledImportCannotReinstateThePreviousSuccessfulReceipt() async throws {
        let root = try directory(); defer { try? FileManager.default.removeItem(at: root) }
        let store = try LyricsStore(root: root), recording = recording(), probe = LyricsImportProbe()
        _ = try await store.importLyrics(data: Data("Retained import fixture".utf8), recording: recording, format: .plain)
        let session = LyricsSession(importReader: { try await probe.read($0) })
        session.activate(recording, store: store)
        try await eventually { session.localResolution?.outcome == .document && !session.isLoading }
        let importTask = Task { await session.importFile(root.appendingPathComponent("never-read-after-cancel.txt"), format: .plain,
                                                        replacingExisting: true, context: session.contextID) }
        try await eventually { await probe.starts == 1 }
        #expect(session.localResolution == nil && !session.canImport && session.isImporting)
        importTask.cancel(); #expect(!(await importTask.value))
        #expect(session.localResolution == nil && !session.isImporting && session.canImport)
        #expect(session.document?.rawText == "Retained import fixture" && session.error == nil)
        #expect(try await store.document(for: recording)?.rawText == "Retained import fixture")
        session.activate(nil, store: nil)
    }

    @Test func actualWriterFailurePreservesBytesAndPublishesFailedResolution() async throws {
        let root = try directory(); defer { try? FileManager.default.removeItem(at: root) }
        let original = try LyricsStore(root: root), recording = recording()
        _ = try await original.importLyrics(data: Data("Protected old lyrics".utf8), recording: recording, format: .plain)
        let stored = try await original.fileURL(for: recording), bytes = try Data(contentsOf: stored)
        let failing = try LyricsStore(root: root, writer: { _, _, _, _ in throw LyricsStoreError.writeFailure })
        let session = LyricsSession()
        session.activate(recording, store: failing)
        try await eventually { session.localResolution?.outcome == .document && !session.isLoading }
        let file = root.appendingPathComponent("writer-failure-import.txt")
        try Data("Rejected new lyrics".utf8).write(to: file)
        #expect(!(await session.importFile(file, format: .plain, replacingExisting: true, context: session.contextID)))
        #expect(session.localResolution?.outcome == .failed && session.error == LyricsStoreError.writeFailure.localizedDescription)
        let afterBytes = try Data(contentsOf: stored)
        #expect(session.document?.rawText == "Protected old lyrics" && afterBytes == bytes)
        session.activate(nil, store: nil)
    }

    @Test func cancellationAfterActualImportCommitDoesNotClaimRollbackOrPublication() async throws {
        let root = try directory(); defer { try? FileManager.default.removeItem(at: root) }
        let cancellation = LyricsImportCancellation(), recording = recording()
        let store = try LyricsStore(root: root, writer: { data, directory, name, replacing in
            try LyricsStore.writeAtomically(data, directory, name, replacing)
            cancellation.cancel()
        })
        let session = LyricsSession()
        session.activate(recording, store: store)
        try await eventually { session.localResolution?.outcome == .savedAbsent && !session.isLoading }
        let file = root.appendingPathComponent("committed-before-cancel.txt")
        try Data("Actually committed before cancellation".utf8).write(to: file)
        let task = Task { await session.importFile(file, format: .plain, context: session.contextID) }
        cancellation.install(task)
        #expect(!(await task.value))
        cancellation.clear()
        #expect(session.localResolution == nil && session.document == nil && session.error == nil && session.canImport)
        #expect(try await store.document(for: recording)?.rawText == "Actually committed before cancellation")
        await session.reload()
        #expect(session.localResolution?.outcome == .document && session.document?.rawText == "Actually committed before cancellation")
        session.activate(nil, store: nil)
    }

    @Test func actualStoreLoadImportReplacementAndRemovalUseOneSessionContext() async throws {
        let root = try directory(); defer { try? FileManager.default.removeItem(at: root) }
        let store = try LyricsStore(root: root), recording = recording()
        _ = try await store.importLyrics(data: Data("First fixture".utf8), recording: recording, format: .plain)
        let session = LyricsSession()
        session.activate(recording, store: store)
        try await eventually { session.document?.rawText == "First fixture" }
        let context = session.contextID
        session.activate(recording, store: store)
        #expect(session.contextID == context && session.document?.rawText == "First fixture")
        let file = root.appendingPathComponent("import-fixture.lrc"), text = "[00:02]Imported fixture"
        try Data(text.utf8).write(to: file)
        #expect(!(await session.importFile(file, format: .lrc, context: context)))
        #expect(session.document?.rawText == "First fixture")
        #expect(session.error == LyricsStoreError.alreadyExists.localizedDescription)
        #expect(await session.importFile(file, format: .lrc, replacingExisting: true, context: context))
        #expect(session.document?.rawText == text && session.document?.source == .userImport)
        #expect(!session.isImporting && session.error == nil)
        #expect(try await store.document(for: recording) == session.document)
        #expect(await session.removeLyrics(context: context))
        #expect(session.document == nil && session.error == nil)
        #expect(try await store.document(for: recording) == nil)
    }

    @Test func lateReloadCannotOverwriteNewerActualStoredText() async throws {
        let root = try directory()
        var fixtureDrained = false
        defer { if fixtureDrained { try? FileManager.default.removeItem(at: root) } }
        let store = try LyricsStore(root: root), recording = recording(), gate = LyricsReadGate()
        _ = try await store.importLyrics(data: Data("Earlier fixture".utf8), recording: recording, format: .plain)
        let session = LyricsSession(importReader: { try await LyricsStore.readImportData(from: $0) }, documentReader: { store, recording in
            try await gate.read(from: store, recording: recording)
        })
        let custody = LyricsFixtureTaskCustody()
        @MainActor func cleanup() async throws {
            session.activate(nil, store: nil)
            await gate.close()
            await custody.cancelAndJoin()
            try await eventually(stage: "session.lateReload.fixtureReadDrain", snapshot: { await gate.waitState }) { await gate.readers == 0 }
            fixtureDrained = true
        }
        do {
            session.activate(recording, store: store)
            try await eventually(stage: "session.lateReload.activationRead", snapshot: { await gate.waitState }) { await gate.count == 1 }
            _ = try await store.importLyrics(data: Data("Latest fixture".utf8), recording: recording, format: .plain, replacingExisting: true)
            let second = custody.retain(Task { await session.reload() })
            try await eventually(stage: "session.lateReload.newerRead", snapshot: { await gate.waitState }) { await gate.count == 2 }
            await gate.release(1)
            await second.value
            #expect(session.document?.rawText == "Latest fixture")
            await gate.release(0)
            await Task.yield()
            #expect(session.document?.rawText == "Latest fixture" && !session.isLoading)
        } catch {
            do { try await cleanup() }
            catch { Issue.record("Lyrics fixture cleanup did not drain: \(error)") }
            throw error
        }
        try await cleanup()
    }

    @Test func aToBToARejectsOldChooserAndOldLoadCompletion() async throws {
        let root = try directory(); defer { try? FileManager.default.removeItem(at: root) }
        let store = try LyricsStore(root: root), a = recording("a"), b = recording("b"), gate = LyricsReadGate()
        _ = try await store.importLyrics(data: Data("Earlier A fixture".utf8), recording: a, format: .plain)
        _ = try await store.importLyrics(data: Data("B fixture".utf8), recording: b, format: .plain)
        let session = LyricsSession(importReader: { try await LyricsStore.readImportData(from: $0) }, documentReader: { store, recording in
            return try await gate.hold(store.document(for: recording))
        })
        session.activate(a, store: store)
        let oldChooser = session.contextID
        try await eventually { await gate.count == 1 }
        session.activate(b, store: store)
        #expect(session.document == nil)
        try await eventually { await gate.count == 2 }
        _ = try await store.importLyrics(data: Data("Latest A fixture".utf8), recording: a, format: .plain, replacingExisting: true)
        session.activate(a, store: store)
        #expect(session.contextID != oldChooser)
        try await eventually { await gate.count == 3 }
        await gate.release(2)
        try await eventually { session.document?.rawText == "Latest A fixture" }
        await gate.release(0); await gate.release(1)
        await Task.yield()
        #expect(session.document?.rawText == "Latest A fixture")
        let absentURL = root.appendingPathComponent("never-read-stale-chooser.lrc")
        #expect(!(await session.importFile(absentURL, format: .lrc, replacingExisting: true, context: oldChooser)))
        #expect(!(await session.removeLyrics(context: oldChooser)))
        #expect(session.error == nil)
        #expect(try await store.document(for: a)?.rawText == "Latest A fixture")
        #expect(try await store.document(for: b)?.rawText == "B fixture")
    }

    @Test func changingTheStoreForTheSameRecordingCreatesANewContext() async throws {
        let firstRoot = try directory(), secondRoot = try directory()
        defer { try? FileManager.default.removeItem(at: firstRoot); try? FileManager.default.removeItem(at: secondRoot) }
        let first = try LyricsStore(root: firstRoot), second = try LyricsStore(root: secondRoot), recording = recording()
        _ = try await first.importLyrics(data: Data("First store fixture".utf8), recording: recording, format: .plain)
        _ = try await second.importLyrics(data: Data("Second store fixture".utf8), recording: recording, format: .plain)
        let session = LyricsSession()
        session.activate(recording, store: first)
        try await eventually { session.document?.rawText == "First store fixture" }
        let old = session.contextID
        session.activate(recording, store: second)
        #expect(session.contextID != old && session.document == nil)
        try await eventually { session.document?.rawText == "Second store fixture" }
        session.activate(nil, store: nil)
        #expect(session.recording == nil && session.document == nil && !session.isLoading && !session.isImporting)
    }

    @Test func busyImportsSerializeAndDeactivationCancelsOwnedReadBeforeAnyCommit() async throws {
        let root = try directory()
        var fixtureDrained = false
        defer { if fixtureDrained { try? FileManager.default.removeItem(at: root) } }
        let store = try LyricsStore(root: root), recording = recording(), probe = LyricsImportProbe()
        let session = LyricsSession(importReader: { try await probe.read($0) })
        let custody = LyricsFixtureTaskCustody()
        @MainActor func cleanup() async throws {
            session.activate(nil, store: nil)
            await probe.close()
            await custody.cancelAndJoin()
            fixtureDrained = true
        }
        do {
            session.activate(recording, store: store)
            let context = session.contextID, file = root.appendingPathComponent("not-opened-after-cancel.lrc")
            let first = custody.retain(Task { await session.importFile(file, format: .lrc, context: context) })
            try await eventually(stage: "session.busyImport.readerEntry", snapshot: { await probe.waitState }) { await probe.starts == 1 }
            #expect(session.isImporting)
            #expect(!session.canImport && !session.canRemove)
            #expect(!(await session.importFile(file, format: .lrc, context: context)))
            #expect(await probe.starts == 1)
            session.activate(nil, store: nil)
            #expect(!session.isImporting && session.document == nil && session.error == nil)
            #expect(!(await first.value))
            #expect(await probe.cancellations == 1)
            #expect(try await store.document(for: recording) == nil)
        } catch {
            do { try await cleanup() }
            catch { Issue.record("Lyrics fixture cleanup did not drain: \(error)") }
            throw error
        }
        try await cleanup()
    }

    @Test func capabilitiesReflectActualIdentityStorageDocumentAndBusyState() async throws {
        let root = try directory(); defer { try? FileManager.default.removeItem(at: root) }
        let store = try LyricsStore(root: root), recording = recording(), session = LyricsSession()
        #expect(!session.isStorageAvailable && !session.canImport && !session.canRemove)
        session.activate(recording, store: nil)
        #expect(session.recording == recording && !session.isStorageAvailable && !session.canImport && !session.canRemove)
        session.activate(nil, store: store)
        #expect(session.isStorageAvailable && !session.canImport && !session.canRemove)
        session.activate(recording, store: store)
        #expect(session.isStorageAvailable && session.canImport && !session.canRemove)
        _ = try await store.importLyrics(data: Data("Actual capability fixture".utf8), recording: recording, format: .plain)
        await session.reload()
        #expect(session.canImport && session.canRemove)
        #expect(await session.removeLyrics(context: session.contextID))
        #expect(session.canImport && !session.canRemove)
        session.activate(nil, store: nil)
        #expect(!session.isStorageAvailable && !session.canImport && !session.canRemove)
    }

    @Test func callerCancellationPropagatesToImportReadAndPreservesExistingLyrics() async throws {
        let root = try directory(); defer { try? FileManager.default.removeItem(at: root) }
        let store = try LyricsStore(root: root), recording = recording(), probe = LyricsImportProbe()
        _ = try await store.importLyrics(data: Data("Retained fixture".utf8), recording: recording, format: .plain)
        let session = LyricsSession(importReader: { try await probe.read($0) })
        session.activate(recording, store: store)
        try await eventually { session.document?.rawText == "Retained fixture" }
        let context = session.contextID
        let task = Task { await session.importFile(root.appendingPathComponent("cancelled-fixture.lrc"), format: .lrc,
                                                   replacingExisting: true, context: context) }
        try await eventually { await probe.starts == 1 }
        task.cancel()
        #expect(!(await task.value))
        #expect(await probe.cancellations == 1)
        #expect(!session.isImporting && session.error == nil && session.document?.rawText == "Retained fixture")
        #expect(try await store.document(for: recording)?.rawText == "Retained fixture")
    }

    @Test func malformedImportAndCorruptReloadHaveSafeErrorsAndPreserveStoredBytes() async throws {
        let root = try directory(); defer { try? FileManager.default.removeItem(at: root) }
        let store = try LyricsStore(root: root), recording = recording()
        _ = try await store.importLyrics(data: Data("Retained fixture".utf8), recording: recording, format: .plain)
        let session = LyricsSession()
        session.activate(recording, store: store)
        try await eventually { session.document?.rawText == "Retained fixture" }
        let file = root.appendingPathComponent("do-not-display-fixture-filename.lrc")
        try Data("[00:60]Malformed fixture".utf8).write(to: file)
        #expect(!(await session.importFile(file, format: .lrc, replacingExisting: true, context: session.contextID)))
        #expect(session.document?.rawText == "Retained fixture")
        #expect(session.error?.contains(file.lastPathComponent) == false)
        #expect(try await store.document(for: recording)?.rawText == "Retained fixture")
        let stored = try await store.fileURL(for: recording), corrupt = Data("{broken-fixture".utf8)
        try corrupt.write(to: stored)
        await session.reload()
        #expect(session.document == nil && session.error == LyricsStoreError.corruptDocument.localizedDescription)
        #expect(try Data(contentsOf: stored) == corrupt)
    }

    @Test func unknownReaderErrorsAreSanitizedWithoutLosingTheCurrentContext() async throws {
        let root = try directory(); defer { try? FileManager.default.removeItem(at: root) }
        let store = try LyricsStore(root: root), recording = recording()
        let session = LyricsSession(importReader: { _ in
            throw NSError(domain: "fixture", code: 1, userInfo: [NSLocalizedDescriptionKey: "do-not-display-fixture-path"])
        })
        session.activate(recording, store: store)
        let context = session.contextID
        #expect(!(await session.importFile(root.appendingPathComponent("fixture.txt"), format: .plain, context: context)))
        #expect(session.contextID == context && session.recording == recording)
        #expect(session.error == "The lyrics operation could not be completed. Try again.")
        #expect(!session.isImporting)
    }
}

@MainActor private final class LyricsRemovalAdmissionProbe {
    private(set) var count = 0
    private(set) var idleFlags = false
    private(set) var mutationUnavailable = false
    private(set) var receiptInvalidated = false
    func record(_ session: LyricsSession) {
        count += 1
        idleFlags = !session.isLoading && !session.isImporting
        mutationUnavailable = !session.canImport && !session.canRemove
        receiptInvalidated = session.localResolution == nil
    }
}

private final class LyricsImportCancellation: Sendable {
    private let task = Mutex<Task<Bool, Never>?>(nil)
    func install(_ task: Task<Bool, Never>) { self.task.withLock { $0 = task } }
    func clear() { task.withLock { $0 = nil } }
    func cancel() { task.withLock { $0 }?.cancel() }
}
