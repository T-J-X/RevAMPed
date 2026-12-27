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
@testable import PlexKit

private actor VerifiedOriginalGate {
    private var entered = false
    private var opened = false
    private var entrants: [CheckedContinuation<Void, Never>] = []
    private var waiters: [CheckedContinuation<Void, Never>] = []
    private var producerFinished = false
    private var producerError: (any Error)?
    func hold() async {
        entered = true; entrants.forEach { $0.resume() }; entrants = []
        if !opened { await withCheckedContinuation { waiters.append($0) } }
    }
    func wait<Result: Sendable>(for producer: Task<Result, any Error>) async throws {
        let observation = Task {
            let result = await producer.result
            if !entered {
                producerFinished = true
                if case .failure(let error) = result { producerError = error }
                entrants.forEach { $0.resume() }; entrants = []
            }
        }
        if !entered && !producerFinished { await withCheckedContinuation { entrants.append($0) } }
        observation.cancel()
        if !entered { throw producerError ?? MusicError.invalidResponse }
    }
    func open() { opened = true; waiters.forEach { $0.resume() }; waiters = [] }
}

/// Every throwing fixture path opens and drains its producer before the root is removed.
private func withVerifiedOriginalHold<Result: Sendable>(_ producer: Task<Result, any Error>,
    gate: VerifiedOriginalGate, operation: () async throws -> Void) async throws {
    do {
        try await gate.wait(for: producer)
        try await operation()
        await gate.open()
        _ = await producer.result
    } catch {
        producer.cancel()
        await gate.open()
        _ = await producer.result
        throw error
    }
}

private final class VerifiedOriginalCredentials: CredentialStore {
    private let value: Mutex<Data?>
    init() throws {
        let date = Date(timeIntervalSince1970: 1_700_000_000)
        value = Mutex(try JSONEncoder().encode(DeviceCredentials(clientID: "fixture-client", keyID: "fixture-key",
            privateKey: Data(repeating: 0, count: 32), accountID: "fixture-bootstrap", accountToken: "fixture-bootstrap-token",
            tokenExpiresAt: date.addingTimeInterval(86_400))))
    }
    func read() throws -> Data? { value.withLock { $0 } }
    func write(_ data: Data) throws { value.withLock { $0 = data } }
    func remove() throws { value.withLock { $0 = nil } }
}

private actor VerifiedOriginalTransport: SyntheticOriginalTransport {
    private(set) var count = 0
    var metadataSize: Int? = 64
    var wrongPart = false
    var serverToken = "fixture-server-token"
    var serverHost = "media.example.test"
    var serverAccess = true
    func configure(size: Int?, wrongPart: Bool = false) { metadataSize = size; self.wrongPart = wrongPart }
    func rotate(_ kind: String) {
        if kind == "token" { serverToken = "fixture-rotated-token" }
        else if kind == "origin" { serverHost = "changed.example.test" }
        else { serverAccess = false }
    }
    func send(_ request: URLRequest, maximumBytes: Int) async throws -> HTTPResult {
        count += 1
        let path = try #require(request.url?.path)
        let body: String
        switch path {
        case "/api/home/users":
            try #require(request.url?.host == "plex.tv")
            body = #"<MediaContainer size="1"><User id="71" title="Synthetic" protected="1"/></MediaContainer>"#
        case "/api/home/users/71/switch":
            try #require(request.url?.query == nil && request.httpBody == Data("pin=1234".utf8))
            body = #"{"id":"71","authenticationToken":"fixture-selected-token"}"#
        case "/api/v2/user":
            try #require(request.url?.host == "plex.tv")
            body = #"{"id":"71","title":"Synthetic"}"#
        case "/api/v2/resources":
            try #require(request.url?.host == "clients.plex.tv")
            try #require(request.value(forHTTPHeaderField: "X-Plex-Token") == "fixture-selected-token")
            body = serverAccess ? "[{\"clientIdentifier\":\"fixture-server\",\"name\":\"Synthetic\",\"provides\":\"server\",\"accessToken\":\"\(serverToken)\",\"connections\":[{\"uri\":\"https://\(serverHost):32400\",\"local\":true}]}]" : "[]"
        case "/identity":
            try #require(request.value(forHTTPHeaderField: "X-Plex-Token") == nil)
            body = #"{"MediaContainer":{"machineIdentifier":"fixture-server"}}"#
        case "/library/metadata/123":
            try #require(request.value(forHTTPHeaderField: "X-Plex-Token") == "fixture-server-token")
            let size = metadataSize.map { ",\"size\":\($0)" } ?? ""
            body = "{\"MediaContainer\":{\"size\":1,\"Metadata\":[{\"ratingKey\":\"123\",\"librarySectionID\":\"7\",\"Media\":[{\"Part\":[{\"id\":\"\(wrongPart ? "other" : "11")\",\"key\":\"/library/parts/11/original.bin\"\(size)}]}]}]}}"
        default: throw MusicError.invalidResponse
        }
        let data = Data(body.utf8); try #require(data.count <= maximumBytes)
        return .init(data: data, status: 200, headers: [:])
    }
}

