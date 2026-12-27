import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import RevAMPedDomain
import Synchronization
import Testing
@testable import LibraryStore
@testable import PlexKit

@Suite("Selected Home Original delivery into the durable Store — synthetic only")
struct VerifiedPlexDownloadImportTests {
    @Test func genuineSelectionPublishesExactOriginalAndReleasePreservesRetainedMusic() async throws {
        let f = try ImportFixture(); defer { f.remove() }
        let enrollment = try await f.select()
        let queue = try await f.saveDuplicateQueue()
        let publication = try await f.download(enrollment)
        let item = publication.item
        let manifest = await f.store.manifest
        let transfer = f.delivery.snapshot()
        let temporary = try #require(transfer.urls.first)
        let local = try #require(await f.store.localURL(for: f.track.id))

        #expect(enrollment.isProtected && enrollment.profileID == f.track.id.account)
        #expect(transfer.urls.count == 1 && transfer.downloadQueries == [true])
        #expect(transfer.selectedGrants == [true])
        #expect(await f.transport.paths == ["/api/home/users", "/api/home/users/71/switch",
            "/api/v2/user", "/api/v2/resources", "/identity", "/library/metadata/123"])
        #expect(local != temporary && local.deletingLastPathComponent() == f.mediaDirectory)
        #expect(try Data(contentsOf: local) == f.bytes)
        #expect(try Data(contentsOf: temporary) == f.bytes)
        #expect(item.bytes == 512 && item.quality == .original && item.storedAudioQuality == ImportFixture.inspectedQuality)
        #expect(manifest.artifacts.count == 1 && manifest.artifacts[0].item == item)
        #expect(manifest.artifacts[0].retentionIDs == ["trip"])
        #expect(manifest.jobs.count == 1 && manifest.jobs[0].state == .ready)
        #expect(manifest.jobs[0].completedArtifactID == item.artifactID && manifest.jobs[0].completionKind == .downloaded)
        #expect(manifest.jobs[0].bytesReceived == 512)
        let saved = try Data(contentsOf: f.manifestURL)
        let wire = String(decoding: saved, as: UTF8.self)
        #expect(!wire.contains(temporary.path) && !wire.contains(enrollment.id.uuidString))
        #expect(!wire.contains(verifiedImportSelectedGrant) && !wire.contains(verifiedImportServerGrant))

        let cold = try LibraryStore(root: f.root)
        #expect(await cold.recoveryMessages.isEmpty)
        #expect(await cold.downloads(account: f.track.id.account) == [item])
        try await expectQueue(queue, in: cold, account: f.track.id.account)
        let reopenedURL = try #require(await cold.localURL(for: f.track.id))
        let reopenedBytes = try Data(contentsOf: reopenedURL)
        #expect(reopenedURL == local && reopenedBytes == f.bytes)
        let afterCold = try Data(contentsOf: f.manifestURL)
        let savedJSON = try #require(JSONSerialization.jsonObject(with: saved) as? NSDictionary)
        let reopenedJSON = try #require(JSONSerialization.jsonObject(with: afterCold) as? NSDictionary)
        #expect(savedJSON.isEqual(reopenedJSON))
        // A second Store at the same root still is not the exact issuing Store.
        await #expect(throws: LibraryStoreError.invalidScope) {
            try await cold.releaseProtectedOriginalImport(publication)
        }
        #expect(FileManager.default.fileExists(atPath: temporary.path))
        #expect(try await f.store.releaseProtectedOriginalImport(publication))
        #expect(!FileManager.default.fileExists(atPath: temporary.path))
        #expect(!(try await f.store.releaseProtectedOriginalImport(publication)))
        #expect(try Data(contentsOf: f.manifestURL) == afterCold)
        #expect(try Data(contentsOf: local) == f.bytes)
        #expect(await f.store.downloads(account: f.track.id.account) == [item])
        try await expectQueue(queue, in: f.store, account: f.track.id.account)
    }

    @Test func rejectedAtomicPublicationKeepsOldArtifactRetentionAndDuplicateQueueAcrossReopen() async throws {
        let f = try ImportFixture(); defer { f.remove() }
        let old = try await f.seed()
        let queue = try await f.saveDuplicateQueue()
        let oldManifest = await f.store.manifest
        let oldMedia = try f.mediaContents()
        let enrollment = try await f.select()
        f.writer.rejectPublication()
        do {
            _ = try await f.download(enrollment)
            Issue.record("The rejected Ready transaction must not return a publication")
        } catch {
            guard case .storage = error as? MusicError else {
                Issue.record("Expected the actual manifest storage failure"); return
            }
        }
        let attempts = try f.writer.attempts().map { try JSONDecoder().decode(StoreManifest.self, from: $0) }
        let accepted = try f.writer.accepted().map { try JSONDecoder().decode(StoreManifest.self, from: $0) }
        let rejected = try #require(attempts.last { $0.jobs.contains { $0.state == .ready } })
        #expect(rejected.artifacts.contains { $0.item.artifactID != old.artifactID })
        #expect(rejected.jobs.last?.completedArtifactID != old.artifactID)
        #expect(!accepted.contains { $0.jobs.contains { $0.state == .ready } })
        let current = await f.store.manifest
        #expect(current.artifacts.map(\.item) == oldManifest.artifacts.map(\.item))
        #expect(current.artifacts.map(\.retentionIDs) == oldManifest.artifacts.map(\.retentionIDs))
        #expect(current.artifacts.map(\.filename) == oldManifest.artifacts.map(\.filename))
        #expect(current.artifacts.map(\.sha256) == oldManifest.artifacts.map(\.sha256))
        #expect(current.jobs.count == 1 && current.jobs[0].state == .failed)
        #expect(current.jobs[0].completedArtifactID == nil && current.jobs[0].completionKind == nil)
        #expect(f.delivery.snapshot().urls.count == 1)
        try await expectPreserved(old, queue: queue, media: oldMedia, fixture: f)
    }

    @Test(arguments: ImportHold.allCases, ImportRetirement.allCases)
    fileprivate func heldCopyOrMetadataCannotPublishAfterCancellationOrRetirement(
        hold: ImportHold, retirement: ImportRetirement
    ) async throws {
        let f = try ImportFixture(); defer { f.remove() }
        let old = try await f.seed()
        let queue = try await f.saveDuplicateQueue()
        let originalMedia = try f.mediaContents()
        let enrollment = try await f.select()
        let gate = ImportGate()
        let beforeCopy: (@Sendable () async throws -> Void)?
        if hold == .copy { beforeCopy = { await gate.hold() } }
        else { beforeCopy = nil }
        let task = Task {
            do {
                let publication = try await f.download(enrollment,
                    beforeCopy: beforeCopy,
                    inspector: { url in
                        if hold == .metadata { await gate.hold(url) }
                        return ImportFixture.inspectedQuality
                    })
                await gate.producerFinished()
                return publication
            } catch {
                await gate.producerFinished()
                throw error
            }
        }
        do {
            guard await gate.waitForEntryOrTermination() else {
                let unexpectedPublication = try await task.value
                _ = try await f.store.releaseProtectedOriginalImport(unexpectedPublication)
                Issue.record("The download completed before reaching the held boundary")
                await gate.release()
                return
            }
            #expect(await f.store.downloadJobs(account: f.track.id.account).last?.state == .verifying)
            let temporary = try #require(f.delivery.snapshot().urls.first)
            #expect(FileManager.default.fileExists(atPath: temporary.path))
            let staged = await gate.url
            if hold == .metadata {
                let managed = try #require(staged)
                let managedBytes = try Data(contentsOf: managed)
                #expect(managed != temporary && managedBytes == f.bytes)
            } else { #expect(try f.mediaContents() == originalMedia) }
            switch retirement {
            case .cancelTask: task.cancel()
            case .lockPerson: try await f.client.requireHomeProfileSelection()
            case .removeRetention: try await f.store.removeRetention("trip", account: f.track.id.account)
            }
            await gate.release()
            await #expect(throws: MusicError.cancelled) { try await task.value }
            let snapshot = try await f.store.downloadsSnapshot(account: f.track.id.account)
            #expect(snapshot.offlineTracks == [old])
            #expect(snapshot.jobs.count == 1 && snapshot.jobs[0].state == .cancelled)
            #expect(snapshot.jobs[0].completedArtifactID == nil && snapshot.jobs[0].completionKind == nil)
            if let staged { #expect(!FileManager.default.fileExists(atPath: staged.path)) }
            try await expectPreserved(old, queue: queue, media: originalMedia, fixture: f)
        } catch {
            task.cancel()
            await gate.release()
            _ = await task.result
            throw error
        }
    }

    @Test(arguments: ImportTampering.allCases)
    fileprivate func changedBytesCannotReplaceOldMusicOrPublishAReceipt(tampering: ImportTampering) async throws {
        let f = try ImportFixture(); defer { f.remove() }
        let old = try await f.seed()
        let queue = try await f.saveDuplicateQueue()
        let beforeMedia = try f.mediaContents()
        let enrollment = try await f.select()
        let inspections = ImportInspectionCount()
        var changed = f.bytes; changed[changed.count - 1] ^= 1
        let damaged = changed
        await #expect(throws: LibraryStoreError.corruptFile) {
            try await f.download(enrollment, beforeCopy: {
                if tampering == .sourceAfterReceipt {
                    let source = try #require(f.delivery.snapshot().urls.first)
                    // This is after Client hashing, before the actual Store copy.
                    try damaged.write(to: source)
                }
            }, inspector: { url in
                inspections.increment()
                if tampering == .managedDuringMetadata {
                    let date = try url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
                    let handle = try FileHandle(forWritingTo: url)
                    defer { try? handle.close() }
                    try handle.write(contentsOf: damaged)
                    if let date { try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: url.path) }
                }
                return ImportFixture.inspectedQuality
            })
        }
        #expect(inspections.value == (tampering == .sourceAfterReceipt ? 0 : 1))
        let jobs = await f.store.downloadJobs(account: f.track.id.account)
        #expect(jobs.count == 1 && jobs[0].state == .failed)
        #expect(jobs[0].completedArtifactID == nil && jobs[0].completionKind == nil)
        try await expectPreserved(old, queue: queue, media: beforeMedia, fixture: f)
    }

    @Test func rejectedInitialManifestWriteSendsNoMediaAuthorizationHTTPOrTransfer() async throws {
        let f = try ImportFixture(); defer { f.remove() }
        let old = try await f.seed()
        let queue = try await f.saveDuplicateQueue()
        let enrollment = try await f.select()
        let paths = await f.transport.paths
        let saved = try Data(contentsOf: f.manifestURL)
        let media = try f.mediaContents()
        f.writer.rejectAll()
        do {
            _ = try await f.download(enrollment)
            Issue.record("Initial storage rejection must stop admission")
        } catch {
            guard case .storage = error as? MusicError else { Issue.record("Expected storage failure"); return }
        }
        #expect(await f.transport.paths == paths && paths.count == 3)
        #expect(f.delivery.snapshot().urls.isEmpty)
        #expect(try Data(contentsOf: f.manifestURL) == saved)
        #expect(await f.store.downloadJobs(account: f.track.id.account).isEmpty)
        try await expectPreserved(old, queue: queue, media: media, fixture: f)
    }

    private func expectPreserved(_ item: OfflineTrack, queue: QueueSnapshot, media: [String: Data], fixture f: ImportFixture) async throws {
        #expect(try f.mediaContents() == media)
        try f.expectTemporaryFilesRemoved()
        let cold = try LibraryStore(root: f.root)
        #expect(await cold.recoveryMessages.isEmpty)
        for store in [f.store, cold] {
            #expect(await store.downloads(account: f.track.id.account) == [item])
            #expect(await store.manifest.artifacts[0].retentionIDs == ["old"])
            let url = try #require(await store.localURL(for: f.track.id))
            #expect(try Data(contentsOf: url) == f.bytes)
            try await expectQueue(queue, in: store, account: f.track.id.account)
        }
    }

    private func expectQueue(_ expected: QueueSnapshot, in store: LibraryStore, account: String) async throws {
        let actual = await store.queue(account: account)
        #expect(actual == expected && actual.entries.map(\.id) == expected.entries.map(\.id))
        #expect(actual.entries.map(\.track.id) == [expected.entries[0].track.id, expected.entries[0].track.id, expected.entries[2].track.id])
        #expect(actual.entries[0].id != actual.entries[1].id)
        #expect(actual.currentID == expected.entries[1].id && actual.position == 23.75)
    }
}

