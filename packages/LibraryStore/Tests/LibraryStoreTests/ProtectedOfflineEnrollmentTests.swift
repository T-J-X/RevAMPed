import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import RevAMPedDomain
import Synchronization
import Testing
@testable import LibraryStore
@testable import PlexKit

private final class OfflineStoreClock: Sendable {
    private let value = Mutex(Date(timeIntervalSince1970: 1_700_000_000))
    func now() -> Date { value.withLock { $0 } }
    func advance(_ seconds: TimeInterval) { value.withLock { $0 = $0.addingTimeInterval(seconds) } }
}
private final class OfflineStoreBackend: ProtectedOfflineBackend {
    struct State: Sendable {
        var keys: [ProtectedOfflineScope: ProtectedOfflineKey] = [:]
        var anchors: [ProtectedOfflineScope: ProtectedOfflineAnchor] = [:]
        var creates = 0, reads = 0, writes = 0
        var rejectWrite = false
        var throwAfterWrites: Set<Int> = []
        var throwBeforeWrites: Set<Int> = []
        var rejectReadsAfter: Int?
        var rejectPresence = false
        var beforePresence: (@Sendable () async -> Void)?
    }
    let state = Mutex(State())
    func accessKey(scope: ProtectedOfflineScope, create: Bool) async throws -> ProtectedOfflineKeyRead {
        try Task.checkCancellation()
        let beforePresence = state.withLock { $0.beforePresence }
        await beforePresence?()
        try Task.checkCancellation()
        return try state.withLock {
            $0.reads += 1
            if $0.rejectPresence { throw ProtectedOfflineError.presenceUnavailable }
            let created = $0.keys[scope] == nil
            if created {
                guard create else { throw ProtectedOfflineError.revoked }
                $0.creates += 1
                $0.keys[scope] = .init(version: 1, keyID: UUID(), deviceID: UUID(), bytes: Data(repeating: 23, count: 32))
            }
            guard let key = $0.keys[scope] else { throw ProtectedOfflineError.revoked }
            return .init(key: key, created: created)
        }
    }
    func readAnchor(scope: ProtectedOfflineScope) throws -> ProtectedOfflineAnchor? {
        try state.withLock {
            if let limit = $0.rejectReadsAfter, $0.writes >= limit { throw ProtectedOfflineError.unavailable }
            return $0.anchors[scope]
        }
    }
    func writeAnchor(_ anchor: ProtectedOfflineAnchor, scope: ProtectedOfflineScope, expectedRevision: UUID?) throws {
        try state.withLock {
            if $0.rejectWrite || $0.throwBeforeWrites.contains($0.writes + 1) { throw ProtectedOfflineError.unavailable }
            guard $0.anchors[scope]?.revision == expectedRevision else { throw ProtectedOfflineError.concurrentChange }
            $0.writes += 1; $0.anchors[scope] = anchor
            if $0.throwAfterWrites.contains($0.writes) { throw ProtectedOfflineError.unavailable }
        }
    }
    func removeSecret(scope: ProtectedOfflineScope) throws { state.withLock { $0.keys[scope] = nil } }
    func enumerateAnchors(bootstrapAccountID: String) throws -> [ProtectedOfflineAnchor] {
        state.withLock { $0.anchors.values.filter { $0.scope.principal.bootstrapAccountID == bootstrapAccountID } }
    }
}
private final class OfflineStoreCredentials: CredentialStore {
    struct State: Sendable { var data: Data?; var reads = 0 }
    let state: Mutex<State>
    init() throws {
        state = Mutex(.init(data: try JSONEncoder().encode(DeviceCredentials(clientID: "offline-store-client",
            keyID: "offline-store-key", privateKey: Data(repeating: 0, count: 32), accountID: "offline-store-bootstrap",
            accountToken: "offline-store-bootstrap-token", tokenExpiresAt: Date(timeIntervalSince1970: 1_700_086_400)))))
    }
    func read() throws -> Data? { state.withLock { $0.reads += 1; return $0.data } }
    func write(_ data: Data) throws { state.withLock { $0.data = data } }
    func remove() throws { state.withLock { $0.data = nil } }
}
private actor OfflineStoreTransport: SyntheticOriginalTransport {
    private(set) var paths: [String] = []
    func send(_ request: URLRequest, maximumBytes: Int) async throws -> HTTPResult {
        let path = try #require(request.url?.path); paths.append(path)
        let body: String
        switch path {
        case "/api/home/users": body = #"<MediaContainer size="1"><User id="71" title="Synthetic" protected="1"/></MediaContainer>"#
        case "/api/home/users/71/switch":
            try #require(request.httpBody == Data("pin=1234".utf8) && request.url?.query == nil)
            body = #"{"id":"71","authenticationToken":"offline-store-selected-token"}"#
        case "/api/v2/user": body = #"{"id":"71","title":"Synthetic"}"#
        case "/api/v2/resources":
            try #require(request.value(forHTTPHeaderField: "X-Plex-Token") == "offline-store-selected-token")
            body = #"[{"clientIdentifier":"offline-store-server","name":"Synthetic","provides":"server","accessToken":"offline-store-server-token","connections":[{"uri":"https://media.example.test:32400","local":true}]}]"#
        case "/identity": body = #"{"MediaContainer":{"machineIdentifier":"offline-store-server"}}"#
        case "/library/metadata/123":
            body = #"{"MediaContainer":{"size":1,"Metadata":[{"ratingKey":"123","librarySectionID":"7","Media":[{"Part":[{"id":"11","key":"/library/parts/11/original.bin","size":512}]}]}]}}"#
        case "/library/metadata/124":
            body = #"{"MediaContainer":{"size":1,"Metadata":[{"ratingKey":"124","librarySectionID":"7","Media":[{"Part":[{"id":"11","key":"/library/parts/11/original.bin","size":512}]}]}]}}"#
        case "/library/metadata/125":
            body = #"{"MediaContainer":{"size":1,"Metadata":[{"ratingKey":"125","librarySectionID":"7","Media":[{"id":"501","Part":[{"id":"11","key":"/library/parts/11/original.bin","size":512}]}]}]}}"#
        default: throw MusicError.invalidResponse
        }
        let data = Data(body.utf8); try #require(data.count <= maximumBytes)
        return .init(data: data, status: 200, headers: [:])
    }
}
private final class OfflineStoreWriter: Sendable {
    struct State: Sendable { var rejectGrant = false, failAfterWrite = false; var attempts: [URL] = [] }
    let state = Mutex(State())
    func write(_ data: Data, to url: URL) throws {
        let flags = state.withLock { $0.attempts.append(url); return ($0.rejectGrant, $0.failAfterWrite) }
        if url.pathExtension == "json", flags.0, !flags.1 { throw MusicError.storage("Synthetic grant writer failure") }
        try LibraryStore.writeNewProtectedFile(data, url)
        if url.pathExtension == "json", flags.0 { throw MusicError.storage("Synthetic post-write failure") }
    }
}
private actor OfflineStoreGate {
    private var entered = false, opened = false, finished = false
    private var error: (any Error)?
    private var observers: [CheckedContinuation<Void, Never>] = [], held: [CheckedContinuation<Void, Never>] = []
    func hold() async {
        entered = true; observers.forEach { $0.resume() }; observers = []
        if !opened { await withCheckedContinuation { held.append($0) } }
    }
    func wait<Result: Sendable>(_ producer: Task<Result, any Error>) async throws {
        let observation = Task {
            let result = await producer.result
            if !entered {
                finished = true; if case .failure(let failure) = result { error = failure }
                observers.forEach { $0.resume() }; observers = []
            }
        }
        if !entered && !finished { await withCheckedContinuation { observers.append($0) } }
        observation.cancel(); if !entered { throw error ?? MusicError.invalidResponse }
    }
    func open() { opened = true; held.forEach { $0.resume() }; held = [] }
}
private func withOfflineStoreHold<Result: Sendable>(_ producer: Task<Result, any Error>, gate: OfflineStoreGate,
    operation: () async throws -> Void) async throws {
    do { try await gate.wait(producer); try await operation(); await gate.open(); _ = await producer.result }
    catch { producer.cancel(); await gate.open(); _ = await producer.result; throw error }
}

