#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import RevAMPedDomain
import Testing
@testable import LibraryStore
@testable import PlexKit

private actor DownloadTransactionGate {
    private var entered = false
    private var released = false
    private var entryWaiters: [CheckedContinuation<Void, Never>] = []
    private var blocked: CheckedContinuation<Void, Never>?
    private(set) var url: URL?

    func hold(_ url: URL? = nil) async {
        self.url = url; entered = true
        entryWaiters.forEach { $0.resume() }; entryWaiters = []
        if !released { await withCheckedContinuation { blocked = $0 } }
    }
    func wait() async {
        if !entered { await withCheckedContinuation { entryWaiters.append($0) } }
    }
    func release() { released = true; blocked?.resume(); blocked = nil }
}

private final class DownloadTransactionWriter: Sendable {
    struct State: Sendable {
        var rejectReady = false
        var rejectTerminal = false
        var rejectAll = false
        var payloads: [Data] = []
        var accepted: [Data] = []
        var onReady: (@Sendable () -> Void)?
    }
    let state = StoreStateLock(initialState: State())
    func write(_ data: Data, _ url: URL) throws {
        let manifest = try JSONDecoder().decode(StoreManifest.self, from: data)
        let ready = manifest.jobs.contains { $0.completionKind != nil }
        let terminal = manifest.jobs.contains { $0.state == .failed || $0.state == .cancelled }
        let action = state.withLock { value -> (Bool, (@Sendable () -> Void)?) in
            value.payloads.append(data)
            return (value.rejectAll || (value.rejectReady && ready) || (value.rejectTerminal && terminal), ready ? value.onReady : nil)
        }
        if action.0 { throw LibraryStoreError.invalidManifest }
        try data.write(to: url, options: .atomic)
        state.withLock { $0.accepted.append(data) }
        action.1?()
    }
}

private struct DownloadTransactionFixture: Sendable {
    let root: URL
    let store: LibraryStore
    let writer: DownloadTransactionWriter
    let track: Track
    let bytes: Data
    let transfers = StoreStateLock(initialState: 0)
    var manifestURL: URL { root.appendingPathComponent("library-v1.json") }
    var part: MediaPart { track.parts[0] }
    var request: AuthorizedRequest {
        .init(url: URL(string: "https://fixture.invalid" + part.path)!, headers: [:])
    }

    init(size: Int = 512, account: String = "person-A", knownSize: Bool = true) throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("RevAMPed-download-transaction-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        writer = DownloadTransactionWriter()
        let writer = self.writer
        store = try LibraryStore(root: root, manifestWriter: { try writer.write($0, $1) })
        bytes = Data((0..<size).map { UInt8($0 % 251) })
        track = Track(id: .init(account: account, server: "server", library: "music", key: "song"),
            title: "Fixture", artist: "Fixture", album: "Fixture", parts: [
                .init(id: "original", path: "/library/parts/fixture/original.bin", size: knownSize ? Int64(size) : nil)
            ])
    }
    func remove() { try? FileManager.default.removeItem(at: root) }
    func transfer(data: Data? = nil, status: Int = 200, encoding: String? = nil,
                  responseURL: URL? = nil, contentRange: String? = nil) -> OriginalDownloadTransfer {
        let body = data ?? bytes; let directory = root; let counter = transfers
        return { request, _, _, progress in
            counter.withLock { $0 += 1 }
            let url = directory.appendingPathComponent("transfer-\(UUID()).bin")
            try body.write(to: url)
            var headers = ["Content-Length": String(body.count)]
            if let encoding { headers["Content-Encoding"] = encoding }
            if let contentRange { headers["Content-Range"] = contentRange }
            let response = HTTPURLResponse(url: responseURL ?? request.url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)!
            progress?(Int64(body.count), Int64(body.count))
            return (url, response)
        }
    }
    func download(retention: String = "manual", transfer: OriginalDownloadTransfer? = nil,
                  maximumBytes: Int64 = 1_024,
                  inspector: @escaping @Sendable (URL) async throws -> AudioQuality = { _ in AudioQuality() }) async throws -> OfflineTrack {
        try await store.downloadOriginal(track: track, part: part, request: request, retentionID: retention,
            maximumBytes: maximumBytes, minimumFreeBytes: 0, transfer: transfer ?? self.transfer(), metadataInspector: inspector)
    }
    func seed(retention: String = "old") async throws -> OfflineTrack {
        let source = root.appendingPathComponent("source.bin"); try bytes.write(to: source)
        return try await store.importOriginalFile(source, track: track, part: part, retentionID: retention,
            metadataInspector: { _ in AudioQuality() })
    }
    func snapshot() async throws -> DownloadsSnapshot { try await store.downloadsSnapshot(account: track.id.account) }
}