private final class VerifiedOriginalAcquisition: Sendable {
    struct State: Sendable { var count = 0; var url: URL?; var request: AuthorizedRequest? }
    let state = Mutex(State())
    let root: URL
    let defect: String
    let gate: VerifiedOriginalGate?
    let bytes = Data((0..<64).map { UInt8($0) })
    init(root: URL, defect: String = "", gate: VerifiedOriginalGate? = nil) { self.root = root; self.defect = defect; self.gate = gate }
    func transfer(_ request: AuthorizedRequest, _ wifiOnly: Bool, _ maximum: Int64,
                  _ progress: (@Sendable (Int64, Int64?) -> Void)?) async throws -> (URL, URLResponse) {
        state.withLock { $0.count += 1; $0.request = request }
        try #require(request.headers["X-Plex-Token"] == "fixture-server-token")
        try #require(request.url.query == "download=1" && request.url.host == "media.example.test" && request.url.port == 32400)
        let url = root.appendingPathComponent("transfer-\(UUID()).bin")
        let body: Data
        switch defect { case "empty": body = Data(); case "truncated": body = bytes.prefix(32); case "oversize": body = bytes + Data([255]); default: body = bytes }
        if defect == "symlink" {
            let target = root.appendingPathComponent("link-target.bin"); try body.write(to: target)
            try FileManager.default.createSymbolicLink(at: url, withDestinationURL: target)
        } else { try body.write(to: url) }
        state.withLock { $0.url = url }
        if let gate { await gate.hold() }
        var components = try #require(URLComponents(url: request.url, resolvingAgainstBaseURL: false))
        switch defect {
        case "origin": components.host = "foreign.example.test"
        case "path": components.path = "/library/parts/other/original.bin"
        case "query": components.percentEncodedQuery = "download=0"
        case "removedQuery": components.percentEncodedQuery = nil
        case "duplicateQuery": components.percentEncodedQuery = "download=1&download=1"
        case "encodedPath": components.percentEncodedPath = "/library/parts/11/%6Friginal.bin"
        default: break
        }
        var headers = ["Content-Length": defect == "truncated" ? "64" : String(body.count)]
        if defect == "encoded" { headers["Content-Encoding"] = "gzip" }
        if defect == "range" { headers["Content-Range"] = "bytes 0-63/64" }
        if defect == "badLength" { headers["Content-Length"] = "63" }
        if defect == "invalidLength" { headers["Content-Length"] = "invalid" }
        if defect == "noLength" { headers = [:] }
        let status = defect == "partial" ? 206 : defect == "denied" ? 403 : 200
        let responseURL = try #require(components.url)
        let response = try #require(HTTPURLResponse(url: responseURL, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers))
        progress?(Int64(body.count), response.expectedContentLength >= 0 ? response.expectedContentLength : nil)
        return (url, response)
    }
}