private struct OfflineStoreFixture: Sendable {
    let root: URL, store: LibraryStore, client: PlexClient, transport: OfflineStoreTransport
    let credentials: OfflineStoreCredentials, backend: OfflineStoreBackend, clock: OfflineStoreClock, writer: OfflineStoreWriter
    let track: Track
    let bytes = Data((0..<512).map { UInt8($0 % 251) })
    var grantDirectory: URL { root.appendingPathComponent("ProtectedOffline", isDirectory: true) }
    var manifestURL: URL { root.appendingPathComponent("library-v1.json") }
    init() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("RevAMPed-protected-store-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        let backend = OfflineStoreBackend(); self.backend = backend
        let clock = OfflineStoreClock(); self.clock = clock
        let writer = OfflineStoreWriter(); self.writer = writer
        store = try LibraryStore(root: root, manifestWriter: { data, url in try data.write(to: url, options: .atomic) }, protectedOfflineWriter: writer.write)
        let credentials = try OfflineStoreCredentials(); self.credentials = credentials
        let transport = OfflineStoreTransport(); self.transport = transport
        let transferRoot = root; let body = bytes
        client = PlexClient(transport: transport, credentialStore: credentials, now: clock.now,
            originalTransfer: { request, _, _, _ in
                try #require(request.headers["X-Plex-Token"] == "offline-store-server-token" && request.url.query == "download=1")
                let url = transferRoot.appendingPathComponent("delivery-\(UUID()).bin")
                try body.write(to: url)
                let response = try #require(HTTPURLResponse(url: request.url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: ["Content-Length": "512"]))
                return (url, response)
            }, offlineVault: ProtectedOfflineVault(backend: backend, now: clock.now))
        track = .init(id: .init(account: "71", server: "offline-store-server", library: "7", key: "123"),
            title: "Synthetic", artist: "Synthetic", album: "Synthetic", parts: [.init(id: "11", path: "/library/parts/11/original.bin", size: 512)])
    }
    func publication(_ other: Track? = nil) async throws -> (PlexVerifiedHomeEnrollment, VerifiedPlexOriginalImport) {
        let track = other ?? self.track
        _ = try await client.homeMembers(); _ = try await client.selectHomeMember(id: "71", pin: "1234")
        let enrollment = try #require(await client.currentVerifiedHomeEnrollment())
        let publication = try await store.downloadProtectedOriginal(track: track, part: track.parts[0], enrollment: enrollment,
            client: client, retentionID: "trip", maximumBytes: 512, minimumFreeBytes: 0,
            metadataInspector: { _ in AudioQuality(codec: "pcm", sampleRate: 48_000, bitDepth: 16, channels: 2) })
        return (enrollment, publication)
    }
    func queue() async throws -> QueueSnapshot {
        let b = Track(id: .init(account: "71", server: track.id.server, library: "7", key: "124"),
            title: "Other synthetic", artist: track.artist, album: track.album, parts: track.parts)
        let entries = [QueueEntry(track: track), QueueEntry(track: track), QueueEntry(track: b)]
        let queue = QueueSnapshot(entries: entries, currentID: entries[1].id, position: 12.25)
        try await store.saveQueue(queue, account: "71"); return queue
    }
    func coldClient() throws -> (PlexClient, OfflineStoreCredentials) {
        let credentials = try OfflineStoreCredentials()
        let client = PlexClient(transport: transport, credentialStore: credentials, now: clock.now,
            offlineVault: ProtectedOfflineVault(backend: backend, now: clock.now))
        return (client, credentials)
    }
    func grants() throws -> [URL] {
        try FileManager.default.contentsOfDirectory(at: grantDirectory, includingPropertiesForKeys: nil).filter { $0.pathExtension == "json" }
    }
    func remove() { try? FileManager.default.removeItem(at: root) }
}
private extension LibraryStore {
    /// Actual actor manifest checkpoint corruption/legacy substitution, not opaque proof construction.
    func alterOfflineFixturePublication(_ id: UUID, kind: String) throws {
        guard let index = manifest.artifacts.firstIndex(where: { $0.item.artifactID == id }) else { throw LibraryStoreError.corruptFile }
        let old = manifest.artifacts[index]
        let item: OfflineTrack
        if kind == "legacyUUID" {
            item = .init(artifactID: UUID(), track: old.item.track, bytes: old.item.bytes, quality: old.item.quality,
                storedAudioQuality: old.item.storedAudioQuality, addedAt: old.item.addedAt)
        } else { item = old.item }
        var next = manifest
        next.artifacts[index] = .init(item: item, filename: old.filename, sha256: old.sha256,
            sourcePartID: kind == "part" ? "legacy-part" : old.sourcePartID, sourceSize: old.sourceSize,
            sourcePath: old.sourcePath, verifiedModificationDate: old.verifiedModificationDate,
            retentionIDs: kind == "unretained" ? [] : old.retentionIDs)
        try commit(next)
    }
}

@Suite("Store protected offline seal — actual import and pins, injected presence only")
struct ProtectedOfflineEnrollmentTests {
    @Test func genuinePublicationSealsColdUnlocksAndUsesExactlyOneExistingLease() async throws {
        let f = try OfflineStoreFixture(); defer { f.remove() }
        let queue = try await f.queue(); let input = try await f.publication()
        let before = await f.store.manifest; let saved = try Data(contentsOf: f.manifestURL)
        let local = try #require(await f.store.localURL(for: f.track.id))
        let grant = try await f.store.sealProtectedOfflineEnrollment(input.1, enrollment: input.0)
        let rawGrant = try Data(contentsOf: f.grantDirectory.appendingPathComponent(grant.uuidString + ".json"))
        let sealedManifest = try Data(contentsOf: f.manifestURL)
        #expect(sealedManifest == saved)
        #expect(await f.store.manifest.artifacts.map(\.item) == before.artifacts.map(\.item))
        let grantFiles = try f.grants()
        #expect(grantFiles.count == 1 && f.backend.state.withLock { $0.writes } == 1)
        #expect(await f.store.leases[input.1.item.artifactID] == nil)
        let released = try await f.store.releaseProtectedOriginalImport(input.1)
        #expect(released && FileManager.default.fileExists(atPath: local.path))

        let coldStore = try LibraryStore(root: f.root); let cold = try f.coldClient()
        let paths = await f.transport.paths
        let session = try await coldStore.unlockProtectedOfflineAccess(grantID: grant, client: cold.0)
        let lease = try #require(await coldStore.acquireProtectedOfflinePlaybackLease(session, artifactID: input.1.item.artifactID, client: cold.0))
        let playable = try Data(contentsOf: lease.url)
        #expect(lease.id == input.1.item.artifactID && lease.url == local && playable == f.bytes)
        #expect(await coldStore.leases[lease.id] == 1)
        #expect(await coldStore.queue(account: "71") == queue)
        #expect(await f.transport.paths == paths && cold.1.state.withLock { $0.reads } == 0)
        try await coldStore.releasePlaybackLease(lease.id)
        #expect(await coldStore.leases[lease.id] == nil)
        let grantAfter = try Data(contentsOf: f.grantDirectory.appendingPathComponent(grant.uuidString + ".json"))
        #expect(grantAfter == rawGrant)
    }

