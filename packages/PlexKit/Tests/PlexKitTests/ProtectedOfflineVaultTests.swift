#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import RevAMPedDomain
import Synchronization
import Testing
@_spi(ProtectedOfflineStore) @testable import PlexKit

private final class OfflineVaultClock: Sendable {
    private let value = Mutex(Date(timeIntervalSince1970: 1_700_000_000))
    func now() -> Date { value.withLock { $0 } }
    func advance(_ seconds: TimeInterval) { value.withLock { $0 = $0.addingTimeInterval(seconds) } }
}
private actor OfflineVaultGate {
    private var entered = false, opened = false, finished = false
    private var failure: (any Error)?
    private var observers: [CheckedContinuation<Void, Never>] = []
    private var held: [CheckedContinuation<Void, Never>] = []
    func hold() async {
        entered = true; observers.forEach { $0.resume() }; observers = []
        if !opened { await withCheckedContinuation { held.append($0) } }
    }
    func wait<Result: Sendable>(_ producer: Task<Result, any Error>) async throws {
        let observer = Task {
            let result = await producer.result
            if !entered {
                finished = true; if case .failure(let error) = result { failure = error }
                observers.forEach { $0.resume() }; observers = []
            }
        }
        if !entered && !finished { await withCheckedContinuation { observers.append($0) } }
        observer.cancel()
        if !entered { throw failure ?? MusicError.invalidResponse }
    }
    func open() { opened = true; held.forEach { $0.resume() }; held = [] }
}
private func withOfflineVaultHold<Result: Sendable>(_ producer: Task<Result, any Error>, gate: OfflineVaultGate,
    operation: () async throws -> Void) async throws {
    do { try await gate.wait(producer); try await operation(); await gate.open(); _ = await producer.result }
    catch { producer.cancel(); await gate.open(); _ = await producer.result; throw error }
}