private struct VerifiedOriginalFixture {
    let root: URL
    let client: PlexClient
    let transport: VerifiedOriginalTransport
    let acquisition: VerifiedOriginalAcquisition
    let track: Track
    var part: MediaPart { track.parts[0] }
    init(defect: String = "", knownSize: Bool = true, gate: VerifiedOriginalGate? = nil,
         beforeHash: (@Sendable () async throws -> Void)? = nil) throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("RevAMPed-verified-original-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let acquisition = VerifiedOriginalAcquisition(root: root, defect: defect, gate: gate)
        self.acquisition = acquisition
        let transport = VerifiedOriginalTransport(); self.transport = transport
        client = PlexClient(transport: transport, credentialStore: try VerifiedOriginalCredentials(),
            now: { Date(timeIntervalSince1970: 1_700_000_000) }, originalTransfer: acquisition.transfer, beforeOriginalHash: beforeHash)
        track = Track(id: .init(account: "71", server: "fixture-server", library: "7", key: "123"),
            title: "Synthetic", artist: "Synthetic", album: "Synthetic",
            parts: [.init(id: "11", path: "/library/parts/11/original.bin", size: knownSize ? 64 : nil)])
    }
    func select() async throws -> PlexVerifiedHomeEnrollment {
        _ = try await client.homeMembers()
        _ = try await client.selectHomeMember(id: "71", pin: "1234") // Explicit synthetic protocol PIN.
        return try #require(await client.currentVerifiedHomeEnrollment())
    }
    func download(_ ticket: PlexVerifiedHomeEnrollment) async throws -> PlexVerifiedOriginalDownload {
        try await client.downloadOriginalForEnrollment(track: track, part: part, enrollment: ticket, maximumBytes: 64)
    }
    func remove() { try? FileManager.default.removeItem(at: root) }
}