private enum ImportHold: Sendable, CaseIterable { case copy, metadata }
private enum ImportRetirement: Sendable, CaseIterable { case cancelTask, lockPerson, removeRetention }
private enum ImportTampering: Sendable, CaseIterable { case sourceAfterReceipt, managedDuringMetadata }
private let verifiedImportDate = Date(timeIntervalSince1970: 1_700_000_000)
private let verifiedImportPIN = "1234" // Synthetic protocol fixture, never a user PIN.
private let verifiedImportBootstrapGrant = "FIXTURE_BOOTSTRAP_CREDENTIAL"
private let verifiedImportSelectedGrant = "FIXTURE_SELECTED_CREDENTIAL"
private let verifiedImportServerGrant = "FIXTURE_SELECTED_SERVER_CREDENTIAL"

private struct ImportFixture: Sendable {
    let root: URL
    let store: LibraryStore
    let writer: ImportWriter
    let client: PlexClient
    let transport: ImportTransport
    let delivery: ImportDelivery
    let bytes = Data((0..<512).map { UInt8($0 % 251) })
    let track = Track(id: .init(account: "71", server: "fixture-server", library: "7", key: "123"),
        title: "Synthetic Original", artist: "Fixture", album: "Fixture Album", duration: 123,
        parts: [.init(id: "11", path: "/library/parts/11/original.bin", size: 512)])
    static var inspectedQuality: AudioQuality { .init(codec: "fixture", sampleRate: 48_000, bitDepth: 16, channels: 2) }
    var mediaDirectory: URL { root.appendingPathComponent("Media", isDirectory: true) }
    var manifestURL: URL { root.appendingPathComponent("library-v1.json") }

