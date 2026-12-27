import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import RevAMPedDomain
import Synchronization
import Testing
@testable import PlexKit

@Suite("Plex typed diagnostics — inert injected boundaries")
struct PlexDiagnosticsTests {
    @Test func switchSuccessAndVerificationRejectionStayDistinct() async throws {
        let fixture = try DiagnosticsFixture([
            .directory, .switchResult(), .verification(status: 401)
        ])
        _ = try await fixture.client.homeMembers()
        await #expect(throws: PlexError.homeProfileVerificationFailed) {
            try await fixture.client.selectHomeMember(id: "71", pin: "1234")
        }
        let receipts = await fixture.client.diagnosticReceipts().filter { $0.stage != .homeDirectory }
        #expect(receipts.map(\.stage) == [.homeSwitch, .homeVerification])
        #expect(receipts.map(\.status) == [201, 401])
        #expect(receipts.map(\.ordinal) == [1, 2])
        #expect(Set(receipts.map(\.operationID)).count == 1)
        #expect(receipts.map(\.originKind) == [.plexHome, .plexHome])
        #expect(receipts.map(\.schema) == [.accepted, .notChecked])
        #expect(receipts.map(\.disposition) == [.accepted, .httpRejected])
        #expect(await fixture.client.activeProfileSession() == nil)
        #expect(await fixture.transport.paths == ["/api/home/users", "/api/home/users/71/switch", "/api/v2/user"])
        #expect(await fixture.transport.hosts == ["plex.tv", "plex.tv", "plex.tv"])
        let requests = await fixture.transport.requests
        #expect(requests[1].httpMethod == "POST" && requests[1].url?.query == nil)
        #expect(requests[1].httpBody == Data("pin=1234".utf8))
        #expect(requests[2].value(forHTTPHeaderField: "X-Plex-Token") == diagnosticsSelectedToken)
        #expect(try fixture.store.device()?.accountToken == diagnosticsBootstrapToken)
        assertPrivate(receipts)
    }

    @Test func switchRejectionNeverCreatesVerificationEvidence() async throws {
        let fixture = try DiagnosticsFixture([.directory, .switchResult(status: 401)])
        _ = try await fixture.client.homeMembers()
        await #expect(throws: PlexError.homeUnlockRejected) {
            try await fixture.client.selectHomeMember(id: "71", pin: "1234")
        }
        let receipts = await fixture.client.diagnosticReceipts()
        let rejection = try #require(receipts.last)
        #expect(rejection.stage == .homeSwitch && rejection.status == 401)
        #expect(rejection.schema == .notChecked && rejection.identity == .notChecked)
        #expect(rejection.disposition == .httpRejected)
        #expect(!receipts.contains { $0.stage == .homeVerification })
        #expect(await fixture.transport.requests.count == 2)
    }

    @Test(arguments: [#"{"id":"71"}"#, #"{"id":"71","authenticationToken":""}"#,
                      #"{"id":"72","authenticationToken":"SELECTED_TOKEN_SENTINEL"}"#])
    func invalidSelectedTokenDoesNotInventIdentityOrVerification(wire: String) async throws {
        let fixture = try DiagnosticsFixture([.directory, .switchResult(wire: wire)])
        _ = try await fixture.client.homeMembers()
        await #expect(throws: PlexError.homeProfileVerificationFailed) {
            try await fixture.client.selectHomeMember(id: "71", pin: "1234")
        }
        let receipts = await fixture.client.diagnosticReceipts()
        let rejection = try #require(receipts.last)
        #expect(rejection.stage == .homeSwitch && rejection.status == 201)
        #expect(rejection.schema == .rejected && rejection.identity == .notChecked)
        #expect(rejection.disposition == .schemaRejected)
        #expect(!receipts.contains { $0.stage == .homeVerification })
        #expect(await fixture.transport.requests.count == 2)
    }

    @Test(arguments: ["{}", "{malformed", #"{"id":"72"}"#])
    func verificationSchemaAndExplicitIdentityHaveDifferentFacts(wire: String) async throws {
        let fixture = try DiagnosticsFixture([.directory, .switchResult(), .verification(wire: wire)])
        _ = try await fixture.client.homeMembers()
        let mismatch = wire.contains("72")
        await #expect(throws: mismatch ? PlexError.homeProfileIdentityMismatch : PlexError.homeProfileVerificationFailed) {
            try await fixture.client.selectHomeMember(id: "71", pin: "1234")
        }
        let receipt = try #require(await fixture.client.diagnosticReceipts().last)
        #expect(receipt.stage == .homeVerification && receipt.status == 200)
        #expect(receipt.schema == (mismatch ? .accepted : .rejected))
        #expect(receipt.identity == (mismatch ? .mismatched : .notChecked))
        #expect(receipt.disposition == (mismatch ? .identityMismatch : .schemaRejected))
    }

    @Test func successfulIdentityDoesNotPersistSelectedAuthority() async throws {
        let fixture = try DiagnosticsFixture([.directory, .switchResult(), .verification()])
        _ = try await fixture.client.homeMembers()
        let session = try await fixture.client.selectHomeMember(id: "71", pin: "1234")
        #expect(session.profileID == "71")
        let receipt = try #require(await fixture.client.diagnosticReceipts().last)
        #expect(receipt.stage == .homeVerification && receipt.identity == .matched)
        #expect(receipt.schema == .accepted && receipt.disposition == .accepted)
        let persisted = String(decoding: try #require(try fixture.store.read()), as: UTF8.self)
        #expect(!persisted.contains(diagnosticsSelectedToken))
        assertPrivate(await fixture.client.diagnosticReceipts())
    }

    @Test func rejectedDisplayNameDoesNotUndoObservedIdentityMatch() async throws {
        let fixture = try DiagnosticsFixture([
            .directory, .switchResult(), .verification(wire: #"{"id":"71","title":""}"#)
        ])
        _ = try await fixture.client.homeMembers()
        await #expect(throws: PlexError.homeProfileVerificationFailed) {
            try await fixture.client.selectHomeMember(id: "71", pin: "1234")
        }
        let receipt = try #require(await fixture.client.diagnosticReceipts().last)
        #expect(receipt.stage == .homeVerification && receipt.status == 200)
        #expect(receipt.identity == .matched && receipt.schema == .rejected)
        #expect(receipt.disposition == .schemaRejected)
        #expect(await fixture.client.activeProfileSession() == nil)
    }

    @Test func accountResources401IsNotPMS401() async throws {
        let fixture = try DiagnosticsFixture([
            .directory, .switchResult(), .verification(), .resources(status: 401)
        ])
        _ = try await fixture.client.homeMembers()
        _ = try await fixture.client.selectHomeMember(id: "71", pin: "1234")
        await #expect(throws: PlexError.homeProfileSelectionRequired) { try await fixture.client.servers() }
        let receipt = try #require(await fixture.client.diagnosticReceipts().last)
        #expect(receipt.stage == .resources && receipt.originKind == .plexAccount && receipt.status == 401)
        #expect(receipt.schema == .notChecked && receipt.disposition == .httpRejected)
        #expect(try await fixture.client.homeSelectionRequired())
        #expect(await fixture.transport.requests.count == 4)
        #expect(await fixture.transport.hosts.last == "clients.plex.tv")
    }

    @Test func PMSRecoveryKeepsOneCorrelationAndExistingRequestBudget() async throws {
        let fixture = try DiagnosticsFixture([
            .resources(), .identity, .sections(status: 401), .resources(), .sections(status: 401)
        ])
        await #expect(throws: PlexError.serverAccessRejected) {
            try await fixture.client.libraries(server: diagnosticsServer)
        }
        let receipts = await fixture.client.diagnosticReceipts()
        #expect(Set(receipts.map(\.operationID)).count == 1)
        #expect(receipts.map(\.ordinal) == Array(1...UInt64(receipts.count)))
        let pms = receipts.filter { $0.stage == .serverRead }
        #expect(pms.map(\.status) == [401, 401])
        #expect(pms.allSatisfy { $0.originKind == .plexServer && $0.schema == .notChecked && $0.disposition == .httpRejected })
        let identity = try #require(receipts.first { $0.stage == .serverIdentity })
        #expect(identity.status == 200 && identity.identity == .matched && identity.schema == .accepted)
        #expect(receipts.filter { $0.stage == .resources }.allSatisfy { $0.status == 200 })
        #expect(await fixture.transport.paths == ["/api/v2/resources", "/identity", "/library/sections", "/api/v2/resources", "/library/sections"])
        let requests = await fixture.transport.requests
        #expect(requests[1].value(forHTTPHeaderField: "X-Plex-Token") == nil)
        #expect(requests[2].value(forHTTPHeaderField: "X-Plex-Token") == diagnosticsServerToken)
        #expect(requests[4].value(forHTTPHeaderField: "X-Plex-Token") == diagnosticsServerToken)
        assertPrivate(receipts)
    }

    @Test func observedAccountRejectionSurvivesExistingValidator() async throws {
        let fixture = try DiagnosticsFixture([.resources(status: 403)])
        await #expect(throws: MusicError.forbidden) { try await fixture.client.servers() }
        let receipt = try #require(await fixture.client.diagnosticReceipts().last)
        #expect(receipt.stage == .resources && receipt.status == 403 && receipt.disposition == .httpRejected)
        #expect(await fixture.transport.requests.count == 1)
    }

    @Test func paginationKeepsCorrelationAndOrdinalsAcrossEviction() async throws {
        let pages = (0..<65).map { offset in
            DiagnosticsTransport.Step.sections(wire: "{\"MediaContainer\":{\"size\":1,\"offset\":\(offset),\"totalSize\":65,\"Directory\":[{\"key\":\"\(offset + 1)\",\"type\":\"artist\",\"title\":\"NAME_SENTINEL\"}]}}")
        }
        let fixture = try DiagnosticsFixture([.resources(), .identity] + pages)
        let libraries = try await fixture.client.libraries(server: diagnosticsServer)
        #expect(libraries.count == 65)
        let receipts = await fixture.client.diagnosticReceipts()
        #expect(receipts.count == 64 && Set(receipts.map(\.operationID)).count == 1)
        #expect(receipts.map(\.ordinal) == Array(UInt64(5)...68))
        #expect(receipts.allSatisfy { $0.stage == .serverRead && $0.status == 200 && $0.schema == .notChecked })
        let requests = await fixture.transport.requests
        #expect(requests.count == 67)
        for (offset, request) in requests.suffix(65).enumerated() {
            #expect(request.value(forHTTPHeaderField: "X-Plex-Container-Start") == String(offset))
            #expect(request.value(forHTTPHeaderField: "X-Plex-Container-Size") == "250")
        }
        assertPrivate(receipts)
    }

    @Test(arguments: [false, true])
    func transportUnsafeOriginDoesNotInventRedirectStatus(deliveredHTTP: Bool) async throws {
        let step = DiagnosticsTransport.Step.resources(status: 302, failure: deliveredHTTP ? nil : .unsafeURL)
        let fixture = try DiagnosticsFixture([step])
        await #expect(throws: MusicError.unsafeURL) { try await fixture.client.servers() }
        let receipt = try #require(await fixture.client.diagnosticReceipts().last)
        #expect(receipt.status == (deliveredHTTP ? 302 : nil))
        #expect(receipt.disposition == (deliveredHTTP ? .httpRejected : .unsafeOrigin))
        #expect(receipt.schema == .notChecked)
    }

    @Test func privateTransportErrorTextCannotEnterVerificationReceipt() async throws {
        let fixture = try DiagnosticsFixture([
            .directory, .switchResult(), .verification(privateError: true)
        ])
        _ = try await fixture.client.homeMembers()
        await #expect(throws: PlexError.homeProfileVerificationFailed) {
            try await fixture.client.selectHomeMember(id: "71", pin: "1234")
        }
        let receipts = await fixture.client.diagnosticReceipts()
        let receipt = try #require(receipts.last)
        #expect(receipt.stage == .homeVerification && receipt.status == nil)
        #expect(receipt.disposition == .transportFailed && receipt.schema == .notChecked)
        assertPrivate(receipts)
    }

    @Test(arguments: DiagnosticsRetirement.allCases, [200, 401])
    fileprivate func lateVerificationCannotRepopulateOrRebaseDiagnostics(action: DiagnosticsRetirement, status: Int) async throws {
        let gate = DiagnosticsGate()
        let fixture = try DiagnosticsFixture([
            .directory, .switchResult(), .verification(status: status, gate: gate)
        ])
        _ = try await fixture.client.homeMembers()
        let selection = Task { try await fixture.client.selectHomeMember(id: "71", pin: "1234") }
        await fixture.transport.waitForRequests(3)
        let operation = try #require(await fixture.client.diagnosticReceipts().last).operationID
        switch action {
        case .cancelSelection: await fixture.client.cancelHomeSelection()
        case .cancelTask: selection.cancel()
        case .signOut: try await fixture.client.signOut()
        case .lock: try await fixture.client.requireHomeProfileSelection()
        case .reset: await fixture.client.resetDiagnosticReceipts()
        }
        await gate.open()
        if action == .reset {
            if status == 200 { _ = try await selection.value }
            else {
                await #expect(throws: PlexError.homeProfileVerificationFailed) { try await selection.value }
            }
        } else {
            await #expect(throws: CancellationError.self) { try await selection.value }
        }
        let receipts = await fixture.client.diagnosticReceipts()
        #expect(!receipts.contains { $0.operationID == operation && $0.stage == .homeVerification })
        if action == .reset || action == .signOut { #expect(receipts.isEmpty) }
        if action != .reset { #expect(await fixture.client.activeProfileSession() == nil) }
        #expect(await fixture.transport.requests.count == 3)
    }

    @Test func connectionChecksShowSelectionAndVerificationAsSeparateSteps() async throws {
        let fixture = try DiagnosticsFixture([.directory, .switchResult(), .verification(status: 401)])
        _ = try await fixture.client.homeMembers()
        let previous = await fixture.client.connectionChecks()
        await #expect(throws: PlexError.homeProfileVerificationFailed) {
            try await fixture.client.selectHomeMember(id: "71", pin: "1234")
        }
        let current = await fixture.client.connectionChecks()
        #expect(current.id != previous.id)
        #expect(current.stepCount == 3 && current.operations.count == 2)
        let selection = try #require(current.operations.first)
        #expect(selection.steps.map(\.checkName) == ["Select profile", "Verify listener"])
        #expect(selection.steps.map(\.outcome) == ["Accepted", "Declined"])
        #expect(selection.steps.map(\.status) == [201, 401])
        #expect(selection.guidance?.contains("locked") == true)
        #expect(!selection.startsMidway)
        #expect(Mirror(reflecting: current).children.isEmpty)
        let messages = current.operations.flatMap { operation in
            [operation.guidance ?? ""] + operation.steps.flatMap { [$0.checkName, $0.outcome] }
        }.joined(separator: " ")
        for sentinel in ["SENTINEL", "1234", "plex.tv", "/api/", "http:", "https:"] {
            #expect(!messages.contains(sentinel))
        }
        #expect(await fixture.client.clearConnectionChecks(previous) == current)
        let cleared = await fixture.client.clearConnectionChecks(current)
        #expect(cleared.id != current.id && cleared.operations.isEmpty && cleared.stepCount == 0)
        #expect(await fixture.transport.requests.count == 3)
        #expect(await fixture.client.activeProfileSession() == nil)
    }

    @Test func inspectionOrdersInterleavedOperationsAndMarksTruncation() throws {
        var journal = PlexDiagnosticJournal()
        let first = UUID(), second = UUID()
        for ordinal in 1...66 {
            let separate = ordinal == 65
            journal.append(.init(operationID: separate ? second : first, ordinal: separate ? 1 : UInt64(ordinal),
                stage: .serverRead, originKind: .plexServer, status: 200,
                schema: .notChecked, identity: .notChecked, disposition: .accepted))
        }
        let view = journal.snapshot
        #expect(view.stepCount == 64)
        #expect(view.operations.map(\.id) == [first, second])
        let newest = try #require(view.operations.first)
        #expect(newest.startsMidway && newest.steps.first?.ordinal == 3)
        #expect(newest.steps.last?.ordinal == 66 && newest.guidance == nil)
        #expect(view.operations.last?.startsMidway == false)
        #expect(view == journal.snapshot)
        journal.reset()
        #expect(journal.snapshot.id != view.id && journal.snapshot.operations.isEmpty)
    }

    @Test func diagnosticResetChangesNoCredentialOrHomeAuthority() async throws {
        let fixture = try DiagnosticsFixture([.directory, .switchResult(), .verification()])
        _ = try await fixture.client.homeMembers()
        let selected = try await fixture.client.selectHomeMember(id: "71", pin: "1234")
        let stored = try fixture.store.read()
        await fixture.client.resetDiagnosticReceipts()
        #expect(await fixture.client.diagnosticReceipts().isEmpty)
        #expect(await fixture.client.activeProfileSession() == selected)
        #expect(try fixture.store.read() == stored)
        #expect(await fixture.transport.requests.count == 3)
    }

    @Test(arguments: [200, 401])
    func newerPersonDiscardsBothLateVerificationOutcomes(status: Int) async throws {
        let gate = DiagnosticsGate()
        let directory = #"<MediaContainer size="2"><User id="71" title="NAME_SENTINEL" protected="1"/><User id="72" title="NAME_SENTINEL" protected="0"/></MediaContainer>"#
        let fixture = try DiagnosticsFixture([
            .directory(wire: directory), .switchResult(), .verification(status: status, gate: gate),
            .switchResult(member: "72", wire: #"{"id":"72","authenticationToken":"SELECTED_TOKEN_SENTINEL"}"#),
            .verification(wire: #"{"id":"72","title":"NAME_SENTINEL"}"#)
        ])
        _ = try await fixture.client.homeMembers()
        let oldSelection = Task { try await fixture.client.selectHomeMember(id: "71", pin: "1234") }
        await fixture.transport.waitForRequests(3)
        let oldOperation = try #require(await fixture.client.diagnosticReceipts().last).operationID
        let selected = try await fixture.client.selectHomeMember(id: "72")
        await gate.open()
        await #expect(throws: CancellationError.self) { try await oldSelection.value }
        let receipts = await fixture.client.diagnosticReceipts()
        #expect(!receipts.contains { $0.operationID == oldOperation && $0.stage == .homeVerification })
        #expect(receipts.contains { $0.operationID != oldOperation && $0.stage == .homeVerification && $0.identity == .matched })
        #expect(await fixture.client.activeProfileSession() == selected)
        #expect(await fixture.transport.requests.count == 5)
    }

    @Test func concurrentOperationsKeepTheirOwnImmutableCorrelation() async throws {
        let gate = DiagnosticsGate()
        let fixture = try DiagnosticsFixture([.directory(gate: gate), .directory])
        let first = Task { try await fixture.client.homeMembers() }
        await fixture.transport.waitForRequests(1)
        _ = try await fixture.client.homeMembers()
        await gate.open()
        _ = try await first.value
        let receipts = await fixture.client.diagnosticReceipts()
        #expect(receipts.count == 2 && Set(receipts.map(\.operationID)).count == 2)
        #expect(receipts.allSatisfy { $0.ordinal == 1 && $0.stage == .homeDirectory })
    }

    @Test func receiptsStayBoundedAndExcludeEverySensitiveInputClass() async throws {
        let fixture = try DiagnosticsFixture(Array(repeating: .directory, count: 70))
        var evicted: Set<UUID> = []
        for _ in 0..<6 {
            _ = try await fixture.client.homeMembers()
            evicted.insert(try #require(await fixture.client.diagnosticReceipts().last).operationID)
        }
        for _ in 0..<64 { _ = try await fixture.client.homeMembers() }
        let receipts = await fixture.client.diagnosticReceipts()
        #expect(receipts.count == 64 && Set(receipts.map(\.operationID)).count == 64)
        #expect(Set(receipts.map(\.operationID)).isDisjoint(with: evicted))
        #expect(receipts.allSatisfy { $0.ordinal == 1 && $0.schema == .accepted })
        #expect(await fixture.transport.requests.count == 70)
        assertPrivate(receipts)
        try await fixture.client.signOut()
        #expect(await fixture.client.diagnosticReceipts().isEmpty)
    }
}

private func assertPrivate(_ receipts: [PlexDiagnosticReceipt]) {
    let fields: Set<String> = ["operationID", "ordinal", "stage", "originKind", "status", "schema", "identity", "disposition"]
    for receipt in receipts {
        #expect(Set(Mirror(reflecting: receipt).children.compactMap(\.label)) == fields)
    }
    // UUID text may coincidentally contain a short PIN. Inspect the fixed fields
    // separately; the field allowlist rejects adding any raw string field.
    let description = receipts.map {
        String(reflecting: ($0.stage, $0.originKind, $0.status, $0.schema, $0.identity, $0.disposition))
    }.joined()
    for sentinel in [diagnosticsBootstrapToken, diagnosticsSelectedToken, diagnosticsServerToken,
                     "ACCOUNT_ID_SENTINEL", "SERVER_ID_SENTINEL", "NAME_SENTINEL", "HEADER_SENTINEL",
                     "BODY_SENTINEL", "ERROR_SENTINEL", "CLIENT_ID_SENTINEL", "KEY_ID_SENTINEL",
                     "music.example.test", "plex.tv", "1234", "authenticationToken", "X-Plex-Token"] {
        #expect(!description.contains(sentinel))
    }
}

private enum DiagnosticsRetirement: Sendable, CaseIterable { case cancelSelection, cancelTask, signOut, lock, reset }
private let diagnosticsDate = Date(timeIntervalSince1970: 1_700_000_000)
private let diagnosticsBootstrapToken = "BOOTSTRAP_TOKEN_SENTINEL"
private let diagnosticsSelectedToken = "SELECTED_TOKEN_SENTINEL"
private let diagnosticsServerToken = "SERVER_TOKEN_SENTINEL"
private let diagnosticsDirectory = #"<MediaContainer size="1"><User id="71" title="NAME_SENTINEL" protected="1"/></MediaContainer>"#
private let diagnosticsResources = #"[{"clientIdentifier":"SERVER_ID_SENTINEL","name":"NAME_SENTINEL","provides":"server","accessToken":"SERVER_TOKEN_SENTINEL","connections":[{"uri":"https://music.example.test:32400","local":true,"relay":false}]}]"#
private let diagnosticsServer = PlexServer(id: "SERVER_ID_SENTINEL", name: "NAME_SENTINEL", connections: [])

private struct DiagnosticsFixture {
    let client: PlexClient
    let transport: DiagnosticsTransport
    let store: DiagnosticsCredentials

    init(_ steps: [DiagnosticsTransport.Step]) throws {
        // Unused synthetic key bytes; no nonce/token/signing flow is scripted.
        let credentials = DeviceCredentials(clientID: "CLIENT_ID_SENTINEL", keyID: "KEY_ID_SENTINEL",
            privateKey: Data(repeating: 0, count: 32), accountID: "ACCOUNT_ID_SENTINEL", accountToken: diagnosticsBootstrapToken,
            tokenExpiresAt: diagnosticsDate.addingTimeInterval(86_400))
        store = try DiagnosticsCredentials(credentials)
        transport = DiagnosticsTransport(steps)
        client = PlexClient(transport: transport, credentialStore: store, now: { diagnosticsDate })
    }
}

private final class DiagnosticsCredentials: CredentialStore {
    private let value: Mutex<Data?>
    init(_ credentials: DeviceCredentials) throws { value = Mutex(try JSONEncoder().encode(credentials)) }
    func read() throws -> Data? { value.withLock { $0 } }
    func write(_ data: Data) throws { value.withLock { $0 = data } }
    func remove() throws { value.withLock { $0 = nil } }
    func device() throws -> DeviceCredentials? { try read().map { try JSONDecoder().decode(DeviceCredentials.self, from: $0) } }
}

private actor DiagnosticsGate {
    private var opened = false
    private var waiters: [CheckedContinuation<Void, Never>] = []
    func wait() async {
        if !opened { await withCheckedContinuation { waiters.append($0) } }
    }
    func open() {
        opened = true
        let pending = waiters; waiters = []
        for waiter in pending { waiter.resume() }
    }
}

private actor DiagnosticsTransport: PlexTransport {
    struct Step: Sendable {
        let path: String
        let host: String
        let result: HTTPResult
        var gate: DiagnosticsGate?
        var failure: MusicError?
        var privateError = false

        static var directory: Step { directory() }
        static func directory(wire: String = diagnosticsDirectory, gate: DiagnosticsGate? = nil) -> Step {
            Step(path: "/api/home/users", host: "plex.tv", result: HTTPResult(data: Data(wire.utf8), status: 200, headers: [:]), gate: gate)
        }
        static func switchResult(member: String = "71", status: Int = 201, wire: String = #"{"id":"71","authenticationToken":"SELECTED_TOKEN_SENTINEL"}"#) -> Step {
            Step(path: "/api/home/users/\(member)/switch", host: "plex.tv", result: HTTPResult(data: Data(wire.utf8), status: status, headers: [:]))
        }
        static func verification(status: Int = 200, wire: String = #"{"id":"71","title":"NAME_SENTINEL"}"#, gate: DiagnosticsGate? = nil, privateError: Bool = false) -> Step {
            Step(path: "/api/v2/user", host: "plex.tv", result: HTTPResult(data: Data(wire.utf8), status: status, headers: [:]), gate: gate, privateError: privateError)
        }
        static func resources(status: Int = 200, failure: MusicError? = nil) -> Step {
            Step(path: "/api/v2/resources", host: "clients.plex.tv", result: HTTPResult(data: Data(diagnosticsResources.utf8), status: status, headers: ["fixture": "HEADER_SENTINEL"]), failure: failure)
        }
        static var identity: Step {
            Step(path: "/identity", host: "music.example.test", result: HTTPResult(data: Data(#"{"MediaContainer":{"machineIdentifier":"SERVER_ID_SENTINEL"}}"#.utf8), status: 200, headers: [:]))
        }
        static func sections(status: Int = 200, wire: String = "BODY_SENTINEL") -> Step {
            Step(path: "/library/sections", host: "music.example.test", result: HTTPResult(data: Data(wire.utf8), status: status, headers: [:]))
        }
    }
    private var steps: [Step]
    private(set) var requests: [URLRequest] = []
    private var waiters: [(Int, CheckedContinuation<Void, Never>)] = []
    var paths: [String] { requests.compactMap { $0.url?.path } }
    var hosts: [String] { requests.compactMap { $0.url?.host } }
    init(_ steps: [Step]) { self.steps = steps }

    func send(_ request: URLRequest, maximumBytes: Int) async throws -> HTTPResult {
        requests.append(request)
        let ready = waiters.filter { requests.count >= $0.0 }
        waiters.removeAll { requests.count >= $0.0 }
        for (_, waiter) in ready { waiter.resume() }
        let step = try #require(steps.isEmpty ? nil : steps.removeFirst(), "Unexpected inert diagnostic request")
        try #require(request.url?.scheme == "https" && request.url?.host == step.host && request.url?.path == step.path)
        try #require(step.result.data.count <= maximumBytes)
        if let gate = step.gate { await gate.wait() }
        if step.privateError { throw DiagnosticsPrivateError() }
        if let failure = step.failure { throw failure }
        return step.result
    }

    func waitForRequests(_ count: Int) async {
        guard requests.count < count else { return }
        await withCheckedContinuation { waiters.append((count, $0)) }
    }
}

private struct DiagnosticsPrivateError: Error {
    let detail = "ERROR_SENTINEL: SELECTED_TOKEN_SENTINEL https://music.example.test/private"
}