    @Test(arguments: ["writer", "postWrite", "anchor"])
    func failedNewSealPreservesOldGrantMusicAndDuplicateQueue(reason: String) async throws {
        let f = try OfflineStoreFixture(); defer { f.remove() }
        let queue = try await f.queue(); let input = try await f.publication()
        let first = try await f.store.sealProtectedOfflineEnrollment(input.1, enrollment: input.0)
        // Root's file-only probe verified the same full-URL normalization for both system aliases.
        func normalizedGrantURL(_ url: URL) -> URL {
            URL(fileURLWithPath: url.path, isDirectory: false)
                .standardizedFileURL.resolvingSymlinksInPath()
        }
        let firstURL = normalizedGrantURL(f.grantDirectory.appendingPathComponent(first.uuidString + ".json"))
        let firstBytes = try Data(contentsOf: firstURL), saved = try Data(contentsOf: f.manifestURL)
        let local = try #require(await f.store.localURL(for: f.track.id))
        f.writer.state.withLock { $0.rejectGrant = reason != "anchor"; $0.failAfterWrite = reason == "postWrite" }
        f.backend.state.withLock { $0.rejectWrite = reason == "anchor" }
        do { _ = try await f.store.sealProtectedOfflineEnrollment(input.1, enrollment: input.0); Issue.record("Rejected new seal must fail") }
        catch { #expect(error is MusicError || error is ProtectedOfflineError) }
        f.backend.state.withLock { $0.rejectWrite = false }
        let manifestBytes = try Data(contentsOf: f.manifestURL), playable = try Data(contentsOf: local)
        #expect(manifestBytes == saved && playable == f.bytes)
        let rawRemaining = try f.grants(), preserved = try Data(contentsOf: firstURL)
        let remaining = rawRemaining.map(normalizedGrantURL)
        #expect(remaining == [firstURL], "Raw grant enumeration: \(rawRemaining)")
        #expect(preserved == firstBytes)
        #expect(await f.store.queue(account: "71") == queue)
        #expect(await f.store.leases[input.1.item.artifactID] == nil)
        #expect(f.backend.state.withLock { $0.creates == 1 && $0.anchors.values.first?.grants.count == 1 })
        let coldStore = try LibraryStore(root: f.root); let cold = try f.coldClient()
        let session = try await coldStore.unlockProtectedOfflineAccess(grantID: first, client: cold.0)
        let lease = try #require(await coldStore.acquireProtectedOfflinePlaybackLease(session, artifactID: input.1.item.artifactID, client: cold.0))
        #expect(lease.url == local)
        try await coldStore.releasePlaybackLease(lease.id)
        #expect(await coldStore.queue(account: "71") == queue)
    }

    @Test(arguments: ["legacyUUID", "part", "unretained"])
    func passiveLegacyOrChangedReadyRecordCannotSealAGenuineDifferentPublication(kind: String) async throws {
        let f = try OfflineStoreFixture(); defer { f.remove() }
        let input = try await f.publication()
        try await f.store.alterOfflineFixturePublication(input.1.item.artifactID, kind: kind)
        let before = f.backend.state.withLock { $0.reads }
        await #expect(throws: ProtectedOfflineError.invalidBinding) {
            _ = try await f.store.sealProtectedOfflineEnrollment(input.1, enrollment: input.0)
        }
        #expect(f.backend.state.withLock { $0.reads == before && $0.keys.isEmpty && $0.anchors.isEmpty })
        #expect(await f.store.leases.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: f.grantDirectory.path))
    }