    init() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("RevAMPed-verified-Plex-import-\(UUID())", isDirectory: true)
        writer = ImportWriter()
        let writer = self.writer
        store = try LibraryStore(root: root, manifestWriter: { try writer.write($0, to: $1) })
        transport = ImportTransport()
        delivery = ImportDelivery(root: root, bytes: bytes)
        let delivery = self.delivery
        let credentials = try ImportCredentials(DeviceCredentials(clientID: "FIXTURE_CLIENT", keyID: "FIXTURE_KEY",
            privateKey: Data(repeating: 0, count: 32), accountID: "FIXTURE_BOOTSTRAP_ACCOUNT",
            accountToken: verifiedImportBootstrapGrant, tokenExpiresAt: verifiedImportDate.addingTimeInterval(86_400)))
        client = PlexClient(transport: transport, credentialStore: credentials, now: { verifiedImportDate },
            originalTransfer: { try delivery.transfer($0, $1, $2, $3) })
    }
    func remove() { try? FileManager.default.removeItem(at: root) }
    func select() async throws -> PlexVerifiedHomeEnrollment {
        _ = try await client.homeMembers()
        #expect(await client.currentVerifiedHomeEnrollment() == nil)
        _ = try await client.selectHomeMember(id: "71", pin: verifiedImportPIN)
        return try #require(await client.currentVerifiedHomeEnrollment())
    }
    func download(_ enrollment: PlexVerifiedHomeEnrollment,
        beforeCopy: (@Sendable () async throws -> Void)? = nil,
        inspector: @escaping @Sendable (URL) async throws -> AudioQuality = { _ in ImportFixture.inspectedQuality }
    ) async throws -> VerifiedPlexOriginalImport {
        try await store.downloadProtectedOriginal(track: track, part: track.parts[0], enrollment: enrollment, client: client,
            retentionID: "trip", maximumBytes: 1_024, minimumFreeBytes: 0,
            beforeCoordinatedCopy: beforeCopy, metadataInspector: inspector)
    }
    func seed() async throws -> OfflineTrack {
        let source = root.appendingPathComponent("seed.bin")
        try bytes.write(to: source)
        defer { try? FileManager.default.removeItem(at: source) }
        return try await store.importOriginalFile(source, track: track, part: track.parts[0], retentionID: "old",
            metadataInspector: { _ in Self.inspectedQuality })
    }
    func saveDuplicateQueue() async throws -> QueueSnapshot {
        let other = Track(id: .init(account: track.id.account, server: track.id.server, library: track.id.library, key: "124"),
            title: "Other", artist: "Fixture", album: "Fixture Album")
        let entries = [QueueEntry(track: track, playbackPolicy: .downloadedOnly), QueueEntry(track: track), QueueEntry(track: other)]
        let queue = QueueSnapshot(entries: entries, currentID: entries[1].id, position: 23.75)
        try await store.saveQueue(queue, account: track.id.account)
        return queue
    }
    func mediaContents() throws -> [String: Data] {
        let files = try FileManager.default.contentsOfDirectory(at: mediaDirectory, includingPropertiesForKeys: nil)
        return try Dictionary(uniqueKeysWithValues: files.map { ($0.lastPathComponent, try Data(contentsOf: $0)) })
    }
    func expectTemporaryFilesRemoved() throws {
        for url in delivery.snapshot().urls { #expect(!FileManager.default.fileExists(atPath: url.path)) }
    }
}

