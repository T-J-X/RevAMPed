import Foundation
import RevAMPedDomain
import Synchronization
import Testing
@testable import PlexKit

@Suite("Fresh Plex media section admission", .serialized)
struct MediaRequestSectionAdmissionTests {
    @Test(arguments: SectionObservation.accepted, [false, true])
    private func matchingFreshSectionsCreateOnlyTheIntendedRequest(observation: SectionObservation, download: Bool) async throws {
        let context = try await MediaAdmissionFixture.context(observation: observation)
        let saved = try context.credentials.read()
        let response = try await context.client.mediaRequest(track: context.track, download: download)
        #expect(response.url.scheme == "https" && response.url.host == "media.example.test" && response.url.port == 32400)
        #expect(response.url.path == "/library/parts/11/file.flac")
        let query = URLComponents(url: response.url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        #expect(query == (download ? [URLQueryItem(name: "download", value: "1")] : []))
        #expect(response.headers["Accept"] == "*/*")
        #expect(response.headers["X-Plex-Session-Identifier"]?.isEmpty == false)
        #expect(response.headers["X-Plex-Token"] == MediaAdmissionFixture.serverGrant)
        let paths = await context.transport.paths
        #expect(paths == MediaAdmissionFixture.setupPaths + [MediaAdmissionFixture.metadataPath] + (download ? [] : [MediaAdmissionFixture.decisionPath]))
        #expect(try context.credentials.read() == saved)
        #expect(try await context.client.restoredAccountID() == "fixture-account")
    }

    @Test(arguments: SectionObservation.rejected, [false, true])
    private func missingChangedConflictingOrMalformedSectionRefusesAuthorization(observation: SectionObservation, download: Bool) async throws {
        let context = try await MediaAdmissionFixture.context(observation: observation)
        let saved = try context.credentials.read()
        await #expect(throws: PlexError.incompatibleResponse) {
            _ = try await context.client.mediaRequest(track: context.track, download: download)
        }
        #expect(await context.transport.paths == MediaAdmissionFixture.setupPaths + [MediaAdmissionFixture.metadataPath])
        #expect(try context.credentials.read() == saved)
        #expect(try await context.client.restoredAccountID() == "fixture-account")
    }

    @Test(arguments: MediaDefect.allCases, [false, true])
    private func existingRecordingPartAndOriginGatesRemainRequired(defect: MediaDefect, download: Bool) async throws {
        let context = try await MediaAdmissionFixture.context(defect: defect)
        let saved = try context.credentials.read()
        if let expected = defect.error as? MusicError {
            await #expect(throws: expected) { _ = try await context.client.mediaRequest(track: context.track, download: download) }
        } else {
            let expected = try #require(defect.error as? PlexError)
            await #expect(throws: expected) { _ = try await context.client.mediaRequest(track: context.track, download: download) }
        }
        #expect(await context.transport.paths == MediaAdmissionFixture.setupPaths + [MediaAdmissionFixture.metadataPath])
        #expect(try context.credentials.read() == saved)
    }

