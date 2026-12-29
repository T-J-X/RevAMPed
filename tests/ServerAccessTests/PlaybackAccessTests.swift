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
    private var rows: String?
    func catalog(_ rows: String) { self.rows = rows }
    private var metadataBytes: Int64? = 8
    private var decisionBytes: Int64?
    func declare(metadata: Int64?, decision: Int64?) {
        metadataBytes = metadata
        decisionBytes = decision
    }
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
        case "/library/sections/2/all", "/playlists/9/items":
            guard let rows else { throw MusicError.invalidResponse }
            data = rows
        case "/library/metadata/3":
            metadata += 1
            let size = metadataBytes.map { ",\"size\":\($0)" } ?? ""
            data = #"{"MediaContainer":{"size":1,"Metadata":[{"ratingKey":"3","librarySectionID":"2","Media":[{"Part":[{"id":"4","key":"/library/parts/4/a.bin"\#(size)}]}]}]}}"#
        case "/music/:/transcode/universal/decision":
            if rejectDecision {
                rejectDecision = false
                return .init(data: Data(), status: 401, headers: [:])
            }
            let size = decisionBytes.map { ",\"size\":\($0)" } ?? ""
            data = #"{"MediaContainer":{"generalDecisionCode":1000,"Metadata":[{"Media":[{"Part":[{"id":"4","decision":"directplay"\#(size)}]}]}]}}"#
        default:
            Issue.record("Unexpected path in isolated client")
            throw MusicError.invalidResponse
        }
        guard data.utf8.count <= maximumBytes else { throw MusicError.invalidResponse }
        return .init(data: Data(data.utf8), status: 200, headers: [:])
    }
}

/// A bad first reply must never contribute either bytes or an If-Range validator.
/// The optional gate lets a tail arrive while a valid earlier request is pending.
private actor OriginalRanges {
    let wrongTotal: Int64
    let gate: Gate?
    private(set) var conditions: [String?] = []
    init(wrongTotal: Int64, gate: Gate?) { self.wrongTotal = wrongTotal; self.gate = gate }

    func send(_ request: URLRequest, count: Int64) async throws -> MediaRangeResponse {
        let index = conditions.count
        conditions.append(request.value(forHTTPHeaderField: "If-Range"))
        let bounds = index == 1 ? "4-7" : "0-3"
        guard count == 4, request.value(forHTTPHeaderField: "Range") == "bytes=\(bounds)" else {
            throw MusicError.invalidResponse
        }
        if index == 0, let gate { await gate.hold() }
        let wrong = index == (gate == nil ? 0 : 1)
        return .init(statusCode: 206, contentRange: "bytes \(bounds)/\(wrong ? wrongTotal : 8)",
                     entityTag: wrong ? "\"wrong\"" : "\"original\"", mimeType: nil,
                     data: Data(repeating: wrong ? 0 : 1, count: 4))
    }
}

@Suite("Plex and range loader grant lifetime", .serialized)
@MainActor
struct PlaybackAccessTests {
    private let track = Track(id: .init(account: "p1", server: "s1", library: "2", key: "3"),
                              title: "Fixture", artist: "Fixture", album: "Fixture",
                              artworkPath: "/library/metadata/3/thumb",
                              parts: [.init(id: "4", path: "/library/parts/4/a.bin", size: 8)])

    private enum Shelf: CaseIterable, Sendable { case library, playlist }

