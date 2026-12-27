import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import RevAMPedDomain
import Synchronization
import Testing
@testable import PlexKit

@Suite("Client-owned receiver transport authorization", .serialized)
struct ReceiverMediaAuthorizationTests {
    @Test(arguments: [ReceiverMediaRequestPurpose.directPlayOriginal, .downloadOriginal])
    func originalPolicyAndBoundedReadUseOnlyTheIssuingTransport(purpose: ReceiverMediaRequestPurpose) async throws {
        let f = try ReceiverFixture()
        let authorization = try await f.client.receiverMediaAuthorization(track: f.track, purpose: purpose)
        let saved = try f.credentials.read()
        #expect(authorization.mediaID == f.track.id && authorization.partID == "11")
        #expect(authorization.purpose == purpose && authorization.isCurrent)
        #expect(String(describing: authorization) == "ReceiverMediaAuthorization")
        #expect(Mirror(reflecting: authorization).children.isEmpty)
        let response = try await f.client.readReceiverMedia(authorization, range: 0...3)
        #expect(response.data == Data([1, 2, 3, 4]) && response.status == 206)
        #expect(response.headers == ["content-range": "bytes 0-3/4", "content-length": "4", "etag": "\"fixture-v1\""])
        let calls = await f.transport.calls
        #expect(calls.filter { $0.path == ReceiverFixture.metadata }.count == 1)
        #expect(calls.filter { $0.path == ReceiverFixture.decision }.count == (purpose == .directPlayOriginal ? 1 : 0))
        let part = try #require(calls.last)
        #expect(part.path == ReceiverFixture.part && part.host == "media.example.test")
        #expect(part.range == "bytes=0-3" && part.encoding == "identity" && part.maximumBytes == 4)
        #expect(part.token == "fixture-server-a" && part.download == (purpose == .downloadOriginal))
        #expect(try f.credentials.read() == saved)
    }

    @Test(arguments: [false, true])
    func actualInnerDispatchAdmissionRejectsRetirementOrCancellationBeforeSend(cancel: Bool) async throws {
        let f = try ReceiverFixture()
        let authorization = try await f.client.receiverMediaAuthorization(track: f.track, purpose: .directPlayOriginal)
        let hold = ReceiverHold()
        authorization.lifetime.holdNextDispatch { await hold.wait() }
        let outcome = ReceiverOutcome<ReceiverMediaResponse>()
        let task = Task {
            do { outcome.finish(.success(try await f.client.readReceiverMedia(authorization, range: 0...3))) }
            catch { outcome.finish(.failure(error)) }
        }
        do {
            try await receiverWait { hold.entered }
            #expect(await f.transport.partCount == 0)
            if cancel { task.cancel() } else { f.client.retireReceiverMediaAuthorizations() }
            hold.open(); try await receiverWait { outcome.completed }; await task.value
            guard case .failure(let error) = try #require(outcome.result) else { Issue.record("Unadmitted read published bytes"); return }
            #expect(error is CancellationError)
            // This real count, not only rejected publication, detects inner-guard omission.
            #expect(await f.transport.partCount == 0)
            let fresh = try await f.client.receiverMediaAuthorization(track: f.track, purpose: .directPlayOriginal)
            #expect(try await f.client.readReceiverMedia(fresh, range: 0...3).data == Data([1, 2, 3, 4]))
            #expect(await f.transport.partCount == 1)
        } catch {
            task.cancel(); hold.open(); try await receiverWait { outcome.completed }; await task.value; throw error
        }
    }

    @Test func foreignClientCannotDispatchAnOtherwiseCurrentAuthorization() async throws {
        let a = try ReceiverFixture(), b = try ReceiverFixture()
        let authorization = try await a.client.receiverMediaAuthorization(track: a.track, purpose: .directPlayOriginal)
        await #expect(throws: CancellationError.self) { _ = try await b.client.readReceiverMedia(authorization, range: 0...3) }
        #expect(await b.transport.calls.isEmpty)
        #expect(authorization.isCurrent)
    }