    @Test(arguments: DecisionDefect.allCases)
    private func streamStillRequiresAffirmativeMatchingDirectPlay(defect: DecisionDefect) async throws {
        let context = try await MediaAdmissionFixture.context(decision: defect.wire)
        let saved = try context.credentials.read()
        await #expect(throws: MusicError.unsupportedMedia) {
            _ = try await context.client.mediaRequest(track: context.track, download: false)
        }
        #expect(await context.transport.paths == MediaAdmissionFixture.setupPaths + [MediaAdmissionFixture.metadataPath, MediaAdmissionFixture.decisionPath])
        #expect(try context.credentials.read() == saved)
    }

    @Test(arguments: [false, true])
    private func callerAccountMismatchMakesNoMetadataRequest(download: Bool) async throws {
        let context = try await MediaAdmissionFixture.context()
        var track = context.track
        track = Track(id: .init(account: "other-account", server: track.id.server, library: track.id.library, key: track.id.key),
                      title: track.title, artist: track.artist, album: track.album, parts: track.parts)
        let saved = try context.credentials.read()
        await #expect(throws: MusicError.authenticationRequired) { _ = try await context.client.mediaRequest(track: track, download: download) }
        #expect(await context.transport.paths == MediaAdmissionFixture.setupPaths)
        #expect(try context.credentials.read() == saved)
    }

    @Test(arguments: [false, true])
    private func selectedHomePersonCannotAuthorizeBootstrapTrack(download: Bool) async throws {
        let context = try await MediaAdmissionFixture.context(home: true)
        let track = Track(id: .init(account: "1", server: context.track.id.server, library: "7", key: "123"),
                          title: "Fixture", artist: "Fixture", album: "Fixture", parts: context.track.parts)
        let paths = await context.transport.paths
        let saved = try context.credentials.read()
        await #expect(throws: MusicError.authenticationRequired) { _ = try await context.client.mediaRequest(track: track, download: download) }
        #expect(await context.transport.paths == paths)
        #expect(await context.client.activeProfileSession()?.profileID == "2")
        #expect(try await context.client.restoredAuthorizationAccountID() == "1")
        #expect(try context.credentials.read() == saved)
    }

    @Test(arguments: HeldMediaObservation.all)
    private func heldMetadataCannotEscapeCancellationOrProfileEpoch(observation: HeldMediaObservation) async throws {
        let retirement = observation.retirement
        let malformed = observation.malformed
        let download = observation.download
        let hold = MediaAdmissionHold()
        let context = try await MediaAdmissionFixture.context(
            observation: malformed ? .init(name: "stale-conflicting", item: .string("8"), container: .string("7")) : .accepted[0],
            metadataHold: hold, home: retirement == .homeABA
        )
        let saved = try context.credentials.read()
        let outcome = MediaAdmissionOutcome()
        let task = Task {
            do { outcome.complete(.success(try await context.client.mediaRequest(track: context.track, download: download))) }
            catch { outcome.complete(.failure(error)) }
        }
        do {
            try await mediaAdmissionWait { hold.hasEntered }
            switch retirement {
            case .taskCancellation: task.cancel()
            case .signOut: try await context.client.signOut()
            case .homeLock: try await context.client.requireHomeProfileSelection()
            case .homeABA:
                _ = try await context.client.selectHomeMember(id: "3")
                _ = try await context.client.selectHomeMember(id: "2")
            }
            hold.open()
            try await mediaAdmissionWait { outcome.hasCompleted }
            await task.value
            let result = try #require(outcome.result)
            guard case .failure(let error) = result else { Issue.record("Retired metadata returned an authorization"); return }
            #expect(error is CancellationError)
            let paths = await context.transport.paths
            #expect(paths.filter { $0 == MediaAdmissionFixture.metadataPath }.count == 1)
            #expect(!paths.contains(MediaAdmissionFixture.decisionPath))
            switch retirement {
            case .taskCancellation: #expect(try context.credentials.read() == saved)
            case .signOut: #expect(try context.credentials.read() == nil)
            case .homeLock:
                #expect(try await context.client.homeSelectionRequired())
                #expect(try await context.client.restoredAuthorizationAccountID() == "fixture-account")
            case .homeABA:
                #expect(await context.client.activeProfileSession()?.profileID == "2")
                #expect(try await context.client.restoredAuthorizationAccountID() == "1")
                let before = try #require(saved)
                let after = try #require(try context.credentials.read())
                #expect(try PlexWire.decode(before) == PlexWire.decode(after))
            }
        } catch {
            task.cancel(); hold.open()
            do { try await mediaAdmissionWait { outcome.hasCompleted }; await task.value }
            catch { Issue.record("Held metadata task did not drain within the fixture deadline") }
            throw error
        }
    }

    @Test(arguments: [false, true])
    private func heldPositiveDecisionCannotReturnAfterRetirement(cancelTask: Bool) async throws {
        let hold = MediaAdmissionHold()
        let context = try await MediaAdmissionFixture.context(decisionHold: hold)
        let outcome = MediaAdmissionOutcome()
        let task = Task {
            do { outcome.complete(.success(try await context.client.mediaRequest(track: context.track, download: false))) }
            catch { outcome.complete(.failure(error)) }
        }
        do {
            try await mediaAdmissionWait { hold.hasEntered }
            if cancelTask { task.cancel() } else { try await context.client.requireHomeProfileSelection() }
            hold.open()
            try await mediaAdmissionWait { outcome.hasCompleted }
            await task.value
            let result = try #require(outcome.result)
            guard case .failure(let error) = result else { Issue.record("Retired decision returned an authorization"); return }
            #expect(error is CancellationError)
            #expect(await context.transport.paths == MediaAdmissionFixture.setupPaths + [MediaAdmissionFixture.metadataPath, MediaAdmissionFixture.decisionPath])
        } catch {
            task.cancel(); hold.open()
            do { try await mediaAdmissionWait { outcome.hasCompleted }; await task.value }
            catch { Issue.record("Held decision task did not drain within the fixture deadline") }
            throw error
        }
    }

    @Test(arguments: [false, true])
    private func firstMediaSelectionIsPreserved(download: Bool) async throws {
        let context = try await MediaAdmissionFixture.context(secondMedia: true)
        let request = try await context.client.mediaRequest(track: context.track, download: download)
        #expect(request.url.path == "/library/parts/11/file.flac")
        #expect(await context.transport.paths == MediaAdmissionFixture.setupPaths + [MediaAdmissionFixture.metadataPath] + (download ? [] : [MediaAdmissionFixture.decisionPath]))
    }

    @Test(arguments: ["7.0", "7e0"], [false, true])
    private func integralNumericSpellingsUseTheActualWireDecoder(spelling: String, download: Bool) async throws {
        let metadata = "{\"MediaContainer\":{\"size\":1,\"librarySectionID\":\(spelling),\"Metadata\":[{\"ratingKey\":\"123\",\"Media\":[{\"Part\":[{\"id\":\"11\",\"key\":\"/library/parts/11/file.flac\"}]}]}]}}"
        let context = try await MediaAdmissionFixture.context(metadataWire: metadata)
        let request = try await context.client.mediaRequest(track: context.track, download: download)
        #expect(request.url.path == "/library/parts/11/file.flac")
        #expect(await context.transport.paths == MediaAdmissionFixture.setupPaths + [MediaAdmissionFixture.metadataPath] + (download ? [] : [MediaAdmissionFixture.decisionPath]))
    }
}