    /// Exercise the real page and playlist decoders before the grant and decision.
    /// An invalid secondary version cannot replace a valid primary or break the page.
    private func catalogTrack(_ shelf: Shelf, size: String?, alternate: String,
                              script: Script, client: PlexClient) async throws -> Track {
        let field = size.map { ",\"size\":\($0)" } ?? ""
        let rows = #"""
        {"MediaContainer":{"offset":0,"size":1,"totalSize":1,"Metadata":[
            {"ratingKey":"3","playlistItemID":"5","librarySectionID":"2","type":"track","Media":[
                {"Part":[{"id":"4","key":"/library/parts/4/a.bin"\#(field)}]},
                {"Part":[{"id":"6","key":"/library/parts/6/b.bin","size":\#(alternate)}]}
            ]}
        ]}}
        """#
        await script.catalog(rows)
        switch shelf {
        case .library:
            let page = try await client.tracks(server: .init(id: "s1", name: "Fixture", connections: []),
                                               library: .init(id: "2", title: "Music"))
            return try #require(page.items.first)
        case .playlist:
            let playlist = MusicPlaylist(id: .init(account: "p1", server: "s1", library: "2", key: "9"), title: "Fixture")
            let entries = try await client.playlistEntries(playlist: playlist)
            return try #require(entries.first?.track)
        }
    }

    @Test(arguments: Shelf.allCases)
    private func anInvalidPrimarySizeCannotBecomeAnOmission(shelf: Shelf) async throws {
        let script = Script()
        await script.declare(metadata: nil, decision: nil)
        let client = PlexClient(transport: script, credentialStore: try MemoryAccount())
        for bad in ["null", "true", "0", "-1", "\"\"", "\"08\"", "\"+8\"", "\"8 \"", "\"8.0\"",
                    "8.5", "8.00000000000000001", "9223372036854775808", "{}", "[]"] {
            do {
                _ = try await catalogTrack(shelf, size: bad, alternate: "8", script: script, client: client)
                Issue.record("Admitted a malformed primary part size \(bad)")
            } catch PlexError.incompatibleResponse {}
        }
        #expect(await script.metadata == 0)
    }

    @Test(arguments: Shelf.allCases)
    private func validOrAbsentPrimarySizeSurvivesAnInvalidAlternate(shelf: Shelf) async throws {
        let script = Script()
        await script.declare(metadata: nil, decision: nil)
        let client = PlexClient(transport: script, credentialStore: try MemoryAccount())
        let sizes: [(String?, Int64?)] = [(nil, nil), ("8", 8), ("\"8\"", 8), (String(Int64.max), .max)]
        for (field, expected) in sizes {
            let decoded = try await catalogTrack(shelf, size: field, alternate: "-1", script: script, client: client)
            #expect(decoded.parts.map(\.id) == ["4"])
            #expect(decoded.parts.first?.size == expected)
            let request = try await client.mediaRequest(track: decoded, download: false)
            #expect(request.expectedOriginalBytes == expected)
        }
    }

    private enum DeclaredLength: CaseIterable, Sendable {
        case catalogue, metadata, decision, all
        var catalogue: Int64? { self == .catalogue || self == .all ? 8 : nil }
        var metadata: Int64? { self == .metadata || self == .all ? 8 : nil }
        var decision: Int64? { self == .decision || self == .all ? 8 : nil }
    }

    private enum FirstReply: CaseIterable, Sendable { case shortened, extended, tailWhileHeadIsHeld }

    private func fixtureTrack(bytes: Int64?) -> Track {
        var original = track
        original.parts = [.init(id: "4", path: "/library/parts/4/a.bin", size: bytes)]
        return original
    }

    @Test(arguments: DeclaredLength.allCases, FirstReply.allCases)
    private func aContradictoryFirstRangeCannotClaimTheOriginal(size: DeclaredLength, reply: FirstReply) async throws {
        let script = Script()
        await script.declare(metadata: size.metadata, decision: size.decision)
        let client = PlexClient(transport: script, credentialStore: try MemoryAccount())
        let request = try await client.mediaRequest(track: fixtureTrack(bytes: size.catalogue), download: false)
        let gate = reply == .tailWhileHeadIsHeld ? Gate() : nil
        let source = OriginalRanges(wrongTotal: reply == .shortened ? 4 : 12, gate: gate)
        let reader = try AuthorizedMediaLoader(authorization: request, transport: { request, count in
            try await source.send(request, count: count)
        })
        defer { reader.cancel() }
        let head = Task {
            var received = Data()
            try await reader.readRange(offset: 0, count: 4) { received.append($0.data) }
            return received
        }
        if let gate {
            try await gate.waitForArrival()
            do {
                try await reader.readRange(offset: 4, count: 4) { _ in Issue.record("Delivered the mismatched tail") }
                Issue.record("A conflicting tail range established the length")
            } catch { #expect(error as? MusicError == .invalidResponse) }
            #expect(reader.rangeConsistency == .notStarted)
            await gate.open()
            #expect(try await head.value == Data(repeating: 1, count: 4))
        } else {
            do {
                _ = try await head.value
                Issue.record("A conflicting head range established the length")
            } catch { #expect(error as? MusicError == .invalidResponse) }
            #expect(reader.rangeConsistency == .notStarted)
            var retried = Data()
            try await reader.readRange(offset: 4, count: 4) { retried.append($0.data) }
            #expect(retried == Data(repeating: 1, count: 4))
        }
        #expect(await source.conditions == [nil, nil])
        #expect(reader.rangeConsistency == .strongValidator)
        try await reader.readRange(offset: 0, count: 4) { #expect($0.range.total == 8) }
        #expect(await source.conditions == [nil, nil, "\"original\""])
        #expect(request.isCurrent)
        try await client.signOut()
        #expect(!request.isCurrent)
    }

    @Test(arguments: [Int64(4), 8, 12, Int64.max])
    func missingPartLengthAllowsTheServerToEstablishItOnce(total: Int64) async throws {
        let script = Script()
        await script.declare(metadata: nil, decision: nil)
        let client = PlexClient(transport: script, credentialStore: try MemoryAccount())
        let request = try await client.mediaRequest(track: fixtureTrack(bytes: nil), download: false)
        let reader = try AuthorizedMediaLoader(authorization: request, transport: { request, _ in
            let length = request.value(forHTTPHeaderField: "If-Range") == nil ? total : (total == 4 ? 8 : 4)
            return .init(statusCode: 206, contentRange: "bytes 0-3/\(length)", entityTag: "\"one\"",
                         mimeType: nil, data: Data(repeating: 0, count: 4))
        })
        defer { reader.cancel() }
        var observed: Int64?
        try await reader.readRange(offset: 0, count: 4) { observed = $0.range.total }
        #expect(observed == total)
        do {
            try await reader.readRange(offset: 0, count: 4) { _ in Issue.record("Delivered a different length") }
            Issue.record("Accepted a later contradictory length")
        } catch { #expect(error as? MusicError == .invalidResponse) }
        #expect(reader.rangeConsistency == .strongValidator)
    }

    @Test(arguments: [Int64(0), -1, Int64.min])
    func anExplicitInvalidCatalogueSizeCannotBecomeAnUnknownLength(bytes: Int64) async throws {
        let script = Script()
        await script.declare(metadata: nil, decision: nil)
        let client = PlexClient(transport: script, credentialStore: try MemoryAccount())
        do {
            _ = try await client.mediaRequest(track: fixtureTrack(bytes: bytes), download: false)
            Issue.record("Nonpositive original length reached playback")
        } catch { #expect(error as? PlexError == .incompatibleResponse) }
    }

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