    @Test func foreignStoreClientAndArtifactCannotBorrowOrSealAnUnrelatedOriginal() async throws {
        let a = try OfflineStoreFixture(); defer { a.remove() }
        let b = try OfflineStoreFixture(); defer { b.remove() }
        let ai = try await a.publication(); let bi = try await b.publication()
        let ag = try await a.store.sealProtectedOfflineEnrollment(ai.1, enrollment: ai.0)
        _ = try await b.store.sealProtectedOfflineEnrollment(bi.1, enrollment: bi.0)
        await #expect(throws: ProtectedOfflineError.invalidBinding) { _ = try await b.store.sealProtectedOfflineEnrollment(ai.1, enrollment: ai.0) }
        let session = try await a.store.unlockProtectedOfflineAccess(grantID: ag, client: a.client)
        await #expect(throws: ProtectedOfflineError.invalidBinding) {
            _ = try await b.store.acquireProtectedOfflinePlaybackLease(session, artifactID: ai.1.item.artifactID, client: a.client)
        }
        await #expect(throws: ProtectedOfflineError.sessionRetired) {
            _ = try await a.store.acquireProtectedOfflinePlaybackLease(session, artifactID: ai.1.item.artifactID, client: b.client)
        }
        await #expect(throws: ProtectedOfflineError.invalidBinding) {
            _ = try await a.store.acquireProtectedOfflinePlaybackLease(session, artifactID: UUID(), client: a.client)
        }
        #expect(await a.store.leases.isEmpty)
        #expect(await b.store.leases.isEmpty)
    }

    @Test(arguments: ["lock", "revoke", "cancel"])
    func retirementInValidationToPinGapCannotPublishALease(retirement: String) async throws {
        let f = try OfflineStoreFixture(); defer { f.remove() }
        let input = try await f.publication(); let grant = try await f.store.sealProtectedOfflineEnrollment(input.1, enrollment: input.0)
        let session = try await f.store.unlockProtectedOfflineAccess(grantID: grant, client: f.client)
        let gate = OfflineStoreGate()
        let producer = Task {
            try await f.store.acquireProtectedOfflinePlaybackLease(session, artifactID: input.1.item.artifactID,
                client: f.client, beforeAcquisition: { await gate.hold() })
        }
        try await withOfflineStoreHold(producer, gate: gate) {
            if retirement == "lock" { await f.client.lockProtectedOfflineAccess() }
            else if retirement == "revoke" { try await f.store.revokeProtectedOfflineAccess(grantID: grant, client: f.client) }
            else { producer.cancel() }
        }
        do { _ = try await producer.value; Issue.record("Retired/cancelled validation cannot publish a lease") }
        catch { #expect(error as? ProtectedOfflineError == .sessionRetired) }
        #expect(await f.store.leases.isEmpty)
        #expect(await f.store.downloads(account: "71") == [input.1.item])
    }

    @Test func coldOldGrantFileRollbackAfterRevocationPreservesBytesAndQueueButDeniesAccess() async throws {
        let f = try OfflineStoreFixture(); defer { f.remove() }
        let queue = try await f.queue(); let input = try await f.publication()
        let grant = try await f.store.sealProtectedOfflineEnrollment(input.1, enrollment: input.0)
        let url = f.grantDirectory.appendingPathComponent(grant.uuidString + ".json"), local = try #require(await f.store.localURL(for: f.track.id))
        let envelope = try Data(contentsOf: url), saved = try Data(contentsOf: f.manifestURL)
        let session = try await f.store.unlockProtectedOfflineAccess(grantID: grant, client: f.client)
        try await f.store.revokeProtectedOfflineAccess(grantID: grant, client: f.client)
        try envelope.write(to: url, options: .atomic) // Rollback only Store file, retain current secure anchor.
        let beforeCold = try Data(contentsOf: f.manifestURL), playable = try Data(contentsOf: local)
        #expect(beforeCold == saved && playable == f.bytes)
        #expect(throws: ProtectedOfflineError.sessionRetired) { try session.withCurrentAccess { } }
        let coldStore = try LibraryStore(root: f.root); let cold = try f.coldClient(); let paths = await f.transport.paths
        await #expect(throws: ProtectedOfflineError.revoked) { _ = try await coldStore.unlockProtectedOfflineAccess(grantID: grant, client: cold.0) }
        #expect(await coldStore.queue(account: "71") == queue)
        #expect(await coldStore.downloads(account: "71") == [input.1.item])
        #expect(await f.transport.paths == paths && cold.1.state.withLock { $0.reads } == 0)
        #expect(await coldStore.leases.isEmpty)
    }

    @Test(arguments: ["missing", "symlink", "tamper"])
    func rejectedStoredEnvelopeKeepsStickyDownloadedOnlyIntentAndExposesNoLease(reason: String) async throws {
        let f = try OfflineStoreFixture(); defer { f.remove() }
        let input = try await f.publication(); let grant = try await f.store.sealProtectedOfflineEnrollment(input.1, enrollment: input.0)
        let url = f.grantDirectory.appendingPathComponent(grant.uuidString + ".json")
        if reason == "missing" { try FileManager.default.removeItem(at: url) }
        else if reason == "symlink" {
            let bytes = try Data(contentsOf: url); let target = f.root.appendingPathComponent("envelope-fixture.json")
            try bytes.write(to: target); try FileManager.default.removeItem(at: url)
            try FileManager.default.createSymbolicLink(at: url, withDestinationURL: target)
        } else { try Data("{\"version\":1}".utf8).write(to: url) }
        let cold = try f.coldClient(); let paths = await f.transport.paths
        do { _ = try await f.store.unlockProtectedOfflineAccess(grantID: grant, client: cold.0); Issue.record("Untrusted stored grant must deny") }
        catch { #expect(error is ProtectedOfflineError) }
        await #expect(throws: ProtectedOfflineError.downloadedOnly) { _ = try await cold.0.servers() }
        #expect(await f.transport.paths == paths && cold.1.state.withLock { $0.reads } == 0)
        #expect(await f.store.leases.isEmpty)
        #expect(await f.store.downloads(account: "71") == [input.1.item])
    }
}

private extension OfflineStoreFixture {
    struct Pair: Sendable {
        let source: ProtectedOfflineLibraryLocator
        let queue: QueueSnapshot
        let first: OfflineTrack
        let second: OfflineTrack
        let firstGrant: UUID
        let secondGrant: UUID
        let cover: Data
    }
    func pair() async throws -> Pair {
        let saved = try await queue()
        let a = try await publication()
        // Seal A first so its two occurrences expire together while B survives.
        let first = try await store.sealProtectedOfflineLibraryEnrollment(a.1, enrollment: a.0)
        #expect(try await store.releaseProtectedOriginalImport(a.1) == false)
        clock.advance(60)
        let b = try await publication(saved.entries[2].track)
        let cover = Data([0x10, 0x79, 0x13, 0x17])
        let target = try ProtectedOfflineArtworkTarget(source: first.locator, kind: .recording, key: "124")
        let second = try await store.sealProtectedOfflineLibraryEnrollment(b.1, enrollment: b.0,
            artwork: [.init(target: target, data: cover, provenance: .localSupplied)])
        #expect(second.locator == first.locator)
        #expect(try await store.releaseProtectedOriginalImport(b.1) == false)
        return .init(source: first.locator, queue: saved, first: a.1.item, second: b.1.item, firstGrant: first.grantID,
                     secondGrant: second.grantID, cover: cover)
    }
    func sidecar(_ id: UUID, _ ext: String) -> URL {
        grantDirectory.appendingPathComponent(id.uuidString + "." + ext)
    }
}

@Suite("Protected downloaded library • verified deliveries, independent local presence and scoped projections")
struct ProtectedOfflineAggregateTests {
    @Test func coldOnePresenceRealDeliveryDuplicateOccurrencesAndIndependentPlaybackReferences() async throws {
        let f = try OfflineStoreFixture(); defer { f.remove() }
        let pair = try await f.pair()
        let store = try LibraryStore(root: f.root)
        let saved = try Data(contentsOf: f.manifestURL)
        let (client, credentials) = try f.coldClient()
        let start = f.backend.state.withLock { $0.reads }
        let paths = await f.transport.paths
        let result = try await store.unlockProtectedOfflineLibraryAccess(locator: pair.source, client: client)
        let view = try result.projection.withCurrentAccess { $0 }
        #expect(view.members.count == 2)
        #expect(view.uniqueRetainedByteTotal == 1_024)
        #expect(view.queue.occurrences.map(\.id) == pair.queue.entries.map(\.id))
        #expect(view.queue.occurrences.map(\.selectedArtifactID) ==
            [pair.first.artifactID, pair.first.artifactID, pair.second.artifactID])
        #expect(view.queue.capturedCurrentOccurrenceID == pair.queue.currentID)
        #expect(view.queue.capturedPositionSeconds == 12.25)
        #expect(view.queue.restoreDisposition == .paused)
        #expect(result.projection.validUntil < result.session.maximumExpiresAt)
        let ref = try #require(view.artwork.first)
        let art = try await store.protectedOfflineArtwork(result.projection, artworkID: ref.id, client: client)
        #expect(art == pair.cover)
        let both = Set([pair.first.artifactID, pair.second.artifactID])
        try result.session.withCurrentAccess(for: both) {}
        #expect(throws: (any Error).self) { try result.session.withCurrentAccess(for: Set<UUID>()) {} }
        #expect(throws: (any Error).self) { try result.session.withCurrentAccess(for: both.union([UUID()])) {} }
        for count in 1...2 {
            let lease = try #require(await store.acquireProtectedOfflinePlaybackLease(result.session,
                artifactID: pair.first.artifactID, client: client))
            #expect(lease.id == pair.first.artifactID)
            #expect(try Data(contentsOf: lease.url) == f.bytes)
            #expect(await store.leases[lease.id] == count)
        }
        try await store.releasePlaybackLease(pair.first.artifactID)
        #expect(await store.leases[pair.first.artifactID] == 1)
        try await store.releasePlaybackLease(pair.first.artifactID)
        #expect(await store.leases.isEmpty)
        await #expect(throws: ProtectedOfflineError.downloadedOnly) { _ = try await client.servers() }
        #expect(f.backend.state.withLock { $0.reads } == start + 1)
        #expect(credentials.state.withLock { $0.reads } == 0)
        #expect(await f.transport.paths == paths)
        #expect(try Data(contentsOf: f.manifestURL) == saved)
    }
}