private struct SectionObservation: Sendable, CustomStringConvertible {
    let name: String
    let item: JSONValue?
    let container: JSONValue?
    var description: String { name }
    static let accepted: [Self] = [
        .init(name: "item-integer", item: .integer(7), container: nil),
        .init(name: "item-string", item: .string("7"), container: nil),
        .init(name: "container-integer-hoisted", item: nil, container: .integer(7)),
        .init(name: "container-string-hoisted", item: nil, container: .string("7")),
        .init(name: "both-integer", item: .integer(7), container: .integer(7)),
        .init(name: "both-string", item: .string("7"), container: .string("7")),
        .init(name: "mixed-item-integer", item: .integer(7), container: .string("7")),
        .init(name: "mixed-container-integer", item: .string("7"), container: .integer(7))
    ]
    static let rejected: [Self] = [
        .init(name: "both-absent", item: nil, container: nil),
        .init(name: "item-changed", item: .integer(8), container: nil),
        .init(name: "container-changed", item: nil, container: .string("8")),
        .init(name: "item-matches-container-conflicts", item: .string("7"), container: .integer(8)),
        .init(name: "container-matches-item-conflicts", item: .integer(8), container: .string("7")),
        .init(name: "both-changed", item: .string("8"), container: .integer(8)),
        .init(name: "no-arithmetic-alias", item: .string("007"), container: .integer(7))
    ] + malformed.flatMap { name, value in [
        Self(name: "item-" + name, item: value, container: .string("7")),
        Self(name: "container-" + name, item: .string("7"), container: value)
    ] }
    private static let malformed: [(String, JSONValue)] = [
        ("null", .null), ("boolean", .bool(true)), ("fraction", .decimal(7.5)),
        ("object", .object([:])), ("array", .array([.integer(7)])), ("empty", .string("")),
        ("blank", .string(" ")), ("padded", .string(" 7 ")), ("newline", .string("7\n")),
        ("control", .string("7\u{7f}")), ("oversized", .string(String(repeating: "7", count: 513))),
        ("oversized-whitespace", .string(String(repeating: " ", count: 20_000)))
    ]
}