private final class ImportWriter: Sendable {
    private struct State: Sendable { var rejectReady = false; var rejectAll = false; var attempts: [Data] = []; var accepted: [Data] = [] }
    private let state = Mutex(State())
    func write(_ data: Data, to url: URL) throws {
        let manifest = try JSONDecoder().decode(StoreManifest.self, from: data)
        let reject = state.withLock {
            $0.attempts.append(data)
            return $0.rejectAll || ($0.rejectReady && manifest.jobs.contains { $0.state == .ready })
        }
        if reject { throw LibraryStoreError.invalidManifest }
        try data.write(to: url, options: .atomic)
        state.withLock { $0.accepted.append(data) }
    }
    func rejectPublication() { state.withLock { $0.rejectReady = true } }
    func rejectAll() { state.withLock { $0.rejectAll = true } }
    func attempts() -> [Data] { state.withLock { $0.attempts } }
    func accepted() -> [Data] { state.withLock { $0.accepted } }
}

private final class ImportCredentials: CredentialStore {
    private let data: Mutex<Data?>
    init(_ credentials: DeviceCredentials) throws { data = Mutex<Data?>(try JSONEncoder().encode(credentials)) }
    func read() throws -> Data? { data.withLock { $0 } }
    func write(_ value: Data) throws { data.withLock { $0 = value } }
    func remove() throws { data.withLock { $0 = nil } }
}

