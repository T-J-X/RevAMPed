import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import RevAMPedDomain
import Synchronization
import Testing
@testable import PlexKit

@Suite("Verified Home enrollment — injected, no offline permission")
struct VerifiedHomeEnrollmentTests {
    @Test func accessorDoesNotRestoreCredentialsOrRequestHTTP() async throws {
        let fixture = try EnrollmentFixture([])
        #expect(await fixture.client.currentVerifiedHomeEnrollment() == nil)
        #expect(fixture.credentials.readCount == 0)
        #expect(await fixture.transport.requestCount == 0)
    }

    @Test(arguments: [false, true])
    func issuesOnlyAfterVerifiedSelectionWithoutPersistingTicket(protected: Bool) async throws {
        let fixture = try EnrollmentFixture([.directory(protected: protected), .selection(), .verification()])
        _ = try await fixture.client.homeMembers()
        #expect(await fixture.client.currentVerifiedHomeEnrollment() == nil)
        _ = try await fixture.client.selectHomeMember(id: "71", pin: protected ? enrollmentFixturePIN : nil)
        let ticket = try #require(await fixture.client.currentVerifiedHomeEnrollment())
        #expect(ticket.authorizationAccountID == "BOOTSTRAP_ACCOUNT_SENTINEL")
        #expect(ticket.profileID == "71" && ticket.isProtected == protected)
        try await fixture.client.validateVerifiedHomeEnrollment(ticket)
        #expect(await fixture.transport.requestCount == 3)
        let saved = String(decoding: try #require(try fixture.credentials.read()), as: UTF8.self)
        #expect(!saved.contains(ticket.id.uuidString))
        #expect(!saved.contains(enrollmentSelectedToken))
        #expect(!saved.contains("homeEnrollment"))
        #expect(String(reflecting: ticket) == ticket.description)
        #expect(!ticket.description.contains(ticket.authorizationAccountID))
        #expect(Set(Mirror(reflecting: ticket).children.compactMap(\.label)) == ["state"])
    }

    @Test(arguments: EnrollmentRejection.allCases)
    fileprivate func rejectedSelectionCannotIssueAnEnrollment(rejection: EnrollmentRejection) async throws {
        let fixture = try EnrollmentFixture(rejection.steps)
        _ = try await fixture.client.homeMembers()
        await #expect(throws: rejection.error) {
            try await fixture.client.selectHomeMember(id: "71", pin: enrollmentFixturePIN)
        }
        #expect(await fixture.client.currentVerifiedHomeEnrollment() == nil)
        #expect(await fixture.transport.requestCount == rejection.steps.count)
    }