/// Injected presence decisions only. Production CryptoKit performs the actual MAC.
private final class OfflineVaultBackend: ProtectedOfflineBackend {
    struct State: Sendable {
        var keys: [ProtectedOfflineScope: ProtectedOfflineKey] = [:]
        var anchors: [ProtectedOfflineScope: ProtectedOfflineAnchor] = [:]
        var creates = 0, reads = 0, writes = 0, removals = 0
        var rejectPresence = false, rejectWrite = false, rejectDelete = false
        var gate: OfflineVaultGate?
    }
    let state = Mutex(State())
    func accessKey(scope: ProtectedOfflineScope, create: Bool) async throws -> ProtectedOfflineKeyRead {
        let pair: (ProtectedOfflineKeyRead, OfflineVaultGate?) = try state.withLock {
            $0.reads += 1
            if $0.rejectPresence { throw ProtectedOfflineError.presenceUnavailable }
            let created = $0.keys[scope] == nil
            if created {
                guard create else { throw ProtectedOfflineError.revoked }
                $0.creates += 1
                $0.keys[scope] = .init(version: 1, keyID: UUID(), deviceID: UUID(), bytes: Data(repeating: 17, count: 32))
            }
            guard let key = $0.keys[scope] else { throw ProtectedOfflineError.revoked }
            let gate = $0.gate; $0.gate = nil
            return (.init(key: key, created: created), gate)
        }
        if let gate = pair.1 { await gate.hold() }
        try Task.checkCancellation(); return pair.0
    }
    func readAnchor(scope: ProtectedOfflineScope) throws -> ProtectedOfflineAnchor? { state.withLock { $0.anchors[scope] } }
    func writeAnchor(_ anchor: ProtectedOfflineAnchor, scope: ProtectedOfflineScope, expectedRevision: UUID?) throws {
        try state.withLock {
            if $0.rejectWrite { throw ProtectedOfflineError.unavailable }
            guard $0.anchors[scope]?.revision == expectedRevision else { throw ProtectedOfflineError.concurrentChange }
            $0.writes += 1; $0.anchors[scope] = anchor
        }
    }
    func removeSecret(scope: ProtectedOfflineScope) throws {
        try state.withLock {
            if $0.rejectDelete { throw ProtectedOfflineError.unavailable }
            $0.removals += 1; $0.keys[scope] = nil
        }
    }
    func enumerateAnchors(bootstrapAccountID: String) throws -> [ProtectedOfflineAnchor] {
        state.withLock { $0.anchors.values.filter { $0.scope.principal.bootstrapAccountID == bootstrapAccountID } }
    }
}
private final class OfflineVaultCredentials: CredentialStore {
    struct State: Sendable { var data: Data?; var reads = 0 }
    let state: Mutex<State>
    init(bootstrap: String = "offline-fixture-bootstrap") throws {
        state = Mutex(.init(data: try JSONEncoder().encode(DeviceCredentials(clientID: "offline-fixture-client",
            keyID: "offline-fixture-key", privateKey: Data(repeating: 0, count: 32), accountID: bootstrap,
            accountToken: "offline-fixture-bootstrap-token", tokenExpiresAt: Date(timeIntervalSince1970: 1_700_086_400)))))
    }
    func read() throws -> Data? { state.withLock { $0.reads += 1; return $0.data } }
    func write(_ data: Data) throws { state.withLock { $0.data = data } }
    func remove() throws { state.withLock { $0.data = nil } }
}
private actor OfflineVaultTransport: SyntheticOriginalTransport {
    let person: String
    private(set) var paths: [String] = []
    init(person: String) { self.person = person }
    func send(_ request: URLRequest, maximumBytes: Int) async throws -> HTTPResult {
        let path = try #require(request.url?.path); paths.append(path)
        let body: String
        switch path {
        case "/api/home/users": body = "<MediaContainer size=\"1\"><User id=\"\(person)\" title=\"Synthetic\" protected=\"1\"/></MediaContainer>"
        case "/api/home/users/\(person)/switch":
            try #require(request.httpBody == Data("pin=1234".utf8) && request.url?.query == nil)
            body = "{\"id\":\"\(person)\",\"authenticationToken\":\"offline-fixture-selected-token\"}"
        case "/api/v2/user": body = "{\"id\":\"\(person)\",\"title\":\"Synthetic\"}"
        case "/api/v2/resources":
            try #require(request.value(forHTTPHeaderField: "X-Plex-Token") == "offline-fixture-selected-token")
            body = #"[{"clientIdentifier":"offline-fixture-server","name":"Synthetic","provides":"server","accessToken":"offline-fixture-server-token","connections":[{"uri":"https://media.example.test:32400","local":true}]}]"#
        case "/identity": body = #"{"MediaContainer":{"machineIdentifier":"offline-fixture-server"}}"#
        case "/library/metadata/123":
            body = #"{"MediaContainer":{"size":1,"Metadata":[{"ratingKey":"123","librarySectionID":"7","Media":[{"Part":[{"id":"11","key":"/library/parts/11/original.bin","size":64}]}]}]}}"#
        case "/music/:/transcode/universal/decision":
            body = #"{"MediaContainer":{"generalDecisionCode":1000,"Metadata":[{"Media":[{"Part":[{"id":"11","decision":"directplay"}]}]}]}}"#
        default: throw MusicError.invalidResponse
        }
        let bytes = Data(body.utf8); try #require(bytes.count <= maximumBytes)
        return .init(data: bytes, status: 200, headers: [:])
    }
}
private struct OfflineVaultFixture: Sendable {
    let root: URL, backend: OfflineVaultBackend, clock: OfflineVaultClock, vault: ProtectedOfflineVault
    let client: PlexClient, credentials: OfflineVaultCredentials, transport: OfflineVaultTransport
    let track: Track
    let bootstrap: String
    init(person: String = "71", bootstrap: String = "offline-fixture-bootstrap", backend: OfflineVaultBackend = OfflineVaultBackend(),
         clock: OfflineVaultClock = OfflineVaultClock(), vault: ProtectedOfflineVault? = nil) throws {
        self.backend = backend; self.clock = clock
        self.bootstrap = bootstrap
        root = FileManager.default.temporaryDirectory.appendingPathComponent("RevAMPed-offline-vault-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        let vault = vault ?? ProtectedOfflineVault(backend: backend, now: clock.now); self.vault = vault
        let credentials = try OfflineVaultCredentials(bootstrap: bootstrap); self.credentials = credentials
        let transport = OfflineVaultTransport(person: person); self.transport = transport
        let directory = root
        client = PlexClient(transport: transport, credentialStore: credentials, now: clock.now,
            originalTransfer: { request, _, _, _ in
                try #require(request.headers["X-Plex-Token"] == "offline-fixture-server-token" && request.url.query == "download=1")
                let url = directory.appendingPathComponent(UUID().uuidString + ".bin")
                try Data(repeating: 42, count: 64).write(to: url)
                let response = try #require(HTTPURLResponse(url: request.url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: ["Content-Length": "64"]))
                return (url, response)
            }, offlineVault: vault)
        track = .init(id: .init(account: person, server: "offline-fixture-server", library: "7", key: "123"),
            title: "Synthetic", artist: "Synthetic", album: "Synthetic", artworkPath: "/art/synthetic",
            parts: [.init(id: "11", path: "/library/parts/11/original.bin", size: 64)])
    }
    func inputs() async throws -> (PlexVerifiedHomeEnrollment, PlexVerifiedOriginalDownload, ProtectedOfflineStoredArtifact) {
        _ = try await client.homeMembers(); _ = try await client.selectHomeMember(id: track.id.account, pin: "1234")
        let enrollment = try #require(await client.currentVerifiedHomeEnrollment())
        let download = try await client.downloadOriginalForEnrollment(track: track, part: track.parts[0], enrollment: enrollment, maximumBytes: 64)
        let descriptor = try ProtectedOfflineStoredArtifact(storeID: UUID(), artifactID: UUID(), recording: download.recording,
            partID: download.partID, content: download.content)
        return (enrollment, download, descriptor)
    }
    func seal(_ inputs: (PlexVerifiedHomeEnrollment, PlexVerifiedOriginalDownload, ProtectedOfflineStoredArtifact)) async throws -> ProtectedOfflineEnvelope {
        try await client.sealProtectedOfflineEnrollment(enrollment: inputs.0, download: inputs.1, storedArtifact: inputs.2) { envelope in
            try envelope.data.write(to: root.appendingPathComponent(envelope.grantID.uuidString + ".json"), options: .atomic)
        }
    }
    func coldClient(vault: ProtectedOfflineVault? = nil) throws -> PlexClient {
        PlexClient(transport: transport, credentialStore: try OfflineVaultCredentials(bootstrap: bootstrap), now: clock.now, offlineVault: vault ?? self.vault)
    }
    func remove() { try? FileManager.default.removeItem(at: root) }
}

@Suite("Device offline grant — injected presence, actual MAC, no native presence claims")
struct ProtectedOfflineVaultTests {
    @Test func syntheticOriginalCannotAcquireFromNetworkWhenTransferIsNotInjected() async throws {
        let f = try OfflineVaultFixture(); defer { f.remove() }
        let client = try f.coldClient()
        _ = try await client.homeMembers()
        _ = try await client.selectHomeMember(id: f.track.id.account, pin: "1234")
        let enrollment = try #require(await client.currentVerifiedHomeEnrollment())
        let before = await f.transport.paths
        await #expect(throws: PlexError.downloadEligibilityUnverified) {
            _ = try await client.downloadOriginalForEnrollment(track: f.track, part: f.track.parts[0],
                                                               enrollment: enrollment, maximumBytes: 64)
        }
        #expect(await f.transport.paths == before)
    }