extension ProtectedOfflineAggregateTests {
    @Test(arguments: ["badGrant", "truncatedMedia", "movedSelection", "expired"])
    func oneBadMemberRedactsBothOccurrencesAndPositionWithoutRewritingTheUsersQueue(_ cause: String) async throws {
        let f = try OfflineStoreFixture(); defer { f.remove() }
        let pair = try await f.pair()
        let (client, _) = try f.coldClient()
        let media = try #require(await f.store.localURL(for: f.track.id))
        let grant = f.sidecar(pair.firstGrant, "json")
        let grantBytes = try Data(contentsOf: grant)
        let before = f.backend.state.withLock { $0.reads }
        switch cause {
        case "badGrant": try Data([0]).write(to: grant, options: .atomic)
        case "truncatedMedia": try f.bytes.prefix(5).write(to: media, options: .atomic)
        case "movedSelection": try await f.store.alterOfflineFixturePublication(pair.first.artifactID, kind: "part")
        default: f.clock.advance(86_340)
        }
        let result = try await f.store.unlockProtectedOfflineLibraryAccess(locator: pair.source, client: client)
        let view = try result.projection.withCurrentAccess { $0 }
        #expect(view.members.map(\.grantID) == [pair.secondGrant])
        #expect(view.uniqueRetainedByteTotal == 512)
        #expect(view.queue.occurrences.map(\.id) == pair.queue.entries.map(\.id))
        let expected: [UUID?] = [nil, nil, pair.second.artifactID]
        #expect(view.queue.occurrences.map(\.selectedArtifactID) == expected)
        #expect(view.queue.capturedCurrentOccurrenceID == nil)
        #expect(view.queue.capturedPositionSeconds == 0)
        #expect(await f.store.queue(account: "71") == pair.queue)
        try grantBytes.write(to: grant, options: .atomic)
        try f.bytes.write(to: media, options: .atomic)
        let next = try await f.store.refreshProtectedOfflineLibraryProjection(result.session, client: client)
        #expect(next.id != result.projection.id)
        #expect(try next.withCurrentAccess { $0.members.count } == 1)
        #expect(throws: (any Error).self) { try result.projection.withCurrentAccess { _ in } }
        #expect(throws: (any Error).self) { try result.session.withCurrentAccess(for: pair.first.artifactID) {} }
        #expect(f.backend.state.withLock { $0.reads } == before + 1)
        if cause == "expired" {
            f.clock.advance(60)
            #expect(throws: (any Error).self) { try next.withCurrentAccess { _ in } }
            #expect(await client.currentDownloadedOnlyLibrarySession() == nil)
        }
    }

    @Test func expiryRetiresPresentationButAllowsAPinAndNewViewOfSurvivor() async throws {
        let f = try OfflineStoreFixture(); defer { f.remove() }
        let pair = try await f.pair()
        let (client, _) = try f.coldClient()
        let unlocked = try await f.store.unlockProtectedOfflineLibraryAccess(locator: pair.source, client: client)
        f.clock.advance(86_340)
        #expect(throws: (any Error).self) { try unlocked.projection.withCurrentAccess { _ in } }
        let pin = try #require(await f.store.acquireProtectedOfflinePlaybackLease(unlocked.session,
            artifactID: pair.second.artifactID, client: client))
        try await f.store.releasePlaybackLease(pin.id)
        let surviving = try await f.store.refreshProtectedOfflineLibraryProjection(unlocked.session, client: client)
        #expect(try surviving.withCurrentAccess { $0.members.map(\.grantID) } == [pair.secondGrant])
        f.clock.advance(-1)
        #expect(throws: (any Error).self) { try surviving.withCurrentAccess { _ in } }
        f.clock.advance(1)
        #expect(throws: (any Error).self) { try surviving.withCurrentAccess { _ in } }
    }

    @Test func lostArtworkNeverRegrowsEvenWhenTheBytesAreRepaired() async throws {
        let f = try OfflineStoreFixture(); defer { f.remove() }
        let pair = try await f.pair()
        let (client, _) = try f.coldClient()
        let unlock = try await f.store.unlockProtectedOfflineLibraryAccess(locator: pair.source, client: client)
        let ref = try #require(unlock.projection.withCurrentAccess { $0.artwork.first })
        let url = f.sidecar(ref.id, "art")
        try Data([0, 1, 2, 3]).write(to: url, options: .atomic)
        let bytes = try await f.store.protectedOfflineArtwork(unlock.projection, artworkID: ref.id, client: client)
        #expect(bytes == nil)
        #expect(throws: (any Error).self) { try unlock.projection.withCurrentAccess { _ in } }
        try pair.cover.write(to: url, options: .atomic)
        let next = try await f.store.refreshProtectedOfflineLibraryProjection(unlock.session, client: client)
        let visible = try next.withCurrentAccess { $0 }
        #expect(visible.members.count == 2 && visible.artwork.isEmpty)
        let repaired = try await f.store.protectedOfflineArtwork(next, artworkID: ref.id, client: client)
        #expect(repaired == nil)
        let fresh = try await f.store.unlockProtectedOfflineLibraryAccess(locator: pair.source, client: client)
        #expect(try fresh.projection.withCurrentAccess { $0.artwork.count } == 1)
        #expect(throws: (any Error).self) { try next.withCurrentAccess { _ in } }
    }

    @Test func knownMediaFailureShrinksOnActualPlaybackEntryAndRepairsNeedNewPresence() async throws {
        let f = try OfflineStoreFixture(); defer { f.remove() }
        let pair = try await f.pair()
        let (client, _) = try f.coldClient()
        let unlock = try await f.store.unlockProtectedOfflineLibraryAccess(locator: pair.source, client: client)
        let media = try #require(await f.store.localURL(for: pair.second.id))
        try Data(repeating: 3, count: f.bytes.count).write(to: media, options: .atomic)
        await #expect(throws: (any Error).self) {
            _ = try await f.store.acquireProtectedOfflinePlaybackLease(unlock.session, artifactID: pair.second.artifactID, client: client)
        }
        #expect(await f.store.leases.isEmpty)
        #expect(throws: (any Error).self) { try unlock.projection.withCurrentAccess { _ in } }
        try f.bytes.write(to: media, options: .atomic)
        let next = try await f.store.refreshProtectedOfflineLibraryProjection(unlock.session, client: client)
        let visible = try next.withCurrentAccess { $0 }
        #expect(visible.members.map(\.grantID) == [pair.firstGrant])
        #expect(visible.artwork.isEmpty)
        #expect(visible.queue.capturedCurrentOccurrenceID == pair.queue.currentID)
    }

    @Test(arguments: ["home", "resume", "mutation", "cancel", "new-unlock"])
    func retirementDuringHeldPinDoesNotBorrowAnotherSession(_ kind: String) async throws {
        let f = try OfflineStoreFixture(); defer { f.remove() }
        let pair = try await f.pair()
        let (client, _) = try f.coldClient()
        let unlock = try await f.store.unlockProtectedOfflineLibraryAccess(locator: pair.source, client: client)
        let gate = OfflineStoreGate()
        let pin = Task { try await f.store.acquireProtectedOfflinePlaybackLease(unlock.session,
            artifactID: pair.first.artifactID, client: client, beforeAcquisition: { await gate.hold() }) }
        try await withOfflineStoreHold(pin, gate: gate) {
            switch kind {
            case "home": await client.lockProtectedOfflineAccess()
            case "resume": await client.resumeOnlineAccess()
            case "mutation": try await f.store.saveQueue(.init(entries: pair.queue.entries,
                currentID: pair.queue.entries[2].id, position: 5), account: "71")
            case "new-unlock": _ = try await f.store.unlockProtectedOfflineLibraryAccess(locator: pair.source, client: client)
            default: pin.cancel()
            }
        }
        await #expect(throws: (any Error).self) { _ = try await pin.value }
        #expect(await f.store.leases.isEmpty)
        if kind != "cancel" { #expect(throws: (any Error).self) { try unlock.projection.withCurrentAccess { _ in } } }
        if kind == "mutation" {
            let updated = try await f.store.refreshProtectedOfflineLibraryProjection(unlock.session, client: client)
            #expect(try updated.withCurrentAccess { $0.queue.capturedCurrentOccurrenceID } == pair.queue.currentID)
            #expect(await f.store.queue(account: "71").currentID == pair.queue.entries[2].id)
        }
    }
}