    @Test func foreignClientCannotValidateIdenticalPersonMetadata() async throws {
        let first = try EnrollmentFixture([.directory(), .selection(), .verification()])
        let second = try EnrollmentFixture([.directory(), .selection(), .verification()])
        let ticket = try await first.select()
        let other = try await second.select()
        #expect(ticket.authorizationAccountID == other.authorizationAccountID && ticket.profileID == other.profileID)
        await #expect(throws: PlexError.homeProfileSelectionRequired) {
            try await second.client.validateVerifiedHomeEnrollment(ticket)
        }
        try await second.client.validateVerifiedHomeEnrollment(other)
        #expect(await first.transport.requestCount == 3)
        #expect(await second.transport.requestCount == 3)
    }

    @Test func internallyReconstructedMetadataIsNotAnIssuedTicket() async throws {
        let fixture = try EnrollmentFixture([.directory(), .selection(), .verification()])
        let ticket = try await fixture.select()
        let session = try #require(await fixture.client.activeProfileSession())
        // Test-only internal access simulates a copied declaration, not a public constructor.
        let fabricated = PlexVerifiedHomeEnrollment(session: session, issuer: ticket.issuer,
            generation: ticket.generation, selectionGeneration: ticket.selectionGeneration)
        #expect(fabricated.id != ticket.id)
        await #expect(throws: PlexError.homeProfileSelectionRequired) {
            try await fixture.client.validateVerifiedHomeEnrollment(fabricated)
        }
        try await fixture.client.validateVerifiedHomeEnrollment(ticket)
    }

    @Test(arguments: EnrollmentRetirement.allCases)
    fileprivate func retirementRejectsPriorTicketEvenWhenCredentialMutationFails(retirement: EnrollmentRetirement) async throws {
        let fixture = try EnrollmentFixture([.directory(), .selection(), .verification()])
        let ticket = try await fixture.select()
        switch retirement {
        case .selectionCancel: await fixture.client.cancelHomeSelection()
        case .lock: try await fixture.client.requireHomeProfileSelection()
        case .signOut: try await fixture.client.signOut()
        case .failedLockSave:
            fixture.credentials.rejectWrites()
            await #expect(throws: PlexError.credentialStorage) { try await fixture.client.requireHomeProfileSelection() }
        case .failedSignOutRemoval:
            fixture.credentials.rejectRemoval()
            await #expect(throws: PlexError.credentialStorage) { try await fixture.client.signOut() }
        }
        #expect(await fixture.client.currentVerifiedHomeEnrollment() == nil)
        await #expect(throws: PlexError.homeProfileSelectionRequired) {
            try await fixture.client.validateVerifiedHomeEnrollment(ticket)
        }
        #expect(await fixture.transport.requestCount == 3)
    }

    @Test func reselectionOfSamePersonDoesNotResurrectThePriorIssuance() async throws {
        let fixture = try EnrollmentFixture([.directory(), .selection(), .verification(), .selection(), .verification()])
        let old = try await fixture.select()
        _ = try await fixture.client.selectHomeMember(id: "71", pin: enrollmentFixturePIN)
        let current = try #require(await fixture.client.currentVerifiedHomeEnrollment())
        #expect(current.id != old.id && current.profileID == old.profileID)
        await #expect(throws: PlexError.homeProfileSelectionRequired) {
            try await fixture.client.validateVerifiedHomeEnrollment(old)
        }
        try await fixture.client.validateVerifiedHomeEnrollment(current)
        #expect(await fixture.transport.requestCount == 5)
    }

    @Test func delayedVerifiedOldPersonCannotReplaceNewerEnrollment() async throws {
        let gate = EnrollmentGate()
        let fixture = try EnrollmentFixture([
            .directory(secondPerson: true), .selection(), .verification(gate: gate),
            .selection(person: "72"), .verification(person: "72")
        ])
        _ = try await fixture.client.homeMembers()
        let old = Task { try await fixture.client.selectHomeMember(id: "71", pin: enrollmentFixturePIN) }
        await fixture.transport.waitForRequests(3)
        #expect(await fixture.client.currentVerifiedHomeEnrollment() == nil)
        _ = try await fixture.client.selectHomeMember(id: "72")
        let current = try #require(await fixture.client.currentVerifiedHomeEnrollment())
        await gate.open()
        await #expect(throws: CancellationError.self) { try await old.value }
        #expect(await fixture.client.currentVerifiedHomeEnrollment() == current)
        #expect(current.profileID == "72")
        try await fixture.client.validateVerifiedHomeEnrollment(current)
        #expect(await fixture.transport.requestCount == 5)
    }

    @Test func cancelledVerificationCannotIssueTicket() async throws {
        let gate = EnrollmentGate()
        let fixture = try EnrollmentFixture([.directory(), .selection(), .verification(gate: gate)])
        _ = try await fixture.client.homeMembers()
        let selection = Task { try await fixture.client.selectHomeMember(id: "71", pin: enrollmentFixturePIN) }
        await fixture.transport.waitForRequests(3)
        selection.cancel()
        await gate.open()
        await #expect(throws: CancellationError.self) { try await selection.value }
        #expect(await fixture.client.currentVerifiedHomeEnrollment() == nil)
        #expect(await fixture.client.activeProfileSession() == nil)
    }

    @Test func cancelledConsumerCannotValidateOrRetireUnrelatedCurrentTicket() async throws {
        let fixture = try EnrollmentFixture([.directory(), .selection(), .verification()])
        let ticket = try await fixture.select()
        let gate = EnrollmentGate()
        let consumer = Task {
            await gate.wait()
            #expect(await fixture.client.currentVerifiedHomeEnrollment() == nil)
            try await fixture.client.validateVerifiedHomeEnrollment(ticket)
        }
        consumer.cancel()
        await gate.open()
        await #expect(throws: CancellationError.self) { try await consumer.value }
        #expect(await fixture.client.currentVerifiedHomeEnrollment() == ticket)
        try await fixture.client.validateVerifiedHomeEnrollment(ticket)
    }

    @Test func selectedResourceRejectionRetiresEnrollmentWithoutBorrowingBootstrapAuthority() async throws {
        let fixture = try EnrollmentFixture([.directory(), .selection(), .verification(), .resourceRejection])
        let ticket = try await fixture.select()
        await #expect(throws: PlexError.homeProfileSelectionRequired) { try await fixture.client.servers() }
        #expect(await fixture.client.currentVerifiedHomeEnrollment() == nil)
        await #expect(throws: PlexError.homeProfileSelectionRequired) {
            try await fixture.client.validateVerifiedHomeEnrollment(ticket)
        }
        #expect(await fixture.transport.requestCount == 4)
    }

    @Test func coldClientHasNoEnrollmentFromSavedBootstrapOrPreviousTicket() async throws {
        let fixture = try EnrollmentFixture([.directory(), .selection(), .verification()])
        let ticket = try await fixture.select()
        let coldTransport = EnrollmentTransport([])
        let cold = PlexClient(transport: coldTransport, credentialStore: fixture.credentials, now: { enrollmentDate })
        #expect(await cold.currentVerifiedHomeEnrollment() == nil)
        await #expect(throws: PlexError.homeProfileSelectionRequired) { try await cold.restoredAccountID() }
        await #expect(throws: PlexError.homeProfileSelectionRequired) { try await cold.validateVerifiedHomeEnrollment(ticket) }
        #expect(await coldTransport.requestCount == 0)
    }

    @Test func diagnosticResetDoesNotChangeEnrollmentAuthority() async throws {
        let fixture = try EnrollmentFixture([.directory(), .selection(), .verification()])
        let ticket = try await fixture.select()
        await fixture.client.resetDiagnosticReceipts()
        #expect(await fixture.client.currentVerifiedHomeEnrollment() == ticket)
        try await fixture.client.validateVerifiedHomeEnrollment(ticket)
        #expect(await fixture.transport.requestCount == 3)
    }

    @Test(arguments: ["BOOTSTRAP_ACCOUNT_SENTINEL", "OTHER_ACCOUNT_SENTINEL"])
    func completedBrowserAuthorizationRetiresTicketEvenForSameAccount(account: String) async throws {
        let fixture = try EnrollmentFixture([
            .directory(), .selection(), .verification(),
            .accountRegistration, .accountPoll, .accountIdentity(account: account)
        ])
        let ticket = try await fixture.select()
        let browser = try await fixture.client.beginSignIn()
        #expect(try await fixture.client.pollSignIn(browser) == account)
        #expect(await fixture.client.currentVerifiedHomeEnrollment() == nil)
        await #expect(throws: PlexError.homeProfileSelectionRequired) {
            try await fixture.client.validateVerifiedHomeEnrollment(ticket)
        }
        #expect(await fixture.transport.requestCount == 6)
    }
}