    @Test func protectedHomeIsLockedAndBootstrapCannotImpersonateTheSelectedPerson() async throws {
        let f = try ReceiverFixture(home: true)
        let saved = try f.credentials.read()
        await #expect(throws: PlexError.homeProfileSelectionRequired) {
            _ = try await f.client.receiverMediaAuthorization(track: f.track, purpose: .directPlayOriginal)
        }
        #expect(await f.transport.calls.isEmpty)
        _ = try await f.client.homeMembers()
        await #expect(throws: PlexError.homePINRequired) { _ = try await f.client.selectHomeMember(id: "2") }
        #expect(await f.transport.calls.count == 1)
        _ = try await f.client.selectHomeMember(id: "2", pin: "0000")
        let before = await f.transport.calls.count
        let bootstrapTrack = ReceiverFixture.track(account: "fixture-account")
        await #expect(throws: MusicError.authenticationRequired) {
            _ = try await f.client.receiverMediaAuthorization(track: bootstrapTrack, purpose: .directPlayOriginal)
        }
        #expect(await f.transport.calls.count == before)
        #expect(try await f.client.restoredAuthorizationAccountID() == "fixture-account")
        #expect(await f.client.activeProfileSession()?.profileID == "2")
        // The genuine lock intent is persisted; selected profile credentials are not.
        let after = try #require(try f.credentials.read())
        #expect(!String(decoding: after, as: UTF8.self).contains("fixture-person-2"))
        #expect(try PlexWire.decode(try #require(saved)) == PlexWire.decode(after))
    }

    @Test(arguments: ReceiverResourceChange.allCases)
    private func resourceABAReplacesLifetimeEvenWhenTheFinalPrincipalAndOriginMatch(change: ReceiverResourceChange) async throws {
        let f = try ReceiverFixture()
        let old = try await f.client.receiverMediaAuthorization(track: f.track, purpose: .directPlayOriginal)
        await f.transport.changeResources(change, changed: true)
        _ = try await f.client.servers()
        #expect(!old.isCurrent)
        await f.transport.changeResources(change, changed: false)
        _ = try await f.client.servers()
        let count = await f.transport.partCount
        await #expect(throws: CancellationError.self) { _ = try await f.client.readReceiverMedia(old, range: 0...3) }
        #expect(await f.transport.partCount == count)
        let fresh = try await f.client.receiverMediaAuthorization(track: f.track, purpose: .directPlayOriginal)
        #expect(fresh.isCurrent && !old.isCurrent)
        #expect(try await f.client.readReceiverMedia(fresh, range: 0...3).data == Data([1, 2, 3, 4]))
    }

    @Test(arguments: [false, true])
    func failedResourceOrAccountRefreshRetiresBeforeItsAwaitFails(accountRefresh: Bool) async throws {
        let f = try ReceiverFixture()
        let old = try await f.client.receiverMediaAuthorization(track: f.track, purpose: .downloadOriginal)
        await f.transport.failRefresh(account: accountRefresh)
        if accountRefresh { f.clock.advance(by: 86_400) }
        await #expect(throws: MusicError.serverUnavailable) { _ = try await f.client.servers() }
        #expect(!old.isCurrent)
        let count = await f.transport.partCount
        await #expect(throws: CancellationError.self) { _ = try await f.client.readReceiverMedia(old, range: 0...3) }
        #expect(await f.transport.partCount == count)
        #expect(try await f.client.restoredAuthorizationAccountID() == "fixture-account")
    }

    @Test(arguments: ReceiverRetirement.allCases, [false, true])
    private func admittedHeldSuccessAndErrorCannotPublishAfterRetirement(retirement: ReceiverRetirement, failed: Bool) async throws {
        let f = try ReceiverFixture(home: retirement == .homeABA || retirement == .homeLock)
        if retirement == .homeABA || retirement == .homeLock {
            _ = try await f.client.homeMembers()
            _ = try await f.client.selectHomeMember(id: "2", pin: "0000")
        }
        let authorization = try await f.client.receiverMediaAuthorization(track: f.track, purpose: .directPlayOriginal)
        let hold = ReceiverHold()
        await f.transport.holdPart(hold, failed: failed)
        let outcome = ReceiverOutcome<ReceiverMediaResponse>()
        let task = Task {
            do { outcome.finish(.success(try await f.client.readReceiverMedia(authorization, range: 0...3))) }
            catch { outcome.finish(.failure(error)) }
        }
        do {
            try await receiverWait { hold.entered }
            switch retirement {
            case .cancel: task.cancel()
            case .signOut: try await f.client.signOut()
            case .explicit: f.client.retireReceiverMediaAuthorizations()
            case .homeLock: try await f.client.requireHomeProfileSelection()
            case .homeABA:
                _ = try await f.client.selectHomeMember(id: "3")
                _ = try await f.client.selectHomeMember(id: "2", pin: "0000")
            case .resourceABA:
                await f.transport.changeResources(.token, changed: true); _ = try await f.client.servers()
                await f.transport.changeResources(.token, changed: false); _ = try await f.client.servers()
            }
            hold.open()
            try await receiverWait { outcome.completed }
            await task.value
            guard case .failure(let error) = try #require(outcome.result) else {
                Issue.record("Retired read published bytes"); return
            }
            #expect(error is CancellationError)
            #expect(await f.transport.partCount == 1)
            if retirement == .cancel { #expect(authorization.isCurrent) }
            else { #expect(!authorization.isCurrent) }
            if retirement == .signOut { #expect(try f.credentials.read() == nil) }
            else { #expect(try await f.client.restoredAuthorizationAccountID() == "fixture-account") }
        } catch {
            task.cancel(); hold.open()
            try await receiverWait { outcome.completed }; await task.value
            throw error
        }
    }

    @Test(arguments: [false, true])
    func resourcesChangingDuringHeldFreshMetadataCannotIssueARequest(failed: Bool) async throws {
        let f = try ReceiverFixture()
        _ = try await f.client.servers()
        _ = try await f.client.libraries(server: ReceiverFixture.server)
        let hold = ReceiverHold()
        await f.transport.holdMetadata(hold, failed: failed)
        let outcome = ReceiverOutcome<ReceiverMediaAuthorization>()
        let task = Task {
            do { outcome.finish(.success(try await f.client.receiverMediaAuthorization(track: f.track, purpose: .directPlayOriginal))) }
            catch { outcome.finish(.failure(error)) }
        }
        do {
            try await receiverWait { hold.entered }
            await f.transport.changeResources(.token, changed: true); _ = try await f.client.servers()
            await f.transport.changeResources(.token, changed: false); _ = try await f.client.servers()
            let fresh = try await f.client.receiverMediaAuthorization(track: f.track, purpose: .directPlayOriginal)
            hold.open(); try await receiverWait { outcome.completed }; await task.value
            guard case .failure(let error) = try #require(outcome.result) else {
                Issue.record("Obsolete metadata issued an authorization"); return
            }
            #expect(error is CancellationError)
            #expect(await f.transport.partCount == 0)
            #expect(fresh.isCurrent)
            #expect(try await f.client.readReceiverMedia(fresh, range: 0...3).data == Data([1, 2, 3, 4]))
        } catch {
            task.cancel(); hold.open(); try await receiverWait { outcome.completed }; await task.value
            throw error
        }
    }

    @Test(arguments: ReceiverMediaDefect.allCases)
    private func existingSectionPartDecisionAndOriginGatesStillRefuseTheCapability(defect: ReceiverMediaDefect) async throws {
        let f = try ReceiverFixture()
        await f.transport.setDefect(defect)
        var track = f.track
        if defect == .origin {
            let part = try #require(track.parts.first)
            track.parts = [.init(id: part.id, path: "https://foreign.example.test/library/parts/11/file.flac",
                                 size: part.size, quality: part.quality)]
        }
        if let expected = defect.expected as? MusicError {
            await #expect(throws: expected) { _ = try await f.client.receiverMediaAuthorization(track: track, purpose: .directPlayOriginal) }
        } else {
            let expected = try #require(defect.expected as? PlexError)
            await #expect(throws: expected) { _ = try await f.client.receiverMediaAuthorization(track: track, purpose: .directPlayOriginal) }
        }
        #expect(await f.transport.partCount == 0)
        #expect(try await f.client.restoredAuthorizationAccountID() == "fixture-account")
    }

    @Test(arguments: [401, 403, 498, 302, 500, 204])
    func aServerResponseIsRequiredAndFailureNeverRetriesOrReauthenticates(status: Int) async throws {
        let f = try ReceiverFixture()
        let authorization = try await f.client.receiverMediaAuthorization(track: f.track, purpose: .downloadOriginal)
        let before = await f.transport.calls.count
        await f.transport.partStatus(status)
        await #expect(throws: (any Error).self) { _ = try await f.client.readReceiverMedia(authorization, range: 0...3) }
        #expect(await f.transport.calls.count == before + 1)
        #expect(!authorization.isCurrent)
        #expect(try await f.client.restoredAuthorizationAccountID() == "fixture-account")
    }

    @Test(arguments: [false, true])
    func boundedResponseAndIdentityEncodingAreEnforcedForInjectedTransport(oversized: Bool) async throws {
        let f = try ReceiverFixture()
        let authorization = try await f.client.receiverMediaAuthorization(track: f.track, purpose: .directPlayOriginal)
        await f.transport.badResponse(oversized: oversized)
        await #expect(throws: (any Error).self) { _ = try await f.client.readReceiverMedia(authorization, range: 0...3) }
        #expect(!authorization.isCurrent)
        #expect(await f.transport.partCount == 1)
    }

    @Test(arguments: [(-1)...3, 0...262_144, 0...Int64.max] as [ClosedRange<Int64>])
    func invalidRangesNeverDispatch(range: ClosedRange<Int64>) async throws {
        let f = try ReceiverFixture()
        let authorization = try await f.client.receiverMediaAuthorization(track: f.track, purpose: .directPlayOriginal)
        await #expect(throws: MusicError.invalidResponse) { _ = try await f.client.readReceiverMedia(authorization, range: range) }
        #expect(await f.transport.partCount == 0)
        #expect(authorization.isCurrent)
    }

    @Test func aLegacyEndpointTransportFailureRetiresTheReceiverAuthorization() async throws {
        let f = try ReceiverFixture()
        let authorization = try await f.client.receiverMediaAuthorization(track: f.track, purpose: .directPlayOriginal)
        await f.transport.failSections()
        await #expect(throws: MusicError.serverUnavailable) { _ = try await f.client.libraries(server: ReceiverFixture.server) }
        #expect(!authorization.isCurrent)
        await #expect(throws: CancellationError.self) { _ = try await f.client.readReceiverMedia(authorization, range: 0...3) }
        #expect(await f.transport.partCount == 0)
    }
    @Test func obsoleteNoncePreflightErrorIsCancellationAfterSignOut() async throws {
        let f = try ReceiverFixture()
        f.clock.advance(by: 86_400)
        let hold = ReceiverHold()
        await f.transport.holdPreflight(hold, nonce: true)
        let outcome = ReceiverOutcome<ReceiverMediaAuthorization>()
        let task = Task {
            do { outcome.finish(.success(try await f.client.receiverMediaAuthorization(track: f.track, purpose: .directPlayOriginal))) }
            catch { outcome.finish(.failure(error)) }
        }
        do {
            try await receiverWait { hold.entered }
            try await f.client.signOut()
            hold.open(); try await receiverWait { outcome.completed }; await task.value
            guard case .failure(let error) = try #require(outcome.result) else { Issue.record("Signed-out preflight issued authorization"); return }
            #expect(error is CancellationError)
            #expect(try f.credentials.read() == nil)
            #expect(await f.transport.partCount == 0)
        } catch {
            task.cancel(); hold.open(); try await receiverWait { outcome.completed }; await task.value; throw error
        }
    }

    @Test(arguments: [false, true])
    func obsoleteIdentityPreflightErrorCannotRetireNewHomeAuthority(profileChange: Bool) async throws {
        let f = try ReceiverFixture(home: true)
        _ = try await f.client.homeMembers()
        _ = try await f.client.selectHomeMember(id: "2", pin: "0000")
        let hold = ReceiverHold()
        await f.transport.holdPreflight(hold, nonce: false)
        let outcome = ReceiverOutcome<ReceiverMediaAuthorization>()
        let task = Task {
            do { outcome.finish(.success(try await f.client.receiverMediaAuthorization(track: f.track, purpose: .directPlayOriginal))) }
            catch { outcome.finish(.failure(error)) }
        }
        do {
            try await receiverWait { hold.entered }
            if profileChange {
                _ = try await f.client.selectHomeMember(id: "3")
                _ = try await f.client.selectHomeMember(id: "2", pin: "0000")
            } else {
                await f.transport.changeResources(.token, changed: true); _ = try await f.client.servers()
                await f.transport.changeResources(.token, changed: false); _ = try await f.client.servers()
            }
            let fresh = try await f.client.receiverMediaAuthorization(track: f.track, purpose: .directPlayOriginal)
            #expect(fresh.isCurrent)
            hold.open(); try await receiverWait { outcome.completed }; await task.value
            guard case .failure(let error) = try #require(outcome.result) else { Issue.record("Obsolete identity issued authorization"); return }
            #expect(error is CancellationError)
            #expect(fresh.isCurrent)
            #expect(try await f.client.readReceiverMedia(fresh, range: 0...3).data == Data([1, 2, 3, 4]))
            #expect(await f.client.activeProfileSession()?.profileID == "2")
        } catch {
            task.cancel(); hold.open(); try await receiverWait { outcome.completed }; await task.value; throw error
        }
    }

    @Test func aHomeAuthorizationIssuedDuringBootstrapRefreshRetiresAtActualTokenPublication() async throws {
        let f = try ReceiverFixture(home: true)
        _ = try await f.client.homeMembers()
        _ = try await f.client.selectHomeMember(id: "2", pin: "0000")
        f.clock.advance(by: 86_400)
        let hold = ReceiverHold()
        await f.transport.holdNonceRefresh(hold)
        let outcome = ReceiverOutcome<[PlexHomeMember]>()
        let task = Task {
            do { outcome.finish(.success(try await f.client.homeMembers())) }
            catch { outcome.finish(.failure(error)) }
        }
        do {
            try await receiverWait { hold.entered }
            // Home authority remains genuine while the separate bootstrap renewal is pending.
            let old = try await f.client.receiverMediaAuthorization(track: f.track, purpose: .directPlayOriginal)
            #expect(old.isCurrent)
            hold.open(); try await receiverWait { outcome.completed }; await task.value
            guard case .success(let members) = try #require(outcome.result) else { Issue.record("Current bootstrap renewal failed"); return }
            #expect(members.count == 2)
            #expect(!old.isCurrent)
            await #expect(throws: CancellationError.self) { _ = try await f.client.readReceiverMedia(old, range: 0...3) }
            #expect(await f.transport.partCount == 0)
            #expect(await f.client.activeProfileSession()?.profileID == "2")
            let fresh = try await f.client.receiverMediaAuthorization(track: f.track, purpose: .directPlayOriginal)
            #expect(try await f.client.readReceiverMedia(fresh, range: 0...3).data == Data([1, 2, 3, 4]))
        } catch {
            task.cancel(); hold.open(); try await receiverWait { outcome.completed }; await task.value; throw error
        }
    }
}

private enum ReceiverResourceChange: String, CaseIterable, Sendable { case endpoint, token, access }
private enum ReceiverRetirement: String, CaseIterable, Sendable { case cancel, signOut, explicit, homeLock, homeABA, resourceABA }
private enum ReceiverFixtureError: Error { case timeout, unexpectedRequest }
private enum ReceiverMediaDefect: String, CaseIterable, Sendable {
    case section, part, decision, origin
    var expected: any Error {
        switch self {
        case .section, .part: PlexError.incompatibleResponse
        case .decision: MusicError.unsupportedMedia
        case .origin: MusicError.unsafeURL
        }
    }
}

private struct ReceiverFixture: Sendable {
    static let date = Date(timeIntervalSince1970: 1_700_000_000)
    static let metadata = "/library/metadata/123"
    static let decision = "/music/:/transcode/universal/decision"
    static let part = "/library/parts/11/file.flac"
    static let server = PlexServer(id: "fixture-server", name: "Fixture", connections: [])
    let client: PlexClient
    let transport: ReceiverTransport
    let credentials: ReceiverCredentials
    let clock: ReceiverClock
    let track: Track
    init(home: Bool = false) throws {
        clock = ReceiverClock()
        let device = DeviceCredentials(clientID: "fixture-client", keyID: "fixture-key", privateKey: Data(repeating: 1, count: 32),
            accountID: "fixture-account", accountToken: "fixture-bootstrap", tokenExpiresAt: Self.date.addingTimeInterval(86_400),
            requiresHomeSelection: home)
        credentials = try ReceiverCredentials(device)
        transport = ReceiverTransport()
        let clock = clock
        client = PlexClient(transport: transport, credentialStore: credentials, now: { clock.date })
        track = Self.track(account: home ? "2" : "fixture-account")
    }
    static func track(account: String) -> Track {
        Track(id: .init(account: account, server: "fixture-server", library: "7", key: "123"),
            title: "Synthetic", artist: "Synthetic", album: "Synthetic",
            parts: [.init(id: "11", path: part, size: 4, quality: .init(codec: "flac"))])
    }
}

private final class ReceiverCredentials: CredentialStore, Sendable {
    private let data: Mutex<Data?>
    init(_ device: DeviceCredentials) throws { data = Mutex(try JSONEncoder().encode(device)) }
    func read() throws -> Data? { data.withLock { $0 } }
    func write(_ value: Data) throws { data.withLock { $0 = value } }
    func remove() throws { data.withLock { $0 = nil } }
}

private final class ReceiverClock: Sendable {
    private let value = Mutex(ReceiverFixture.date)
    var date: Date { value.withLock { $0 } }
    func advance(by amount: TimeInterval) { value.withLock { $0 += amount } }
}

private actor ReceiverTransport: SyntheticOriginalTransport {
    struct Call: Sendable {
        let path: String
        let host: String?
        let token: String?
        let range: String?
        let encoding: String?
        let maximumBytes: Int
        let download: Bool
    }
    private(set) var calls: [Call] = []
    var partCount: Int { calls.filter { $0.path == ReceiverFixture.part }.count }
    private var origin = "media.example.test", token = "fixture-server-a", access = true
    private var resourceFailure = false, accountFailure = false, sectionsFailure = false
    private var defect: ReceiverMediaDefect?
    private var partHold: ReceiverHold?, metadataHold: ReceiverHold?
    private var nonceHold: ReceiverHold?, identityHold: ReceiverHold?
    private var nonceHoldFails = true
    private var failedPart = false, failedMetadata = false, status = 206
    private var oversized = false, compressed = false
    private var selectedPerson = "2"
    func changeResources(_ change: ReceiverResourceChange, changed: Bool) {
        switch change {
        case .endpoint: origin = changed ? "other.example.test" : "media.example.test"
        case .token: token = changed ? "fixture-server-b" : "fixture-server-a"
        case .access: access = !changed
        }
    }
    func failRefresh(account: Bool) { accountFailure = account; resourceFailure = !account }
    func failSections() { sectionsFailure = true }
    func setDefect(_ defect: ReceiverMediaDefect) { self.defect = defect }
    func holdPart(_ hold: ReceiverHold, failed: Bool) { partHold = hold; failedPart = failed }
    func holdMetadata(_ hold: ReceiverHold, failed: Bool) { metadataHold = hold; failedMetadata = failed }
    func partStatus(_ status: Int) { self.status = status }
    func badResponse(oversized: Bool) { self.oversized = oversized; compressed = !oversized }
    func holdPreflight(_ hold: ReceiverHold, nonce: Bool) {
        if nonce { nonceHold = hold; nonceHoldFails = true } else { identityHold = hold }
    }
    func holdNonceRefresh(_ hold: ReceiverHold) { nonceHold = hold; nonceHoldFails = false }
    func send(_ request: URLRequest, maximumBytes: Int) async throws -> HTTPResult {
        let path = try #require(request.url?.path)
        guard calls.count < 64 else { throw ReceiverFixtureError.unexpectedRequest }
        calls.append(.init(path: path, host: request.url?.host, token: request.value(forHTTPHeaderField: "X-Plex-Token"),
            range: request.value(forHTTPHeaderField: "Range"), encoding: request.value(forHTTPHeaderField: "Accept-Encoding"),
            maximumBytes: maximumBytes, download: URLComponents(url: try #require(request.url), resolvingAgainstBaseURL: false)?.queryItems?.contains(.init(name: "download", value: "1")) == true))
        switch path {
        case "/api/v2/resources":
            if resourceFailure { throw MusicError.serverUnavailable }
            return response(access ? "[{\"clientIdentifier\":\"fixture-server\",\"name\":\"Fixture\",\"provides\":\"server\",\"accessToken\":\"\(token)\",\"connections\":[{\"uri\":\"https://\(origin):32400\",\"local\":true}]}]" : "[]")
        case "/identity":
            if let hold = identityHold { identityHold = nil; await hold.wait(); throw MusicError.serverUnavailable }
            return response(#"{"MediaContainer":{"machineIdentifier":"fixture-server"}}"#)
        case "/library/sections":
            if sectionsFailure { throw MusicError.serverUnavailable }
            return response(#"{"MediaContainer":{"size":1,"Directory":[{"key":"7","type":"artist"}]}}"#)
        case ReceiverFixture.metadata:
            if let hold = metadataHold {
                metadataHold = nil
                let failed = failedMetadata
                await hold.wait()
                if failed { throw MusicError.forbidden }
            }
            let section = defect == .section ? "8" : "7", part = defect == .part ? "12" : "11"
            let mediaPath = defect == .origin ? "https://foreign.example.test/library/parts/11/file.flac" : ReceiverFixture.part
            return response("{\"MediaContainer\":{\"size\":1,\"Metadata\":[{\"ratingKey\":\"123\",\"librarySectionID\":\"\(section)\",\"Media\":[{\"Part\":[{\"id\":\"\(part)\",\"key\":\"\(mediaPath)\"}]}]}]}}")
        case ReceiverFixture.decision:
            let decision = defect == .decision ? "transcode" : "directplay"
            return response("{\"MediaContainer\":{\"generalDecisionCode\":1000,\"Metadata\":[{\"Media\":[{\"Part\":[{\"id\":\"11\",\"decision\":\"\(decision)\"}]}]}]}}")
        case ReceiverFixture.part:
            if let hold = partHold { await hold.wait() }
            if failedPart { throw MusicError.forbidden }
            var headers = ["content-range": "bytes 0-3/4", "content-length": "4", "etag": "\"fixture-v1\"",
                           "x-plex-token": "fixture-echo", "set-cookie": "fixture-cookie", "location": "https://foreign.example.test"]
            if compressed { headers["content-encoding"] = "gzip" }
            return .init(data: oversized ? Data(repeating: 1, count: 5) : Data([1, 2, 3, 4]), status: status, headers: headers)
        case "/api/home/users": return response(#"<MediaContainer size="2"><User id="2" title="A" protected="1"/><User id="3" title="B" protected="0"/></MediaContainer>"#)
        case "/api/home/users/2/switch", "/api/home/users/3/switch":
            selectedPerson = path.contains("/2/") ? "2" : "3"
            return response("<user id=\"\(selectedPerson)\" authenticationToken=\"fixture-person-\(selectedPerson)\"/>")
        case "/api/v2/user": return response("{\"id\":\"\(selectedPerson)\",\"username\":\"Synthetic\"}")
        case "/api/v2/auth/nonce":
            if let hold = nonceHold {
                nonceHold = nil
                let failed = nonceHoldFails
                await hold.wait()
                if failed { throw MusicError.serverUnavailable }
            }
            if accountFailure { throw MusicError.serverUnavailable }
            return response(#"{"nonce":"fixture-nonce"}"#)
        case "/api/v2/auth/token": return response(#"{"auth_token":"fixture-refreshed"}"#)
        default: throw ReceiverFixtureError.unexpectedRequest
        }
    }
    private func response(_ string: String) -> HTTPResult { .init(data: Data(string.utf8), status: 200, headers: [:]) }
}

private final class ReceiverHold: Sendable {
    private struct State { var entered = false; var open = false; var continuation: CheckedContinuation<Void, Never>? }
    private let value = Mutex(State())
    var entered: Bool { value.withLock { $0.entered } }
    func wait() async {
        await withCheckedContinuation { continuation in
            let ready = value.withLock { state in
                state.entered = true
                if state.open { return true }
                state.continuation = continuation; return false
            }
            if ready { continuation.resume() }
        }
    }
    func open() {
        let pending = value.withLock { state in
            state.open = true; let pending = state.continuation; state.continuation = nil; return pending
        }
        pending?.resume()
    }
}

private final class ReceiverOutcome<Value: Sendable>: Sendable {
    private let value = Mutex<Result<Value, any Error>?>(nil)
    var result: Result<Value, any Error>? { value.withLock { $0 } }
    var completed: Bool { value.withLock { $0 != nil } }
    func finish(_ result: Result<Value, any Error>) { value.withLock { $0 = result } }
}

private func receiverWait(_ condition: @Sendable () -> Bool) async throws {
    let clock = ContinuousClock(), deadline = clock.now.advanced(by: .seconds(2))
    while !condition() {
        guard clock.now < deadline else { throw ReceiverFixtureError.timeout }
        try await Task.sleep(for: .milliseconds(2))
    }
}