extension ProtectedOfflineAggregateTests {
    @Test(arguments: ["pre-write", "post-write", "reject-anchor", "commit-throw", "double-commit-throw", "unproved", "failed-recovery"])
    func reconciliationPreservesEarlierMaterialAndNeverRetriesThePositiveWrite(_ fault: String) async throws {
        let f = try OfflineStoreFixture(); defer { f.remove() }
        let queue = try await f.queue()
        let a = try await f.publication()
        let first = try await f.store.sealProtectedOfflineLibraryEnrollment(a.1, enrollment: a.0)
        let source = first.locator
        let before = try #require(f.backend.state.withLock { $0.anchors.values.first })
        let prior = try #require(before.heads.first)
        let grant = try Data(contentsOf: f.sidecar(first.grantID, "json"))
        let listing = try Data(contentsOf: f.sidecar(prior.projectionID, "listing"))
        let b = try await f.publication(queue.entries[2].track)
        let beforeSeal = try Data(contentsOf: f.manifestURL)
        f.writer.state.withLock { value in
            value.rejectGrant = fault == "pre-write" || fault == "post-write"
            value.failAfterWrite = fault == "post-write"
        }
        f.backend.state.withLock { value in
            switch fault {
            case "reject-anchor": value.rejectWrite = true
            case "commit-throw": value.throwAfterWrites = [2]
            case "double-commit-throw": value.throwAfterWrites = [2, 3]
            case "unproved": value.throwAfterWrites = [2]; value.rejectReadsAfter = 2
            case "failed-recovery": value.throwAfterWrites = [2]; value.throwBeforeWrites = [3]
            default: break
            }
        }
        do {
            _ = try await f.store.sealProtectedOfflineLibraryEnrollment(b.1, enrollment: b.0)
            Issue.record("Failed persistence/activation cannot become success")
        } catch ProtectedOfflineError.librarySealFailed(let result) {
            switch fault {
            case "unproved", "failed-recovery":
                #expect(result.disposition == .unresolved && result.compensationFailed && result.cleanup == .preserved)
                await #expect(throws: ProtectedOfflineError.downloadedOnly) { _ = try await f.client.servers() }
            case "commit-throw", "double-commit-throw":
                #expect(result.disposition == .compensatedPriorHead)
                #expect(result.compensationFailed == (fault == "double-commit-throw"))
                #expect(result.cleanup == .removed)
            default:
                #expect(result.disposition == .activationNotPublished && result.cleanup == .removed)
            }
        }
        #expect(try await f.store.releaseProtectedOriginalImport(b.1) == false)
        #expect(await f.store.leases.isEmpty)
        #expect(try Data(contentsOf: f.manifestURL) == beforeSeal)
        #expect(try Data(contentsOf: f.sidecar(first.grantID, "json")) == grant)
        #expect(try Data(contentsOf: f.sidecar(prior.projectionID, "listing")) == listing)
        #expect(await f.store.queue(account: "71") == queue)
        #expect(await f.store.downloads(account: "71").count == 2)
        let after = try #require(f.backend.state.withLock { $0.anchors.values.first })
        #expect(after.generation == before.generation)
        #expect(after.highWater >= before.highWater)
        if fault == "unproved" || fault == "failed-recovery" {
            #expect(f.backend.state.withLock { $0.writes } == 2)
            #expect(try f.grants().count == 2)
        } else {
            #expect(try f.grants().count == 1)
            #expect(after.heads == [prior])
            if fault.contains("commit-throw") {
                #expect(f.backend.state.withLock { $0.writes } == 3)
                #expect(after.grants.count == 2 && after.grants.last?.revoked == true)
            } else {
                #expect(f.backend.state.withLock { $0.writes } == 1)
            }
            let cold = try f.coldClient()
            let access = try await f.store.unlockProtectedOfflineLibraryAccess(locator: source, client: cold.0)
            #expect(try access.projection.withCurrentAccess { $0.members.map(\.grantID) } == [first.grantID])
        }
    }