private final class ImportDelivery: Sendable {
    struct State: Sendable { var urls: [URL] = []; var downloadQueries: [Bool] = []; var selectedGrants: [Bool] = [] }
    private let state = Mutex(State())
    let root: URL
    let bytes: Data
    init(root: URL, bytes: Data) { self.root = root; self.bytes = bytes }
    func snapshot() -> State { state.withLock { $0 } }
    func transfer(_ request: AuthorizedRequest, _ wifiOnly: Bool, _ maximumBytes: Int64,
        _ progress: (@Sendable (Int64, Int64?) -> Void)?) throws -> (URL, URLResponse) {
        let components = try #require(URLComponents(url: request.url, resolvingAgainstBaseURL: false))
        let isDownload = components.queryItems == [.init(name: "download", value: "1")]
        let selectedGrant = request.headers["X-Plex-Token"] == verifiedImportServerGrant
        try #require(request.url.scheme == "https" && request.url.host == "media.example.test")
        try #require(request.url.path == "/library/parts/11/original.bin" && isDownload && selectedGrant)
        try #require(wifiOnly && maximumBytes >= Int64(bytes.count))
        let temporary = root.appendingPathComponent("delivered-\(UUID()).bin")
        try bytes.write(to: temporary)
        state.withLock { $0.urls.append(temporary); $0.downloadQueries.append(isDownload); $0.selectedGrants.append(selectedGrant) }
        let response = try #require(HTTPURLResponse(url: request.url, statusCode: 200, httpVersion: "HTTP/1.1",
            headerFields: ["Content-Length": String(bytes.count), "Content-Encoding": "identity"]))
        progress?(Int64(bytes.count), Int64(bytes.count))
        return (temporary, response)
    }
}