private enum EnrollmentRejection: Sendable, CaseIterable {
    case switchRejected, malformedSwitch, verificationRejected, identityMismatch
    var error: PlexError {
        switch self {
        case .switchRejected: .homeUnlockRejected
        case .identityMismatch: .homeProfileIdentityMismatch
        case .malformedSwitch, .verificationRejected: .homeProfileVerificationFailed
        }
    }
    var steps: [EnrollmentTransport.Step] {
        switch self {
        case .switchRejected: [.directory(), .selection(status: 401)]
        case .malformedSwitch: [.directory(), .selection(wire: "{}")]
        case .verificationRejected: [.directory(), .selection(), .verification(status: 401)]
        case .identityMismatch: [.directory(), .selection(), .verification(person: "72")]
        }
    }
}

private enum EnrollmentRetirement: Sendable, CaseIterable {
    case selectionCancel, lock, signOut, failedLockSave, failedSignOutRemoval
}
private let enrollmentDate = Date(timeIntervalSince1970: 1_700_000_000)
private let enrollmentFixturePIN = "1234" // Synthetic protocol fixture, never a user PIN.
private let enrollmentSelectedToken = "SELECTED_CREDENTIAL_SENTINEL"

private struct EnrollmentFixture {
    let client: PlexClient
    let transport: EnrollmentTransport
    let credentials: EnrollmentCredentials
    init(_ steps: [EnrollmentTransport.Step]) throws {
        let stored = DeviceCredentials(clientID: "CLIENT_SENTINEL", keyID: "KEY_SENTINEL",
            privateKey: Data(repeating: 0, count: 32), accountID: "BOOTSTRAP_ACCOUNT_SENTINEL",
            accountToken: "BOOTSTRAP_CREDENTIAL_SENTINEL", tokenExpiresAt: enrollmentDate.addingTimeInterval(86_400))
        credentials = try EnrollmentCredentials(stored)
        transport = EnrollmentTransport(steps)
        client = PlexClient(transport: transport, credentialStore: credentials, now: { enrollmentDate })
    }
    func select() async throws -> PlexVerifiedHomeEnrollment {
        _ = try await client.homeMembers()
        _ = try await client.selectHomeMember(id: "71", pin: enrollmentFixturePIN)
        return try #require(await client.currentVerifiedHomeEnrollment())
    }
}