    @Test func genuineDeliverySealsAndUntrustedRoundTripUnlocksOnlyAnOpaqueSession() async throws {
        let f = try OfflineVaultFixture(); defer { f.remove() }
        let inputs = try await f.inputs(); let envelope = try await f.seal(inputs)
        let decoded = try ProtectedOfflineEnvelope(untrustedData: envelope.data)
        let before = await f.transport.paths
        let session = try await f.client.unlockProtectedOfflineAccess(decoded)
        try await f.client.validateDownloadedOnlySession(session)
        #expect(session.storedArtifact == inputs.2 && session.principal == inputs.1.recording.principal)
        #expect(session.expiresAt.timeIntervalSince(f.clock.now()) == 86_400)
        #expect(await f.client.activeProfileSession() == nil)
        #expect(await f.client.currentVerifiedHomeEnrollment() == nil)
        let current = await f.client.currentDownloadedOnlySession()
        #expect(current?.id == session.id)
        #expect(await f.transport.paths == before)
        let counts = f.backend.state.withLock { ($0.creates, $0.reads, $0.writes) }
        #expect(counts.0 == 1 && counts.1 == 2 && counts.2 == 1)
        let exported = String(decoding: envelope.data, as: UTF8.self)
        #expect(!exported.contains("token") && !exported.contains("pin") && !exported.contains(f.root.path))
    }