    @Test func oldGrantStaysHeadlessUntilAnotherGenuineDeliveryPromotesTheSameLedger() async throws {
        let f = try OfflineStoreFixture(); defer { f.remove() }
        let queue = try await f.queue()
        let a = try await f.publication()
        let oldID = try await f.store.sealProtectedOfflineEnrollment(a.1, enrollment: a.0)
        try await f.store.releaseProtectedOriginalImport(a.1)
        let old = try #require(f.backend.state.withLock { $0.anchors.values.first })
        let source = try ProtectedOfflineLibraryLocator(principal: old.scope.principal, storeID: old.scope.storeID,
            serverMachineID: f.track.id.server, libraryID: f.track.id.library)
        let bytes = try Data(contentsOf: f.sidecar(oldID, "json"))
        let cold = try f.coldClient()
        let reads = f.backend.state.withLock { $0.reads }
        await #expect(throws: ProtectedOfflineError.unsealedListing) {
            _ = try await f.store.unlockProtectedOfflineLibraryAccess(locator: source, client: cold.0)
        }
        #expect(f.backend.state.withLock { $0.reads } == reads)
        #expect(old.version == 1 && old.heads.isEmpty)
        let b = try await f.publication(queue.entries[2].track)
        let latest = try await f.store.sealProtectedOfflineLibraryEnrollment(b.1, enrollment: b.0)
        let migrated = try #require(f.backend.state.withLock { $0.anchors.values.first })
        #expect(latest.locator == source && migrated.version == 2)
        #expect(old.generation == migrated.generation && old.keyID == migrated.keyID && old.deviceID == migrated.deviceID)
        #expect(try Data(contentsOf: f.sidecar(oldID, "json")) == bytes)
        let unlock = try await f.store.unlockProtectedOfflineLibraryAccess(locator: source, client: cold.0)
        #expect(try unlock.projection.withCurrentAccess { $0.members.count } == 2)
        let legacy = try await f.store.unlockProtectedOfflineAccess(grantID: oldID, client: cold.0)
        try legacy.withCurrentAccess {}
        #expect(throws: (any Error).self) { try unlock.projection.withCurrentAccess { _ in } }
        _ = try await f.store.unlockProtectedOfflineLibraryAccess(locator: source, client: cold.0)
        #expect(throws: (any Error).self) { try legacy.withCurrentAccess {} }
    }

    @Test(arguments: ["missing-secret", "presence", "clock", "edited", "old-frame", "symlink", "hardlink", "anchor"])
    func coldWholeListingDenialIsStickyAndCannotPromptAgainOrFetch(_ fault: String) async throws {
        let f = try OfflineStoreFixture(); defer { f.remove() }
        let pair = try await f.pair()
        let current = try #require(f.backend.state.withLock { $0.anchors.values.first?.heads.first })
        let url = f.sidecar(current.projectionID, "listing")
        let initial = try Data(contentsOf: url)
        let other = try #require(FileManager.default.contentsOfDirectory(at: f.grantDirectory, includingPropertiesForKeys: nil)
            .first { $0.pathExtension == "listing" && $0.lastPathComponent != url.lastPathComponent })
        let reads = f.backend.state.withLock { $0.reads }
        let paths = await f.transport.paths
        switch fault {
        case "missing-secret": f.backend.state.withLock { $0.keys.removeAll() }
        case "presence": f.backend.state.withLock { $0.rejectPresence = true }
        case "clock": f.clock.advance(-2)
        case "edited": try (initial + Data([32])).write(to: url, options: .atomic)
        case "old-frame": try Data(contentsOf: other).write(to: url, options: .atomic)
        case "symlink":
            let moved = url.appendingPathExtension("old")
            try FileManager.default.moveItem(at: url, to: moved)
            try FileManager.default.createSymbolicLink(at: url, withDestinationURL: moved)
        case "hardlink": try FileManager.default.linkItem(at: url, to: url.appendingPathExtension("same"))
        default: f.backend.state.withLock { $0.rejectReadsAfter = 0 }
        }
        let (client, credentials) = try f.coldClient()
        await #expect(throws: (any Error).self) {
            _ = try await f.store.unlockProtectedOfflineLibraryAccess(locator: pair.source, client: client)
        }
        #expect(await client.currentDownloadedOnlyLibrarySession() == nil)
        #expect(f.backend.state.withLock { $0.reads } <= reads + 1)
        #expect(f.backend.state.withLock { $0.creates } == 1)
        await #expect(throws: ProtectedOfflineError.downloadedOnly) { _ = try await client.servers() }
        #expect(await f.transport.paths == paths)
        #expect(credentials.state.withLock { $0.reads } == 0)
    }

    @Test(arguments: ["lock", "cancel", "mutation", "resume"])
    func presenceIsNeverAProvisionalSession(_ action: String) async throws {
        let f = try OfflineStoreFixture(); defer { f.remove() }
        let pair = try await f.pair()
        let (client, credentials) = try f.coldClient()
        let gate = OfflineStoreGate()
        f.backend.state.withLock { $0.beforePresence = { await gate.hold() } }
        let task = Task { try await f.store.unlockProtectedOfflineLibraryAccess(locator: pair.source, client: client) }
        try await withOfflineStoreHold(task, gate: gate) {
            #expect(await client.currentDownloadedOnlyLibrarySession() == nil)
            await #expect(throws: ProtectedOfflineError.downloadedOnly) { _ = try await client.servers() }
            switch action {
            case "lock": await client.lockProtectedOfflineAccess()
            case "resume": await client.resumeOnlineAccess()
            case "mutation": try await f.store.saveQueue(.init(entries: pair.queue.entries), account: "71")
            default: task.cancel()
            }
        }
        await #expect(throws: (any Error).self) { _ = try await task.value }
        #expect(await client.currentDownloadedOnlyLibrarySession() == nil)
        #expect(credentials.state.withLock { $0.reads } == 0)
    }

    @Test func aggregateSignOutRetiresBothReadersWithoutRecoveringBootstrap() async throws {
        let f = try OfflineStoreFixture(); defer { f.remove() }
        let pair = try await f.pair()
        let (client, credentials) = try f.coldClient()
        let other = try f.coldClient().0
        let first = try await f.store.unlockProtectedOfflineLibraryAccess(locator: pair.source, client: client)
        let second = try await f.store.unlockProtectedOfflineLibraryAccess(locator: pair.source, client: other)
        let before = await f.transport.paths
        try await client.signOut()
        #expect(credentials.state.withLock { $0.reads } == 0)
        #expect(await f.transport.paths == before)
        #expect(throws: (any Error).self) { try first.session.withCurrentAccess(for: pair.first.artifactID) {} }
        #expect(throws: (any Error).self) { try second.projection.withCurrentAccess { _ in } }
        #expect(f.backend.state.withLock { $0.anchors.values.allSatisfy { $0.grants.allSatisfy(\.revoked) } })
        #expect(await f.store.queue(account: "71") == pair.queue)
        #expect(await f.store.downloads(account: "71").count == 2)
    }
}