@Suite("Verified permitted Plex Original — injected acquisition, no offline unlock")
struct VerifiedOriginalDownloadTests {
    @Test(arguments: ["earlyClientRejection", "postEntrySetupError"])
    func fixtureFailuresWakeAndDrainTheActualClientTask(stage: String) async throws {
        let gate = VerifiedOriginalGate()
        let f = try VerifiedOriginalFixture(gate: gate); defer { f.remove() }
        let ticket = try await f.select()
        if stage == "earlyClientRejection" { await f.client.cancelHomeSelection() }
        let producer = Task { try await f.download(ticket) }
        do {
            try await withVerifiedOriginalHold(producer, gate: gate) { throw MusicError.forbidden }
            Issue.record("The fixture's real producer/setup failure must surface")
        } catch {
            if stage == "earlyClientRejection" { #expect(error as? PlexError == .homeProfileSelectionRequired) }
            else { #expect(error as? MusicError == .forbidden) }
        }
        #expect(f.acquisition.state.withLock { $0.count } == (stage == "earlyClientRejection" ? 0 : 1))
        if let temporary = f.acquisition.state.withLock({ $0.url }) {
            #expect(!FileManager.default.fileExists(atPath: temporary.path))
        }
    }

    @Test func completeSelectedDeliveryIssuesOpaqueReceiptAndExactOwnerRelease() async throws {
        let f = try VerifiedOriginalFixture(); defer { f.remove() }
        let ticket = try await f.select(); let receipt = try await f.download(ticket)
        try await f.client.validateVerifiedOriginalDownload(receipt)
        #expect(receipt.enrollmentID == ticket.id && receipt.recording.principal.personID == "71" && receipt.partID == "11")
        #expect(receipt.content.bytes == 64 && receipt.content.sha256 == SHA256.hash(data: f.acquisition.bytes).map { String(format: "%02x", $0) }.joined())
        #expect(!receipt.description.contains("71") && String(reflecting: receipt) == receipt.description)
        #expect(Set(Mirror(reflecting: receipt).children.compactMap(\.label)) == ["state"])
        let copied = try await f.client.withVerifiedOriginalDownload(receipt) { url, expected in
            #expect(expected == receipt.content); return try Data(contentsOf: url)
        }
        #expect(copied == f.acquisition.bytes)
        #expect(try receipt.withCurrentEnrollment { true })
        let temporary = try #require(f.acquisition.state.withLock { $0.url })
        #expect(FileManager.default.fileExists(atPath: temporary.path))
        #expect(try await f.client.releaseVerifiedOriginalDownload(receipt))
        #expect(!FileManager.default.fileExists(atPath: temporary.path))
        #expect(try await !f.client.releaseVerifiedOriginalDownload(receipt))
        #expect(throws: CancellationError.self) { try receipt.withCurrentEnrollment { true } }
    }

    @Test(arguments: ["foreign", "retired"])
    func invalidEnrollmentCannotDispatchHTTPOrAcquisition(kind: String) async throws {
        let f = try VerifiedOriginalFixture(); defer { f.remove() }
        let other = try VerifiedOriginalFixture(); defer { other.remove() }
        let ticket = try await f.select()
        if kind == "retired" { await f.client.cancelHomeSelection() }
        let recipient = kind == "foreign" ? other : f
        let count = await recipient.transport.count
        await #expect(throws: PlexError.homeProfileSelectionRequired) { try await recipient.download(ticket) }
        #expect(await recipient.transport.count == count)
        #expect(recipient.acquisition.state.withLock { $0.count } == 0)
    }

    @Test func sourcePartMismatchStopsBeforeAcquisition() async throws {
        let f = try VerifiedOriginalFixture(); defer { f.remove() }
        let ticket = try await f.select(); await f.transport.configure(size: 64, wrongPart: true)
        await #expect(throws: PlexError.incompatibleResponse) { try await f.download(ticket) }
        #expect(f.acquisition.state.withLock { $0.count } == 0)
    }

    @Test(arguments: ["origin", "path", "query", "removedQuery", "duplicateQuery", "encodedPath", "encoded", "range", "partial", "denied", "empty", "truncated", "oversize", "badLength", "invalidLength", "symlink"])
    func rejectedResponseNeverIssuesAndCleansOnlyAcquiredFile(defect: String) async throws {
        let f = try VerifiedOriginalFixture(defect: defect); defer { f.remove() }
        let ticket = try await f.select()
        do { _ = try await f.download(ticket); Issue.record("Invalid selected delivery issued a completion") }
        catch {
            if defect == "denied" { #expect(error as? MusicError == .forbidden) }
            else { #expect(error is PlexOriginalAcquisitionError) }
        }
        #expect(f.acquisition.state.withLock { $0.count } == 1)
        let temporary = try #require(f.acquisition.state.withLock { $0.url })
        #expect(!FileManager.default.fileExists(atPath: temporary.path))
        // The active enrollment is intact; rejected acquisition has released capacity.
        try await f.client.validateVerifiedHomeEnrollment(ticket)
    }

    @Test func noLengthRequiresCompleteKnownSourceLength() async throws {
        let f = try VerifiedOriginalFixture(defect: "noLength", knownSize: false); defer { f.remove() }
        let ticket = try await f.select(); await f.transport.configure(size: nil)
        await #expect(throws: PlexOriginalAcquisitionError.sizeMismatch) { try await f.download(ticket) }
        #expect(f.acquisition.state.withLock { $0.count } == 1)
    }

    @Test func freshServerSizeRejectsTruncationEvenWhenCallerSizeIsUnknown() async throws {
        let f = try VerifiedOriginalFixture(defect: "truncated", knownSize: false); defer { f.remove() }
        let ticket = try await f.select()
        await #expect(throws: PlexOriginalAcquisitionError.sizeMismatch) { try await f.download(ticket) }
        #expect(f.acquisition.state.withLock { $0.count } == 1)
    }

    @Test(arguments: ["cancel", "retire", "signOut"])
    func heldActualTransferCannotIssueAfterRetirementOrCancellation(action: String) async throws {
        let gate = VerifiedOriginalGate()
        let f = try VerifiedOriginalFixture(gate: gate); defer { f.remove() }
        let ticket = try await f.select()
        let task = Task { try await f.download(ticket) }
        try await withVerifiedOriginalHold(task, gate: gate) {
            if action == "cancel" { task.cancel() }
            else if action == "signOut" { try await f.client.signOut() }
            else { await f.client.cancelHomeSelection() }
            await gate.open()
            await #expect(throws: CancellationError.self) { try await task.value }
            #expect(f.acquisition.state.withLock { $0.count } == 1)
            let temporary = try #require(f.acquisition.state.withLock { $0.url })
            #expect(!FileManager.default.fileExists(atPath: temporary.path))
        }
    }

    @Test(arguments: ["cancel", "retire"])
    func hashWorkDrainsAndCleansAfterCancellationOrRetirement(action: String) async throws {
        let gate = VerifiedOriginalGate()
        let f = try VerifiedOriginalFixture(beforeHash: { await gate.hold() }); defer { f.remove() }
        let ticket = try await f.select(); let task = Task { try await f.download(ticket) }
        try await withVerifiedOriginalHold(task, gate: gate) {
            if action == "cancel" { task.cancel() } else { await f.client.cancelHomeSelection() }
            await gate.open()
            await #expect(throws: CancellationError.self) { try await task.value }
            #expect(f.acquisition.state.withLock { $0.count } == 1)
            let temporary = try #require(f.acquisition.state.withLock { $0.url })
            #expect(!FileManager.default.fileExists(atPath: temporary.path))
        }
        if action == "cancel" { try await f.client.validateVerifiedHomeEnrollment(ticket) }
    }

    @Test(arguments: ["overwrite", "replace", "symlink"])
    func changedAcquiredInodeCannotBeAdoptedByDelayedHash(kind: String) async throws {
        let gate = VerifiedOriginalGate()
        let f = try VerifiedOriginalFixture(beforeHash: { await gate.hold() }); defer { f.remove() }
        let ticket = try await f.select(); let task = Task { try await f.download(ticket) }
        try await withVerifiedOriginalHold(task, gate: gate) {
            let temporary = try #require(f.acquisition.state.withLock { $0.url })
            let replacement = Data(f.acquisition.bytes.reversed())
            if kind == "overwrite" {
                let handle = try FileHandle(forWritingTo: temporary)
                try handle.write(contentsOf: replacement); try handle.close()
            } else {
                let old = f.root.appendingPathComponent("previous-inode.bin")
                try FileManager.default.moveItem(at: temporary, to: old)
                if kind == "symlink" { try FileManager.default.createSymbolicLink(at: temporary, withDestinationURL: old) }
                else { try replacement.write(to: temporary) }
            }
            await gate.open()
            await #expect(throws: PlexOriginalAcquisitionError.corruptFile) { try await task.value }
            #expect(f.acquisition.state.withLock { $0.count } == 1)
            // Cleanup has ownership only of the acquired inode. Foreign replacements survive.
            #expect(FileManager.default.fileExists(atPath: temporary.path) == (kind != "overwrite"))
        }
        try await f.client.validateVerifiedHomeEnrollment(ticket)
    }

    @Test(arguments: ["token", "origin", "access"])
    func actualTransferCannotIssueAfterSelectedServerGrantChanges(kind: String) async throws {
        let gate = VerifiedOriginalGate()
        let f = try VerifiedOriginalFixture(gate: gate); defer { f.remove() }
        let ticket = try await f.select(); let task = Task { try await f.download(ticket) }
        try await withVerifiedOriginalHold(task, gate: gate) {
            await f.transport.rotate(kind)
            _ = try await f.client.servers()
            await gate.open()
            await #expect(throws: CancellationError.self) { try await task.value }
            #expect(f.acquisition.state.withLock { $0.count } == 1)
            let temporary = try #require(f.acquisition.state.withLock { $0.url })
            #expect(!FileManager.default.fileExists(atPath: temporary.path))
        }
        try await f.client.validateVerifiedHomeEnrollment(ticket)
    }

    @Test(arguments: [401, 498])
    func rediscoveredSameCredentialCannotCompleteAnObsoleteHash(status: Int) async throws {
        let gate = VerifiedOriginalGate()
        let f = try VerifiedOriginalFixture(beforeHash: { await gate.hold() }); defer { f.remove() }
        let ticket = try await f.select()
        let task = Task { try await f.download(ticket) }
        try await withVerifiedOriginalHold(task, gate: gate) {
            let request = try #require(f.acquisition.state.withLock { $0.request })
            #expect(request.observeResponse(status: status))
            _ = try await f.client.servers()
            #expect(!request.isCurrent)
            await gate.open()
            await #expect(throws: CancellationError.self) { try await task.value }
            let temporary = try #require(f.acquisition.state.withLock { $0.url })
            #expect(!FileManager.default.fileExists(atPath: temporary.path))
        }
        try await f.client.validateVerifiedHomeEnrollment(ticket)
        let fresh = try await f.download(ticket)
        #expect(try await f.client.releaseVerifiedOriginalDownload(fresh))
    }

    @Test(arguments: ["401", "498", "token", "origin", "access", "equivalent", "403"])
    func issuedOriginalRequiresTheSameServerGrantAtEachPublication(event: String) async throws {
        let f = try VerifiedOriginalFixture(); defer { f.remove() }
        let ticket = try await f.select()
        let receipt = try await f.download(ticket)
        let request = try #require(f.acquisition.state.withLock { $0.request })
        if let status = Int(event) { #expect(request.observeResponse(status: status)) }
        else if event != "equivalent" { await f.transport.rotate(event) }
        _ = try await f.client.servers()
        let allowed = event == "equivalent" || event == "403"
        #expect(request.isCurrent == allowed)
        if allowed {
            try await f.client.validateVerifiedOriginalDownload(receipt)
            #expect(try receipt.withCurrentEnrollment { true })
        } else {
            await #expect(throws: PlexOriginalAcquisitionError.invalidCompletion) {
                try await f.client.validateVerifiedOriginalDownload(receipt)
            }
            #expect(throws: CancellationError.self) { try receipt.withCurrentEnrollment { true } }
            await #expect(throws: PlexOriginalAcquisitionError.invalidCompletion) {
                try await f.client.withVerifiedOriginalDownload(receipt) { _, _ in
                    Issue.record("A retired grant must not lend a file to a new importer.")
                }
            }
        }
        try await f.client.validateVerifiedHomeEnrollment(ticket)
        #expect(try await f.client.releaseVerifiedOriginalDownload(receipt))
        let temporary = try #require(f.acquisition.state.withLock { $0.url })
        #expect(!FileManager.default.fileExists(atPath: temporary.path))
    }

    @Test func throwingPublicationClosureReleasesRetirementFence() async throws {
        let f = try VerifiedOriginalFixture(); defer { f.remove() }
        let ticket = try await f.select(); let receipt = try await f.download(ticket)
        #expect(throws: MusicError.forbidden) { try receipt.withCurrentEnrollment { throw MusicError.forbidden } }
        // A lock retained by the throwing closure would block this actual Client retirement.
        await f.client.cancelHomeSelection()
        #expect(throws: CancellationError.self) { try receipt.withCurrentEnrollment { true } }
        let temporary = try #require(f.acquisition.state.withLock { $0.url })
        #expect(!FileManager.default.fileExists(atPath: temporary.path))
    }

    @Test func pendingCompletionRejectsAnotherAdmissionAndForeignRelease() async throws {
        let f = try VerifiedOriginalFixture(); defer { f.remove() }
        let other = try VerifiedOriginalFixture(); defer { other.remove() }
        let ticket = try await f.select(); let receipt = try await f.download(ticket)
        let count = await f.transport.count
        await #expect(throws: PlexOriginalAcquisitionError.busy) { try await f.download(ticket) }
        #expect(await f.transport.count == count && f.acquisition.state.withLock { $0.count } == 1)
        await #expect(throws: PlexOriginalAcquisitionError.invalidCompletion) { try await other.client.validateVerifiedOriginalDownload(receipt) }
        await #expect(throws: PlexOriginalAcquisitionError.invalidCompletion) {
            try await other.client.withVerifiedOriginalDownload(receipt) { _, _ in true }
        }
        await #expect(throws: PlexOriginalAcquisitionError.invalidCompletion) { try await other.client.releaseVerifiedOriginalDownload(receipt) }
        #expect(await other.transport.count == 0 && other.acquisition.state.withLock { $0.count } == 0)
        let temporary = try #require(f.acquisition.state.withLock { $0.url })
        #expect(FileManager.default.fileExists(atPath: temporary.path))
        #expect(try await f.client.releaseVerifiedOriginalDownload(receipt))
    }

    @Test func liveTransferOwnsOneAdmissionUntilItReallyDrains() async throws {
        let gate = VerifiedOriginalGate()
        let f = try VerifiedOriginalFixture(gate: gate); defer { f.remove() }
        let ticket = try await f.select(); let task = Task { try await f.download(ticket) }
        try await withVerifiedOriginalHold(task, gate: gate) {
            let count = await f.transport.count
            await #expect(throws: PlexOriginalAcquisitionError.busy) { try await f.download(ticket) }
            #expect(await f.transport.count == count && f.acquisition.state.withLock { $0.count } == 1)
            let temporary = try #require(f.acquisition.state.withLock { $0.url })
            #expect(FileManager.default.fileExists(atPath: temporary.path))
            await gate.open(); let receipt = try await task.value
            #expect(try await f.client.releaseVerifiedOriginalDownload(receipt))
            let replacement = try await f.download(ticket)
            #expect(replacement.id != receipt.id && f.acquisition.state.withLock { $0.count } == 2)
            #expect(try await f.client.releaseVerifiedOriginalDownload(replacement))
        }
    }

    @Test func retirementDuringBorrowRejectsPublicationAndWaitsForRealDrain() async throws {
        let f = try VerifiedOriginalFixture(); defer { f.remove() }
        let ticket = try await f.select(); let receipt = try await f.download(ticket)
        let temporary = try #require(f.acquisition.state.withLock { $0.url }); let gate = VerifiedOriginalGate()
        let borrower = Task { try await f.client.withVerifiedOriginalDownload(receipt) { url, _ in
            await gate.hold(); return FileManager.default.fileExists(atPath: url.path)
        } }
        try await withVerifiedOriginalHold(borrower, gate: gate) {
            await #expect(throws: PlexOriginalAcquisitionError.busy) { try await f.client.releaseVerifiedOriginalDownload(receipt) }
            await #expect(throws: PlexOriginalAcquisitionError.busy) { try await f.client.withVerifiedOriginalDownload(receipt) { _, _ in true } }
            await f.client.cancelHomeSelection()
            #expect(FileManager.default.fileExists(atPath: temporary.path))
            #expect(throws: CancellationError.self) { try receipt.withCurrentEnrollment { true } }
            await gate.open()
            let existedWhileBorrowed = try await borrower.value
            #expect(existedWhileBorrowed)
            #expect(!FileManager.default.fileExists(atPath: temporary.path))
            let releasedAgain = try await f.client.releaseVerifiedOriginalDownload(receipt)
            #expect(!releasedAgain)
        }
    }
}
