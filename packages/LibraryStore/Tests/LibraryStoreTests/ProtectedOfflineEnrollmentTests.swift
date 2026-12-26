import Foundation
import RevAMPedDomain
import Synchronization
import Testing
@testable import LibraryStore
@testable import PlexKit

private final class OfflineStoreClock: Sendable {
    private let value = Mutex(Date(timeIntervalSince1970: 1_700_000_000))
    func now() -> Date { value.withLock { $0 } }
}
private final class OfflineStoreBackend: ProtectedOfflineBackend {
    struct State: Sendable {
        var keys: [ProtectedOfflineScope: ProtectedOfflineKey] = [:]
        var anchors: [ProtectedOfflineScope: ProtectedOfflineAnchor] = [:]
        var creates = 0, reads = 0, writes = 0
        var rejectWrite = false
    }
    let state = Mutex(State())
    func accessKey(scope: ProtectedOfflineScope, create: Bool) async throws -> ProtectedOfflineKeyRead {
        try Task.checkCancellation()
        return try state.withLock {
            $0.reads += 1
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
    func readAnchor(scope: ProtectedOfflineScope) throws -> ProtectedOfflineAnchor? { state.withLock { $0.anchors[scope] } }
    func writeAnchor(_ anchor: ProtectedOfflineAnchor, scope: ProtectedOfflineScope, expectedRevision: UUID?) throws {
        try state.withLock {
            if $0.rejectWrite { throw ProtectedOfflineError.unavailable }
            guard $0.anchors[scope]?.revision == expectedRevision else { throw ProtectedOfflineError.concurrentChange }
            $0.writes += 1; $0.anchors[scope] = anchor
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
private actor OfflineStoreTransport: PlexTransport {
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
        try data.write(to: url, options: .atomic)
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
    func publication() async throws -> (PlexVerifiedHomeEnrollment, VerifiedPlexOriginalImport) {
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