private final class EnrollmentCredentials: CredentialStore {
    private struct State: Sendable { var data: Data?; var reads = 0; var rejectWrites = false; var rejectRemoval = false }
    private let state: Mutex<State>
    init(_ credentials: DeviceCredentials) throws { state = Mutex(State(data: try JSONEncoder().encode(credentials))) }
    var readCount: Int { state.withLock { $0.reads } }
    func read() throws -> Data? { state.withLock { $0.reads += 1; return $0.data } }
    func write(_ data: Data) throws {
        try state.withLock { guard !$0.rejectWrites else { throw PlexError.credentialStorage }; $0.data = data }
    }
    func remove() throws {
        try state.withLock { guard !$0.rejectRemoval else { throw PlexError.credentialStorage }; $0.data = nil }
    }
    func rejectWrites() { state.withLock { $0.rejectWrites = true } }
    func rejectRemoval() { state.withLock { $0.rejectRemoval = true } }
}

private actor EnrollmentGate {
    private var opened = false
    private var waiters: [CheckedContinuation<Void, Never>] = []
    func wait() async { if !opened { await withCheckedContinuation { waiters.append($0) } } }
    func open() { opened = true; let pending = waiters; waiters = []; pending.forEach { $0.resume() } }
}

private actor EnrollmentTransport: PlexTransport {
    struct Step: Sendable {
        let host: String
        let path: String
        let result: HTTPResult
        var gate: EnrollmentGate?
        static func directory(protected: Bool = true, secondPerson: Bool = false) -> Self {
            let second = secondPerson ? #"<User id="72" title="SECOND_PERSON" protected="0"/>"# : ""
            let wire = "<MediaContainer size=\"\(secondPerson ? 2 : 1)\"><User id=\"71\" title=\"PERSON_SENTINEL\" protected=\"\(protected ? 1 : 0)\"/>\(second)</MediaContainer>"
            return .init(host: "plex.tv", path: "/api/home/users", result: .init(data: Data(wire.utf8), status: 200, headers: [:]))
        }
        static func selection(person: String = "71", status: Int = 201, wire: String? = nil) -> Self {
            let body = wire ?? "{\"id\":\"\(person)\",\"authenticationToken\":\"\(enrollmentSelectedToken)\"}"
            return .init(host: "plex.tv", path: "/api/home/users/\(person)/switch", result: .init(data: Data(body.utf8), status: status, headers: [:]))
        }
        static func verification(person: String = "71", status: Int = 200, gate: EnrollmentGate? = nil) -> Self {
            let wire = "{\"id\":\"\(person)\",\"title\":\"PERSON_SENTINEL\"}"
            return .init(host: "plex.tv", path: "/api/v2/user", result: .init(data: Data(wire.utf8), status: status, headers: [:]), gate: gate)
        }
        static var resourceRejection: Self {
            .init(host: "clients.plex.tv", path: "/api/v2/resources", result: .init(data: Data("[]".utf8), status: 401, headers: [:]))
        }
        static var accountRegistration: Self {
            .init(host: "clients.plex.tv", path: "/api/v2/pins", result: .init(
                data: Data(#"{"id":1,"code":"BROWSER_CODE_SENTINEL","expiresIn":600}"#.utf8), status: 201, headers: [:]))
        }
        static var accountPoll: Self {
            .init(host: "clients.plex.tv", path: "/api/v2/pins/1", result: .init(
                data: Data(#"{"authToken":"NEW_BOOTSTRAP_CREDENTIAL_SENTINEL"}"#.utf8), status: 200, headers: [:]))
        }
        static func accountIdentity(account: String) -> Self {
            .init(host: "clients.plex.tv", path: "/api/v2/user", result: .init(
                data: Data("{\"id\":\"\(account)\"}".utf8), status: 200, headers: [:]))
        }
    }
    private var steps: [Step]
    private(set) var requestCount = 0
    private var waiters: [(Int, CheckedContinuation<Void, Never>)] = []
    init(_ steps: [Step]) { self.steps = steps }
    func send(_ request: URLRequest, maximumBytes: Int) async throws -> HTTPResult {
        requestCount += 1
        let ready = waiters.filter { requestCount >= $0.0 }
        waiters.removeAll { requestCount >= $0.0 }
        ready.forEach { $0.1.resume() }
        let step = try #require(steps.isEmpty ? nil : steps.removeFirst(), "Unexpected injected enrollment request")
        try #require(request.url?.scheme == "https" && request.url?.host == step.host && request.url?.path == step.path)
        try #require(step.result.data.count <= maximumBytes)
        if let gate = step.gate { await gate.wait() }
        return step.result
    }
    func waitForRequests(_ count: Int) async {
        guard requestCount < count else { return }
        await withCheckedContinuation { waiters.append((count, $0)) }
    }
}