    @Test(arguments: ["expired", "rollback", "tampered", "foreignDevice", "missingAnchor", "presenceDenied"])
    func deniedGrantNeverCreatesAKeyOrMakesHTTP(reason: String) async throws {
        let f = try OfflineVaultFixture(); defer { f.remove() }
        let inputs = try await f.inputs(); let sealed = try await f.seal(inputs)
        var envelope = sealed
        var vault = f.vault
        switch reason {
        case "expired": f.clock.advance(86_400)
        case "rollback": f.clock.advance(-0.001)
        case "tampered":
            var object = try #require(JSONSerialization.jsonObject(with: sealed.data) as? [String: Any])
            var claims = try #require(object["claims"] as? [String: Any]); claims["deviceID"] = UUID().uuidString
            object["claims"] = claims
            let data = try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes])
            envelope = try ProtectedOfflineEnvelope(untrustedData: data)
        case "foreignDevice": vault = ProtectedOfflineVault(backend: OfflineVaultBackend(), now: f.clock.now)
        case "missingAnchor": f.backend.state.withLock { $0.anchors = [:] }
        default: f.backend.state.withLock { $0.rejectPresence = true }
        }
        let cold = try f.coldClient(vault: vault); let before = await f.transport.paths
        do { _ = try await cold.unlockProtectedOfflineAccess(envelope); Issue.record("A denied grant must not unlock") }
        catch { #expect(error is ProtectedOfflineError) }
        let current = await cold.currentDownloadedOnlySession()
        let after = await f.transport.paths
        #expect(current == nil && after == before)
        #expect(f.backend.state.withLock { $0.creates } == 1)
        await #expect(throws: ProtectedOfflineError.downloadedOnly) { _ = try await cold.restoredAuthorizationAccountID() }
    }

    @Test func everyOnlineAndRestorationEntrypointRejectsBeforeHTTPOrCredentialRead() async throws {
        let f = try OfflineVaultFixture(); defer { f.remove() }
        let inputs = try await f.inputs(); let envelope = try await f.seal(inputs)
        let receiver = try await f.client.receiverMediaAuthorization(track: f.track, purpose: .directPlayOriginal)
        _ = try await f.client.unlockProtectedOfflineAccess(envelope)
        let before = await f.transport.paths; let reads = f.credentials.state.withLock { $0.reads }
        let server = PlexServer(id: f.track.id.server, name: "Synthetic", connections: [])
        let library = MusicLibrary(id: "7", title: "Synthetic")
        let playlist = MusicPlaylist(id: .init(account: "71", server: server.id, library: "7", key: "9"), title: "Synthetic")
        let pin = PINAuthorization(id: 1, code: "SYNTHETIC", browserURL: URL(string: "https://example.test")!, expiresAt: f.clock.now().addingTimeInterval(60))
        let operations: [@Sendable () async throws -> Void] = [
            { _ = try await f.client.restoredAccountID() }, { _ = try await f.client.restoredAuthorizationAccountID() },
            { _ = try await f.client.homeSelectionRequired() }, { try await f.client.requireHomeProfileSelection() },
            { _ = try await f.client.homeMembers() }, { _ = try await f.client.selectHomeMember(id: "71", pin: "1234") },
            { _ = try await f.client.beginSignIn() }, { _ = try await f.client.pollSignIn(pin) },
            { _ = try await f.client.servers() }, { _ = try await f.client.libraries(server: server) },
            { _ = try await f.client.tracks(server: server, library: library) },
            { _ = try await f.client.playlists(server: server, library: library) }, { _ = try await f.client.playlistEntries(playlist: playlist) },
            { _ = try await f.client.makePlaylistMutationLease(serverID: server.id) },
            { _ = try await f.client.mediaRequest(track: f.track, download: false) },
            { _ = try await f.client.receiverMediaAuthorization(track: f.track, purpose: .directPlayOriginal) },
            { _ = try await f.client.readReceiverMedia(receiver, range: 0...31) },
            { _ = try await f.client.artworkRequest(track: f.track) }
        ]
        for operation in operations {
            do { try await operation(); Issue.record("Downloaded-only cannot enter an online operation") }
            catch { #expect(error as? ProtectedOfflineError == .downloadedOnly) }
        }
        #expect(await f.transport.paths == before)
        #expect(f.credentials.state.withLock { $0.reads } == reads)
    }

    @Test(arguments: ["persist", "anchor", "retired"])
    func failedSealCannotActivateAndPreservesEarlierGrant(reason: String) async throws {
        let f = try OfflineVaultFixture(); defer { f.remove() }
        let inputs = try await f.inputs(); let first = try await f.seal(inputs)
        if reason == "anchor" { f.backend.state.withLock { $0.rejectWrite = true } }
        if reason == "retired" { await f.client.cancelHomeSelection() }
        do {
            _ = try await f.client.sealProtectedOfflineEnrollment(enrollment: inputs.0, download: inputs.1, storedArtifact: inputs.2) { _ in
                if reason == "persist" { throw MusicError.storage("Synthetic grant writer failure") }
            }
            Issue.record("Rejected seal cannot return an activated envelope")
        } catch { #expect(error is ProtectedOfflineError || error is PlexError || error is PlexOriginalAcquisitionError || error is MusicError) }
        f.backend.state.withLock { $0.rejectWrite = false }
        let anchors = f.backend.state.withLock { Array($0.anchors.values) }
        #expect(anchors.count == 1 && anchors.first?.grants.count == 1)
        let cold = try f.coldClient(vault: ProtectedOfflineVault(backend: f.backend, now: f.clock.now))
        let session = try await cold.unlockProtectedOfflineAccess(first)
        #expect(session.storedArtifact == inputs.2)
    }

    @Test func cancelledHeldPersistenceDoesNotActivateAnotherGrant() async throws {
        let f = try OfflineVaultFixture(); defer { f.remove() }
        let inputs = try await f.inputs(); let gate = OfflineVaultGate()
        let producer = Task {
            try await f.client.sealProtectedOfflineEnrollment(enrollment: inputs.0, download: inputs.1, storedArtifact: inputs.2) { _ in await gate.hold() }
        }
        try await withOfflineVaultHold(producer, gate: gate) { producer.cancel() }
        do { _ = try await producer.value; Issue.record("Cancelled seal must not activate") } catch { #expect(error is CancellationError) }
        #expect(f.backend.state.withLock { $0.anchors.isEmpty && $0.writes == 0 })
    }

    @Test(arguments: [false, true])
    func durableRevocationFailureRetiresMemoryAndReportsExactEmergencyOutcome(deleteFails: Bool) async throws {
        let backend = OfflineVaultBackend(); let clock = OfflineVaultClock()
        let a = try OfflineVaultFixture(backend: backend, clock: clock); defer { a.remove() }
        let b = try OfflineVaultFixture(person: "72", backend: backend, clock: clock); defer { b.remove() }
        let ai = try await a.inputs(); let bi = try await b.inputs()
        let ae = try await a.seal(ai); let be = try await b.seal(bi)
        let asession = try await a.client.unlockProtectedOfflineAccess(ae); let bsession = try await b.client.unlockProtectedOfflineAccess(be)
        backend.state.withLock { $0.rejectWrite = true; $0.rejectDelete = deleteFails }
        await #expect(throws: ProtectedOfflineError.durableRevocationFailed(emergencyKeyInvalidated: !deleteFails)) {
            try await a.client.revokeProtectedOfflineAccess(ae)
        }
        await #expect(throws: ProtectedOfflineError.sessionRetired) { try await a.client.validateDownloadedOnlySession(asession) }
        try await b.client.validateDownloadedOnlySession(bsession)
        backend.state.withLock { $0.rejectWrite = false }
        let cold = try a.coldClient(vault: ProtectedOfflineVault(backend: backend, now: clock.now))
        if !deleteFails {
            await #expect(throws: ProtectedOfflineError.revoked) { _ = try await cold.unlockProtectedOfflineAccess(ae) }
            #expect(backend.state.withLock { $0.creates } == 2)
        } else {
            // Both durable operations failed: cold denial is explicitly UNPROVEN.
            let surviving = try await cold.unlockProtectedOfflineAccess(ae)
            #expect(surviving.storedArtifact == ai.2)
        }
        #expect(backend.state.withLock { $0.keys[ProtectedOfflineScope(bi.2)] != nil })
    }

    @Test func independentAnchorRejectsOldEnvelopeAfterColdReopenAndMemoryRetirement() async throws {
        let f = try OfflineVaultFixture(); defer { f.remove() }
        let inputs = try await f.inputs(); let envelope = try await f.seal(inputs)
        let session = try await f.client.unlockProtectedOfflineAccess(envelope)
        try await f.client.revokeProtectedOfflineAccess(envelope)
        #expect(throws: ProtectedOfflineError.sessionRetired) { try session.withCurrentAccess { } }
        let cold = try f.coldClient(vault: ProtectedOfflineVault(backend: f.backend, now: f.clock.now))
        let restored = try ProtectedOfflineEnvelope(untrustedData: envelope.data)
        await #expect(throws: ProtectedOfflineError.revoked) { _ = try await cold.unlockProtectedOfflineAccess(restored) }
        #expect(f.backend.state.withLock { $0.removals == 0 && $0.creates == 1 })
    }

    @Test func unlockAlreadyHoldingKeyCannotCrossFailedRevocationAndEmergencyDeletion() async throws {
        let f = try OfflineVaultFixture(); defer { f.remove() }
        let inputs = try await f.inputs(); let envelope = try await f.seal(inputs)
        let cold = try f.coldClient(); let gate = OfflineVaultGate()
        f.backend.state.withLock { $0.gate = gate }
        let producer = Task { try await cold.unlockProtectedOfflineAccess(envelope) }
        try await withOfflineVaultHold(producer, gate: gate) {
            f.backend.state.withLock { $0.rejectWrite = true }
            await #expect(throws: ProtectedOfflineError.durableRevocationFailed(emergencyKeyInvalidated: true)) {
                try await f.client.revokeProtectedOfflineAccess(envelope)
            }
        }
        do { _ = try await producer.value; Issue.record("An old copied key must not adopt the revocation epoch") }
        catch { #expect(error as? ProtectedOfflineError == .sessionRetired) }
        #expect(await cold.currentDownloadedOnlySession() == nil)
    }

    @Test func foreignClientAndExplicitOnlineResumeRetireTheExactOfflineFence() async throws {
        let f = try OfflineVaultFixture(); defer { f.remove() }
        let inputs = try await f.inputs(); let envelope = try await f.seal(inputs)
        let session = try await f.client.unlockProtectedOfflineAccess(envelope); let other = try f.coldClient()
        await #expect(throws: ProtectedOfflineError.sessionRetired) { try await other.validateDownloadedOnlySession(session) }
        await f.client.resumeOnlineAccess()
        #expect(throws: ProtectedOfflineError.sessionRetired) { try session.withCurrentAccess { } }
        let account = try await f.client.restoredAuthorizationAccountID()
        #expect(account == "offline-fixture-bootstrap")
        await #expect(throws: PlexError.homeProfileSelectionRequired) { _ = try await f.client.restoredAccountID() }
    }

    @Test(arguments: ["success", "anchorFails", "bothFail"])
    func freshClientSignOutEnumeratesOnlyItsBootstrapAccountAndReportsFailures(outcome: String) async throws {
        let backend = OfflineVaultBackend(); let clock = OfflineVaultClock()
        let vault = ProtectedOfflineVault(backend: backend, now: clock.now)
        let a = try OfflineVaultFixture(backend: backend, clock: clock, vault: vault); defer { a.remove() }
        let c = try OfflineVaultFixture(person: "72", backend: backend, clock: clock, vault: vault); defer { c.remove() }
        let b = try OfflineVaultFixture(bootstrap: "other-bootstrap", backend: backend, clock: clock, vault: vault); defer { b.remove() }
        let ai = try await a.inputs(); let ci = try await c.inputs(); let bi = try await b.inputs()
        let ae = try await a.seal(ai); let ce = try await c.seal(ci); let be = try await b.seal(bi)
        let asession = try await a.client.unlockProtectedOfflineAccess(ae)
        let csession = try await c.client.unlockProtectedOfflineAccess(ce)
        let bsession = try await b.client.unlockProtectedOfflineAccess(be)
        let cold = try a.coldClient(); let before = await a.transport.paths
        backend.state.withLock { $0.rejectWrite = outcome != "success"; $0.rejectDelete = outcome == "bothFail" }
        do {
            try await cold.signOut()
            #expect(outcome == "success")
        } catch {
            guard let offlineError = error as? ProtectedOfflineError,
                  case .durableAccountRevocationFailed(let failures) = offlineError else {
                Issue.record("Cold sign-out must report per-scope durable and emergency outcomes"); return
            }
            #expect(outcome != "success" && failures.count == 2)
            #expect(Set(failures.map(\.storeID)) == Set([ai.2.storeID, ci.2.storeID]))
            #expect(failures.allSatisfy { $0.principal.bootstrapAccountID == "offline-fixture-bootstrap"
                && $0.emergencyKeyInvalidated == (outcome == "anchorFails") })
        }
        await #expect(throws: ProtectedOfflineError.sessionRetired) { try await a.client.validateDownloadedOnlySession(asession) }
        await #expect(throws: ProtectedOfflineError.sessionRetired) { try await c.client.validateDownloadedOnlySession(csession) }
        try await b.client.validateDownloadedOnlySession(bsession)
        backend.state.withLock { $0.rejectWrite = false }
        let coldVault = ProtectedOfflineVault(backend: backend, now: clock.now)
        let reopened = try a.coldClient(vault: coldVault)
        if outcome == "bothFail" {
            let surviving = try await reopened.unlockProtectedOfflineAccess(ae)
            #expect(surviving.storedArtifact == ai.2) // Cold denial remains UNPROVEN.
        } else {
            await #expect(throws: ProtectedOfflineError.revoked) { _ = try await reopened.unlockProtectedOfflineAccess(ae) }
        }
        let after = await a.transport.paths; let restored = try await cold.restoredAuthorizationAccountID()
        #expect(after == before && restored == nil)
        #expect(backend.state.withLock { $0.keys[ProtectedOfflineScope(bi.2)] != nil })
    }
}