private enum MediaDefect: String, CaseIterable, Sendable {
    case ratingKey, missingMedia, multipleParts, missingPartID, changedPartID, changedPartPath, foreignOrigin, partQuery, wrongPartRoot
    var error: any Error {
        switch self {
        case .ratingKey, .missingMedia, .multipleParts, .missingPartID: MusicError.unsupportedMedia
        case .changedPartID, .changedPartPath: PlexError.incompatibleResponse
        case .foreignOrigin, .partQuery, .wrongPartRoot: MusicError.unsafeURL
        }
    }
}

private enum DecisionDefect: String, CaseIterable, Sendable {
    case missingCode, refused, transcode, otherPart, missingPart
    var wire: String {
        var container: WireObject = ["generalDecisionCode": .integer(self == .refused ? 2000 : 1000)]
        if self == .missingCode { container.removeValue(forKey: "generalDecisionCode") }
        let part: WireObject = ["id": .string(self == .otherPart ? "12" : "11"), "decision": .string(self == .transcode ? "transcode" : "directplay")]
        container["Metadata"] = .array([.object(["Media": .array([.object(["Part": .array(self == .missingPart ? [] : [.object(part)])])])])])
        return String(decoding: try! JSONEncoder().encode(JSONValue.object(["MediaContainer": .object(container)])), as: UTF8.self)
    }
}

private enum MediaRetirement: String, CaseIterable, Sendable { case taskCancellation, signOut, homeLock, homeABA }

private struct HeldMediaObservation: Sendable, CustomStringConvertible {
    let retirement: MediaRetirement
    let malformed: Bool
    let download: Bool
    var description: String { retirement.rawValue + (malformed ? "-malformed" : "-matching") + (download ? "-download" : "-stream") }
    static let all: [Self] = MediaRetirement.allCases.flatMap { retirement in
        [false, true].flatMap { malformed in
            [false, true].map { download in Self(retirement: retirement, malformed: malformed, download: download) }
        }
    }
}

private enum MediaAdmissionFixture {
    static let date = Date(timeIntervalSince1970: 1_700_000_000)
    static let serverGrant = "fixture-only-server-grant"
    static let metadataPath = "/library/metadata/123"
    static let decisionPath = "/music/:/transcode/universal/decision"
    static let setupPaths = ["/api/v2/resources", "/identity", "/library/sections"]
    static let resources = #"[{"clientIdentifier":"fixture-server","name":"Fixture","provides":"server","accessToken":"fixture-only-server-grant","connections":[{"uri":"https://media.example.test:32400","local":true,"relay":false}]}]"#
    static let identity = #"{"MediaContainer":{"machineIdentifier":"fixture-server","version":"fixture-only"}}"#
    static let sections = #"{"MediaContainer":{"size":1,"Directory":[{"key":"7","type":"artist","title":"Fixture"}]}}"#
    static let decision = #"{"MediaContainer":{"generalDecisionCode":1000,"Metadata":[{"Media":[{"Part":[{"id":"11","decision":"directplay"}]}]}]}}"#