@Suite("Atomic original Downloads transactions")
struct DownloadTransactionTests {
    @Test(arguments: [false, true])
    func retainedPlaybackPinsMeasuredOriginalAndRejectsChangedBytes(knownSize: Bool) async throws {
        let f = try DownloadTransactionFixture(knownSize: knownSize)
        defer { f.remove() }
        let retained = try await f.seed()
        let lease = try #require(await f.store.acquireOriginalPlaybackLease(matching: f.track))
        let pin = try #require(await f.store.acquirePlaybackLease(matching: f.track))
        let expected = SHA256.hash(data: f.bytes).map { String(format: "%02x", $0) }.joined()
        #expect(lease.id == retained.artifactID && lease.id == pin.id && lease.url == pin.url)
        #expect(lease.content.sha256 == expected && lease.content.bytes == Int64(f.bytes.count))
        #expect(await f.store.leases[lease.id] == 2)
        var changed = f.bytes
        changed[changed.startIndex] ^= 1
        try changed.write(to: lease.url, options: .atomic)
        await #expect(throws: LibraryStoreError.corruptFile) {
            _ = try await f.store.acquireOriginalPlaybackLease(matching: f.track)
        }
        #expect(await f.store.leases[lease.id] == 2)
        try await f.store.releasePlaybackLease(pin.id)
        try await f.store.releasePlaybackLease(lease.id)
        #expect(await f.store.leases.isEmpty)
    }

    @Test func explicitAlternateLeadsOnlyTheRetainedCopyAndCannotBeRelabelled() async throws {
        let f = try DownloadTransactionFixture()
        defer { f.remove() }
        let source = f.root.appendingPathComponent("alternate.bin")
        try f.bytes.write(to: source)
        func edition(_ version: String) -> MediaPart {
            .init(id: f.part.id, path: f.part.path, size: f.part.size, mediaVersionID: version)
        }
        let a = edition("300"), b = edition("301"), c = edition("302")
        var catalogue = f.track
        catalogue.parts = [a, b, c]
        let item = try await f.store.importOriginalFile(source, track: catalogue, part: c, retentionID: "alternate",
            metadataInspector: { _ in .init() })
        #expect(catalogue.parts == [a, b, c])
        #expect(item.track.parts == [c, a, b])
        #expect(item.retainedEdition?.parts.first == c)
        let restored = try LibraryStore(root: f.root)
        #expect(try await restored.acquirePlaybackLease(matching: catalogue) == nil)
        let lease = try #require(await restored.acquirePlaybackLease(matching: item.track))
        #expect(try Data(contentsOf: lease.url) == f.bytes)
        try await restored.releasePlaybackLease(lease.id)
        #expect(try await restored.receiverOriginalSelection(for: catalogue.id, part: c) != nil)
        let id = catalogue.id
        await #expect(throws: ReceiverDeliveryLeaseError.invalidSelection) {
            try await restored.receiverOriginalSelection(for: id, part: a)
        }
    }

    @Test func legacySelectionAgreesAcrossLibraryLeaseAndRetentionWithoutRewritingMetadata() async throws {
        let f = try DownloadTransactionFixture()
        defer { f.remove() }
        let prior = try await f.seed()
        let older = MediaPart(id: "earlier", path: "/library/parts/earlier/original.bin", size: f.part.size)
        var raw = f.track
        raw.parts.insert(older, at: 0)
        var preUpgrade = try JSONDecoder().decode(StoreManifest.self, from: Data(contentsOf: f.manifestURL))
        let record = try #require(preUpgrade.artifacts.first)
        let saved = OfflineTrack(artifactID: prior.artifactID, track: raw, bytes: prior.bytes,
            quality: .original, storedAudioQuality: prior.storedAudioQuality, addedAt: prior.addedAt)
        preUpgrade.artifacts[0] = ArtifactRecord(item: saved, filename: record.filename,
            sharedAssetID: record.sharedAssetID, sha256: record.sha256, sourcePartID: record.sourcePartID,
            sourceSize: record.sourceSize, sourcePath: record.sourcePath,
            verifiedModificationDate: record.verifiedModificationDate, retentionIDs: record.retentionIDs)
        try JSONEncoder().encode(preUpgrade).write(to: f.manifestURL, options: .atomic)

        let restored = try LibraryStore(root: f.root)
        let snapshot = try await restored.downloadsSnapshot(account: raw.id.account)
        let selected = try #require(snapshot.offlineTracks.first)
        #expect(selected.track.parts == [f.part, older] && selected.artifactID == prior.artifactID)
        #expect(selected.retainedEdition?.parts.first == f.part)
        #expect(try await restored.acquirePlaybackLease(matching: raw) == nil)
        let lease = try #require(await restored.acquirePlaybackLease(matching: selected.track))
        #expect(try Data(contentsOf: lease.url) == f.bytes)
        try await restored.releasePlaybackLease(lease.id)
        try await restored.retain(original: selected, retentionID: "other")
        try await restored.removeRetention("other", account: raw.id.account, matching: selected)
        let after = try JSONDecoder().decode(StoreManifest.self, from: Data(contentsOf: f.manifestURL))
        #expect(after.artifacts.first?.item.track.parts == [older, f.part])
        #expect(after.artifacts.first?.retentionIDs == record.retentionIDs)
    }

    @Test func legacyStoredTupleMustResolveUniquelyWithoutNewRequestEvidence() throws {
        let f = try DownloadTransactionFixture()
        defer { f.remove() }
        let older = MediaPart(id: "old", path: "/library/parts/old/original.bin", size: f.part.size)
        func legacy(_ parts: [MediaPart]) -> ArtifactRecord {
            var track = f.track
            track.parts = parts
            let row = OfflineTrack(artifactID: UUID(), track: track, bytes: 512, quality: .original,
                                   storedAudioQuality: .init(), addedAt: .distantPast)
            return .init(item: row, filename: "fixture.bin", sha256: String(repeating: "0", count: 64),
                         sourcePartID: f.part.id, sourceSize: f.part.size, sourcePath: f.part.path,
                         verifiedModificationDate: nil, retentionIDs: ["saved"])
        }
        let old = legacy([older, f.part])
        #expect(old.selectedOriginal?.parts == [f.part, older])
        #expect(old.item.track.parts == [older, f.part])
        #expect(legacy([older, f.part, f.part]).selectedOriginal == nil)
        #expect(legacy([older]).selectedOriginal == nil)
        #expect(legacy([f.part]).selectedOriginal?.parts == [f.part])
    }

    @Test func versionChangeRequiresFreshBytesAndKeepsThePriorLeaseUsable() async throws {
        let f = try DownloadTransactionFixture()
        defer { f.remove() }
        func edition(_ version: String) -> Track {
            var next = f.track
            next.parts = [.init(id: f.part.id, path: f.part.path, size: f.part.size, mediaVersionID: version)]
            return next
        }
        func keep(_ track: Track, bytes: Data) async throws -> OfflineTrack {
            try await f.store.downloadOriginal(track: track, part: track.parts[0], request: f.request,
                retentionID: "kept", maximumBytes: 1_024, minimumFreeBytes: 0,
                transfer: f.transfer(data: bytes), metadataInspector: { _ in AudioQuality() })
        }
        var a = edition("300")
        let b = edition("301")
        a.parts.append(b.parts[0])
        let saved = try await keep(a, bytes: f.bytes)
        await #expect(throws: ReceiverDeliveryLeaseError.invalidSelection) {
            try await f.store.receiverOriginalSelection(for: b.id, part: b.parts[0])
        }
        let repeated = try await keep(a, bytes: f.bytes)
        #expect(saved.artifactID == repeated.artifactID && f.transfers.withLock { $0 } == 1)
        let lease = try #require(await f.store.acquirePlaybackLease(matching: a))
        #expect(try await f.store.acquirePlaybackLease(matching: b) == nil)
        let changed = Data(f.bytes.reversed())
        let replacement = try await keep(b, bytes: changed)
        #expect(replacement.artifactID != saved.artifactID && f.transfers.withLock { $0 } == 2)
        #expect(try Data(contentsOf: lease.url) == f.bytes)
        #expect(try await f.store.acquirePlaybackLease(matching: a) == nil)
        let newLease = try #require(await f.store.acquirePlaybackLease(matching: b))
        #expect(try Data(contentsOf: newLease.url) == changed)
        try await f.store.releasePlaybackLease(newLease.id)
        try await f.store.releasePlaybackLease(lease.id)
        let restored = try LibraryStore(root: f.root)
        #expect(try await restored.acquirePlaybackLease(matching: a) == nil)
        let reopened = try #require(await restored.acquirePlaybackLease(matching: b))
        #expect(try Data(contentsOf: reopened.url) == changed)
        try await restored.releasePlaybackLease(reopened.id)
    }

    @Test(arguments: [nil, "", "download=0", "download=1&download=1", "download=1&quality=128", "download=1"] as [String?])
    func ordinaryPlaybackOrModifiedSelectorCannotStartProductionAcquisition(query: String?) async throws {
        let f = try DownloadTransactionFixture(); defer { f.remove() }
        let url = try originalURL(f.part, query: query)
        let read = AuthorizedRequest(url: url, headers: [:])
        let study = AuthorizedRequest(url: url, headers: [:], purpose: .syntheticOriginal,
                                      isCurrent: { true }, reject: { true })
        for request in [read, study] {
            do {
                _ = try await f.store.downloadOriginal(track: f.track, part: f.part, request: request, retentionID: "manual")
                Issue.record("An unverified or synthetic request was admitted")
            } catch {
                if query == "download=1" { #expect(error as? PlexError == .downloadEligibilityUnverified) }
                else { #expect(error as? MusicError == .unsafeURL) }
            }
        }
        #expect(try await f.snapshot().jobs.isEmpty)
        #expect(try await f.snapshot().offlineTracks.isEmpty)
    }

    @Test(arguments: ["before", "metadata", "response401", "response498"])
    func invalidationDuringDownloadNeverPublishesAnOriginal(stage: String) async throws {
        let f = try DownloadTransactionFixture(); defer { f.remove() }
        let current = StoreStateLock(initialState: stage != "before")
        let request = AuthorizedRequest(url: try originalURL(f.part, query: "download=1"), headers: [:],
            purpose: .syntheticOriginal, isCurrent: { current.withLock { $0 } },
            reject: { current.withLock { open in let wasOpen = open; open = false; return wasOpen } })
        let code = stage == "response401" ? 401 : stage == "response498" ? 498 : 200
        let acquired = f.transfer(status: code)
        do {
            _ = try await f.store.downloadOriginal(track: f.track, part: f.part, request: request, retentionID: "manual",
                maximumBytes: 1_024, minimumFreeBytes: 0, transfer: acquired,
                metadataInspector: { _ in
                    #expect(stage == "metadata")
                    current.withLock { $0 = false }
                    return AudioQuality()
                })
            Issue.record("Retired acquisition committed a ready file")
        } catch {
            #expect(error as? MusicError == (code == 200 ? .cancelled : .authenticationRequired))
        }
        #expect(!request.isCurrent)
        #expect(f.transfers.withLock { $0 } == (stage == "before" ? 0 : 1))
        let reopened = try LibraryStore(root: f.root)
        let after = try await reopened.downloadsSnapshot(account: f.track.id.account)
        #expect(after.offlineTracks.isEmpty)
        #expect(after.jobs.count == (stage == "before" ? 0 : 1))
        #expect(after.jobs.allSatisfy { $0.state == .cancelled || $0.state == .failed })
        #expect(try await reopened.localURL(for: f.track.id) == nil)
    }

    private func originalURL(_ part: MediaPart, query: String?) throws -> URL {
        var components = try #require(URLComponents(string: "https://fixture.invalid" + part.path))
        components.percentEncodedQuery = query
        return try #require(components.url)
    }

    @Test(arguments: [nil, "", "download=1", "edition=A&edition=B", "edition=A%2FB&download=1"] as [String?])
    func unchangedOriginalQueryPublishesReady(query: String?) async throws {
        let f = try DownloadTransactionFixture(); defer { f.remove() }
        let request = AuthorizedRequest(url: try originalURL(f.part, query: query), headers: [:])
        let saved = try await f.store.downloadOriginal(track: f.track, part: f.part, request: request,
            retentionID: "manual", maximumBytes: 1_024, minimumFreeBytes: 0,
            transfer: f.transfer(), metadataInspector: { _ in AudioQuality() })
        let result = try await f.snapshot()
        #expect(result.offlineTracks.map(\.artifactID) == [saved.artifactID])
        #expect(result.jobs.count == 1 && result.jobs[0].state == .ready)
        #expect(f.transfers.withLock { $0 } == 1)
    }

    @Test(arguments: ["added", "empty", "removed", "changed", "extra", "duplicate", "order", "duplicateOrder", "encoding"])
    func changedFinalQueryPreservesPreviousOriginalAndQueue(change: String) async throws {
        let f = try DownloadTransactionFixture(); defer { f.remove() }
        let old = try await f.seed()
        let lease = try #require(await f.store.acquirePlaybackLease(for: f.track.id))
        let changedPart = MediaPart(id: "replacement", path: f.part.path, size: f.part.size)
        var track = f.track; track.parts = [changedPart]
        let other = Track(id: .init(account: f.track.id.account, server: "server", library: "music", key: "other"),
            title: "Other", artist: "Fixture", album: "Fixture", parts: [f.part])
        let entries = [QueueEntry(track: f.track), QueueEntry(track: f.track), QueueEntry(track: other)]
        let queue = QueueSnapshot(entries: entries, currentID: entries[1].id, position: 23)
        try await f.store.saveQueue(queue, account: f.track.id.account)
        let queries: (String?, String?)
        switch change {
        case "added": queries = (nil, "download=1")
        case "empty": queries = (nil, "")
        case "removed": queries = ("download=1", nil)
        case "changed": queries = ("edition=A", "edition=B")
        case "extra": queries = ("edition=A", "edition=A&quality=128")
        case "duplicate": queries = ("edition=A&edition=B", "edition=A")
        case "order": queries = ("edition=A&download=1", "download=1&edition=A")
        case "duplicateOrder": queries = ("edition=A&edition=B", "edition=B&edition=A")
        default: queries = ("edition=A%2FB", "edition=A/B")
        }
        let request = AuthorizedRequest(url: try originalURL(changedPart, query: queries.0), headers: [:])
        let responseURL = try originalURL(changedPart, query: queries.1)
        let inspected = StoreStateLock(initialState: 0)
        await #expect(throws: LibraryStoreError.transferFailed) {
            try await f.store.downloadOriginal(track: track, part: changedPart, request: request,
                retentionID: "new", maximumBytes: 1_024, minimumFreeBytes: 0,
                transfer: f.transfer(responseURL: responseURL), metadataInspector: { _ in
                    inspected.withLock { $0 += 1 }; return AudioQuality()
                })
        }
        let result = try await f.snapshot()
        #expect(f.transfers.withLock { $0 } == 1 && inspected.withLock { $0 } == 0)
        #expect(result.offlineTracks.map(\.artifactID) == [old.artifactID])
        #expect(result.protectedBytes == Int64(f.bytes.count))
        #expect(result.jobs.count == 1 && result.jobs[0].state == .failed && result.jobs[0].completedArtifactID == nil)
        #expect(await f.store.queue(account: f.track.id.account) == queue)
        #expect(try Data(contentsOf: lease.url) == f.bytes)
        #expect(await f.store.manifest.artifacts[0].retentionIDs == ["old"])
        #expect(try FileManager.default.contentsOfDirectory(atPath: f.root.path).allSatisfy { !$0.hasPrefix("transfer-") })
        let reopened = try LibraryStore(root: f.root)
        let cold = try await reopened.downloadsSnapshot(account: f.track.id.account)
        #expect(cold.offlineTracks == result.offlineTracks && cold.jobs.count == 1)
        #expect(cold.jobs[0].id == result.jobs[0].id && cold.jobs[0].state == .failed)
        #expect(cold.jobs[0].track == track && cold.jobs[0].retentionID == "new")
        #expect(cold.jobs[0].completedArtifactID == nil && cold.jobs[0].completionKind == nil)
        #expect(cold.protectedBytes == Int64(f.bytes.count))
        #expect(await reopened.queue(account: f.track.id.account) == queue)
        #expect(await reopened.manifest.artifacts[0].retentionIDs == ["old"])
        let coldURL = try #require(await reopened.localURL(for: f.track.id))
        #expect(try Data(contentsOf: coldURL) == f.bytes)
        try await f.store.releasePlaybackLease(lease.id)
    }

    @Test(arguments: ["unchanged", "changed", "removed", "added", "duplicate", "order", "origin", "path"])
    func actualRedirectDelegatePreservesOriginalQuery(change: String) async throws {
        let origin = try #require(URL(string: "https://fixture.invalid/original?edition=A&edition=B&download=1"))
        let target: String
        switch change {
        case "changed": target = "https://fixture.invalid/original?edition=A&edition=C&download=1"
        case "removed": target = "https://fixture.invalid/original"
        case "added": target = origin.absoluteString + "&quality=128"
        case "duplicate": target = "https://fixture.invalid/original?edition=A&download=1"
        case "order": target = "https://fixture.invalid/original?download=1&edition=A&edition=B"
        case "origin": target = "https://other.invalid/original?edition=A&edition=B&download=1"
        case "path": target = "https://fixture.invalid/transcode?edition=A&edition=B&download=1"
        default: target = origin.absoluteString
        }
        let destination = try #require(URL(string: target))
        let delegate = PlexOriginalTransferDelegate(origin: origin, maximumBytes: 1_024, progress: nil)
        let session = URLSession(configuration: .ephemeral)
        let task = session.dataTask(with: origin)
        defer { task.cancel(); session.invalidateAndCancel() }
        let response = try #require(HTTPURLResponse(url: origin, statusCode: 302, httpVersion: "HTTP/1.1", headerFields: nil))
        let result = await delegate.urlSession(session, task: task, willPerformHTTPRedirection: response,
            newRequest: URLRequest(url: destination))
        #expect((result != nil) == (change == "unchanged"))
        if change == "unchanged" { #expect(result?.url == destination) }
        // The task is never resumed; this exercises the production policy without network I/O.
    }

    @Test func successfulTransferPublishesArtifactAndReadyJobInOneDurablePayloadAndReopens() async throws {
        let f = try DownloadTransactionFixture(); defer { f.remove() }
        let gate = DownloadTransactionGate()
        let task = Task { try await f.download(inspector: { url in await gate.hold(url); return AudioQuality() }) }
        await gate.wait()
        let pending = try await f.snapshot()
        #expect(pending.offlineTracks.isEmpty && pending.protectedBytes == 0)
        #expect(pending.jobs.count == 1 && pending.jobs[0].state == .verifying && pending.jobs[0].completedArtifactID == nil)
        await gate.release(); let item = try await task.value
        let payloads = f.writer.state.withLock { $0.accepted }
        for data in payloads {
            let manifest = try JSONDecoder().decode(StoreManifest.self, from: data)
            if manifest.artifacts.contains(where: { $0.item.artifactID == item.artifactID }) {
                #expect(manifest.jobs.contains { $0.state == .ready && $0.completedArtifactID == item.artifactID && $0.completionKind == .downloaded })
            }
        }
        let ready = try await f.snapshot()
        #expect(ready.jobs[0].state == .ready && ready.jobs[0].bytesReceived == Int64(f.bytes.count))
        #expect(ready.offlineTracks.map(\.artifactID) == [item.artifactID] && ready.protectedBytes == item.bytes)
        let reopened = try LibraryStore(root: f.root)
        let cold = try await reopened.downloadsSnapshot(account: f.track.id.account)
        #expect(cold.jobs[0].completedArtifactID == item.artifactID && cold.jobs[0].completionKind == .downloaded)
        let lease = try #require(await reopened.acquirePlaybackLease(for: f.track.id))
        #expect(try Data(contentsOf: lease.url) == f.bytes)
        try await reopened.releasePlaybackLease(lease.id)
    }

    @Test func fullHashReuseAtomicallyAddsRetentionAndZeroTransferJobWithoutInvokingAcquisition() async throws {
        let f = try DownloadTransactionFixture(); defer { f.remove() }
        let old = try await f.seed(); let before = f.writer.state.withLock { $0.accepted.count }
        let reused = try await f.download(retention: "playlist", transfer: { _, _, _, _ in
            Issue.record("A fully verified reuse must not construct a transfer"); throw LibraryStoreError.transferFailed
        }, inspector: { _ in Issue.record("Reuse must not reinspect or copy"); throw LibraryStoreError.unplayable })
        #expect(reused.artifactID == old.artifactID && f.transfers.withLock { $0 } == 0)
        let newWrites = f.writer.state.withLock { Array($0.accepted.dropFirst(before)) }
        #expect(newWrites.count == 1)
        let saved = try JSONDecoder().decode(StoreManifest.self, from: #require(newWrites.first))
        #expect(saved.artifacts[0].retentionIDs == ["old", "playlist"])
        #expect(saved.jobs.last?.completedArtifactID == old.artifactID && saved.jobs.last?.completionKind == .reused)
        #expect(saved.jobs.last?.bytesReceived == 0)
        try await f.store.removeRetention("old", account: f.track.id.account)
        #expect(try await f.snapshot().protectedBytes == old.bytes)
        try await f.store.removeRetention("playlist", account: f.track.id.account)
        let historical = try await f.snapshot()
        #expect(historical.offlineTracks.isEmpty && historical.jobs.last?.completedArtifactID == old.artifactID)
        let cold = try LibraryStore(root: f.root)
        #expect(await cold.recoveryMessages.isEmpty)
    }

    @Test(arguments: ["download", "reuse", "retain", "import", "snapshot"])
    func cancellationAtEntryMakesNoManifestOrRetentionChange(operation: String) async throws {
        let f = try DownloadTransactionFixture(); defer { f.remove() }
        if operation != "download" { _ = try await f.seed() }
        let before = try Data(contentsOf: f.manifestURL)
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            switch operation {
            case "retain": try await f.store.retain(trackID: f.track.id, retentionID: "new")
            case "import": _ = try await f.seed(retention: "new")
            case "snapshot": _ = try await f.snapshot()
            default: _ = try await f.store.downloadOriginal(track: f.track, part: f.part, request: f.request, retentionID: "new", minimumFreeBytes: 0)
            }
        }
        await #expect(throws: MusicError.cancelled) { try await task.value }
        #expect(try Data(contentsOf: f.manifestURL) == before && f.transfers.withLock { $0 } == 0)
    }

    @Test(arguments: ["transfer", "metadata", "retention", "collection"])
    func cancellationAndMembershipRetirementNeverPublishProtectedArtifactOrReady(stage: String) async throws {
        let f = try DownloadTransactionFixture(); defer { f.remove() }
        if stage == "collection" {
            try await f.store.saveDownloadCollection(.init(id: "manual", account: f.track.id.account, title: "Playlist", kind: .playlist, tracks: [f.track]))
        }
        let gate = DownloadTransactionGate(); let acquisition = f.transfer()
        let task = Task { try await f.download(transfer: { request, wifi, maximum, progress in
            if stage == "transfer" || stage == "retention" { await gate.hold() }
            return try await acquisition(request, wifi, maximum, progress)
        }, inspector: { url in
            if stage == "metadata" || stage == "collection" { await gate.hold(url) }
            return AudioQuality()
        }) }
        await gate.wait()
        if stage == "retention" { try await f.store.removeRetention("manual", account: f.track.id.account) }
        else if stage == "collection" {
            try await f.store.saveDownloadCollection(.init(id: "manual", account: f.track.id.account, title: "Playlist", kind: .playlist, tracks: []))
        } else { task.cancel() }
        await gate.release()
        await #expect(throws: MusicError.cancelled) { try await task.value }
        let state = try await f.snapshot()
        #expect(state.offlineTracks.isEmpty && state.protectedBytes == 0 && state.jobs[0].state == .cancelled)
        #expect(state.jobs[0].completedArtifactID == nil && state.jobs[0].completionKind == nil)
        if let staged = await gate.url { #expect(!FileManager.default.fileExists(atPath: staged.path)) }
    }

    @Test(arguments: ["accent", "escaped", "slash"])
    func differentEncodedPathNeverStartsAnOriginalTransfer(_ variant: String) async throws {
        let f = try DownloadTransactionFixture(); defer { f.remove() }
        let prefix = "/library/parts/7/"
        let path = variant == "accent" ? "Café.bin" : variant == "slash" ? "folder/file.bin" : "file.bin"
        let alternate = variant == "accent" ? "Cafe\u{301}.bin" : variant == "slash" ? "folder%2Ffile.bin" : "%66ile.bin"
        var selected = f.track
        let part = MediaPart(id: "7", path: prefix + path, size: f.part.size)
        selected.parts = [part]
        let url = try #require(URL(string: "https://fixture.invalid" + prefix + alternate + "?download=1"))
        let request = AuthorizedRequest(url: url, headers: [:])
        await #expect(throws: MusicError.unsafeURL) {
            try await f.store.downloadOriginal(track: selected, part: part, request: request,
                retentionID: "manual", maximumBytes: 1_024, minimumFreeBytes: 0,
                transfer: f.transfer(), metadataInspector: { _ in AudioQuality() })
        }
        #expect(f.transfers.withLock { $0 } == 0)
        let state = try await f.snapshot()
        #expect(state.jobs.isEmpty && state.offlineTracks.isEmpty)
    }

    @Test func byteDistinctProfileCannotSeeOrRemoveAnotherProfilesDownload() async throws {
        let owner = "Café", other = "Cafe\u{301}"
        let f = try DownloadTransactionFixture(account: owner); defer { f.remove() }
        let item = try await f.download()
        try await f.store.saveDownloadCollection(.init(id: "album", account: owner,
            title: "Record", kind: .album, tracks: [item.track]))
        let store = try LibraryStore(root: f.root)
        let lease = try #require(await store.acquireOriginalPlaybackLease(matching: item.track))
        let hidden = try await store.downloadsSnapshot(account: other)
        #expect(hidden.offlineTracks.isEmpty && hidden.jobs.isEmpty && hidden.collections.isEmpty)
        #expect(hidden.protectedBytes == 0 && !hidden.retains(item.artifactID, for: "manual"))
        #expect(await store.downloads(account: other).isEmpty)
        #expect(await store.downloadJobs(account: other).isEmpty)
        #expect(await store.downloadCollections(account: other).isEmpty)
        await #expect(throws: LibraryStoreError.invalidScope) {
            try await store.removeRetention("manual", account: other, matching: item)
        }
        await #expect(throws: LibraryStoreError.invalidScope) {
            try await store.saveDownloadCollection(.init(id: "album", account: other,
                title: "Mismatch", kind: .album, tracks: [item.track]))
        }
        try await store.saveDownloadCollection(.init(id: "album", account: other,
            title: "Empty", kind: .album, tracks: []))
        try await store.removeRetention("album", account: other)
        try await store.removeRetention("manual", account: other)
        let current = try await store.downloadsSnapshot(account: owner)
        #expect(current.offlineTracks == [item] && current.jobs.count == 1)
        #expect(current.collections.map(\.title) == ["Record"])
        #expect(current.retains(item.artifactID, for: "manual") && current.retains(item.artifactID, for: "album"))
        try await store.removeRetention("manual", account: owner, matching: item)
        #expect(await store.downloads(account: owner) == [item])
        try await store.removeRetention("album", account: owner)
        #expect(await store.downloads(account: owner).isEmpty)
        #expect(try Data(contentsOf: lease.url) == f.bytes)
        try await store.releasePlaybackLease(lease.id)
        #expect(!FileManager.default.fileExists(atPath: lease.url.path))
    }

    @Test func byteDistinctReceiverSourceOrVersionCannotBorrowOriginalProofOrPin() async throws {
        let f = try DownloadTransactionFixture(account: "Café"); defer { f.remove() }
        let id = f.track.id
        let other = MediaID(account: "Cafe\u{301}", server: id.server, library: id.library, key: id.key)
        func version(_ value: String) -> MediaPart {
            MediaPart(id: f.part.id, path: f.part.path, size: f.part.size, mediaVersionID: value)
        }
        let part = version("Édition"), different = version("E\u{301}dition")
        var track = f.track
        track.parts = [part]
        let source = f.root.appendingPathComponent("source.bin")
        try f.bytes.write(to: source)
        let item = try await f.store.importOriginalFile(source, track: track, part: part, retentionID: "manual",
            metadataInspector: { _ in AudioQuality() })
        let lease = try #require(await f.store.acquireOriginalPlaybackLease(matching: item.track))
        #expect(try await f.store.receiverOriginalSelection(for: other, part: part) == nil)
        await #expect(throws: ReceiverDeliveryLeaseError.invalidSelection) {
            try await f.store.receiverOriginalSelection(for: id, part: different)
        }
        await #expect(throws: ReceiverDeliveryLeaseError.invalidSelection) {
            try await f.store.acquireReceiverDeliveryLease(for: .plex(recording: id, part: different,
                expectedContent: lease.content))
        }
        #expect(await f.store.receiverDeliveryReferences.isEmpty)
        #expect(await f.store.leases[lease.id] == 1)
        let selection = try #require(await f.store.receiverOriginalSelection(for: id, part: part))
        let receipt = try #require(await f.store.acquireReceiverDeliveryLease(for: selection))
        #expect(receipt.expectedContent == lease.content)
        try await f.store.removeRetention("manual", account: id.account)
        try await f.store.releasePlaybackLease(lease.id)
        #expect(try Data(contentsOf: lease.url) == f.bytes)
        #expect(try await f.store.releaseReceiverDeliveryLease(receipt))
        #expect(!FileManager.default.fileExists(atPath: lease.url.path))
    }

    @Test(arguments: ["before", "during"])
    func byteDistinctLibraryCannotBorrowOrReplaceAnOriginal(_ timing: String) async throws {
        let f = try DownloadTransactionFixture(); defer { f.remove() }
        let account = f.track.id.account, part = f.part
        func row(_ library: String) -> Track {
            Track(id: .init(account: account, server: "s", library: library, key: "7"),
                  title: "Same", artist: "Artist", album: "Record", parts: [part])
        }
        let a = row("Café"), b = row("Cafe\u{301}")
        let file = f.root.appendingPathComponent("test.bin")
        try f.bytes.write(to: file)
        let gate = DownloadTransactionGate()
        let delayed = timing == "during" ? Task {
            try await f.store.importOriginalFile(file, track: b, part: part, retentionID: "second",
                metadataInspector: { url in await gate.hold(url); return AudioQuality() })
        } : nil
        if delayed != nil { await gate.wait() }
        let old = try await f.store.importOriginalFile(file, track: a, part: part, retentionID: "first",
            metadataInspector: { _ in AudioQuality() })
        if let delayed {
            await gate.release()
            await #expect(throws: LibraryStoreError.invalidScope) { try await delayed.value }
        }
        try await f.store.saveDownloadCollection(.init(id: "album", account: account, title: "Other", kind: .album, tracks: [b]))
        await #expect(throws: LibraryStoreError.corruptFile) {
            try await f.store.retain(trackID: b.id, retentionID: "wrong")
        }
        #expect(try await f.store.localURL(for: b.id) == nil)
        #expect(try await f.store.acquirePlaybackLease(for: b.id) == nil)
        await #expect(throws: LibraryStoreError.invalidScope) {
            try await f.store.downloadOriginal(track: b, part: part, request: f.request, retentionID: "other",
                maximumBytes: 1_024, minimumFreeBytes: 0, transfer: f.transfer(), metadataInspector: { _ in AudioQuality() })
        }
        #expect(f.transfers.withLock { $0 } == 0)
        let state = await f.store.manifest
        #expect(state.artifacts.count == 1 && state.artifacts.first?.retentionIDs == ["first"])
        #expect(state.artifacts.first?.item.artifactID == old.artifactID && state.jobs.isEmpty)
    }

    @Test(arguments: ["retain", "exact", "reuse", "publication", "new"])
    func incompatiblePlaylistCannotClaimAnOriginal(_ route: String) async throws {
        let f = try DownloadTransactionFixture(); defer { f.remove() }
        var other = f.track
        other.parts = [.init(id: "alternate", path: "/library/parts/2/alternate.bin", size: f.part.size)]
        try await f.store.saveDownloadedPlaylistSnapshot(collectionID: "trip", account: f.track.id.account,
            title: "Trip", occurrences: [.init(track: other)])
        if route == "new" {
            await #expect(throws: MusicError.cancelled) { try await f.download(retention: "trip") }
            #expect(f.transfers.withLock { $0 } == 0)
            let state = try await f.snapshot()
            #expect(state.jobs.isEmpty && state.offlineTracks.isEmpty)
            return
        }
        let old = try await f.seed()
        let prior = try Data(contentsOf: f.manifestURL)
        switch route {
        case "retain":
            await #expect(throws: MusicError.cancelled) {
                try await f.store.retain(trackID: f.track.id, retentionID: "trip")
            }
        case "exact":
            await #expect(throws: MusicError.cancelled) {
                try await f.store.retain(original: old, retentionID: "trip")
            }
        case "reuse":
            await #expect(throws: MusicError.cancelled) { try await f.download(retention: "trip") }
        default:
            await #expect(throws: MusicError.cancelled) { try await f.seed(retention: "trip") }
        }
        #expect(try Data(contentsOf: f.manifestURL) == prior)
        let state = await f.store.manifest
        #expect(state.artifacts.first?.retentionIDs == ["old"])
        #expect(state.artifacts.map(\.item.artifactID) == [old.artifactID])
        #expect(state.jobs.isEmpty && f.transfers.withLock { $0 } == 0)
    }

    @Test(arguments: ["part", "length", "same"])
    func publicationRechecksPlaylistEditionAfterInspection(_ edit: String) async throws {
        let f = try DownloadTransactionFixture(knownSize: false); defer { f.remove() }
        let account = f.track.id.account
        try await f.store.saveDownloadCollection(.init(id: "trip", account: account, title: "Trip",
            kind: .playlist, tracks: [f.track, f.track]))
        let gate = DownloadTransactionGate()
        let task = Task {
            try await f.download(retention: "trip", inspector: { url in await gate.hold(url); return AudioQuality() })
        }
        await gate.wait()
        var wanted = f.track
        wanted.parts = [.init(id: edit == "part" ? "changed" : f.part.id, path: f.part.path,
                              size: Int64(f.bytes.count + (edit == "length" ? 1 : 0)))]
        try await f.store.saveDownloadCollection(.init(id: "trip", account: account, title: "Trip",
            kind: .playlist, tracks: [wanted, wanted]))
        await gate.release()
        if edit == "same" {
            let item = try await task.value
            #expect(item.bytes == Int64(f.bytes.count))
            let snap = try #require(try await f.store.downloadedPlaylistSnapshots(account: account).first)
            #expect(snap.availableOccurrenceCount == 2)
        } else {
            await #expect(throws: MusicError.cancelled) { try await task.value }
            let state = try await f.snapshot()
            #expect(state.offlineTracks.isEmpty && state.protectedBytes == 0 && state.jobs.first?.state == .cancelled)
            #expect(state.jobs.first?.completedArtifactID == nil)
        }
        #expect(f.transfers.withLock { $0 } == 1)
        let staged = try #require(await gate.url)
        if edit == "same" {
            #expect(try await f.store.localURL(for: f.track.id) == staged)
            #expect(try Data(contentsOf: staged) == f.bytes)
        } else {
            #expect(!FileManager.default.fileExists(atPath: staged.path))
        }
    }

    @Test func replacingARecordingRecomputesOnlyCompatiblePlaylistReasons() async throws {
        let f = try DownloadTransactionFixture(); defer { f.remove() }
        let account = f.track.id.account
        let old = try await f.seed(retention: "individual")
        let held = try #require(await f.store.acquireOriginalPlaybackLease(matching: f.track, expectedArtifactID: old.artifactID))
        var next = f.track
        next.parts = [.init(id: "newer", path: f.part.path, size: f.part.size)]
        for (id, track) in [("before", f.track), ("after", next)] {
            try await f.store.saveDownloadedPlaylistSnapshot(collectionID: id, account: account,
                title: id, occurrences: [.init(track: track)])
        }
        try await f.store.saveDownloadCollection(.init(id: "album", account: account,
            title: "Record", kind: .album, tracks: [f.track]))
        let replacement = try await f.store.downloadOriginal(track: next, part: next.parts[0], request: f.request,
            retentionID: "after", maximumBytes: 1_024, minimumFreeBytes: 0,
            transfer: f.transfer(), metadataInspector: { _ in AudioQuality() })
        let manifest = await f.store.manifest
        let latest = try #require(manifest.artifacts.first { $0.item.artifactID == replacement.artifactID })
        #expect(latest.retentionIDs == ["individual", "album", "after"])
        #expect(manifest.artifacts.first { $0.item.artifactID == old.artifactID }?.retentionIDs.isEmpty == true)
        #expect(try Data(contentsOf: held.url) == f.bytes)
        try await f.store.releasePlaybackLease(held.id)
        let snapshots = try await f.store.downloadedPlaylistSnapshots(account: account)
        #expect(snapshots.first { $0.id == "before" }?.availableOccurrenceCount == 0)
        #expect(snapshots.first { $0.id == "after" }?.availableOccurrenceCount == 1)
    }

    @Test func latestQueueCollectionsAndOtherAccountSurviveHeldCompletion() async throws {
        let f = try DownloadTransactionFixture(); defer { f.remove() }
        let gate = DownloadTransactionGate()
        let task = Task { try await f.download(inspector: { url in await gate.hold(url); return AudioQuality() }) }
        await gate.wait()
        let first = QueueEntry(track: f.track); let second = QueueEntry(track: f.track, playbackPolicy: .downloadedOnly)
        let queue = QueueSnapshot(entries: [first, second], currentID: second.id, position: 13)
        try await f.store.saveQueue(queue, account: f.track.id.account)
        try await f.store.saveDownloadCollection(.init(id: "playlist", account: f.track.id.account, title: "Repeated", kind: .playlist, tracks: [f.track, f.track]))
        let foreign = DownloadCollection(id: "playlist", account: "person-B", title: "Other", kind: .playlist, tracks: [])
        try await f.store.saveDownloadCollection(foreign)
        let scope = PlaylistMutationScope(account: f.track.id.account, server: f.track.id.server, target: .playlist("remote"))
        let remote = PlaylistServerSnapshot(scope: scope, title: "Remote", entries: [
            .init(id: "first", track: f.track), .init(id: "second", track: f.track)
        ], evidence: .stableComplete)
        try await f.store.installPlaylistMutationSnapshot(remote)
        let mutation = try await f.store.enqueuePlaylistMutation(scope, intent: .rename("Pending edit"))
        let projection = await f.store.playlistMutationDocument(scope)
        let bookmark = ListeningBookmark(trackID: f.track.id, sourcePartID: f.part.id, title: "Passage", position: 0.3)
        try await f.store.saveBookmark(bookmark, account: f.track.id.account)
        await gate.release(); let item = try await task.value
        #expect(await f.store.playlistMutationDocument(scope) == projection)
        #expect(await f.store.remotePlaylistJournal(account: scope.account, server: scope.server) == [mutation])
        #expect(await f.store.bookmarks(account: f.track.id.account) == [bookmark])
        let result = try await f.snapshot()
        #expect(await f.store.queue(account: f.track.id.account) == queue)
        #expect(result.collections[0].tracks == [f.track, f.track] && result.protectedBytes == item.bytes)
        let other = try await f.store.downloadsSnapshot(account: "person-B")
        #expect(other.offlineTracks.isEmpty && other.jobs.isEmpty && other.collections.count == 1 && other.protectedBytes == 0)
        let saved = try JSONDecoder().decode(StoreManifest.self, from: Data(contentsOf: f.manifestURL))
        #expect(saved.artifacts[0].retentionIDs == ["manual", "playlist"])
        await #expect(throws: LibraryStoreError.invalidScope) { try await f.store.downloadsSnapshot(account: "") }
    }

    @Test func finalCommitFailureCannotLeakArtifactOrReadyAndSameStoreExplicitRetryRecovers() async throws {
        let f = try DownloadTransactionFixture(); defer { f.remove() }
        let old = try await f.seed(); let lease = try #require(await f.store.acquirePlaybackLease(for: f.track.id))
        // Force replacement by corrupting source evidence, while preserving the leased old bytes.
        let changedPart = MediaPart(id: "new-edition", path: f.part.path, size: f.part.size)
        let track = Track(id: f.track.id, title: f.track.title, artist: f.track.artist, album: f.track.album, parts: [changedPart])
        f.writer.state.withLock { $0.rejectReady = true; $0.rejectTerminal = true }
        do {
            _ = try await f.store.downloadOriginal(track: track, part: changedPart, request: f.request, retentionID: "manual",
                maximumBytes: 1_024, minimumFreeBytes: 0, transfer: f.transfer(), metadataInspector: { _ in AudioQuality() })
            Issue.record("Final and terminal writer failures must surface storage failure")
        } catch { guard case .storage = error as? MusicError else { Issue.record("Expected safe storage error"); return } }
        let interrupted = try await f.snapshot()
        #expect(interrupted.offlineTracks.map(\.artifactID) == [old.artifactID])
        #expect(interrupted.jobs.count == 1 && interrupted.jobs[0].state == .verifying && interrupted.jobs[0].completedArtifactID == nil)
        #expect(try Data(contentsOf: lease.url) == f.bytes)
        // Retrying while the writer is still broken cannot dispatch or mutate saved state.
        f.writer.state.withLock { $0.rejectAll = true }
        let saved = try Data(contentsOf: f.manifestURL); let transfers = f.transfers.withLock { $0 }
        do {
            _ = try await f.store.downloadOriginal(track: track, part: changedPart, request: f.request, retentionID: "manual",
                maximumBytes: 1_024, minimumFreeBytes: 0, transfer: f.transfer(), metadataInspector: { _ in AudioQuality() })
            Issue.record("A rejected retry cannot dispatch")
        } catch { guard case .storage = error as? MusicError else { Issue.record("Expected safe storage error"); return } }
        #expect(try Data(contentsOf: f.manifestURL) == saved && f.transfers.withLock { $0 } == transfers)
        f.writer.state.withLock { $0.rejectAll = false; $0.rejectReady = false; $0.rejectTerminal = false }
        let repaired = try await f.store.downloadOriginal(track: track, part: changedPart, request: f.request, retentionID: "manual",
            maximumBytes: 1_024, minimumFreeBytes: 0, transfer: f.transfer(), metadataInspector: { _ in AudioQuality() })
        let result = try await f.snapshot()
        #expect(result.jobs.map(\.state) == [.failed, .ready] && result.jobs[1].completedArtifactID == repaired.artifactID)
        #expect(repaired.artifactID != old.artifactID && FileManager.default.fileExists(atPath: lease.url.path))
        try await f.store.releasePlaybackLease(lease.id)
        #expect(!FileManager.default.fileExists(atPath: lease.url.path))
    }

    @Test func simultaneousRequestCannotDispatchOrReuseWhileAnActualWorkerOwnsTheTrack() async throws {
        let f = try DownloadTransactionFixture(); defer { f.remove() }
        let gate = DownloadTransactionGate(); let acquisition = f.transfer()
        let task = Task { try await f.download(transfer: { request, wifi, maximum, progress in
            await gate.hold(); return try await acquisition(request, wifi, maximum, progress)
        }) }
        await gate.wait(); let saved = try Data(contentsOf: f.manifestURL)
        await #expect(throws: LibraryStoreError.downloadInProgress) { try await f.download(retention: "another") }
        #expect(try Data(contentsOf: f.manifestURL) == saved && f.transfers.withLock { $0 } == 0)
        await gate.release(); let item = try await task.value
        #expect(f.transfers.withLock { $0 } == 1)
        #expect(try await f.snapshot().jobs.count == 1)
        #expect(try await f.snapshot().jobs[0].completedArtifactID == item.artifactID)
    }

    @Test func rejectedReuseCommitPreservesRetentionAndCreatesNoJobOrTransfer() async throws {
        let f = try DownloadTransactionFixture(); defer { f.remove() }; _ = try await f.seed()
        let saved = try Data(contentsOf: f.manifestURL)
        f.writer.state.withLock { $0.rejectReady = true }
        do { _ = try await f.download(retention: "new"); Issue.record("Reuse commit must fail") }
        catch { guard case .storage = error as? MusicError else { Issue.record("Expected storage error"); return } }
        #expect(try Data(contentsOf: f.manifestURL) == saved && f.transfers.withLock { $0 } == 0)
        #expect(try await f.snapshot().jobs.isEmpty)
    }

    @Test func lateCancellationInsideWinningWriterDoesNotRelabelOrRollBackReady() async throws {
        let f = try DownloadTransactionFixture(); defer { f.remove() }
        let taskCell = StoreStateLock<Task<OfflineTrack, any Error>?>(initialState: nil)
        let gate = DownloadTransactionGate()
        f.writer.state.withLock { $0.onReady = { taskCell.withLock { $0?.cancel() } } }
        let task = Task { try await f.download(inspector: { url in await gate.hold(url); return AudioQuality() }) }
        taskCell.withLock { $0 = task }; await gate.wait(); await gate.release()
        let item = try await task.value; let state = try await f.snapshot()
        #expect(task.isCancelled && state.jobs[0].state == .ready && state.jobs[0].completedArtifactID == item.artifactID)
        #expect(state.offlineTracks[0].artifactID == item.artifactID)
    }

    @Test func sameSizePreservedDateCorruptionCannotReuseAndFreshTransferRepairsFullVerifiedLease() async throws {
        let f = try DownloadTransactionFixture(); defer { f.remove() }; let old = try await f.seed()
        let lease = try #require(await f.store.acquirePlaybackLease(for: f.track.id))
        var before = stat(); #expect(lstat(lease.url.path, &before) == 0)
        var damaged = f.bytes; damaged[damaged.count - 1] ^= 1
        let handle = try FileHandle(forWritingTo: lease.url); try handle.write(contentsOf: damaged)
        #if canImport(Darwin)
        let dates = [before.st_atimespec, before.st_mtimespec]
        #else
        let dates = [before.st_atim, before.st_mtim]
        #endif
        #expect(dates.withUnsafeBufferPointer { futimens(handle.fileDescriptor, $0.baseAddress) } == 0)
        try handle.close()
        var after = stat(); #expect(lstat(lease.url.path, &after) == 0)
        #if canImport(Darwin)
        #expect(before.st_mtimespec.tv_sec == after.st_mtimespec.tv_sec && before.st_mtimespec.tv_nsec == after.st_mtimespec.tv_nsec)
        #else
        #expect(before.st_mtim.tv_sec == after.st_mtim.tv_sec && before.st_mtim.tv_nsec == after.st_mtim.tv_nsec)
        #endif
        let repaired = try await f.download()
        #expect(f.transfers.withLock { $0 } == 1 && repaired.artifactID != old.artifactID)
        let verified = try #require(await f.store.acquirePlaybackLease(for: f.track.id))
        #expect(try Data(contentsOf: verified.url) == f.bytes)
        let again = try await f.download(retention: "second")
        #expect(again.artifactID == repaired.artifactID && f.transfers.withLock { $0 } == 1)
        try await f.store.releasePlaybackLease(lease.id); try await f.store.releasePlaybackLease(verified.id)
    }

    @Test(arguments: ["size", "limit", "range", "encoding", "origin", "path", "401", "403", "transport", "typedCancel", "cancelError", "cancelLimit"])
    func failedTransferValidationNeverPublishesReadyOrProtectedBytes(failure: String) async throws {
        let f = try DownloadTransactionFixture(knownSize: failure != "limit"); defer { f.remove() }
        var acquisition = f.transfer(); var maximum: Int64 = 1_024
        var expected: (any Error) = LibraryStoreError.transferFailed
        switch failure {
        case "size": acquisition = f.transfer(data: Data([1])); expected = LibraryStoreError.sizeMismatch
        case "limit": maximum = 100; expected = LibraryStoreError.transferTooLarge
        case "range": acquisition = f.transfer(contentRange: "bytes 0-511/512")
        case "encoding": acquisition = f.transfer(encoding: "gzip")
        case "origin": acquisition = f.transfer(responseURL: URL(string: "https://other.invalid" + f.part.path)!)
        case "path": acquisition = f.transfer(responseURL: URL(string: "https://fixture.invalid/transcode")!)
        case "401": acquisition = f.transfer(status: 401); expected = MusicError.authenticationRequired
        case "403": acquisition = f.transfer(status: 403); expected = MusicError.forbidden
        case "transport": acquisition = { _, _, _, _ in throw URLError(.cannotConnectToHost) }
        case "typedCancel": acquisition = { _, _, _, _ in throw MusicError.cancelled }; expected = MusicError.cancelled
        case "cancelError": acquisition = { _, _, _, _ in withUnsafeCurrentTask { $0?.cancel() }; throw URLError(.cannotConnectToHost) }; expected = MusicError.cancelled
        case "cancelLimit": acquisition = { _, _, _, _ in withUnsafeCurrentTask { $0?.cancel() }; throw LibraryStoreError.transferTooLarge }; expected = LibraryStoreError.transferTooLarge
        default: break
        }
        let selectedTransfer = acquisition; let selectedMaximum = maximum
        let task = Task { try await f.download(transfer: selectedTransfer, maximumBytes: selectedMaximum) }
        do { _ = try await task.value; Issue.record("Transfer must fail") }
        catch {
            if let expected = expected as? MusicError { #expect(error as? MusicError == expected) }
            else { #expect(error as? LibraryStoreError == expected as? LibraryStoreError) }
        }
        let result = try await f.snapshot()
        #expect(result.offlineTracks.isEmpty && result.protectedBytes == 0)
        #expect(result.jobs[0].state == (failure == "typedCancel" || failure == "cancelError" ? .cancelled : .failed))
        #expect(result.jobs[0].completedArtifactID == nil)
    }

    @Test(arguments: [false, true])
    func tamperingDuringInjectedMetadataPreservesLastProtectedCopyAndQueue(truncated: Bool) async throws {
        let f = try DownloadTransactionFixture(); defer { f.remove() }; let old = try await f.seed()
        let lease = try #require(await f.store.acquirePlaybackLease(for: f.track.id))
        let changedPart = MediaPart(id: "different", path: f.part.path, size: f.part.size)
        let track = Track(id: f.track.id, title: "New", artist: "Fixture", album: "Fixture", parts: [changedPart])
        let queue = QueueSnapshot(entries: [QueueEntry(track: f.track), QueueEntry(track: f.track)], position: 23)
        try await f.store.saveQueue(queue, account: f.track.id.account)
        let gate = DownloadTransactionGate()
        let task = Task { try await f.store.downloadOriginal(track: track, part: changedPart, request: f.request, retentionID: "manual",
            maximumBytes: 1_024, minimumFreeBytes: 0, transfer: f.transfer(), metadataInspector: { url in await gate.hold(url); return AudioQuality() }) }
        await gate.wait(); let staged = try #require(await gate.url)
        if truncated { try Data([1]).write(to: staged) } else {
            var data = f.bytes; data[data.count - 1] ^= 1; try data.write(to: staged)
        }
        await gate.release()
        await #expect(throws: LibraryStoreError.corruptFile) { try await task.value }
        #expect(try await f.snapshot().offlineTracks.map(\.artifactID) == [old.artifactID])
        #expect(await f.store.queue(account: f.track.id.account) == queue)
        #expect(try Data(contentsOf: lease.url) == f.bytes)
        #expect(!FileManager.default.fileExists(atPath: staged.path))
        try await f.store.releasePlaybackLease(lease.id)
    }

    @Test(arguments: ["missing", "cancelled", "foreign", "retention"])
    func retiredOrReplacedJobDuringMetadataCannotReviveOrMutateAnotherOwner(change: String) async throws {
        let f = try DownloadTransactionFixture(); defer { f.remove() }
        let gate = DownloadTransactionGate()
        let task = Task { try await f.download(inspector: { url in await gate.hold(url); return AudioQuality() }) }
        await gate.wait()
        var next = await f.store.manifest
        let job = try #require(next.jobs.first)
        if change == "missing" { next.jobs = [] }
        else if change == "cancelled" { next.jobs[0].state = .cancelled }
        else {
            let track = change == "foreign" ? Track(id: .init(account: "person-B", server: "other", library: "music", key: "other"),
                title: "Other", artist: "Other", album: "Other", parts: [f.part]) : f.track
            next.jobs[0] = DownloadJob(id: job.id, track: track, retentionID: change == "retention" ? "another" : job.retentionID,
                state: .verifying, bytesReceived: job.bytesReceived, expectedBytes: job.expectedBytes, createdAt: job.createdAt)
        }
        try await f.store.commit(next)
        let before = try Data(contentsOf: f.manifestURL)
        await gate.release()
        await #expect(throws: MusicError.cancelled) { try await task.value }
        #expect(try Data(contentsOf: f.manifestURL) == before)
        #expect(try await f.snapshot().offlineTracks.isEmpty)
        let staged = try #require(await gate.url)
        #expect(!FileManager.default.fileExists(atPath: staged.path))
    }

    @Test(arguments: ["account", "recording", "version", "retention"], [false, true])
    func byteDistinctReplacementJobSurvivesMetadataCompletion(change: String, inspectorFails: Bool) async throws {
        let f = try DownloadTransactionFixture(); defer { f.remove() }
        let original = "Café", alternate = "Cafe\u{301}"
        func row(_ value: String) -> Track {
            let id = MediaID(account: change == "account" ? value : f.track.id.account, server: "server",
                             library: "music", key: change == "recording" ? value : "song")
            let part = MediaPart(id: f.part.id, path: f.part.path, size: f.part.size,
                                 mediaVersionID: change == "version" ? value : nil)
            return Track(id: id, title: "Fixture", artist: "Fixture", album: "Fixture", parts: [part])
        }
        let track = row(original), replacement = row(alternate)
        let retention = change == "retention" ? alternate : original
        #expect(track == replacement && retention == original)
        #expect(!track.matchesDisplayedTrack(replacement) || !retention.utf8.elementsEqual(original.utf8))
        let gate = DownloadTransactionGate()
        let task = Task {
            try await f.store.downloadOriginal(track: track, part: track.parts[0], request: f.request, retentionID: original,
                maximumBytes: 1_024, minimumFreeBytes: 0, transfer: f.transfer(), metadataInspector: { url in
                    await gate.hold(url)
                    if inspectorFails { throw LibraryStoreError.unplayable }
                    return AudioQuality()
                })
        }
        await gate.wait()
        var next = await f.store.manifest
        let job = try #require(next.jobs.first)
        next.jobs[0] = DownloadJob(id: job.id, track: replacement, retentionID: retention,
            state: job.state, bytesReceived: job.bytesReceived, expectedBytes: job.expectedBytes, createdAt: job.createdAt)
        try await f.store.commit(next)
        let before = try Data(contentsOf: f.manifestURL)
        await gate.release()
        if inspectorFails {
            await #expect(throws: LibraryStoreError.unplayable) { try await task.value }
        } else {
            await #expect(throws: MusicError.cancelled) { try await task.value }
        }
        #expect(try Data(contentsOf: f.manifestURL) == before)
        #expect(await f.store.manifest.artifacts.isEmpty)
        let staged = try #require(await gate.url)
        #expect(!FileManager.default.fileExists(atPath: staged.path))
    }

    @Test func cancellationWithFailedTerminalWriteRetainsTruthAndExplicitRetryCanProceedWithoutRestart() async throws {
        let f = try DownloadTransactionFixture(); defer { f.remove() }
        let gate = DownloadTransactionGate(); let acquisition = f.transfer()
        let task = Task { try await f.download(transfer: { request, wifi, maximum, progress in
            await gate.hold(); return try await acquisition(request, wifi, maximum, progress)
        }) }
        await gate.wait(); f.writer.state.withLock { $0.rejectTerminal = true }; task.cancel(); await gate.release()
        do { _ = try await task.value; Issue.record("Unsaved cancellation must report a storage failure") }
        catch { guard case .storage = error as? MusicError else { Issue.record("Expected storage failure"); return } }
        let before = try await f.snapshot()
        #expect(before.jobs[0].state == .downloading && before.offlineTracks.isEmpty)
        f.writer.state.withLock { $0.rejectTerminal = false }
        let item = try await f.download()
        let result = try await f.snapshot()
        #expect(result.jobs.map(\.state) == [.failed, .ready] && result.jobs[1].completedArtifactID == item.artifactID)
        #expect(f.transfers.withLock { $0 } == 2)
    }

    @Test func inspectorFailureDoesNotInventFormatOrReplaceProtectedBytes() async throws {
        let f = try DownloadTransactionFixture(); defer { f.remove() }
        await #expect(throws: LibraryStoreError.unplayable) {
            try await f.download(inspector: { _ in throw LibraryStoreError.unplayable })
        }
        let snapshot = try await f.snapshot()
        #expect(snapshot.jobs[0].state == .failed && snapshot.offlineTracks.isEmpty && snapshot.protectedBytes == 0)
    }

    @Test func unavailableHistoricalCompletionRemainsAJobWhileSnapshotExcludesMissingPhysicalBytes() async throws {
        let f = try DownloadTransactionFixture(); defer { f.remove() }; let item = try await f.download()
        let url = try #require(await f.store.localURL(for: f.track.id)); try FileManager.default.removeItem(at: url)
        let snapshot = try await f.snapshot()
        #expect(snapshot.offlineTracks.isEmpty && snapshot.protectedBytes == 0)
        #expect(snapshot.jobs[0].state == .ready && snapshot.jobs[0].completedArtifactID == item.artifactID)
        await #expect(throws: LibraryStoreError.corruptFile) { try await f.store.acquirePlaybackLease(for: f.track.id) }
        let cold = try LibraryStore(root: f.root)
        #expect(await cold.recoveryMessages.isEmpty)
    }

    @Test(arguments: ["partial", "nullID", "nullKind", "unknown", "badID", "notReady", "reuseBytes", "downloadBytes"])
    func malformedPresentLinkagePreservesExactRecoveryBytesAndProtectedOriginal(failure: String) async throws {
        let f = try DownloadTransactionFixture(); defer { f.remove() }; let item = try await f.download()
        let lease = try #require(await f.store.acquirePlaybackLease(for: f.track.id))
        var object = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: f.manifestURL)) as? [String: Any])
        var jobs = try #require(object["jobs"] as? [[String: Any]])
        switch failure {
        case "partial": jobs[0].removeValue(forKey: "completionKind")
        case "nullID": jobs[0]["completedArtifactID"] = NSNull()
        case "nullKind": jobs[0]["completionKind"] = NSNull()
        case "unknown": jobs[0]["completionKind"] = "transcoded"
        case "badID": jobs[0]["completedArtifactID"] = "not-a-uuid"
        case "notReady": jobs[0]["state"] = "verifying"
        case "reuseBytes": jobs[0]["completionKind"] = "reused"
        case "downloadBytes": jobs[0]["bytesReceived"] = 0
        default: break
        }
        object["jobs"] = jobs; let corrupt = try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
        try corrupt.write(to: f.manifestURL, options: .atomic)
        let reopened = try LibraryStore(root: f.root)
        #expect(!(await reopened.recoveryMessages).isEmpty)
        let copies = try FileManager.default.contentsOfDirectory(at: f.root, includingPropertiesForKeys: nil).filter { $0.lastPathComponent.hasPrefix("recovery-") }
        #expect(try copies.contains { try Data(contentsOf: $0) == corrupt })
        #expect(FileManager.default.fileExists(atPath: lease.url.path) && item.artifactID == lease.id)
        #expect(try Data(contentsOf: lease.url) == f.bytes)
        try await f.store.releasePlaybackLease(lease.id)
    }

    @Test(arguments: ["space", "initialWrite", "selectedSize"])
    func rejectedAdmissionStartsNoTransferAndChangesNoSavedBytes(failure: String) async throws {
        let f = try DownloadTransactionFixture(); defer { f.remove() }
        let saved = try Data(contentsOf: f.manifestURL)
        if failure == "initialWrite" { f.writer.state.withLock { $0.rejectAll = true } }
        do {
            _ = try await f.store.downloadOriginal(track: f.track, part: f.part, request: f.request, retentionID: "manual",
                maximumBytes: failure == "selectedSize" ? 1 : 1_024,
                minimumFreeBytes: failure == "space" ? Int64.max : 0,
                transfer: f.transfer(), metadataInspector: { _ in AudioQuality() })
            Issue.record("Rejected admission must not start transfer")
        } catch {
            if failure == "space" { #expect(error as? LibraryStoreError == .insufficientSpace) }
            else if failure == "selectedSize" { #expect(error as? LibraryStoreError == .transferTooLarge) }
            else { guard case .storage = error as? MusicError else { Issue.record("Expected storage failure"); return } }
        }
        #expect(try Data(contentsOf: f.manifestURL) == saved && f.transfers.withLock { $0 } == 0)
        #expect(try await f.snapshot().jobs.isEmpty)
    }

    @Test func oldAbsentLinkageStaysLegacyAndInvalidConstructedPairCannotCommit() async throws {
        let f = try DownloadTransactionFixture(); defer { f.remove() }; _ = try await f.download()
        var object = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: f.manifestURL)) as? [String: Any])
        var jobs = try #require(object["jobs"] as? [[String: Any]])
        jobs[0].removeValue(forKey: "completionKind"); jobs[0].removeValue(forKey: "completedArtifactID")
        object["jobs"] = jobs; try JSONSerialization.data(withJSONObject: object).write(to: f.manifestURL)
        let cold = try LibraryStore(root: f.root)
        let legacy = try await cold.downloadsSnapshot(account: f.track.id.account)
        #expect(await cold.recoveryMessages.isEmpty)
        #expect(legacy.jobs[0].state == .ready && legacy.jobs[0].completionKind == nil && legacy.jobs[0].completedArtifactID == nil)
        var invalid = try JSONDecoder().decode(StoreManifest.self, from: Data(contentsOf: f.manifestURL))
        invalid.jobs[0].completedArtifactID = UUID()
        let saved = try Data(contentsOf: f.manifestURL)
        await #expect(throws: LibraryStoreError.invalidManifest) { try await cold.commit(invalid) }
        #expect(try Data(contentsOf: f.manifestURL) == saved)
    }
}