private extension OfflineVaultFixture {
    /// Exercises the Store SPI using a real selected-person completion. The
    /// Store test suite separately verifies retained bytes and the public APIs.
    func activatedListing() async throws -> ProtectedOfflineLibrarySealOperation {
        let (enrollment, download, item) = try await inputs()
        let source = try ProtectedOfflineLibraryLocator(principal: item.recording.principal, storeID: item.storeID,
            serverMachineID: item.recording.serverMachineID, libraryID: item.recording.libraryID)
        let row = try ProtectedOfflineLibraryCapturedItem(artifact: item,
            selectedPartPathSHA256: SHA256.hash(data: Data(track.parts[0].path.utf8)).map { String(format: "%02x", $0) }.joined(),
            presentation: .init(title: track.title, artist: track.artist, album: track.album), quality: .init())
        let captured = try ProtectedOfflineLibraryCapture(source: source, storeOwnerID: UUID(), items: [row],
            collections: [], queue: .init(), artwork: [], issues: [])
        let inventory = try await client.protectedLibraryInventory(source, download: download)
        let proposal = try await client.prepareProtectedLibrary(enrollment: enrollment, download: download,
            artifact: item, capture: captured, inventory: inventory, grants: [:], prior: nil, artwork: [])
        try await client.activateProtectedLibrary(proposal, download: download)
        try await client.releaseVerifiedOriginalDownload(download)
        return proposal
    }
}