    struct Context: Sendable {
        let client: PlexClient
        let transport: MediaAdmissionTransport
        let credentials: MediaAdmissionCredentials
        let track: Track
    }

    static func context(observation: SectionObservation = .accepted[0], defect: MediaDefect? = nil,
                        decision: String = MediaAdmissionFixture.decision, metadataHold: MediaAdmissionHold? = nil,
                        decisionHold: MediaAdmissionHold? = nil, home: Bool = false, secondMedia: Bool = false,
                        metadataWire: String? = nil) async throws -> Context {
        let account = home ? "1" : "fixture-account"
        let device = DeviceCredentials(clientID: "fixture-client", keyID: "fixture-key", privateKey: Data(repeating: 1, count: 32),
                                       accountID: account, accountToken: "fixture-only-account-grant", tokenExpiresAt: date.addingTimeInterval(86_400))
        let credentials = try MediaAdmissionCredentials(device)
        let foreignPath = "https://other.example.test:32400/library/parts/11/file.flac"
        let path: String = defect == .foreignOrigin ? foreignPath
            : defect == .partQuery ? "/library/parts/11/file.flac?unexpected=1"
            : defect == .wrongPartRoot ? "/library/metadata/11/file.flac" : "/library/parts/11/file.flac"
        var part: WireObject = ["id": .string(defect == .changedPartID ? "12" : "11"),
                                "key": .string(defect == .changedPartPath ? "/library/parts/11/changed.flac" : path)]
        if defect == .missingPartID { part.removeValue(forKey: "id") }
        let parts: [JSONValue] = defect == .multipleParts ? [.object(part), .object(part)] : [.object(part)]
        var item: WireObject = ["ratingKey": .string(defect == .ratingKey ? "124" : "123"), "Media": .array([.object(["Part": .array(parts)])])]
        if defect == .missingMedia { item.removeValue(forKey: "Media") }
        if secondMedia { item["Media"] = .array([.object(["Part": .array(parts)]), .object(["Part": .array([.object(["id": .string("99"), "key": .string(foreignPath)])])])]) }
        if let value = observation.item { item["librarySectionID"] = value }
        var container: WireObject = ["size": .integer(1), "Metadata": .array([.object(item)])]
        if let value = observation.container { container["librarySectionID"] = value }
        let metadata = try metadataWire ?? String(decoding: JSONEncoder().encode(JSONValue.object(["MediaContainer": .object(container)])), as: UTF8.self)
        let homeSteps: [MediaAdmissionTransport.Step] = home ? [
            .init("/api/home/users", #"<MediaContainer size="2"><User id="2" title="Fixture A" protected="0" admin="0" restricted="0"/><User id="3" title="Fixture B" protected="0" admin="0" restricted="0"/></MediaContainer>"#),
            .init("/api/home/users/2/switch", #"<user id="2" authenticationToken="fixture-only-profile-a-grant"/>"#),
            .init("/api/v2/user", #"{"id":2,"username":"Fixture A"}"#)
        ] : []
        let laterHome: [MediaAdmissionTransport.Step] = home ? [
            .init("/api/home/users/3/switch", #"<user id="3" authenticationToken="fixture-only-profile-b-grant"/>"#),
            .init("/api/v2/user", #"{"id":3,"username":"Fixture B"}"#),
            .init("/api/home/users/2/switch", #"<user id="2" authenticationToken="fixture-only-profile-a-grant"/>"#),
            .init("/api/v2/user", #"{"id":2,"username":"Fixture A"}"#)
        ] : []
        // Keep a valid decision for rejected-section controls: the old client must actually admit it.
        let decisionSteps: [MediaAdmissionTransport.Step] = home && metadataHold != nil ? [] : [.init(decisionPath, decision, hold: decisionHold)]
        let transport = MediaAdmissionTransport(homeSteps + [.init("/api/v2/resources", resources), .init("/identity", identity), .init("/library/sections", sections),
                                                          .init(metadataPath, metadata, hold: metadataHold)] + decisionSteps + laterHome)
        let client = PlexClient(transport: transport, credentialStore: credentials, now: { date })
        if home { _ = try await client.homeMembers(); _ = try await client.selectHomeMember(id: "2") }
        let libraries = try await client.libraries(server: .init(id: "fixture-server", name: "Fixture", connections: []))
        #expect(libraries.map(\.id) == ["7"])
        let track = Track(id: .init(account: home ? "2" : account, server: "fixture-server", library: "7", key: "123"),
                          title: "Fixture", artist: "Fixture", album: "Fixture", parts: [.init(id: "11", path: path)])
        return .init(client: client, transport: transport, credentials: credentials, track: track)
    }
}

private final class MediaAdmissionCredentials: CredentialStore {
    private let value: Mutex<Data?>
    init(_ credentials: DeviceCredentials) throws { value = Mutex(try JSONEncoder().encode(credentials)) }
    func read() throws -> Data? { value.withLock { $0 } }
    func write(_ data: Data) throws { value.withLock { $0 = data } }
    func remove() throws { value.withLock { $0 = nil } }
}

private actor MediaAdmissionTransport: PlexTransport {
    struct Step: Sendable {
        let path: String
        let wire: String
        let hold: MediaAdmissionHold?
        init(_ path: String, _ wire: String, hold: MediaAdmissionHold? = nil) { self.path = path; self.wire = wire; self.hold = hold }
    }
    private var steps: [Step]
    private(set) var paths: [String] = []
    init(_ steps: [Step]) { self.steps = steps }
    func send(_ request: URLRequest, maximumBytes: Int) async throws -> HTTPResult {
        let path = try #require(request.url?.path)
        paths.append(path)
        guard !steps.isEmpty else { throw MediaAdmissionFixtureError.unexpectedRequest }
        let step = steps.removeFirst()
        #expect(path == step.path)
        guard path == step.path else { throw MediaAdmissionFixtureError.unexpectedRequest }
        if let hold = step.hold { await hold.wait() }
        let bytes = Data(step.wire.utf8)
        #expect(bytes.count <= maximumBytes)
        return .init(data: bytes, status: 200, headers: [:])
    }
}

private final class MediaAdmissionHold: Sendable {
    private struct State { var entered = false; var open = false; var continuation: CheckedContinuation<Void, Never>? }
    private let value = Mutex(State())
    var hasEntered: Bool { value.withLock { $0.entered } }
    func wait() async {
        await withCheckedContinuation { continuation in
            let ready = value.withLock { state in
                state.entered = true
                if state.open { return true }
                state.continuation = continuation
                return false
            }
            if ready { continuation.resume() }
        }
    }
    func open() {
        let continuation = value.withLock { state in
            state.open = true
            let result = state.continuation
            state.continuation = nil
            return result
        }
        continuation?.resume()
    }
}

private final class MediaAdmissionOutcome: Sendable {
    private let value = Mutex<Result<AuthorizedRequest, any Error>?>(nil)
    var result: Result<AuthorizedRequest, any Error>? { value.withLock { $0 } }
    var hasCompleted: Bool { value.withLock { $0 != nil } }
    func complete(_ result: Result<AuthorizedRequest, any Error>) { value.withLock { $0 = result } }
}

private enum MediaAdmissionFixtureError: Error { case timeout, unexpectedRequest }

private func mediaAdmissionWait(_ condition: @Sendable () -> Bool) async throws {
    let clock = ContinuousClock()
    let deadline = clock.now.advanced(by: .seconds(2))
    while !condition() {
        guard clock.now < deadline else { throw MediaAdmissionFixtureError.timeout }
        try await Task.sleep(for: .milliseconds(2))
    }
}
