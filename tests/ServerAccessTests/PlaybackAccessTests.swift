import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Synchronization
import Testing
import RevAMPedDomain
@testable import PlexKit
@testable import PlaybackKit

/// Real client and range admission. No network sessions are dispatched.
private final class MemoryAccount: CredentialStore {
    private let value: Mutex<Data?>
    init() throws {
        let device = DeviceCredentials(clientID: "generated", keyID: "test", privateKey: Data(repeating: 2, count: 32),
            accountID: "p1", accountToken: "synthetic", tokenExpiresAt: .distantFuture)
        value = Mutex(try JSONEncoder().encode(device))
    }
    func read() -> Data? { value.withLock { $0 } }
    func write(_ data: Data) { value.withLock { $0 = data } }
    func remove() { value.withLock { $0 = nil } }
}

private actor Gate {
    private var reached = false
    private var released = false
    func hold() async {
        reached = true
        while !released { await Task.yield() }
    }
    func waitForArrival() async throws {
        let clock = ContinuousClock()
        let end = clock.now.advanced(by: .seconds(5))
        while !reached {
            guard clock.now < end else { released = true; throw MusicError.serverUnavailable }
            try await Task.sleep(for: .milliseconds(1))
        }
    }
    func open() { released = true }
}

private actor Script: PlexTransport {
    private(set) var discoveries = 0
    private(set) var metadata = 0
    private(set) var identities = 0
    private var failures = 0
    private var held: Gate?
    private var rejectDecision = false
    func suspendNextDiscovery(_ gate: Gate) { held = gate }
    func failNext(_ count: Int) { failures = count }
    func changeGrantBeforeDecision() { rejectDecision = true }

    func send(_ request: URLRequest, maximumBytes: Int) async throws -> HTTPResult {
        let data: String
        switch request.url?.path {
        case "/api/v2/resources":
            discoveries += 1
            let grant = discoveries
            if let gate = held {
                held = nil
                await gate.hold()
            }
            if failures > 0 {
                failures -= 1
                return .init(data: Data(), status: 503, headers: [:])
            }
            data = #"[{"clientIdentifier":"s1","name":"Test","provides":"server","accessToken":"synthetic-\#(grant)","connections":[{"uri":"https://box.example.test:32400","local":true,"relay":false}]}]"#
        case "/identity":
            identities += 1
            #expect(request.value(forHTTPHeaderField: "X-Plex-Token") == nil)
            data = #"{"MediaContainer":{"machineIdentifier":"s1","version":"fixture"}}"#
        case "/library/metadata/3":
            metadata += 1
            data = #"{"MediaContainer":{"size":1,"Metadata":[{"ratingKey":"3","librarySectionID":"2","Media":[{"Part":[{"id":"4","key":"/library/parts/4/a.bin","size":8}]}]}]}}"#
        case "/music/:/transcode/universal/decision":
            if rejectDecision {
                rejectDecision = false
                return .init(data: Data(), status: 401, headers: [:])
            }
            data = #"{"MediaContainer":{"generalDecisionCode":1000,"Metadata":[{"Media":[{"Part":[{"id":"4","decision":"directplay"}]}]}]}}"#
        default:
            Issue.record("Unexpected path in isolated client")
            throw MusicError.invalidResponse
        }
        guard data.utf8.count <= maximumBytes else { throw MusicError.invalidResponse }
        return .init(data: Data(data.utf8), status: 200, headers: [:])
    }
}

@Suite("Plex and range loader grant lifetime", .serialized)
@MainActor
struct PlaybackAccessTests {
    private let track = Track(id: .init(account: "p1", server: "s1", library: "2", key: "3"),
                              title: "Fixture", artist: "Fixture", album: "Fixture",
                              artworkPath: "/library/metadata/3/thumb",
                              parts: [.init(id: "4", path: "/library/parts/4/a.bin", size: 8)])