// Synthetic, process-local behaviour. A protected Store must never refresh a
// superseded view, change the saved queue or confirm an interrupted removal.
extension ProtectedOfflineAggregateTests {
    @Test(arguments: [false, true])
    func interruptedManifestSaveDistinguishesNoWriteFromLostAcknowledgement(replaced: Bool) async throws {
        let f = try OfflineStoreFixture(); defer { f.remove() }
        let pair = try await f.pair()
        let fault = Mutex(false)
        let store = try LibraryStore(root: f.root, manifestWriter: { data, url in
            let fail = fault.withLock { $0 }
            if !fail || replaced { try data.write(to: url, options: .atomic) }
            if fail { throw MusicError.storage("Interrupted test save") }
        })
        let (client, credentials) = try f.coldClient()
        let previous = await f.transport.paths
        let entry = try await store.unlockProtectedOfflineLibraryAccess(locator: pair.source, client: client)
        fault.withLock { $0 = true }
        await #expect(throws: MusicError.self) { try await store.removeRetention("trip", account: "71") }
        let saved = try JSONDecoder().decode(StoreManifest.self, from: Data(contentsOf: f.manifestURL))
        #expect(saved.artifacts.allSatisfy { $0.retentionIDs.isEmpty } == replaced)
        #expect(await store.manifestRequiresReopen == replaced)
        fault.withLock { $0 = false }
        if replaced {
            #expect(throws: (any Error).self) { try entry.projection.withCurrentAccess { _ in } }
            await #expect(throws: (any Error).self) {
                _ = try await store.refreshProtectedOfflineLibraryProjection(entry.session, client: client)
            }
            await #expect(throws: (any Error).self) {
                _ = try await store.acquireProtectedOfflinePlaybackLease(entry.session, artifactID: pair.first.artifactID, client: client)
            }
            await #expect(throws: (any Error).self) {
                _ = try await store.unlockProtectedOfflineLibraryAccess(locator: pair.source, client: client)
            }
            await #expect(throws: MusicError.self) { try await store.saveQueue(pair.queue, account: "71") }
            #expect(await store.downloads(account: "71").isEmpty)
            await #expect(throws: MusicError.self) { _ = try await store.downloadsSnapshot(account: "71") }
            await #expect(throws: MusicError.self) { _ = try await store.downloadedPlaylistSnapshots(account: "71") }
            let reopened = try LibraryStore(root: f.root)
            #expect(await reopened.downloads(account: "71").isEmpty)
            #expect(try await reopened.downloadsSnapshot(account: "71").offlineTracks.isEmpty)
            await #expect(throws: (any Error).self) {
                _ = try await reopened.unlockProtectedOfflineLibraryAccess(locator: pair.source, client: client)
            }
        } else {
            #expect(try entry.projection.withCurrentAccess { $0.members.count } == 2)
            try await store.saveQueue(pair.queue, account: "71")
            #expect(await store.downloads(account: "71").count == 2)
            #expect(try await store.downloadsSnapshot(account: "71").offlineTracks.count == 2)
        }
        #expect(await f.transport.paths == previous)
        #expect(credentials.state.withLock { $0.reads } == 0)
    }

    @Test func replacingTheListenerPermanentlyRetiresTheirOldViewAndRefresh() async throws {
        let f = try OfflineStoreFixture(); defer { f.remove() }
        let pair = try await f.pair()
        let (firstClient, _) = try f.coldClient(), (currentClient, _) = try f.coldClient()
        let old = try await f.store.unlockProtectedOfflineLibraryAccess(locator: pair.source, client: firstClient)
        let latest = try await f.store.unlockProtectedOfflineLibraryAccess(locator: pair.source, client: currentClient)
        #expect(throws: (any Error).self) { try old.projection.withCurrentAccess { _ in } }
        await #expect(throws: ProtectedOfflineError.sessionRetired) {
            _ = try await f.store.refreshProtectedOfflineLibraryProjection(old.session, client: firstClient)
        }
        await #expect(throws: ProtectedOfflineError.sessionRetired) {
            _ = try await f.store.acquireProtectedOfflinePlaybackLease(old.session, artifactID: pair.first.artifactID, client: firstClient)
        }
        #expect(try latest.projection.withCurrentAccess { $0.members.count } == 2)
        #expect(await f.store.leases.isEmpty)
    }

    @Test func changedLibraryIdentityRequiresAnotherExplicitUnlock() async throws {
        let f = try OfflineStoreFixture(); defer { f.remove() }
        let pair = try await f.pair()
        let (client, _) = try f.coldClient()
        let initial = try await f.store.unlockProtectedOfflineLibraryAccess(locator: pair.source, client: client)
        let marker = f.grantDirectory.appendingPathComponent("store-v1.id")
        let saved = try Data(contentsOf: marker)
        try Data(UUID().uuidString.utf8).write(to: marker, options: .atomic)
        await #expect(throws: ProtectedOfflineError.invalidBinding) {
            _ = try await f.store.acquireProtectedOfflinePlaybackLease(initial.session, artifactID: pair.first.artifactID, client: client)
        }
        try saved.write(to: marker, options: .atomic)
        #expect(throws: (any Error).self) { try initial.projection.withCurrentAccess { _ in } }
        await #expect(throws: (any Error).self) {
            _ = try await f.store.acquireProtectedOfflinePlaybackLease(initial.session, artifactID: pair.first.artifactID, client: client)
        }
        let fresh = try await f.store.unlockProtectedOfflineLibraryAccess(locator: pair.source, client: client)
        #expect(try fresh.projection.withCurrentAccess { $0.members.count } == 2)
        #expect(await f.store.leases.isEmpty)
    }

    @Test func repeatedUnavailableSongsExplainExpiryWithoutRewritingTheQueue() async throws {
        let f = try OfflineStoreFixture(); defer { f.remove() }
        let pair = try await f.pair()
        let (client, _) = try f.coldClient()
        let initial = try await f.store.unlockProtectedOfflineLibraryAccess(locator: pair.source, client: client)
        f.clock.advance(86_340)
        let next = try await f.store.refreshProtectedOfflineLibraryProjection(initial.session, client: client)
        let snapshot = try next.withCurrentAccess { $0 }
        #expect(snapshot.queue.occurrences.map(\.availability) == [.expired, .expired, .ready])
        #expect(snapshot.queue.occurrences.map(\.id) == pair.queue.entries.map(\.id))
        #expect(snapshot.issues.filter { $0.kind == .expired }.count == 1)
        #expect(snapshot.queue.currentOccurrenceID == nil && snapshot.queue.positionSeconds == 0)
        #expect(snapshot.members.count == 1)
        #expect(await f.store.queue(account: "71") == pair.queue)
    }

    @Test func aClockCorrectionAfterColdExpiryDoesNotBringBackAListing() async throws {
        let f = try OfflineStoreFixture(); defer { f.remove() }
        let pair = try await f.pair()
        let (client, _) = try f.coldClient()
        f.clock.advance(86_400)
        await #expect(throws: ProtectedOfflineError.noUsableMembers) {
            _ = try await f.store.unlockProtectedOfflineLibraryAccess(locator: pair.source, client: client)
        }
        f.clock.advance(-1)
        let (later, _) = try f.coldClient()
        let reopened = try LibraryStore(root: f.root)
        await #expect(throws: ProtectedOfflineError.clockRollback) {
            _ = try await reopened.unlockProtectedOfflineLibraryAccess(locator: pair.source, client: later)
        }
    }

    @Test func staleQueueAndPlaylistVersionCannotSelectSameLengthOriginal() async throws {
        let f = try OfflineStoreFixture(); defer { f.remove() }
        let id = MediaID(account: f.track.id.account, server: f.track.id.server, library: f.track.id.library, key: "125")
        let part = f.track.parts[0]
        func edition(_ version: String?) -> Track {
            Track(id: id, title: "Edition", artist: "Synthetic", album: "Fixture",
                parts: [.init(id: part.id, path: part.path, size: part.size, mediaVersionID: version)])
        }
        let tracks = [edition("501"), edition("502"), edition(nil), edition("501")]
        let entries = tracks.map { QueueEntry(track: $0, playbackPolicy: .downloadedOnly) }
        let saved = QueueSnapshot(entries: entries, currentID: entries[1].id, position: 10)
        try await f.store.saveQueue(saved, account: id.account)
        let list = MediaID(account: id.account, server: id.server, library: id.library, key: "700")
        let rows = tracks.map { DownloadedPlaylistOccurrence(track: $0) }
        try await f.store.saveDownloadedPlaylistSnapshot(collectionID: "editions", account: id.account,
            title: "Editions", origin: .plex(list), occurrences: rows)
        let input = try await f.publication(tracks[0])
        let source = try await f.store.sealProtectedOfflineLibraryEnrollment(input.1, enrollment: input.0).locator
        let (client, _) = try f.coldClient()
        let paths = await f.transport.paths
        let reopened = try LibraryStore(root: f.root)
        let access = try await reopened.unlockProtectedOfflineLibraryAccess(locator: source, client: client)
        let view = try access.projection.withCurrentAccess { $0 }
        let expected: [ProtectedOfflineLibraryAvailability] = [.ready, .ambiguousRepresentation, .ready, .ready]
        #expect(view.queue.occurrences.map(\.id) == entries.map(\.id))
        #expect(view.queue.occurrences.map(\.availability) == expected)
        #expect(view.queue.currentOccurrenceID == nil && view.queue.positionSeconds == 0)
        let collection = try #require(view.collections.first)
        #expect(collection.occurrences.map(\.id) == rows.map(\.id))
        #expect(collection.occurrences.map(\.availability) == expected)
        #expect(await reopened.queue(account: id.account) == saved)
        #expect(await f.transport.paths == paths)
    }

    @Test func staleQueueFileSizeDoesNotSelectAnotherVersion() async throws {
        let f = try OfflineStoreFixture(); defer { f.remove() }
        let part = f.track.parts[0]
        let other = Track(id: f.track.id, title: "Another edition", artist: f.track.artist, album: f.track.album,
                parts: [.init(id: part.id, path: part.path, size: 1_024)])
        let entries = [QueueEntry(track: f.track), QueueEntry(track: other)]
        let saved = QueueSnapshot(entries: entries, currentID: entries[1].id, position: 10)
        try await f.store.saveQueue(saved, account: "71")
        let input = try await f.publication()
        let source = try await f.store.sealProtectedOfflineLibraryEnrollment(input.1, enrollment: input.0).locator
        let (client, _) = try f.coldClient()
        let entry = try await f.store.unlockProtectedOfflineLibraryAccess(locator: source, client: client)
        let view = try entry.projection.withCurrentAccess { $0.queue }
        #expect(view.occurrences.map(\.id) == entries.map(\.id))
        #expect(view.occurrences.map(\.availability) == [.ready, .ambiguousRepresentation])
        #expect(view.currentOccurrenceID == nil && view.positionSeconds == 0)
        #expect(await f.store.queue(account: "71") == saved)
    }
}