private actor ImportTransport: SyntheticOriginalTransport {
    private(set) var paths: [String] = []
    func send(_ request: URLRequest, maximumBytes: Int) async throws -> HTTPResult {
        let url = try #require(request.url)
        try #require(url.scheme == "https" && paths.count < 16)
        paths.append(url.path)
        let wire: String
        var status = 200
        switch url.path {
        case "/api/home/users":
            try #require(url.host == "plex.tv" && request.value(forHTTPHeaderField: "X-Plex-Token") == verifiedImportBootstrapGrant)
            wire = #"<MediaContainer size="1"><User id="71" title="Fixture person" protected="1"/></MediaContainer>"#
        case "/api/home/users/71/switch":
            try #require(url.host == "plex.tv" && request.httpMethod == "POST")
            try #require(request.httpBody == Data("pin=\(verifiedImportPIN)".utf8))
            wire = "{\"id\":\"71\",\"authenticationToken\":\"\(verifiedImportSelectedGrant)\"}"; status = 201
        case "/api/v2/user":
            try #require(url.host == "plex.tv" && request.value(forHTTPHeaderField: "X-Plex-Token") == verifiedImportSelectedGrant)
            wire = #"{"id":"71","title":"Fixture person"}"#
        case "/api/v2/resources":
            try #require(url.host == "clients.plex.tv" && request.value(forHTTPHeaderField: "X-Plex-Token") == verifiedImportSelectedGrant)
            wire = "[{\"clientIdentifier\":\"fixture-server\",\"name\":\"Fixture\",\"provides\":\"server\",\"accessToken\":\"\(verifiedImportServerGrant)\",\"connections\":[{\"uri\":\"https://media.example.test:32400\",\"local\":true}]}]"
        case "/identity":
            try #require(url.host == "media.example.test" && request.value(forHTTPHeaderField: "X-Plex-Token") == nil)
            wire = #"{"MediaContainer":{"machineIdentifier":"fixture-server"}}"#
        case "/library/metadata/123":
            try #require(url.host == "media.example.test" && request.value(forHTTPHeaderField: "X-Plex-Token") == verifiedImportServerGrant)
            wire = #"{"MediaContainer":{"size":1,"Metadata":[{"ratingKey":"123","librarySectionID":"7","Media":[{"Part":[{"id":"11","key":"/library/parts/11/original.bin","size":512}]}]}]}}"#
        default: throw PlexError.incompatibleResponse
        }
        let bytes = Data(wire.utf8)
        try #require(bytes.count <= maximumBytes)
        return HTTPResult(data: bytes, status: status, headers: [:])
    }
}

private final class ImportInspectionCount: Sendable {
    private let count = Mutex(0)
    var value: Int { count.withLock { $0 } }
    func increment() { count.withLock { $0 += 1 } }
}

private actor ImportGate {
    private var entered = false
    private var producerEnded = false
    private var released = false
    private var entryWaiters: [CheckedContinuation<Bool, Never>] = []
    private var blocked: CheckedContinuation<Void, Never>?
    private(set) var url: URL?
    func hold(_ url: URL? = nil) async {
        self.url = url; entered = true
        let waiters = entryWaiters; entryWaiters = []; waiters.forEach { $0.resume(returning: true) }
        if !released { await withCheckedContinuation { blocked = $0 } }
    }
    func waitForEntryOrTermination() async -> Bool {
        if entered { return true }
        if producerEnded { return false }
        return await withCheckedContinuation { entryWaiters.append($0) }
    }
    func producerFinished() {
        producerEnded = true
        let waiters = entryWaiters; entryWaiters = []
        waiters.forEach { $0.resume(returning: entered) }
    }
    func release() { released = true; blocked?.resume(); blocked = nil }
}