    @Test(arguments: [401, 498, 403], [true, false])
    func denialWhileCancelledPreventsFurtherRangesAndReusesNoRejectedServer(status: Int, throwsError: Bool) async throws {
        let script = Script()
        let client = PlexClient(transport: script, credentialStore: try MemoryAccount())
        let request = try await client.mediaRequest(track: track, download: false)
        let cover = try #require(try await client.artworkRequest(track: track))
        #expect(String(reflecting: request) == "AuthorizedRequest(redacted)")
        #expect(Mirror(reflecting: request).children.isEmpty)
        let gate = Gate()
        let reader = try AuthorizedMediaLoader(authorization: request, transport: { _, _ in
            await gate.hold()
            if throwsError { throw status == 403 ? MusicError.forbidden : MusicError.authenticationRequired }
            return .init(statusCode: status, contentRange: nil, entityTag: nil, mimeType: nil, data: Data())
        })
        defer { reader.cancel() }
        let first = Task {
            try await reader.readRange(offset: 0, count: 4) { _ in Issue.record("Denied data was delivered") }
        }
        try await gate.waitForArrival()
        first.cancel()
        await gate.open()
        do { try await first.value; Issue.record("Cancelled read succeeded") }
        catch is CancellationError {}
        #expect(cover.isCurrent == (status == 403))
        #expect(request.isCurrent == (status == 403))
        do {
            try await reader.readRange(offset: 4, count: 4) { _ in Issue.record("Denied loader was reused") }
            Issue.record("A second range succeeded")
        } catch {
            #expect(error as? MusicError == (status == 403 ? .forbidden : .authenticationRequired))
        }
        if status != 403 {
            await script.failNext(2)
            for _ in 0..<2 {
                do {
                    _ = try await client.mediaRequest(track: track, download: false)
                    Issue.record("Rediscovery outage reused a rejected grant")
                } catch { #expect(error as? MusicError == .serverUnavailable) }
            }
            #expect(await script.metadata == 1)
        }
        let next = try await client.mediaRequest(track: track, download: false)
        #expect(await script.discoveries == (status == 403 ? 1 : 4))
        #expect(next.isCurrent)
        if status != 403 {
            #expect(!cover.observeResponse(status: 401))
            #expect(next.isCurrent)
        }
        try await client.signOut()
        #expect(!next.isCurrent)
    }

    @Test func olderResourceReplyCannotResurrectARejectedGrant() async throws {
        let script = Script()
        let client = PlexClient(transport: script, credentialStore: try MemoryAccount())
        let request = try await client.mediaRequest(track: track, download: false)
        let gate = Gate()
        await script.suspendNextDiscovery(gate)
        let refreshing = Task { try await client.servers() }
        try await gate.waitForArrival()
        #expect(request.observeResponse(status: 498))
        await gate.open()
        do { _ = try await refreshing.value; Issue.record("Old discovery was accepted") }
        catch is CancellationError {}
        #expect(!request.isCurrent)
        let renewed = try #require(try await client.artworkRequest(track: track))
        #expect(renewed.isCurrent)
        #expect(await script.discoveries == 3)
        #expect(await script.identities == 1)
    }

    @Test func playbackDecisionCannotMixMetadataAcrossGrants() async throws {
        let script = Script()
        let client = PlexClient(transport: script, credentialStore: try MemoryAccount())
        await script.changeGrantBeforeDecision()
        do {
            _ = try await client.mediaRequest(track: track, download: false)
            Issue.record("Cross-grant decision created a playable URL")
        } catch is CancellationError {}
        let fresh = try await client.mediaRequest(track: track, download: false)
        #expect(fresh.isCurrent)
        #expect(await script.discoveries == 2)
        #expect(await script.metadata == 2)
    }

    @Test func successfulReadHeldAcrossSignOutCannotPublishBytes() async throws {
        let script = Script()
        let client = PlexClient(transport: script, credentialStore: try MemoryAccount())
        let grant = try await client.mediaRequest(track: track, download: false)
        let gate = Gate()
        let loader = try AuthorizedMediaLoader(authorization: grant, transport: { _, _ in
            await gate.hold()
            return .init(statusCode: 206, contentRange: "bytes 0-3/8", entityTag: "\"v1\"",
                         mimeType: "application/octet-stream", data: Data([0, 1, 2, 3]))
        })
        defer { loader.cancel() }
        let read = Task {
            try await loader.readRange(offset: 0, count: 4) { _ in Issue.record("Retired bytes reached output") }
        }
        try await gate.waitForArrival()
        try await client.signOut()
        await gate.open()
        do { try await read.value; Issue.record("A retired operation succeeded") }
        catch is CancellationError {}
        #expect(!grant.isCurrent)
        #expect(loader.rangeConsistency == .notStarted)
    }
}