@Suite("Protected downloaded library • grant broker and ledger")
struct ProtectedOfflineLibraryVaultTests {
    @Test func eachPresenceAndPublicationIsSingleUseAndScopedToItsIssuer() async throws {
        let f = try OfflineVaultFixture(); defer { f.remove() }
        let proposal = try await f.activatedListing()
        let issuer = try f.coldClient()
        let stranger = try f.coldClient()
        let frame = proposal.envelope
        let grant = [frame.grantID: frame]
        let id = frame.storedArtifact.artifactID
        let intent = try await issuer.beginProtectedLibraryUnlock(proposal.source)
        let before = f.backend.state.withLock { $0.reads }
        let candidate = try await issuer.prepareProtectedLibraryUnlock(proposal.source, epoch: intent.epoch,
            storeOwnerID: proposal.storeOwnerID, projection: proposal.projectionData, grants: grant)
        #expect(await issuer.currentDownloadedOnlyLibrarySession() == nil)
        await #expect(throws: ProtectedOfflineError.sessionRetired) {
            _ = try await issuer.prepareProtectedLibraryUnlock(proposal.source, epoch: intent.epoch,
                storeOwnerID: proposal.storeOwnerID, projection: proposal.projectionData, grants: grant)
        }
        await #expect(throws: ProtectedOfflineError.sessionRetired) {
            _ = try await stranger.publishProtectedLibrary(candidate, memberIDs: [id], artworkIDs: []) { _, _, _ in () }
        }
        let session = try await issuer.publishProtectedLibrary(candidate, memberIDs: [id], artworkIDs: []) { current, _, _ in current }
        #expect(session.issuingStoreOwnerID == proposal.storeOwnerID)
        #expect(await issuer.currentDownloadedOnlyLibrarySession()?.id == session.id)
        await #expect(throws: ProtectedOfflineError.sessionRetired) {
            _ = try await issuer.publishProtectedLibrary(candidate, memberIDs: [id], artworkIDs: []) { _, _, _ in () }
        }
        f.clock.advance(3)
        let writes = f.backend.state.withLock { $0.writes }
        try session.withCurrentAccess(for: Set([id])) {}
        #expect(f.backend.state.withLock { $0.writes } == writes + 1)
        try session.withCurrentAccess(for: id) {}
        #expect(f.backend.state.withLock { $0.reads } == before + 1)
        #expect(f.backend.state.withLock { $0.writes } == writes + 1)
        #expect(!String(reflecting: session).contains(f.bootstrap))
        await issuer.lockProtectedOfflineAccess()
        #expect(throws: (any Error).self) { try session.withCurrentAccess(for: id) {} }
    }

    @Test(arguments: ["throw", "empty", "stale", "changed-head", "generation", "unknown", "rollback"])
    func rejectedPublicationLeavesNoCurrentSessionAndNoImplicitRetry(_ fault: String) async throws {
        let f = try OfflineVaultFixture(); defer { f.remove() }
        let proposal = try await f.activatedListing()
        let issuer = try f.coldClient()
        let intent = try await issuer.beginProtectedLibraryUnlock(proposal.source)
        let frame = proposal.envelope
        let id = frame.storedArtifact.artifactID
        let before = f.backend.state.withLock { $0.reads }
        let candidate = try await issuer.prepareProtectedLibraryUnlock(proposal.source, epoch: intent.epoch,
            storeOwnerID: proposal.storeOwnerID, projection: proposal.projectionData, grants: [frame.grantID: frame])
        let scope = ProtectedOfflineScope(proposal.source)
        switch fault {
        case "stale": await issuer.lockProtectedOfflineAccess()
        case "changed-head": f.backend.state.withLock { $0.anchors[scope]?.heads = [] }
        case "generation": f.backend.state.withLock { $0.anchors[scope]?.generation = UUID() }
        case "rollback": f.clock.advance(-1)
        default: break
        }
        let members: Set<UUID> = fault == "empty" ? [] : fault == "unknown" ? [UUID()] : [id]
        await #expect(throws: (any Error).self) {
            _ = try await issuer.publishProtectedLibrary(candidate, memberIDs: members, artworkIDs: []) { _, _, _ in
                if fault == "throw" { throw ProtectedOfflineError.invalidBinding }
            }
        }
        #expect(await issuer.currentDownloadedOnlyLibrarySession() == nil)
        await #expect(throws: ProtectedOfflineError.sessionRetired) {
            _ = try await issuer.publishProtectedLibrary(candidate, memberIDs: [id], artworkIDs: []) { _, _, _ in () }
        }
        #expect(f.backend.state.withLock { $0.reads } == before + 1)
        await #expect(throws: ProtectedOfflineError.downloadedOnly) { _ = try await issuer.servers() }
    }

    @Test func unrelatedHighWaterChangeAndNewerHeadSurviveCompensation() async throws {
        let f = try OfflineVaultFixture(); defer { f.remove() }
        let proposal = try await f.activatedListing()
        let scope = ProtectedOfflineScope(proposal.source)
        var anchor = try #require(f.backend.state.withLock { $0.anchors[scope] })
        let original = try #require(anchor.heads.first)
        let otherID = UUID()
        let other = ProtectedOfflineGrant(id: otherID, digest: String(repeating: "a", count: 64),
                                           expiresAt: anchor.grants[0].expiresAt, revoked: false)
        anchor.grants.append(other)
        let newer = ProtectedOfflineLibraryHead(serverMachineID: original.serverMachineID, libraryID: original.libraryID,
            projectionID: UUID(), frameVersion: 1, digest: other.digest, grantIDs: [otherID], artwork: [])
        anchor.heads = [newer]
        anchor.revision = UUID()
        anchor.highWater += 10
        try anchor.validate()
        let current = anchor
        f.backend.state.withLock { $0.anchors[scope] = current }
        let status = try await f.client.reconcileProtectedLibrary(proposal, prior: nil)
        #expect(status.disposition == .foreignHeadPreserved)
        #expect(status.mayRemoveGrant && status.mayRemoveProjection)
        let final = try #require(f.backend.state.withLock { $0.anchors[scope] })
        #expect(final.heads == [newer] && final.highWater == current.highWater)
        #expect(final.grants[0].revoked && !final.grants[1].revoked)
        #expect(final.generation == current.generation)
    }

    @Test(arguments: ["elevated-version", "v1-with-head", "repeated-grant", "unknown-grant", "reused-head",
                      "too-many-ledger-entries", "oversize-frame", "bad-digest", "oversize-art", "malformed-time"])
    func anchorRejectsMalformedScopeAndInventories(_ cause: String) async throws {
        let f = try OfflineVaultFixture(); defer { f.remove() }
        let proposal = try await f.activatedListing()
        let scope = ProtectedOfflineScope(proposal.source)
        var anchor = try #require(f.backend.state.withLock { $0.anchors[scope] })
        let first = try #require(anchor.heads.first)
        switch cause {
        case "elevated-version": anchor.version = 3
        case "v1-with-head": anchor.version = 1
        case "repeated-grant": anchor.grants.append(anchor.grants[0])
        case "reused-head": anchor.heads.append(first)
        case "malformed-time": anchor.highWater = -1
        case "too-many-ledger-entries":
            let sample = anchor.grants[0]
            for _ in 1..<1_024 {
                anchor.grants.append(.init(id: UUID(), digest: sample.digest, expiresAt: sample.expiresAt, revoked: true))
            }
            try anchor.validate()
            anchor.grants.append(.init(id: UUID(), digest: sample.digest, expiresAt: sample.expiresAt, revoked: true))
        default:
            let art: [ProtectedOfflineLibraryHeadArtwork] = cause == "oversize-art"
                ? [.init(id: UUID(), digest: first.digest, bytes: 4_194_305)] : []
            anchor.heads = [.init(serverMachineID: first.serverMachineID, libraryID: first.libraryID,
                projectionID: first.projectionID, frameVersion: cause == "oversize-frame" ? 2 : 1,
                digest: cause == "bad-digest" ? "FF" : first.digest,
                grantIDs: cause == "unknown-grant" ? [UUID()] : first.grantIDs, artwork: art)]
        }
        #expect(throws: (any Error).self) { try anchor.validate() }
    }

    @Test func boundedPresentationAndUnambiguousOccurrenceSelection() throws {
        let maxTitle = String(repeating: "é", count: 1_024)
        let genres = Array(repeating: String(repeating: "g", count: 256), count: 64)
        _ = try ProtectedOfflinePresentation(title: maxTitle, artist: "", album: "", durationSeconds: 604_800,
                                              discNumber: 65_535, trackNumber: 1, year: 9_999, genres: genres)
        #expect(throws: (any Error).self) { _ = try ProtectedOfflinePresentation(title: maxTitle + "X", artist: "", album: "") }
        #expect(throws: (any Error).self) { _ = try ProtectedOfflinePresentation(title: "Bad\nTitle", artist: "", album: "") }
        #expect(throws: (any Error).self) { _ = try ProtectedOfflinePresentation(title: "", artist: "", album: "", genres: genres + ["x"]) }
        #expect(throws: (any Error).self) { _ = try ProtectedOfflinePresentation(title: "", artist: "", album: "", durationSeconds: .infinity) }
        let id = UUID()
        let rows = try (0..<4_096).map { index in
            try ProtectedOfflineLibraryOccurrence(id: UUID(), ordinal: index, selectedArtifactID: id,
                                                  capturedSourceIntent: .downloadedOnly, availability: .ready)
        }
        _ = try ProtectedOfflineLibraryQueue(occurrences: rows, capturedCurrentOccurrenceID: rows[2].id, capturedPositionSeconds: 2)
        #expect(throws: (any Error).self) { _ = try ProtectedOfflineLibraryQueue(occurrences: rows + [rows[0]]) }
        #expect(throws: (any Error).self) { _ = try ProtectedOfflineLibraryQueue(occurrences: rows, capturedCurrentOccurrenceID: UUID()) }
    }
}
