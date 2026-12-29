import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import RevAMPedDomain

/// Owns one Plex account, refresh lifecycle, and verified server endpoints.
/// Public media values never contain credentials; authorization is created just before use.
public actor PlexClient {
    private static let accountBase = URL(string: "https://clients.plex.tv")!
    private static let homeBase = URL(string: "https://plex.tv")!
    private let transport: any PlexTransport

    /// A sign-in, selected Home profile and playable part do not establish download
    /// rights. No live eligibility service is configured. A future service must
    /// verify both integration rights and current person/server permissions.
    public nonisolated let canRequestOfflineOriginals: Bool

    private nonisolated func requireOriginalEligibility() throws {
        guard canRequestOfflineOriginals else { throw PlexError.downloadEligibilityUnverified }
    }
    private let credentialStore: any CredentialStore
    private let now: @Sendable () -> Date
    private var credentials: DeviceCredentials?
    private var didRestore = false
    private var generation = UUID()
    private var pendingPIN: PINAuthorization?
    private var signInGeneration = UUID()
    private var refreshTask: Task<String, any Error>?
    private var refreshID: UUID?
    private var discoveredServers: [String: PlexServer] = [:]
    private var endpoints: [String: ServerConnection] = [:]
    private let serverGrants = PlexServerGrants()
    private var homeAuthorization: HomeAuthorization?
    private let homeEnrollmentIssuer = UUID()
    private var homeEnrollment: PlexVerifiedHomeEnrollment?
    private let originalDownloadIssuer = UUID()
    private let originalPublicationFence = PlexOriginalPublicationFence()
    private let originalTransfer: PlexOriginalTransfer?
    private let beforeOriginalHash: (@Sendable () async throws -> Void)?
    private var originalDownloadAdmission: UUID?
    private var originalCompletion: PlexOriginalPendingCompletion?
    private let protectedOfflineVault: ProtectedOfflineVault?
    private let downloadedOnlyIssuer = UUID()
    private let downloadedOnlyFence = PlexDownloadedOnlyFence()
    private var downloadedOnly = false
    private var downloadedOnlySession: PlexDownloadedOnlySession?
    private var downloadedLibrarySession: PlexDownloadedOnlyLibrarySession?
    private var pendingLibraryUnlock: (epoch: UUID, source: ProtectedOfflineLibraryLocator, prepared: Bool)?
    private var protectedOfflineEnvelopes: [UUID: ProtectedOfflineEnvelope] = [:]
    private var homeDirectory: [String: PlexHomeMember] = [:]
    private var homeDirectoryAccountID: String?
    private var homeSelectionGeneration = UUID()
    private var homeLockRequired = false
    private var diagnosticJournal = PlexDiagnosticJournal()

    // Each reference belongs to this actor; only its append ordinal is mutable.
    private final class DiagnosticOperation {
        let id = UUID()
        let generation: UUID
        let homeSelection: UUID
        let revision: UUID
        var ordinal: UInt64 = 0

        init(generation: UUID, homeSelection: UUID, revision: UUID) {
            self.generation = generation; self.homeSelection = homeSelection; self.revision = revision
        }
    }
    private nonisolated let receiverMediaLifetime = ReceiverMediaLifetime()
    private struct PlaylistLeaseIdentity {
        let lease: PlaylistMutationLease
        let generation: UUID
    }
    private var playlistLease: PlaylistLeaseIdentity?

    #if canImport(Security) && canImport(LocalAuthentication)
    /// Uses ephemeral URLSession networking and device-only Keychain storage.
    public init() {
        transport = SecureTransport()
        canRequestOfflineOriginals = false
        credentialStore = KeychainCredentialStore()
        now = Date.init
        originalTransfer = nil
        beforeOriginalHash = nil
        protectedOfflineVault = .shared
    }

    #endif

    init(transport: any PlexTransport, credentialStore: any CredentialStore, now: @escaping @Sendable () -> Date = Date.init,
         originalTransfer: PlexOriginalTransfer? = nil,
         beforeOriginalHash: (@Sendable () async throws -> Void)? = nil,
         offlineVault: ProtectedOfflineVault? = nil) {
        self.transport = transport; self.credentialStore = credentialStore; self.now = now
        canRequestOfflineOriginals = transport is any SyntheticOriginalTransport
        self.originalTransfer = originalTransfer; self.beforeOriginalHash = beforeOriginalHash
        protectedOfflineVault = offlineVault
    }

    #if DEBUG
    /// Isolated entry point for the signed-out UI study. There is no Keychain,
    /// protected vault, URL session or authorization fallback in this composition.
    public static func disconnectedStudy() -> PlexClient {
        PlexClient(transport: StudyIsolation(), credentialStore: StudyIsolation())
    }

    private struct StudyIsolation: CredentialStore, PlexTransport {
        func read() throws -> Data? { nil }
        func write(_ data: Data) throws { throw PlexError.credentialStorage }
        func remove() throws {}
        func send(_ request: URLRequest, maximumBytes: Int) async throws -> HTTPResult {
            throw MusicError.authenticationRequired
        }
    }
    #endif

    /// Returns at most 64 immutable, memory-only request-boundary observations.
    public func diagnosticReceipts() -> [PlexDiagnosticReceipt] { diagnosticJournal.receipts }

    /// Clears observations and prevents already suspended operations from repopulating them.
    /// This reset changes no credential, request, retry or authentication state.
    public func resetDiagnosticReceipts() { diagnosticJournal.reset() }

    /// Settings shows one immutable sample. Reading never probes the network.
    public func connectionChecks() -> PlexConnectionChecks { diagnosticJournal.snapshot }

    /// A delayed tap may not clear new observations or a different session.
    /// The caller can show the newly sampled view if the clear became stale.
    public func clearConnectionChecks(_ reviewed: PlexConnectionChecks) -> PlexConnectionChecks {
        if !Task.isCancelled, reviewed.id == diagnosticJournal.snapshotID { diagnosticJournal.reset() }
        return diagnosticJournal.snapshot
    }

    /// Returns locally retained account identity without requiring a network connection.
    public func restoredAccountID() throws -> String? {
        try restore()
        guard let account = credentials?.accountID else { return nil }
        if homeModeEnabled {
            guard let homeAuthorization else { throw PlexError.homeProfileSelectionRequired }
            return homeAuthorization.session.profileID
        }
        return account
    }

    /// Bootstrap identity can present a locked profile picker without exposing a prior library.
    public func restoredAuthorizationAccountID() throws -> String? {
        try restore()
        return credentials?.accountID
    }

    /// True when Home mode was selected but no profile is unlocked in this process.
    public func homeSelectionRequired() throws -> Bool {
        try restore()
        return homeModeEnabled && homeAuthorization == nil
    }

    /// Persists the cold-launch lock before invalidating current profile/catalog authority.
    /// No selected profile token or PIN is saved; offline cold unlocking remains unsupported.
    public func requireHomeProfileSelection() throws {
        try Task.checkCancellation()
        try restore()
        guard var device = credentials, device.accountID != nil else { throw MusicError.authenticationRequired }
        device.requiresHomeSelection = true
        homeLockRequired = true
        // Fail closed in this process even if secure storage cannot save the lock intent.
        lockHomeContext()
        try save(device)
    }

    /// Lists safe Home metadata through the bootstrap account; never changes profile authority.
    public func homeMembers() async throws -> [PlexHomeMember] {
        try Task.checkCancellation()
        try restore()
        let epoch = generation
        let diagnostic = makeDiagnosticOperation()
        let token = try await bootstrapAccountToken()
        try check(epoch)
        guard let device = credentials, let account = device.accountID else { throw MusicError.authenticationRequired }
        let result: HTTPResult
        do { result = try await homeRequest(path: "/api/home/users", token: token, device: device) }
        catch {
            recordDiagnostic(diagnostic, stage: .homeDirectory, origin: .plexHome,
                             disposition: Self.diagnosticTransportDisposition(error))
            throw error
        }
        try check(epoch)
        do {
            try Self.validateHomeStatus(result.status, selecting: false)
            let members = try HomeWire.members(result.data)
            recordDiagnostic(diagnostic, stage: .homeDirectory, origin: .plexHome, status: result.status,
                             schema: .accepted, disposition: .accepted)
            homeDirectory = Dictionary(uniqueKeysWithValues: members.map { ($0.id, $0) })
            homeDirectoryAccountID = account
            return members
        } catch {
            let acceptedHTTP = (200...299).contains(result.status)
            recordDiagnostic(diagnostic, stage: .homeDirectory, origin: .plexHome, status: result.status,
                             schema: acceptedHTTP ? .rejected : .notChecked,
                             disposition: acceptedHTTP ? .schemaRejected : .httpRejected)
            throw error
        }
    }

    /// Explicitly selects a directory member. Protected PINs travel only in a form body.
    /// Form-body compatibility is not yet live-qualified; there is no secret-query fallback.
    public func selectHomeMember(id: String, pin: String? = nil) async throws -> PlexProfileSession {
        try Task.checkCancellation()
        try restore()
        guard let account = credentials?.accountID else { throw MusicError.authenticationRequired }
        guard homeDirectoryAccountID == account, let member = homeDirectory[id] else { throw PlexError.homeDiscoveryUnavailable }
        if member.isProtected {
            guard let pin, pin.utf8.count == 4, pin.utf8.allSatisfy({ (48...57).contains($0) }) else { throw PlexError.homePINRequired }
        } else if let pin, !pin.isEmpty {
            throw PlexError.homeUnlockRejected
        }
        try requireHomeProfileSelection()
        let epoch = generation
        let attempt = UUID()
        homeSelectionGeneration = attempt
        let diagnostic = makeDiagnosticOperation()
        let token = try await bootstrapAccountToken()
        try checkHomeSelection(epoch, attempt: attempt)
        guard let device = credentials else { throw MusicError.authenticationRequired }
        let body = member.isProtected ? Data("pin=\(pin ?? "")".utf8) : nil
        let result: HTTPResult
        do {
            result = try await homeRequest(path: "/api/home/users/\(try PlexWire.pathID(id))/switch",
                                           method: "POST", token: token, device: device, body: body)
        } catch {
            try checkHomeSelection(epoch, attempt: attempt)
            recordDiagnostic(diagnostic, stage: .homeSwitch, origin: .plexHome,
                             disposition: Self.diagnosticTransportDisposition(error))
            throw error
        }
        try checkHomeSelection(epoch, attempt: attempt)
        do { try Self.validateHomeStatus(result.status, selecting: true) }
        catch {
            recordDiagnostic(diagnostic, stage: .homeSwitch, origin: .plexHome, status: result.status,
                             disposition: .httpRejected)
            throw error
        }
        let selectedToken: String
        let displayName: String
        var diagnosticStage: PlexDiagnosticStage = .homeSwitch
        var diagnosticStatus: Int? = result.status
        var diagnosticSchema: PlexDiagnosticSchema = .rejected
        var diagnosticIdentity: PlexDiagnosticIdentity = .notChecked
        var diagnosticDisposition: PlexDiagnosticDisposition = .schemaRejected
        do {
            selectedToken = try HomeWire.selectedToken(result.data, expectedID: id)
            recordDiagnostic(diagnostic, stage: .homeSwitch, origin: .plexHome, status: result.status,
                             schema: .accepted, disposition: .accepted)
            diagnosticStage = .homeVerification; diagnosticStatus = nil
            diagnosticSchema = .notChecked; diagnosticDisposition = .transportFailed
            let verified = try await homeIdentityRequest(token: selectedToken, device: device)
            diagnosticStatus = verified.status
            try checkHomeSelection(epoch, attempt: attempt)
            diagnosticDisposition = .httpRejected
            try Self.validateStatus(verified.status)
            diagnosticSchema = .rejected; diagnosticDisposition = .schemaRejected
            guard let user = try PlexWire.decode(verified.data).object,
                  let verifiedID = user.text("id") else { throw PlexError.homeProfileVerificationFailed }
            diagnosticSchema = .accepted
            diagnosticIdentity = verifiedID == id ? .matched : .mismatched
            diagnosticDisposition = .identityMismatch
            guard verifiedID == id else { throw PlexError.homeProfileIdentityMismatch }
            diagnosticSchema = .rejected; diagnosticDisposition = .schemaRejected
            displayName = try PlexWire.identifier(user.text("title") ?? user.text("friendlyName") ?? user.text("username") ?? member.title)
            diagnosticSchema = .accepted
            recordDiagnostic(diagnostic, stage: .homeVerification, origin: .plexHome, status: verified.status,
                             schema: .accepted, identity: .matched, disposition: .accepted)
        } catch {
            // Obsolete failures must not reach the current picker or invalidate a newer profile.
            try checkHomeSelection(epoch, attempt: attempt)
            recordDiagnostic(diagnostic, stage: diagnosticStage, origin: .plexHome, status: diagnosticStatus,
                             schema: diagnosticSchema, identity: diagnosticIdentity,
                             disposition: diagnosticStatus == nil ? Self.diagnosticTransportDisposition(error) : diagnosticDisposition)
            if error is CancellationError { throw CancellationError() }
            if let error = error as? PlexError, error == .homeProfileIdentityMismatch { throw error }
            throw PlexError.homeProfileVerificationFailed
        }
        try checkHomeSelection(epoch, attempt: attempt)
        let session = PlexProfileSession(authorizationAccountID: account, profileID: id,
                                         displayName: displayName, isProtected: member.isProtected)
        retireOriginalDownloadCompletion()
        receiverMediaLifetime.retire()
        serverGrants.retireAll()
        homeAuthorization = HomeAuthorization(session: session, token: selectedToken)
        generation = UUID()
        homeEnrollment = PlexVerifiedHomeEnrollment(session: session, issuer: homeEnrollmentIssuer,
            generation: generation, selectionGeneration: homeSelectionGeneration)
        endpoints = [:]; discoveredServers = [:]
        return session
    }

    /// Invalidates pending selection; an unsuccessful attempt remains locked.
    public func cancelHomeSelection() {
        retireOriginalDownloadCompletion()
        receiverMediaLifetime.retire(); homeSelectionGeneration = UUID(); homeEnrollment = nil
    }

    /// Returns verified, non-secret metadata for the current in-memory profile only.
    public func activeProfileSession() -> PlexProfileSession? { downloadedOnly ? nil : homeAuthorization?.session }

    /// Returns the one still-current verified Home enrollment input. No restore, Keychain
    /// read, network request, local unlock or new permission is performed by this accessor.
    public func currentVerifiedHomeEnrollment() -> PlexVerifiedHomeEnrollment? {
        guard !Task.isCancelled, let enrollment = homeEnrollment,
              isCurrentHomeEnrollment(enrollment) else { return nil }
        return enrollment
    }

    /// Revalidates the issuing Client and current account/person/selection lifetime.
    /// A consumer must recheck after any suspended enrollment work. Success is not
    /// download authorization, durable revocation or permission to listen offline.
    public func validateVerifiedHomeEnrollment(_ enrollment: PlexVerifiedHomeEnrollment) throws {
        try Task.checkCancellation()
        guard isCurrentHomeEnrollment(enrollment) else { throw PlexError.homeProfileSelectionRequired }
    }

    private func isCurrentHomeEnrollment(_ enrollment: PlexVerifiedHomeEnrollment) -> Bool {
        guard !downloadedOnly, homeEnrollment == enrollment, enrollment.issuer == homeEnrollmentIssuer,
              enrollment.generation == generation, enrollment.selectionGeneration == homeSelectionGeneration,
              let session = homeAuthorization?.session,
              credentials?.accountID == enrollment.authorizationAccountID else { return false }
        return session.authorizationAccountID == enrollment.authorizationAccountID
            && session.profileID == enrollment.profileID && session.isProtected == enrollment.isProtected
    }

    /// Delivers one Original under the current verified person and fresh server permission.
    /// Only a full selected `download=1` response and complete verified bytes issue a receipt.
    public func downloadOriginalForEnrollment(track: Track, part: MediaPart, enrollment: PlexVerifiedHomeEnrollment,
        wifiOnly: Bool = true, maximumBytes: Int64 = 2_147_483_648,
        progress: (@Sendable (Int64, Int64?) -> Void)? = nil) async throws -> PlexVerifiedOriginalDownload {
        try ensureOnlineAccess()
        try requireOriginalEligibility()
        // A fixture can never fall back to production URLSession transfer.
        if transport is any SyntheticOriginalTransport, originalTransfer == nil {
            throw PlexError.downloadEligibilityUnverified
        }
        try validateVerifiedHomeEnrollment(enrollment)
        guard track.id.account == enrollment.profileID, track.parts.first == part else { throw PlexError.incompatibleResponse }
        guard maximumBytes > 0, part.size == nil || (part.size! > 0 && part.size! <= maximumBytes) else {
            throw PlexOriginalAcquisitionError.transferTooLarge
        }
        // A rejected grant may leave an outstanding receipt. Drain a live
        // borrower first, then let an explicit new request reclaim the slot.
        if let pending = originalCompletion, !pending.borrowed, !pending.receipt.grant.isCurrent {
            originalPublicationFence.release(pending.receipt.id)
            originalCompletion = nil
        }
        guard originalDownloadAdmission == nil, originalCompletion == nil else { throw PlexOriginalAcquisitionError.busy }
        let admission = UUID(); originalDownloadAdmission = admission
        defer { if originalDownloadAdmission == admission { originalDownloadAdmission = nil } }
        let epoch = originalPublicationFence.snapshot()
        let selected = try await originalMediaAuthorization(track: track, download: true, expectedDownloadPart: part)
        try originalPublicationFence.admit(epoch)
        try validateVerifiedHomeEnrollment(enrollment)
        let grant = try serverGrants.observe(track.id.server)
        guard selected.partID == part.id, selected.request.isCurrent,
              originalPublicationFence.contains(epoch) else { throw CancellationError() }
        let serverCapture = try receiverMediaCapture(serverID: track.id.server)
        guard SecureOrigin.matches(serverCapture.connection.url, selected.request.url),
              selected.request.headers["X-Plex-Token"] == serverCapture.serverToken else { throw CancellationError() }
        var temporary: PlexOriginalTemporaryOwnership?
        do {
            let url: URL
            let response: URLResponse
            if let originalTransfer {
                try originalPublicationFence.admit(epoch)
                (url, response) = try await originalTransfer(selected.request, wifiOnly, maximumBytes, progress)
            } else {
                (url, response) = try await PlexOriginalAcquisition.transferVerified(selected.request, wifiOnly, maximumBytes,
                    progress, fence: originalPublicationFence, epoch: epoch)
            }
            temporary = PlexOriginalTemporaryOwnership(url)
            guard let response = response as? HTTPURLResponse,
                  PlexOriginalAcquisition.matchesTarget(response.url, selected.request.url) else {
                throw PlexOriginalAcquisitionError.transferFailed
            }
            let admitted = selected.request.observeResponse(status: response.statusCode)
            try originalPublicationFence.admit(epoch)
            guard admitted else { throw CancellationError() }
            if response.statusCode == 401 || response.statusCode == 498 { throw MusicError.authenticationRequired }
            try validateVerifiedHomeEnrollment(enrollment)
            guard grant.isCurrent, let currentServerCapture = try? receiverMediaCapture(serverID: track.id.server),
                  serverCapture == currentServerCapture else { throw CancellationError() }
            guard response.statusCode == 200 else {
                if response.statusCode == 403 { throw MusicError.forbidden }
                throw PlexOriginalAcquisitionError.transferFailed
            }
            guard response.value(forHTTPHeaderField: "Content-Range") == nil,
                  response.value(forHTTPHeaderField: "Content-Encoding").map({ $0.lowercased() == "identity" }) ?? true else {
                throw PlexOriginalAcquisitionError.transferFailed
            }
            let declaredLength: Int64?
            if let value = response.value(forHTTPHeaderField: "Content-Length") {
                let trimmed = value.trimmingCharacters(in: .whitespaces)
                guard !trimmed.isEmpty, trimmed.utf8.allSatisfy({ (48...57).contains($0) }),
                      let length = Int64(trimmed), length > 0 else { throw PlexOriginalAcquisitionError.sizeMismatch }
                guard length <= maximumBytes else { throw PlexOriginalAcquisitionError.transferTooLarge }
                declaredLength = length
            } else { declaredLength = nil }
            guard let acquiredIdentity = temporary?.acquiredIdentity else { throw PlexOriginalAcquisitionError.corruptFile }
            let file = try await PlexOriginalTemporaryFile.verify(url, acquiredIdentity: acquiredIdentity,
                maximumBytes: maximumBytes, beforeHash: beforeOriginalHash)
            if let size = selected.sourceSize ?? part.size, size != file.content.bytes { throw PlexOriginalAcquisitionError.sizeMismatch }
            if let declaredLength, declaredLength != file.content.bytes { throw PlexOriginalAcquisitionError.sizeMismatch }
            if response.expectedContentLength >= 0, response.expectedContentLength != file.content.bytes {
                throw PlexOriginalAcquisitionError.sizeMismatch
            }
            // A receipt needs a positive complete size supplied by the selected part or HTTP.
            guard selected.sourceSize != nil || part.size != nil || declaredLength != nil || response.expectedContentLength > 0 else { throw PlexOriginalAcquisitionError.sizeMismatch }
            try originalPublicationFence.admit(epoch)
            try validateVerifiedHomeEnrollment(enrollment)
            guard grant.isCurrent, let currentServerCapture = try? receiverMediaCapture(serverID: track.id.server),
                  serverCapture == currentServerCapture else { throw CancellationError() }
            let principal = try PlexListeningPrincipal(bootstrapAccountID: enrollment.authorizationAccountID, personID: enrollment.profileID)
            let recording = try PlexListeningRecording(principal: principal, serverMachineID: track.id.server,
                libraryID: track.id.library, recordingKey: track.id.key)
            let receipt = PlexVerifiedOriginalDownload(enrollment: enrollment, recording: recording,
                partID: part.id, content: file.content, issuer: originalDownloadIssuer,
                fence: originalPublicationFence, grant: grant, epoch: epoch)
            try originalPublicationFence.publish(receipt.id, epoch: epoch)
            originalCompletion = .init(receipt: receipt, enrollment: enrollment, file: file)
            // The verified reference takes the same inode ownership; keep raw ownership
            // alive until after the receipt is installed, then suppress its cleanup.
            temporary?.relinquish()
            temporary = nil
            return receipt
        } catch {
            temporary = nil
            if let typed = error as? PlexOriginalAcquisitionError, typed == .transferTooLarge { throw typed }
            if Task.isCancelled || error is CancellationError || (error as? URLError)?.code == .cancelled { throw CancellationError() }
            if let typed = error as? PlexOriginalAcquisitionError { throw typed }
            if let typed = error as? PlexError { throw typed }
            if let typed = error as? MusicError { throw typed }
            throw PlexOriginalAcquisitionError.transferFailed
        }
    }

    /// Rechecks issuer, issued receipt and current online enrollment. No HTTP or restore occurs.
    public func validateVerifiedOriginalDownload(_ download: PlexVerifiedOriginalDownload) throws {
        try Task.checkCancellation()
        guard download.issuer == originalDownloadIssuer, download.fence === originalPublicationFence,
              let pending = originalCompletion, pending.receipt.id == download.id,
              pending.receipt.enrollmentID == download.enrollmentID, pending.receipt.recording == download.recording,
              pending.receipt.partID == download.partID, pending.receipt.content == download.content,
              pending.receipt.grant.isCurrent, originalPublicationFence.contains(download.epoch) else {
            throw PlexOriginalAcquisitionError.invalidCompletion
        }
        try validateVerifiedHomeEnrollment(pending.enrollment)
    }

    /// Borrows the owned verified file for one drained importer; no URL or grant is persisted.
    public func withVerifiedOriginalDownload<Result: Sendable>(_ download: PlexVerifiedOriginalDownload,
        importing: @Sendable (URL, VerifiedOriginalContentID) async throws -> Result) async throws -> Result {
        try validateVerifiedOriginalDownload(download)
        guard originalCompletion?.borrowed == false else { throw PlexOriginalAcquisitionError.busy }
        guard let pending = originalCompletion else { throw PlexOriginalAcquisitionError.invalidCompletion }
        originalCompletion?.borrowed = true
        defer {
            if originalCompletion?.receipt.id == download.id {
                originalCompletion?.borrowed = false
                if !pending.receipt.grant.isCurrent || !isCurrentHomeEnrollment(pending.enrollment)
                    || !originalPublicationFence.contains(download.epoch) {
                    originalPublicationFence.release(download.id); originalCompletion = nil
                }
            }
        }
        return try await importing(pending.file.url, pending.file.content)
    }

    /// Releases only this Client's owned temporary completion. Retained Store music is untouched.
    /// A foreign receipt throws, an already released receipt returns false, and a live borrow is busy.
    @discardableResult public func releaseVerifiedOriginalDownload(_ download: PlexVerifiedOriginalDownload) throws -> Bool {
        guard download.issuer == originalDownloadIssuer, download.fence === originalPublicationFence else {
            throw PlexOriginalAcquisitionError.invalidCompletion
        }
        guard let pending = originalCompletion, pending.receipt.id == download.id else { return false }
        guard !pending.borrowed else { throw PlexOriginalAcquisitionError.busy }
        originalPublicationFence.release(download.id); originalCompletion = nil
        return true
    }

    private func retireOriginalDownloadCompletion() {
        downloadedOnlyFence.retire()
        downloadedOnlySession = nil
        downloadedLibrarySession = nil
        pendingLibraryUnlock = nil
        originalPublicationFence.retire()
        if originalCompletion?.borrowed != true { originalCompletion = nil }
    }

    /// Authenticates only the actual current selected-person delivery. The passive
    /// descriptor is checked here against the opaque receipt and by the Store broker
    /// against its exact retained publication. Persist NEW bytes before activation.
    /// This SPI assumes the trusted Store broker. It is API encapsulation, not a
    /// cryptographic attestation of Store publication against deliberate SPI callers.
    @_spi(ProtectedOfflineStore) public func sealProtectedOfflineEnrollment(enrollment: PlexVerifiedHomeEnrollment,
        download: PlexVerifiedOriginalDownload, storedArtifact: ProtectedOfflineStoredArtifact,
        persist: @Sendable (ProtectedOfflineEnvelope) async throws -> Void) async throws -> ProtectedOfflineEnvelope {
        try ensureOnlineAccess(); try validateVerifiedHomeEnrollment(enrollment)
        try validateVerifiedOriginalDownload(download)
        guard download.enrollmentID == enrollment.id, storedArtifact.recording == download.recording,
              storedArtifact.partID == download.partID, storedArtifact.content == download.content,
              let vault = protectedOfflineVault else { throw ProtectedOfflineError.invalidBinding }
        let prepared = try await vault.prepare(storedArtifact)
        try ensureOnlineAccess(); try validateVerifiedOriginalDownload(download)
        try await persist(prepared.envelope)
        try ensureOnlineAccess(); try validateVerifiedOriginalDownload(download)
        try download.withCurrentEnrollment { try vault.activate(prepared) }
        protectedOfflineEnvelopes[prepared.envelope.grantID] = prepared.envelope
        return prepared.envelope
    }

    /// Enters sticky downloaded-only intent before any presence read. Failure leaves
    /// HTTP/restoration blocked; metadata cannot silently reopen online authorization.
    public func unlockProtectedOfflineAccess(_ envelope: ProtectedOfflineEnvelope) async throws -> PlexDownloadedOnlySession {
        lockProtectedOfflineAccess()
        guard let vault = protectedOfflineVault else { throw ProtectedOfflineError.unavailable }
        let epoch = downloadedOnlyFence.snapshot()
        let access = try await vault.unlock(envelope)
        try Task.checkCancellation()
        let session = PlexDownloadedOnlySession(issuer: downloadedOnlyIssuer, fence: downloadedOnlyFence,
            epoch: epoch, vault: vault, access: access)
        try downloadedOnlyFence.publish(session.id, epoch: epoch)
        downloadedOnlySession = session; protectedOfflineEnvelopes[envelope.grantID] = envelope
        return session
    }

    public func currentDownloadedOnlySession() -> PlexDownloadedOnlySession? {
        guard let session = downloadedOnlySession, (try? validateDownloadedOnlySession(session)) != nil else { return nil }
        return session
    }

    /// No credential restoration or HTTP; clock/anchor failures deny access.
    public func validateDownloadedOnlySession(_ session: PlexDownloadedOnlySession) throws {
        guard downloadedOnly, session.issuer == downloadedOnlyIssuer, session.fence === downloadedOnlyFence,
              downloadedOnlySession?.id == session.id else { throw ProtectedOfflineError.sessionRetired }
        try session.withCurrentAccess { }
    }

    public func lockProtectedOfflineAccess() {
        downloadedOnly = true
        lockHomeContext()
        pendingPIN = nil; signInGeneration = UUID(); playlistLease = nil
        credentials = nil; didRestore = false; diagnosticJournal.reset()
    }

    /// An explicit user action only. Restores a locked bootstrap on the next online
    /// operation; this method performs no network or automatic catalog reopening.
    public func resumeOnlineAccess() {
        lockHomeContext(); downloadedOnly = false
        credentials = nil; didRestore = false; homeLockRequired = true
    }

    /// Local revocation is independent of Plex's remote state. Memory retires first;
    /// a failed durable tombstone is reported even if emergency key deletion succeeds.
    public func revokeProtectedOfflineAccess(_ envelope: ProtectedOfflineEnvelope) throws {
        lockProtectedOfflineAccess()
        guard let vault = protectedOfflineVault else { throw ProtectedOfflineError.unavailable }
        try vault.revoke(envelope)
        protectedOfflineEnvelopes[envelope.grantID] = nil
    }

    private func ensureOnlineAccess() throws {
        guard !downloadedOnly else { throw ProtectedOfflineError.downloadedOnly }
    }

    /// Creates a strong PIN and device-signed key registration for the system browser.
    public func beginSignIn() async throws -> PINAuthorization {
        try Task.checkCancellation()
        try restore()
        if credentials == nil { try save(.make()) }
        guard let device = credentials else { throw MusicError.authenticationRequired }
        pendingPIN = nil
        let attempt = UUID()
        signInGeneration = attempt
        let epoch = generation
        let body = JSONValue.object(["jwk": .object(try DeviceJWT.publicJWK(credentials: device).mapValues(JSONValue.string)), "strong": .bool(true)])
        let result = try await accountRequest(path: "/api/v2/pins", method: "POST", body: body, device: device)
        try check(epoch)
        guard signInGeneration == attempt else { throw CancellationError() }
        guard let object = try PlexWire.decode(result.data).object,
              let id = object.number("id"), id > 0,
              let code = object.text("code"), !code.isEmpty, code.count <= 256 else { throw MusicError.invalidResponse }
        let expiresAt: Date
        if let text = object.text("expiresAt"), let date = Self.parseDate(text) { expiresAt = date }
        else if let seconds = object.number("expiresIn"), seconds > 0 { expiresAt = now().addingTimeInterval(Double(seconds)) }
        else { throw MusicError.invalidResponse }
        guard expiresAt > now() else { throw PlexError.pinExpired }
        var fragment = URLComponents()
        fragment.queryItems = [URLQueryItem(name: "clientID", value: device.clientID), URLQueryItem(name: "code", value: code),
            URLQueryItem(name: "context[device][product]", value: "RevAMPed")]
        guard let query = fragment.percentEncodedQuery,
              let browserURL = URL(string: "https://app.plex.tv/auth#?" + query) else { throw MusicError.invalidResponse }
        let pin = PINAuthorization(id: id, code: code, browserURL: browserURL, expiresAt: expiresAt)
        pendingPIN = pin
        return pin
    }

    /// Checks one PIN once. The caller owns cancellable polling and browser presentation.
    public func pollSignIn(_ pin: PINAuthorization) async throws -> String? {
        try restore()
        guard pin == pendingPIN else { throw PlexError.pinExpired }
        guard now() < pin.expiresAt else { pendingPIN = nil; throw PlexError.pinExpired }
        guard let device = credentials else { throw MusicError.authenticationRequired }
        let epoch = generation
        let signed = try DeviceJWT.sign(credentials: device, now: now())
        let result = try await accountRequest(path: "/api/v2/pins/\(pin.id)",
            query: [URLQueryItem(name: "deviceJWT", value: signed)], device: device)
        try check(epoch)
        guard pendingPIN == pin else { throw CancellationError() }
        guard let object = try PlexWire.decode(result.data).object else { throw MusicError.invalidResponse }
        guard let token = object.text("authToken"), !token.isEmpty else { return nil }
        let user = try await accountRequest(path: "/api/v2/user", token: token, device: device)
        try check(epoch)
        guard pendingPIN == pin else { throw CancellationError() }
        guard now() < pin.expiresAt else { pendingPIN = nil; throw PlexError.pinExpired }
        let accountID = try PlexWire.identifier(try PlexWire.decode(user.data).object?.text("id"))
        var updated = device
        updated.accountID = accountID; updated.accountToken = token
        updated.tokenExpiresAt = DeviceJWT.expiryHint(token) ?? now().addingTimeInterval(7 * 86_400)
        updated.serverTokens = [:]
        retireOriginalDownloadCompletion()
        receiverMediaLifetime.retire()
        try commitSignIn(updated, replacing: device)
        serverGrants.retireAll()
        pendingPIN = nil; endpoints = [:]; discoveredServers = [:]
        homeAuthorization = nil; homeEnrollment = nil; homeDirectory = [:]; homeDirectoryAccountID = nil
        homeSelectionGeneration = UUID()
        // Invalidate prior account-scoped operations, even when signing in to the same account.
        generation = UUID()
        diagnosticJournal.reset()
        refreshTask?.cancel(); refreshTask = nil; refreshID = nil
        return accountID
    }

    /// Cancels the current PIN locally; no account credential is removed.
    public func cancelSignIn() { pendingPIN = nil; signInGeneration = UUID() }

    /// Lists server resources from the authenticated Plex account. No endpoint is trusted solely because it is listed.
    public func servers() async throws -> [PlexServer] {
        try await servers(diagnostic: makeDiagnosticOperation())
    }

    // Same actor delegation preserves the public API; no extra transport/auth work.
    private func servers(diagnostic: DiagnosticOperation) async throws -> [PlexServer] {
        receiverMediaLifetime.retire()
        let epoch = generation
        let token = try await accountToken()
        try check(epoch)
        guard let device = credentials else { throw MusicError.authenticationRequired }
        var discoveryRevision = serverGrants.revision
        var result = try await accountRequest(path: "/api/v2/resources", query: Self.resourceQuery,
                                             token: token, device: device, allowExpired: true, diagnostic: diagnostic)
        try check(epoch)
        if result.status == 498 || result.status == 401 {
            let refreshed = try await accountToken(forceRefresh: true)
            try check(epoch)
            discoveryRevision = serverGrants.revision
            result = try await accountRequest(path: "/api/v2/resources", query: Self.resourceQuery,
                                             token: refreshed, device: device, diagnostic: diagnostic)
        }
        try check(epoch)
        do {
            let resources = try acceptResources(result.data, discoveryRevision: discoveryRevision)
            recordDiagnostic(diagnostic, stage: .resources, origin: .plexAccount, status: result.status,
                             schema: .accepted, disposition: .accepted)
            return resources
        } catch {
            let rejectedSchema = error as? MusicError == .invalidResponse
            recordDiagnostic(diagnostic, stage: .resources, origin: .plexAccount, status: result.status,
                             schema: rejectedSchema ? .rejected : .notChecked,
                             disposition: rejectedSchema ? .schemaRejected : .unavailable)
            throw error
        }
    }

    /// Verifies the server identity on a secure candidate, then reads canonical music sections.
    public func libraries(server: PlexServer) async throws -> [MusicLibrary] {
        let epoch = generation
        let rows = try await allRows(serverID: server.id, path: "/library/sections", element: "Directory")
        try check(epoch)
        let libraries = try rows.filter { $0.text("type") == "artist" }.map {
            let key = try PlexWire.identifier($0.text("key"))
            try PlexWire.checkCatalogSource($0, server: server.id, section: key)
            return MusicLibrary(id: key, title: $0.text("title") ?? "Music")
        }
        guard Set(libraries.map(\.id)).count == libraries.count else { throw PlexError.paginationChanged }
        return libraries
    }

    /// Reads a bounded page; server offsets and item counts are checked before returning it.
    public func tracks(server: PlexServer, library: MusicLibrary, start: Int = 0, count: Int = 100) async throws -> TrackPage {
        guard start >= 0, start <= 10_000_000, (1...500).contains(count) else { throw MusicError.invalidResponse }
        let epoch = generation
        let account = try accountID()
        let section = try PlexWire.pathID(library.id)
        let result = try await serverRequest(serverID: server.id, path: "/library/sections/\(section)/all", query: [URLQueryItem(name: "type", value: "10")], headers: Self.pageHeaders(start: start, count: count))
        try check(epoch)
        let admission = try serverGrants.observe(server.id, matching: result)
        let container = try PlexWire.container(PlexWire.decode(result.data))
        // An empty page still belongs to a section. Never replace a saved
        // library with a response naming a different or malformed section.
        try PlexWire.checkCatalogSource(container, server: server.id, section: section)
        let rawItems = try container.requiredObjects("Metadata")
        let page = try PlexWire.pagination(container: container, headers: result.headers, requestedStart: start,
                                           count: rawItems.count, requestedCount: count, trackListing: true)
        let items = try rawItems.map { item in
            try PlexWire.checkCatalogSource(item, server: server.id, section: section)
            return try PlexWire.track(item, account: account, server: server.id, library: library.id)
        }
        guard Set(items.map(\.id)).count == items.count else { throw PlexError.paginationChanged }
        return TrackPage(items: items, total: page.total, nextOffset: page.next, admission: admission)
    }

    /// Reads audio playlists. Playlist membership may span sections of this same server.
    public func playlists(server: PlexServer, library: MusicLibrary) async throws -> [MusicPlaylist] {
        let epoch = generation
        let account = try accountID()
        let rows = try await allRows(serverID: server.id, path: "/playlists", query: [URLQueryItem(name: "playlistType", value: "audio"), URLQueryItem(name: "type", value: "15")])
        try check(epoch)
        return try rows.map { item in
            MusicPlaylist(id: MediaID(account: account, server: server.id, library: library.id, key: try PlexWire.identifier(item.text("ratingKey"))),
                          title: item.text("title") ?? "Untitled playlist", summary: item.text("summary") ?? "",
                          isSmart: item["smart"]?.bool ?? false, totalCount: item.number("leafCount"))
        }
    }

    /// Preserves duplicate track occurrences by the server's playlistItemID.
    public func playlistEntries(playlist: MusicPlaylist) async throws -> [PlaylistEntry] {
        let epoch = generation
        guard try accountID() == playlist.id.account else { throw MusicError.authenticationRequired }
        let key = try PlexWire.pathID(playlist.id.key)
        let rows = try await allRows(serverID: playlist.id.server, path: "/playlists/\(key)/items")
        try check(epoch)
        let entries = try rows.map { item in
            PlaylistEntry(id: try PlexWire.identifier(item.text("playlistItemID")),
                          track: try PlexWire.track(item, account: playlist.id.account, server: playlist.id.server, library: playlist.id.library))
        }
        guard Set(entries.map(\.id)).count == entries.count else { throw PlexError.paginationChanged }
        return entries
    }

    /// Issues a credential-free playlist lease for this verified person and server.
    /// Issuing another lease retires the previous playlist authorization in this process.
    public func makePlaylistMutationLease(serverID: String) async throws -> PlaylistMutationLease {
        try Task.checkCancellation()
        let account = try accountID()
        let epoch = generation
        _ = try await authorizedRequest(serverID: serverID, path: "/playlists")
        try check(epoch)
        guard try accountID() == account else { throw PlaylistMutationError.sessionChanged }
        let lease = PlaylistMutationLease(account: account, server: serverID)
        playlistLease = PlaylistLeaseIdentity(lease: lease, generation: epoch)
        return lease
    }

    // Playlist reads retain the existing bounded resource-grant refresh policy.
    // A playlist-specific404 is returned for visibility adjudication, never global status coercion.
    func playlistReadResponse(lease: PlaylistMutationLease, path: String, start: Int? = nil,
                              admission: @Sendable () -> Bool) async throws -> HTTPResult {
        try checkPlaylistLease(lease)
        guard path.hasPrefix("/playlists/") else { throw MusicError.unsafeURL }
        let diagnostic = makeDiagnosticOperation()
        let headers = start.map { Self.pageHeaders(start: $0, count: 250) } ?? [:]
        for attempt in 0...1 {
            try checkPlaylistLease(lease)
            guard admission() else { throw PlaylistMutationError.sessionChanged }
            let authorization = try await authorizedRequest(serverID: lease.server, path: path, headers: headers, diagnostic: diagnostic)
            try checkPlaylistLease(lease)
            guard admission() else { throw PlaylistMutationError.sessionChanged }
            var request = URLRequest(url: authorization.url)
            request.allHTTPHeaderFields = authorization.headers
            try ensureOnlineAccess()
            guard authorization.isCurrent else { throw PlaylistMutationError.sessionChanged }
            let result = try await transport.send(request, maximumBytes: 8 * 1_024 * 1_024)
            guard authorization.observeResponse(status: result.status) else { throw PlaylistMutationError.sessionChanged }
            try checkPlaylistLease(lease)
            guard admission() else { throw PlaylistMutationError.sessionChanged }
            if attempt == 0 && (result.status == 401 || result.status == 498) {
                _ = try await servers(diagnostic: diagnostic)
                continue
            }
            if result.status == 401 || result.status == 498 { throw PlexError.serverAccessRejected }
            if result.status != 404 { try Self.validateStatus(result.status) }
            return result
        }
        throw PlexError.serverAccessRejected
    }

    // Exactly one mutation transport invocation; no automatic write retry or raw authorization export.
    func playlistSendResponse(lease: PlaylistMutationLease, command: PlexPlaylistWire.Command,
                              admission: @Sendable () -> Bool,
                              responseAdmission: @Sendable () -> Bool) async -> PlexPlaylistWire.Dispatch {
        let diagnostic = makeDiagnosticOperation()
        let request: URLRequest
        let authorization: AuthorizedRequest
        do {
            try checkPlaylistLease(lease)
            guard admission() else { throw PlaylistMutationError.sessionChanged }
            authorization = try await authorizedRequest(serverID: lease.server, path: command.path,
                                                             query: command.query, diagnostic: diagnostic)
            try checkPlaylistLease(lease)
            guard admission() else { throw PlaylistMutationError.sessionChanged }
            var authorized = URLRequest(url: authorization.url)
            authorized.httpMethod = command.method
            authorized.allHTTPHeaderFields = authorization.headers
            request = authorized
        } catch {
            return .notSent(Self.playlistIssue(error))
        }
        do {
            try ensureOnlineAccess()
            guard authorization.isCurrent else { return .notSent(.authorization) }
            let result = try await transport.send(request, maximumBytes: 512 * 1_024)
            guard authorization.observeResponse(status: result.status) else { return .possiblyApplied }
            try checkPlaylistLease(lease)
            guard responseAdmission() else { return .possiblyApplied }
            return .response(result)
        } catch {
            // This includes cancellation or retirement after dispatch and unsafe/malformed transport.
            return .possiblyApplied
        }
    }

    private func checkPlaylistLease(_ lease: PlaylistMutationLease) throws {
        try ensureOnlineAccess()
        try Task.checkCancellation()
        guard let issued = playlistLease, issued.lease == lease, issued.generation == generation,
              try accountID() == lease.account else { throw PlaylistMutationError.sessionChanged }
    }

    private static func playlistIssue(_ error: any Error) -> PlaylistMutationIssue {
        if error is CancellationError || error as? PlaylistMutationError == .sessionChanged { return .authorization }
        if error as? PlexError == .homeProfileSelectionRequired || error as? MusicError == .authenticationRequired
            || error as? MusicError == .forbidden { return .authorization }
        return .unavailable
    }

    /// Creates a fresh Original request. Stream requests require an affirmative server direct-play decision.
    /// Download permission is enforced by the server's `download=1` endpoint response.
    public func mediaRequest(track: Track, download: Bool) async throws -> AuthorizedRequest {
        try await originalMediaAuthorization(track: track, download: download).request
    }

    private func originalMediaAuthorization(track: Track, download: Bool, diagnostic: DiagnosticOperation? = nil,
        expectedDownloadPart: MediaPart? = nil) async throws -> (request: AuthorizedRequest, partID: String, sourceSize: Int64?) {
        if download { try requireOriginalEligibility() }
        let catalogueSize = track.parts.first?.size
        if !download, let catalogueSize, catalogueSize <= 0 { throw PlexError.incompatibleResponse }
        let epoch = generation
        let diagnostic = diagnostic ?? makeDiagnosticOperation()
        guard try accountID() == track.id.account else { throw MusicError.authenticationRequired }
        let key = try PlexWire.pathID(track.id.key)
        let metadata = try await serverRequest(serverID: track.id.server, path: "/library/metadata/\(key)", diagnostic: diagnostic)
        try check(epoch)
        let container = try PlexWire.container(PlexWire.decode(metadata.data))
        let recordings = try container.requiredObjects("Metadata")
        guard recordings.count == 1, let item = recordings.first,
              item.text("ratingKey") == track.id.key else { throw MusicError.unsupportedMedia }
        let itemSection = try Self.mediaSectionID(in: item)
        let containerSection = try Self.mediaSectionID(in: container)
        guard let section = itemSection ?? containerSection, section == track.id.library,
              itemSection == nil || containerSection == nil || itemSection == containerSection else {
            throw PlexError.incompatibleResponse
        }
        // Request index zero, including when there are other versions.
        // Filtering malformed elements would silently renumber the selection.
        guard item["type"] == nil || item.text("type") == "track",
              item["key"] == nil || item.text("key") == "/library/metadata/\(key)",
              let version = item["Media"]?.array?.first?.object,
              let firstParts = version["Part"]?.array, firstParts.count == 1,
              let part = firstParts.first?.object,
              let partID = part.text("id"), !partID.isEmpty,
              let path = part.text("key") else { throw MusicError.unsupportedMedia }
        guard Self.permitsMedia(container, item, version, part) else { throw MusicError.unsupportedMedia }
        guard Self.exactMediaNumbers(metadata.data, decision: false) else { throw PlexError.incompatibleResponse }
        let versionID = try PlexWire.mediaVersionID(version)
        if let expected = track.parts.first {
            guard expected.id == partID, expected.path.utf8.elementsEqual(path.utf8),
                  expected.mediaVersionID == nil || expected.mediaVersionID == versionID else {
                throw PlexError.incompatibleResponse
            }
        }
        let freshSize = try Self.checkedMediaFacts([container, item, version, part], for: track.id,
                                                   byteCount: catalogueSize)
        if let expectedDownloadPart {
            guard expectedDownloadPart.id == partID, expectedDownloadPart.path.utf8.elementsEqual(path.utf8),
                  expectedDownloadPart.mediaVersionID == nil || expectedDownloadPart.mediaVersionID == versionID,
                  freshSize == nil || expectedDownloadPart.size == nil || expectedDownloadPart.size == freshSize else {
                throw PlexError.incompatibleResponse
            }
        }
        let connection = try await verifiedConnection(serverID: track.id.server, diagnostic: diagnostic)
        let partURL = try SecureOrigin.resolve(path, on: connection.url)
        guard partURL.path.hasPrefix("/library/parts/"), partURL.query == nil else { throw MusicError.unsafeURL }
        let prefix = "/library/parts/\(partID)/"
        guard partID.utf8.allSatisfy({ (48...57).contains($0) }), path.hasPrefix(prefix),
              path.utf8.count > prefix.utf8.count else { throw PlexError.incompatibleResponse }
        let sessionID = UUID().uuidString
        var playbackBytes: Int64?
        if !download {
            let connection = try await verifiedConnection(serverID: track.id.server, diagnostic: diagnostic)
            let decision = try await serverRequest(serverID: track.id.server, path: "/music/:/transcode/universal/decision", query: [
                URLQueryItem(name: "path", value: "/library/metadata/\(key)"),
                URLQueryItem(name: "mediaIndex", value: "0"), URLQueryItem(name: "partIndex", value: "0"),
                URLQueryItem(name: "directPlay", value: "1"), URLQueryItem(name: "directStream", value: "0"),
                URLQueryItem(name: "directStreamAudio", value: "0"), URLQueryItem(name: "protocol", value: "http"),
                URLQueryItem(name: "location", value: connection.isLocal ? "lan" : "wan"),
                URLQueryItem(name: "transcodeSessionId", value: sessionID)
            ], headers: ["X-Plex-Client-Profile-Name": "Generic", "X-Plex-Session-Identifier": sessionID], diagnostic: diagnostic)
            guard decision.serverGrant == metadata.serverGrant else { throw CancellationError() }
            let response = try PlexWire.container(PlexWire.decode(decision.data))
            // PMS may omit redundant fields. When present, the decision must
            // refer to the exact recording, version, source path and byte count.
            // A reused part ID alone cannot authorize a changed representation.
            // PMS universal decision separates direct play (1000) from
            // conversion only (1001). A part label cannot override a refusal.
            guard Self.exactMediaNumbers(decision.data, decision: true),
                  response.text("generalDecisionCode") == "1000",
                  response["directPlayDecisionCode"] == nil || response.text("directPlayDecisionCode") == "1000",
                  let rows = response["Metadata"]?.array, rows.count == 1, let row = rows.first?.object,
                  row["type"] == nil || row.text("type") == "track",
                  row["key"] == nil || row.text("key") == "/library/metadata/\(key)",
                  let versions = row["Media"]?.array, versions.count == 1, let decisionMedia = versions.first?.object,
                  let parts = decisionMedia["Part"]?.array, parts.count == 1, let chosen = parts.first?.object,
                  Self.permitsMedia(response, row, decisionMedia, chosen),
                  chosen.text("decision") == "directplay", chosen.text("id") == partID,
                  chosen["key"] == nil || chosen.text("key")?.utf8.elementsEqual(path.utf8) == true else {
                throw MusicError.unsupportedMedia
            }
            let decisionSize = try Self.checkDecision([response, row, decisionMedia, chosen], for: track.id,
                                                      version: version, selected: decisionMedia,
                                                      byteCount: freshSize ?? catalogueSize)
            // Each declaration has been checked against the others. When all
            // are absent the first admitted range still establishes the size.
            playbackBytes = decisionSize ?? freshSize ?? catalogueSize
        }
        let purpose: AuthorizedRequest.Purpose = !download ? .read :
            (transport is any SyntheticOriginalTransport ? .syntheticOriginal : .originalDownload)
        let request = try await authorizedRequest(serverID: track.id.server, path: path,
            query: download ? [URLQueryItem(name: "download", value: "1")] : [],
            headers: ["X-Plex-Session-Identifier": sessionID, "Accept": "*/*"], purpose: purpose,
            expectedOriginalBytes: playbackBytes, diagnostic: diagnostic)
        try check(epoch)
        guard let issued = metadata.serverGrant, request.isCurrent,
              issued == serverGrants.id(for: track.id.server) else { throw CancellationError() }
        return (request, partID, freshSize)
    }

    /// Issues a sender-side Original authorization after the existing fresh media checks.
    /// This does not authorize redistribution or offline receiver use.
    public func receiverMediaAuthorization(track: Track, purpose: ReceiverMediaRequestPurpose) async throws -> ReceiverMediaAuthorization {
        try Task.checkCancellation()
        if purpose == .downloadOriginal { try requireOriginalEligibility() }
        let accountEpoch = generation
        let diagnostic = makeDiagnosticOperation()
        guard try accountID() == track.id.account else { throw MusicError.authenticationRequired }
        do {
            _ = try await accountToken()
            if effectiveServerTokens[track.id.server] == nil || discoveredServers[track.id.server] == nil ||
                serverGrants.id(for: track.id.server) == nil {
                _ = try await servers(diagnostic: diagnostic)
            }
            _ = try await verifiedConnection(serverID: track.id.server, diagnostic: diagnostic)
        } catch {
            try check(accountEpoch)
            throw error
        }
        try check(accountEpoch)
        let epoch = receiverMediaLifetime.snapshot()
        let capture = try receiverMediaCapture(serverID: track.id.server)
        do {
            let selected = try await originalMediaAuthorization(track: track, download: purpose == .downloadOriginal, diagnostic: diagnostic)
            try receiverMediaLifetime.admit(epoch)
            guard capture == (try receiverMediaCapture(serverID: track.id.server)),
                  SecureOrigin.matches(capture.connection.url, selected.request.url),
                  selected.request.headers["X-Plex-Token"] == capture.serverToken else { throw CancellationError() }
            return ReceiverMediaAuthorization(mediaID: track.id, partID: selected.partID, purpose: purpose,
                lifetime: receiverMediaLifetime, epoch: epoch, capture: capture, request: selected.request)
        } catch {
            try receiverMediaLifetime.admit(epoch)
            try check(accountEpoch)
            if !(error is CancellationError) { receiverMediaLifetime.retire() }
            throw error
        }
    }

    /// Retires future sender dispatch and publication without removing credentials or bytes.
    /// Existing admitted physical I/O may finish; its obsolete response is suppressed.
    public nonisolated func retireReceiverMediaAuthorizations() { receiverMediaLifetime.retire() }

    /// Reads one explicit bounded range using this Client's original request and transport.
    /// The consumer must still verify Content-Range/entity continuity and receiver-use policy.
    public func readReceiverMedia(_ authorization: ReceiverMediaAuthorization,
                                  range: ClosedRange<Int64>) async throws -> ReceiverMediaResponse {
        guard range.lowerBound >= 0, range.upperBound < Int64.max,
              range.upperBound - range.lowerBound < 256 * 1_024 else { throw MusicError.invalidResponse }
        try checkReceiverMedia(authorization)
        var request = URLRequest(url: authorization.request.url)
        request.allHTTPHeaderFields = authorization.request.headers
        request.setValue("bytes=\(range.lowerBound)-\(range.upperBound)", forHTTPHeaderField: "Range")
        request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        let maximumBytes = Int(range.upperBound - range.lowerBound + 1)
        let result: HTTPResult
        do {
            result = try await ReceiverMediaDispatch.send(request, maximumBytes: maximumBytes, transport: transport,
                lifetime: receiverMediaLifetime, epoch: authorization.epoch, grant: authorization.request)
        } catch {
            // Check the original lifetime before reporting an error from an old server/person.
            try checkReceiverMedia(authorization)
            if error is CancellationError { throw CancellationError() }
            receiverMediaLifetime.retire()
            if let error = error as? MusicError { throw error }
            if let error = error as? PlexError { throw error }
            throw MusicError.serverUnavailable
        }
        try receiverMediaLifetime.admit(authorization.epoch)
        if result.status == 401 || result.status == 498 {
            receiverMediaLifetime.retire()
            throw PlexError.serverAccessRejected
        }
        try checkReceiverMedia(authorization)
        do {
            try Self.validateStatus(result.status)
            guard [200, 206].contains(result.status), result.data.count <= maximumBytes else { throw MusicError.invalidResponse }
            guard result.headers["content-encoding"].map({ $0.lowercased() == "identity" }) ?? true else { throw PlexError.incompatibleResponse }
            try checkReceiverMedia(authorization)
            return ReceiverMediaResponse(result)
        } catch {
            if !(error is CancellationError) { receiverMediaLifetime.retire() }
            throw error
        }
    }

    private func receiverMediaCapture(serverID: String) throws -> ReceiverMediaCapture {
        let effectiveAccountID = try accountID()
        guard serverGrants.id(for: serverID) != nil,
              let device = credentials, let bootstrapAccountID = device.accountID,
              let bootstrapToken = device.accountToken, let serverToken = effectiveServerTokens[serverID],
              let connection = endpoints[serverID],
              discoveredServers[serverID]?.connections.contains(connection) == true else { throw MusicError.forbidden }
        return ReceiverMediaCapture(generation: generation, clientID: device.clientID,
            bootstrapAccountID: bootstrapAccountID, effectiveAccountID: effectiveAccountID,
            bootstrapToken: bootstrapToken, effectiveToken: homeAuthorization?.token ?? bootstrapToken,
            serverID: serverID, serverToken: serverToken, connection: connection)
    }

    private func checkReceiverMedia(_ authorization: ReceiverMediaAuthorization) throws {
        try ensureOnlineAccess()
        try Task.checkCancellation()
        guard authorization.lifetime === receiverMediaLifetime, authorization.request.isCurrent else { throw CancellationError() }
        try receiverMediaLifetime.admit(authorization.epoch)
        guard authorization.capture == (try receiverMediaCapture(serverID: authorization.mediaID.server)),
              authorization.capture.effectiveAccountID == authorization.mediaID.account else { throw CancellationError() }
    }

    /// JSONDecoder can round near-integer decimals to an Int64. Inspect
    /// Foundation's numeric types for this single selection before trusting
    /// the corresponding decoded values. Album positions and the legacy
    /// section-number spelling are independent of this admission.
    private static func exactMediaNumbers(_ data: Data, decision: Bool) -> Bool {
        typealias Object = [String: Any]
        func first(_ node: Object, _ name: String) -> Object? {
            (node[name] as? [Any])?.first as? Object
        }
        func exact(_ raw: Any?) -> Bool {
            guard let raw else { return true }
            if raw is String { return true }
            guard let number = raw as? NSNumber else { return false }
            switch String(cString: number.objCType) {
            case "s", "i", "l", "q", "S", "I", "L", "Q": return true
            default: return false
            }
        }
        guard let root = try? JSONSerialization.jsonObject(with: data) as? Object,
              let container = root["MediaContainer"] as? Object, let row = first(container, "Metadata"),
              let version = first(row, "Media"), let part = first(version, "Part") else { return false }
        if decision, !exact(container["generalDecisionCode"]) || !exact(container["directPlayDecisionCode"]) {
            return false
        }
        for node in [container, row, version, part] {
            guard exact(node["size"]), exact(node["ratingKey"]),
                  exact(node["mediaIndex"]), exact(node["partIndex"]) else { return false }
        }
        return exact(version["id"]) && exact(part["id"])
    }

    /// The server may omit redundant information. A conflicting declaration
    /// anywhere in this single-version answer invalidates the decision.
    private static func checkDecision(_ nodes: [WireObject], for id: MediaID, version: WireObject,
                                      selected: WireObject, byteCount: Int64?) throws -> Int64? {
        if let value = selected["id"] {
            guard let selectedID = value.string, !selectedID.isEmpty,
                  version.text("id") == selectedID else {
                throw MusicError.unsupportedMedia
            }
        }
        do {
            return try checkedMediaFacts(nodes, for: id, byteCount: byteCount)
        } catch {
            throw MusicError.unsupportedMedia
        }
    }

    /// Check only the chosen version and part. A track's index and parentIndex
    /// describe its place on the album, independently of this zero-based choice.
    /// Return only the byte count actually declared by this response.
    private static func checkedMediaFacts(_ nodes: [WireObject], for id: MediaID, byteCount: Int64?) throws -> Int64? {
        var declaredSize: Int64?
        for (index, node) in nodes.enumerated() {
            guard node["machineIdentifier"] == nil || node.text("machineIdentifier") == id.server,
                  node["librarySectionID"] == nil || node.text("librarySectionID") == id.library,
                  node["ratingKey"] == nil || node.text("ratingKey") == id.key,
                  node["mediaIndex"] == nil || node.text("mediaIndex") == "0",
                  node["partIndex"] == nil || node.text("partIndex") == "0",
                  node["decision"] == nil || node.text("decision") == "directplay" else {
                throw PlexError.incompatibleResponse
            }
            // MediaContainer.size counts rows. Descendant sizes refer to bytes.
            if index == 0 {
                guard node["size"] == nil || node.text("size") == "1" else { throw PlexError.incompatibleResponse }
                continue
            }
            guard let value = try PlexWire.originalByteCount(node) else { continue }
            guard byteCount == nil || byteCount == value, declaredSize == nil || declaredSize == value else {
                throw PlexError.incompatibleResponse
            }
            declaredSize = value
        }
        return declaredSize
    }

    /// Some servers omit redundant accessibility facts. An explicit denial
    /// or malformed fact at any level overrides an otherwise matching ID.
    private static func permitsMedia(_ rows: WireObject...) -> Bool {
        for row in rows {
            for key in ["accessible", "exists"] {
                guard let flag = row[key] else { continue }
                switch flag {
                case .bool(true), .integer(1), .string("true"), .string("1"): continue
                default: return false
                }
            }
        }
        return true
    }

    // Absent hoisted attributes differ from present malformed values. Never repair an ID.
    private static func mediaSectionID(in object: WireObject) throws -> String? {
        guard let raw = object["librarySectionID"] else { return nil }
        guard let value = raw.string, !value.isEmpty, value.utf8.prefix(513).count <= 512,
              value == value.trimmingCharacters(in: .whitespacesAndNewlines),
              !value.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else {
            throw PlexError.incompatibleResponse
        }
        return value
    }

    /// Resolves a server-owned image on the verified HTTPS origin, with ephemeral header authorization.
    public func artworkRequest(track: Track) async throws -> AuthorizedRequest? {
        guard try accountID() == track.id.account else { throw MusicError.authenticationRequired }
        guard let path = track.artworkPath else { return nil }
        let epoch = generation
        let diagnostic = makeDiagnosticOperation()
        let connection = try await verifiedConnection(serverID: track.id.server, diagnostic: diagnostic)
        let url = try SecureOrigin.resolve(path, on: connection.url)
        let components = url.path.split(separator: "/")
        guard components.count >= 4, components[0] == "library", components[1] == "metadata",
              ["thumb", "art", "squareArt"].contains(String(components[3])), url.query == nil else { throw MusicError.unsafeURL }
        let request = try await authorizedRequest(serverID: track.id.server, path: path, headers: ["Accept": "image/*"], diagnostic: diagnostic)
        try check(epoch)
        return request
    }

    /// Removes device and account credentials and invalidates in-flight results.
    public func signOut() throws {
        // Explicit sign-out may read the bootstrap identity directly, without restoring
        // an effective person or discovering anything online. Cold grants are independent.
        var offlineAccount = credentials?.accountID ?? downloadedOnlySession?.principal.bootstrapAccountID
            ?? downloadedLibrarySession?.source.principal.bootstrapAccountID
        var offlineFailure: (any Error)?
        retireOriginalDownloadCompletion()
        receiverMediaLifetime.retire()
        if protectedOfflineVault != nil, offlineAccount == nil {
            do {
                if let data = try credentialStore.read() {
                    offlineAccount = try JSONDecoder().decode(DeviceCredentials.self, from: data).accountID
                }
            } catch { offlineFailure = PlexError.credentialStorage }
        }
        serverGrants.retireAll()
        generation = UUID(); pendingPIN = nil; signInGeneration = UUID()
        diagnosticJournal.reset()
        refreshTask?.cancel(); refreshTask = nil; refreshID = nil
        credentials = nil; didRestore = true; endpoints = [:]; discoveredServers = [:]
        homeAuthorization = nil; homeEnrollment = nil; homeDirectory = [:]; homeDirectoryAccountID = nil
        homeSelectionGeneration = UUID()
        // Preserve the existing credential-removal result while reporting an offline
        // durable failure after memory is already retired. Never touch browser keys here.
        if let vault = protectedOfflineVault, let offlineAccount {
            do { try vault.revokeAccount(offlineAccount) }
            catch { if offlineFailure == nil { offlineFailure = error } }
        }
        protectedOfflineEnvelopes = [:]
        try credentialStore.remove()
        homeLockRequired = false
        if let offlineFailure { throw offlineFailure }
    }

    private func restore() throws {
        try ensureOnlineAccess()
        guard !didRestore else { return }
        if let data = try credentialStore.read() {
            do { credentials = try JSONDecoder().decode(DeviceCredentials.self, from: data) }
            catch { throw PlexError.credentialStorage }
        }
        didRestore = true
    }

    /// Cancellation can arrive during a synchronous Keychain write. Keep the
    /// prior identity in memory until the write finishes. Only the exact value
    /// from this operation is eligible for compensating restoration.
    private func commitSignIn(_ next: DeviceCredentials, replacing previous: DeviceCredentials) throws {
        try Task.checkCancellation()
        let bytes = try JSONEncoder().encode(next)
        do {
            try credentialStore.write(bytes)
            try Task.checkCancellation()
        } catch {
            pendingPIN = nil
            signInGeneration = UUID()
            do {
                if try credentialStore.read() == bytes {
                    let prior = try JSONEncoder().encode(previous)
                    try credentialStore.write(prior)
                    guard try credentialStore.read() == prior else { throw PlexError.credentialStorage }
                }
            } catch {
                // A storage failure is not an assertion that cancellation
                // durably removed the just-written account.
                credentials = nil
                didRestore = true
                lockHomeContext()
                throw PlexError.credentialStorage
            }
            if error is CancellationError { throw CancellationError() }
            throw PlexError.credentialStorage
        }
        credentials = next
        didRestore = true
    }

    private func save(_ value: DeviceCredentials) throws {
        try credentialStore.write(JSONEncoder().encode(value))
        credentials = value; didRestore = true
    }

    private func accountID() throws -> String {
        guard let id = try restoredAccountID() else { throw MusicError.authenticationRequired }
        return id
    }

    private func check(_ epoch: UUID) throws {
        try ensureOnlineAccess()
        try Task.checkCancellation()
        guard generation == epoch else { throw CancellationError() }
    }

    private func accountToken(forceRefresh: Bool = false) async throws -> String {
        try restore()
        if homeModeEnabled {
            guard let homeAuthorization else { throw PlexError.homeProfileSelectionRequired }
            if forceRefresh {
                lockHomeContext()
                throw PlexError.homeProfileSelectionRequired
            }
            return homeAuthorization.token
        }
        return try await bootstrapAccountToken(forceRefresh: forceRefresh)
    }

    private func bootstrapAccountToken(forceRefresh: Bool = false) async throws -> String {
        try restore()
        guard let device = credentials, let token = device.accountToken, device.accountID != nil else { throw MusicError.authenticationRequired }
        if !forceRefresh, let expiry = device.tokenExpiresAt, expiry.timeIntervalSince(now()) > 300 { return token }
        if let refreshTask { return try await refreshTask.value }
        receiverMediaLifetime.retire()
        let id = UUID()
        let epoch = generation
        let task = Task { try await self.refresh(device: device, epoch: epoch) }
        refreshTask = task; refreshID = id
        defer { if refreshID == id { refreshTask = nil; refreshID = nil } }
        return try await task.value
    }

    private func refresh(device: DeviceCredentials, epoch: UUID) async throws -> String {
        let nonceResult = try await accountRequest(path: "/api/v2/auth/nonce", device: device)
        try check(epoch)
        guard let nonce = try PlexWire.decode(nonceResult.data).object?.text("nonce"), !nonce.isEmpty else { throw MusicError.invalidResponse }
        let jwt = try DeviceJWT.sign(credentials: device, now: now(), nonce: nonce)
        let tokenResult = try await accountRequest(path: "/api/v2/auth/token", method: "POST", body: .object(["jwt": .string(jwt)]), device: device)
        try check(epoch)
        guard let token = try PlexWire.decode(tokenResult.data).object?.text("auth_token"), !token.isEmpty else { throw MusicError.invalidResponse }
        var updated = credentials ?? device
        updated.accountToken = token
        updated.tokenExpiresAt = DeviceJWT.expiryHint(token) ?? now().addingTimeInterval(7 * 86_400)
        // Resource credentials are re-discovered after account rotation, never replaced with an account token.
        updated.serverTokens = [:]
        receiverMediaLifetime.retire()
        serverGrants.retireAll()
        try save(updated)
        return token
    }

    private func accountRequest(path: String, method: String = "GET", query: [URLQueryItem] = [], body: JSONValue? = nil,
                                token: String? = nil, device: DeviceCredentials, allowExpired: Bool = false,
                                diagnostic: DiagnosticOperation? = nil) async throws -> HTTPResult {
        try ensureOnlineAccess()
        let url = try SecureOrigin.endpoint(Self.accountBase, path: path, query: query)
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.allHTTPHeaderFields = Self.headers(clientID: device.clientID, token: token)
        if let body { request.httpBody = try JSONEncoder().encode(body); request.setValue("application/json", forHTTPHeaderField: "Content-Type") }
        let result: HTTPResult
        do { result = try await transport.send(request, maximumBytes: 8 * 1_024 * 1_024) }
        catch {
            if let diagnostic {
                recordDiagnostic(diagnostic, stage: .resources, origin: .plexAccount,
                                 disposition: Self.diagnosticTransportDisposition(error))
            }
            throw error
        }
        if let diagnostic {
            recordDiagnostic(diagnostic, stage: .resources, origin: .plexAccount, status: result.status,
                             disposition: (200...299).contains(result.status) ? .accepted : .httpRejected)
        }
        if allowExpired && (result.status == 401 || result.status == 498) { return result }
        try Self.validateStatus(result.status)
        return result
    }

    private func acceptResources(_ data: Data, discoveryRevision: UUID) throws -> [PlexServer] {
        guard let raw = try PlexWire.decode(data).array else { throw MusicError.invalidResponse }
        var resources: [PlexServer] = []
        guard var device = credentials else { throw MusicError.authenticationRequired }
        var tokens: [String: String] = [:]
        for row in raw {
            guard let item = row.object else { throw MusicError.invalidResponse }
            guard item.text("provides")?.split(separator: ",").contains("server") == true else { continue }
            let id = try PlexWire.identifier(item.text("clientIdentifier"))
            guard let token = item.text("accessToken"), !token.isEmpty else { continue }
            let connections = item.objects("connections").compactMap { connection -> ServerConnection? in
                guard let uri = connection.text("uri"), let url = URL(string: uri),
                      (try? SecureOrigin.validate(url)) != nil,
                      url.query == nil, url.path.isEmpty || url.path == "/" else { return nil }
                return ServerConnection(url: url, isLocal: connection["local"]?.bool ?? false, isRelay: connection["relay"]?.bool ?? false)
            }.sorted { lhs, rhs in
                let left = lhs.isRelay ? 2 : (lhs.isLocal ? 0 : 1)
                let right = rhs.isRelay ? 2 : (rhs.isLocal ? 0 : 1)
                return left < right
            }
            tokens[id] = token
            resources.append(PlexServer(id: id, name: item.text("name") ?? "Plex server", connections: connections))
        }
        guard Set(resources.map(\.id)).count == resources.count else { throw MusicError.invalidResponse }
        let priorTokens = effectiveServerTokens
        let unchanged = Set(resources.compactMap { server -> String? in
            let id = server.id
            guard let prior = priorTokens[id], let next = tokens[id],
                  prior.utf8.elementsEqual(next.utf8),
                  discoveredServers[id]?.connections == server.connections else { return nil }
            return id
        })
        guard try serverGrants.replace(servers: Set(tokens.keys), preserving: unchanged, expected: discoveryRevision) else {
            return resources.compactMap { discoveredServers[$0.id] }
        }
        receiverMediaLifetime.retire()
        if var selected = homeAuthorization {
            selected.serverTokens = tokens
            homeAuthorization = selected
        } else {
            device.serverTokens = tokens
            do { try save(device) }
            catch { serverGrants.retireAll(); throw error }
        }
        discoveredServers = Dictionary(uniqueKeysWithValues: resources.map { ($0.id, $0) })
        endpoints = endpoints.filter { id, connection in discoveredServers[id]?.connections.contains(connection) == true }
        return resources
    }

    private func verifiedConnection(serverID: String, diagnostic: DiagnosticOperation? = nil) async throws -> ServerConnection {
        let epoch = generation
        let diagnostic = diagnostic ?? makeDiagnosticOperation()
        _ = try accountID()
        if let connection = endpoints[serverID] { return connection }
        if discoveredServers[serverID] == nil { _ = try await servers(diagnostic: diagnostic) }
        try check(epoch)
        guard let server = discoveredServers[serverID] else { throw MusicError.forbidden }
        guard let device = credentials else { throw MusicError.authenticationRequired }
        let receiverEpoch = receiverMediaLifetime.snapshot()
        for connection in server.connections.prefix(12) {
            try check(epoch)
            var diagnosticStatus: Int?
            var diagnosticSchema: PlexDiagnosticSchema = .notChecked
            do {
                var request = URLRequest(url: try SecureOrigin.endpoint(connection.url, path: "/identity"))
                request.timeoutInterval = 5
                request.allHTTPHeaderFields = Self.headers(clientID: device.clientID, token: nil)
                try ensureOnlineAccess()
                let result = try await transport.send(request, maximumBytes: 128 * 1_024)
                diagnosticStatus = result.status
                try Self.validateStatus(result.status)
                diagnosticSchema = .rejected
                let identity = try PlexWire.container(PlexWire.decode(result.data))
                diagnosticSchema = .accepted
                guard identity.text("machineIdentifier") == serverID else {
                    recordDiagnostic(diagnostic, stage: .serverIdentity, origin: .plexServer, status: result.status,
                                     schema: .accepted, identity: .mismatched, disposition: .identityMismatch)
                    continue
                }
                try check(epoch)
                try receiverMediaLifetime.admit(receiverEpoch)
                receiverMediaLifetime.retire()
                endpoints[serverID] = connection
                recordDiagnostic(diagnostic, stage: .serverIdentity, origin: .plexServer, status: result.status,
                                 schema: .accepted, identity: .matched, disposition: .accepted)
                return connection
            } catch is CancellationError { throw CancellationError() }
            catch {
                try check(epoch)
                try receiverMediaLifetime.admit(receiverEpoch)
                let disposition: PlexDiagnosticDisposition
                if diagnosticStatus == nil { disposition = Self.diagnosticTransportDisposition(error) }
                else { disposition = diagnosticSchema == .rejected ? .schemaRejected : .httpRejected }
                recordDiagnostic(diagnostic, stage: .serverIdentity, origin: .plexServer, status: diagnosticStatus,
                                 schema: diagnosticSchema, disposition: disposition)
                continue
            }
        }
        try check(epoch)
        try receiverMediaLifetime.admit(receiverEpoch)
        receiverMediaLifetime.retire()
        throw MusicError.serverUnavailable
    }

    private func authorizedRequest(serverID: String, path: String, query: [URLQueryItem] = [], headers: [String: String] = [:],
                                   purpose: AuthorizedRequest.Purpose = .read, expectedOriginalBytes: Int64? = nil,
                                   diagnostic: DiagnosticOperation? = nil) async throws -> AuthorizedRequest {
        try ensureOnlineAccess()
        let epoch = generation
        let diagnostic = diagnostic ?? makeDiagnosticOperation()
        _ = try await accountToken()
        if effectiveServerTokens[serverID] == nil || serverGrants.id(for: serverID) == nil {
            _ = try await servers(diagnostic: diagnostic)
            try check(epoch)
            guard serverGrants.id(for: serverID) != nil else { throw MusicError.forbidden }
        }
        let connection = try await verifiedConnection(serverID: serverID, diagnostic: diagnostic)
        try check(epoch)
        guard let device = credentials, let token = effectiveServerTokens[serverID] else { throw MusicError.forbidden }
        let url = try SecureOrigin.endpoint(connection.url, path: path, query: query)
        return try serverGrants.request(server: serverID, url: url,
            headers: Self.headers(clientID: device.clientID, token: token).merging(headers) { _, new in new },
            purpose: purpose, expectedOriginalBytes: expectedOriginalBytes)
    }

    private func serverRequest(serverID: String, path: String, query: [URLQueryItem] = [], headers: [String: String] = [:],
                               diagnostic: DiagnosticOperation? = nil) async throws -> HTTPResult {
        let epoch = generation
        let diagnostic = diagnostic ?? makeDiagnosticOperation()
        for attempt in 0...1 {
            let authorization = try await authorizedRequest(serverID: serverID, path: path, query: query, headers: headers,
                                                            diagnostic: diagnostic)
            var request = URLRequest(url: authorization.url)
            request.allHTTPHeaderFields = authorization.headers
            let receiverEpoch = receiverMediaLifetime.snapshot()
            guard let grant = serverGrants.id(for: serverID), authorization.isCurrent else { throw CancellationError() }
            var result: HTTPResult
            do { try ensureOnlineAccess(); result = try await transport.send(request, maximumBytes: 8 * 1_024 * 1_024) }
            catch {
                try check(epoch)
                try receiverMediaLifetime.admit(receiverEpoch)
                receiverMediaLifetime.retire(); endpoints[serverID] = nil
                recordDiagnostic(diagnostic, stage: .serverRead, origin: .plexServer,
                                 disposition: Self.diagnosticTransportDisposition(error))
                throw error
            }
            // Even a cancelled reader can observe a rejection. Retire only its
            // exact grant before checking cancellation or attempting discovery.
            let admitted = authorization.observeResponse(status: result.status)
            try check(epoch)
            try receiverMediaLifetime.admit(receiverEpoch)
            guard admitted else { throw CancellationError() }
            result.serverGrant = grant
            recordDiagnostic(diagnostic, stage: .serverRead, origin: .plexServer, status: result.status,
                             disposition: (200...299).contains(result.status) ? .accepted : .httpRejected)
            if attempt == 0 && (result.status == 401 || result.status == 498) {
                // A PMS rejection is not evidence that the Plex account JWT is invalid.
                // Resources may supply a renewed server-specific token; servers() refreshes
                // the account only when its expiry or the account service requires it.
                _ = try await servers(diagnostic: diagnostic)
                continue
            }
            if result.status == 401 || result.status == 498 { receiverMediaLifetime.retire(); throw PlexError.serverAccessRejected }
            do { try Self.validateStatus(result.status) }
            catch { receiverMediaLifetime.retire(); throw error }
            return result
        }
        throw PlexError.serverAccessRejected
    }

    private func allRows(serverID: String, path: String, query: [URLQueryItem] = [], element: String = "Metadata") async throws -> [WireObject] {
        let epoch = generation
        var offset = 0
        var rows: [WireObject] = []
        var admission: PlexServerGrants.Observation?
        var expectedTotal: Int?
        let diagnostic = makeDiagnosticOperation()
        for _ in 0..<200 {
            let result = try await serverRequest(serverID: serverID, path: path, query: query,
                                                headers: Self.pageHeaders(start: offset, count: 250), diagnostic: diagnostic)
            try check(epoch)
            let current = try serverGrants.observe(serverID, matching: result)
            if let admission, admission != current { throw PlexError.paginationChanged }
            admission = current
            let container = try PlexWire.container(PlexWire.decode(result.data))
            try PlexWire.checkCatalogSource(container, server: serverID)
            let pageRows = try container.requiredObjects(element)
            for row in pageRows { try PlexWire.checkCatalogSource(row, server: serverID) }
            let page = try PlexWire.pagination(container: container, headers: result.headers, requestedStart: offset, count: pageRows.count, requestedCount: 250)
            if let expectedTotal, page.total != expectedTotal { throw PlexError.paginationChanged }
            expectedTotal = page.total
            rows.append(contentsOf: pageRows)
            guard rows.count <= 50_000 else { throw PlexError.incompatibleResponse }
            guard let next = page.next else { return rows }
            offset = next
        }
        throw PlexError.incompatibleResponse
    }

    private func makeDiagnosticOperation() -> DiagnosticOperation {
        DiagnosticOperation(generation: generation, homeSelection: homeSelectionGeneration,
                            revision: diagnosticJournal.revision)
    }

    private func recordDiagnostic(_ operation: DiagnosticOperation, stage: PlexDiagnosticStage,
                                  origin: PlexDiagnosticOriginKind, status: Int? = nil,
                                  schema: PlexDiagnosticSchema = .notChecked,
                                  identity: PlexDiagnosticIdentity = .notChecked,
                                  disposition: PlexDiagnosticDisposition) {
        guard !Task.isCancelled, operation.generation == generation,
              operation.homeSelection == homeSelectionGeneration,
              operation.revision == diagnosticJournal.revision, operation.ordinal < UInt64.max else { return }
        operation.ordinal += 1
        let observedStatus = status.flatMap { (100...599).contains($0) ? $0 : nil }
        diagnosticJournal.append(PlexDiagnosticReceipt(operationID: operation.id, ordinal: operation.ordinal,
            stage: stage, originKind: origin, status: observedStatus, schema: schema,
            identity: identity, disposition: disposition))
    }

    private static func diagnosticTransportDisposition(_ error: any Error) -> PlexDiagnosticDisposition {
        if error is CancellationError { return .cancelled }
        if error as? MusicError == .unsafeURL { return .unsafeOrigin }
        return .transportFailed
    }

    private static var resourceQuery: [URLQueryItem] {
        [URLQueryItem(name: "includeHttps", value: "1"), URLQueryItem(name: "includeRelay", value: "1"), URLQueryItem(name: "includeIPv6", value: "1")]
    }

    private var effectiveServerTokens: [String: String] {
        homeAuthorization?.serverTokens ?? credentials?.serverTokens ?? [:]
    }

    private var homeModeEnabled: Bool { homeLockRequired || credentials?.requiresHomeSelection == true }

    private func lockHomeContext() {
        retireOriginalDownloadCompletion()
        receiverMediaLifetime.retire()
        serverGrants.retireAll()
        generation = UUID(); homeSelectionGeneration = UUID()
        homeAuthorization = nil; homeEnrollment = nil; endpoints = [:]; discoveredServers = [:]
        refreshTask?.cancel(); refreshTask = nil; refreshID = nil
    }

    private func checkHomeSelection(_ epoch: UUID, attempt: UUID) throws {
        try check(epoch)
        guard homeSelectionGeneration == attempt else { throw CancellationError() }
    }

    private func homeIdentityRequest(token: String, device: DeviceCredentials) async throws -> HTTPResult {
        try ensureOnlineAccess()
        // Home-issued credentials use the documented Plex account identity origin.
        // Device JWT authorization and resource discovery retain their own fixed origin.
        let url = try SecureOrigin.endpoint(Self.homeBase, path: "/api/v2/user")
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.allHTTPHeaderFields = Self.headers(clientID: device.clientID, token: token)
        return try await transport.send(request, maximumBytes: 1_048_576)
    }

    private func homeRequest(path: String, method: String = "GET", token: String,
                             device: DeviceCredentials, body: Data? = nil) async throws -> HTTPResult {
        try ensureOnlineAccess()
        // Home calls cannot follow server-provided paths or carry a PIN in their URL.
        let isDirectory = path == "/api/home/users"
        let parts = path.split(separator: "/")
        let isSelection = parts.count == 5 && parts[0] == "api" && parts[1] == "home"
            && parts[2] == "users" && (try? PlexWire.pathID(String(parts[3]))) != nil && parts[4] == "switch"
        guard (isDirectory && method == "GET" && body == nil) || (isSelection && method == "POST") else { throw MusicError.unsafeURL }
        let url = try SecureOrigin.endpoint(Self.homeBase, path: path)
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.allHTTPHeaderFields = Self.headers(clientID: device.clientID, token: token)
        request.setValue("application/xml", forHTTPHeaderField: "Accept")
        if let body {
            request.httpBody = body
            request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        }
        return try await transport.send(request, maximumBytes: 1_048_576)
    }

    private static func validateHomeStatus(_ status: Int, selecting: Bool) throws {
        switch status {
        case 200...299: return
        case 300...399: throw MusicError.unsafeURL
        case 404, 405, 415, 501: throw PlexError.homeUnlockUnsupported
        case 429: throw PlexError.rateLimited
        default: throw selecting ? PlexError.homeUnlockRejected : PlexError.homeDiscoveryUnavailable
        }
    }
    private static func pageHeaders(start: Int, count: Int) -> [String: String] {
        ["X-Plex-Container-Start": String(start), "X-Plex-Container-Size": String(count)]
    }
    private static func headers(clientID: String, token: String?) -> [String: String] {
        var headers = ["Accept": "application/json", "X-Plex-Product": "RevAMPed", "X-Plex-Version": "0.1", "X-Plex-Client-Identifier": clientID]
        if let token { headers["X-Plex-Token"] = token }
        return headers
    }
    private static func validateStatus(_ status: Int) throws {
        switch status {
        case 200...299: return
        case 401, 498: throw MusicError.authenticationRequired
        case 403: throw MusicError.forbidden
        case 429: throw PlexError.rateLimited
        case 300...399: throw MusicError.unsafeURL
        case 404, 422: throw PlexError.incompatibleResponse
        case 500...599: throw MusicError.serverUnavailable
        default: throw MusicError.invalidResponse
        }
    }
    private static func parseDate(_ value: String) -> Date? {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = formatter.date(from: value) { return date }
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.date(from: value)
    }
}

// MARK: - Protected LibraryStore broker
extension PlexClient {
    /// The SPI is an internal trust boundary between the existing Store and
    /// this issuer. Native views never construct claims, retention or grants.
    @_spi(ProtectedOfflineStore) public func protectedLibraryInventory(
        _ source: ProtectedOfflineLibraryLocator, download: PlexVerifiedOriginalDownload
    ) throws -> ProtectedOfflineLibraryInventory {
        try ensureOnlineAccess()
        try validateVerifiedOriginalDownload(download)
        guard let vault = protectedOfflineVault, source.principal == download.recording.principal,
              source.serverMachineID == download.recording.serverMachineID,
              source.libraryID == download.recording.libraryID else { throw ProtectedOfflineError.invalidBinding }
        return try vault.libraryInventory(source, online: true)
    }

    @_spi(ProtectedOfflineStore) public func prepareProtectedLibrary(
        enrollment: PlexVerifiedHomeEnrollment, download: PlexVerifiedOriginalDownload,
        artifact: ProtectedOfflineStoredArtifact, capture: ProtectedOfflineLibraryCapture,
        inventory: ProtectedOfflineLibraryInventory, grants: [UUID: ProtectedOfflineEnvelope],
        prior: Data?, artwork: [ProtectedOfflineArtworkCandidate]
    ) async throws -> ProtectedOfflineLibrarySealOperation {
        try ensureOnlineAccess()
        try validateVerifiedHomeEnrollment(enrollment)
        try validateVerifiedOriginalDownload(download)
        guard let vault = protectedOfflineVault, enrollment.id == download.enrollmentID else {
            throw ProtectedOfflineError.invalidBinding
        }
        let proposal = try await vault.prepareLibrary(issuer: downloadedOnlyIssuer, completion: download,
            artifact: artifact, capture: capture, inventory: inventory, grants: grants, prior: prior, artwork: artwork)
        try ensureOnlineAccess()
        try validateVerifiedHomeEnrollment(enrollment)
        try validateVerifiedOriginalDownload(download)
        return proposal
    }

    @_spi(ProtectedOfflineStore) public func activateProtectedLibrary(
        _ proposal: ProtectedOfflineLibrarySealOperation, download: PlexVerifiedOriginalDownload
    ) throws {
        try ensureOnlineAccess()
        try validateVerifiedOriginalDownload(download)
        guard let vault = protectedOfflineVault, proposal.issuer == downloadedOnlyIssuer,
              proposal.completionID == download.id, proposal.enrollmentID == download.enrollmentID else {
            throw ProtectedOfflineError.invalidBinding
        }
        try download.withCurrentEnrollment {
            try vault.activateLibrary(proposal)
            try vault.confirmLibrary(proposal)
        }
    }

    /// Never retry an ambiguous positive activation. Reconcile the exact issuer's
    /// already-owned operation even if the original enrollment has since retired.
    @_spi(ProtectedOfflineStore) public func reconcileProtectedLibrary(
        _ proposal: ProtectedOfflineLibrarySealOperation, prior: Data?
    ) throws -> ProtectedOfflineLibraryReconciliation {
        guard let vault = protectedOfflineVault, proposal.issuer == downloadedOnlyIssuer else {
            throw ProtectedOfflineError.invalidBinding
        }
        let result = vault.reconcileLibrary(proposal, priorData: prior)
        if result.disposition == .unresolved { lockProtectedOfflineAccess() }
        return result
    }

    /// Installs the offline HTTP fence before looking up any untrusted files.
    @_spi(ProtectedOfflineStore) public func beginProtectedLibraryUnlock(
        _ source: ProtectedOfflineLibraryLocator
    ) throws -> (epoch: UUID, inventory: ProtectedOfflineLibraryInventory) {
        lockProtectedOfflineAccess()
        try Task.checkCancellation()
        guard let vault = protectedOfflineVault else { throw ProtectedOfflineError.unavailable }
        let inventory = try vault.libraryInventory(source, online: false)
        let epoch = downloadedOnlyFence.snapshot()
        pendingLibraryUnlock = (epoch, source, false)
        return (epoch, inventory)
    }

    @_spi(ProtectedOfflineStore) public func prepareProtectedLibraryUnlock(
        _ source: ProtectedOfflineLibraryLocator, epoch: UUID, storeOwnerID: UUID,
        projection: Data, grants: [UUID: ProtectedOfflineEnvelope]
    ) async throws -> ProtectedOfflineLibraryUnlockCandidate {
        try Task.checkCancellation()
        guard let vault = protectedOfflineVault, downloadedOnly, pendingLibraryUnlock?.epoch == epoch,
              pendingLibraryUnlock?.source == source, pendingLibraryUnlock?.prepared == false,
              downloadedOnlyFence.snapshot() == epoch else {
            throw ProtectedOfflineError.sessionRetired
        }
        // Consume before suspending. Even a failed presence check requires a fresh user action.
        pendingLibraryUnlock = nil
        let access = try await vault.unlockLibrary(source, projection: projection, grants: grants)
        try Task.checkCancellation()
        guard downloadedOnly, downloadedOnlyFence.snapshot() == epoch else {
            throw ProtectedOfflineError.sessionRetired
        }
        pendingLibraryUnlock = (epoch, source, true)
        return .init(issuer: downloadedOnlyIssuer, epoch: epoch, storeOwnerID: storeOwnerID, access: access)
    }

    @_spi(ProtectedOfflineStore) public func publishProtectedLibrary<Result: Sendable>(
        _ candidate: ProtectedOfflineLibraryUnlockCandidate,
        memberIDs: Set<UUID>, artworkIDs: Set<UUID>,
        publish: @Sendable (PlexDownloadedOnlyLibrarySession, ProtectedOfflineLibrarySnapshot, UInt64) throws -> Result
    ) throws -> Result {
        try Task.checkCancellation()
        guard let vault = protectedOfflineVault, downloadedOnly, candidate.issuer == downloadedOnlyIssuer,
              downloadedLibrarySession == nil, downloadedOnlySession == nil,
              pendingLibraryUnlock?.epoch == candidate.epoch, pendingLibraryUnlock?.prepared == true,
              pendingLibraryUnlock?.source == candidate.snapshot.source else { throw ProtectedOfflineError.sessionRetired }
        pendingLibraryUnlock = nil
        let session = PlexDownloadedOnlyLibrarySession(issuer: downloadedOnlyIssuer, fence: downloadedOnlyFence,
            epoch: candidate.epoch, storeOwnerID: candidate.storeOwnerID, vault: vault, access: candidate.access)
        let result = try session.publishVerifiedLibrary(members: memberIDs, artwork: artworkIDs) { snapshot, revision in
            try publish(session, snapshot, revision)
        }
        downloadedLibrarySession = session
        return result
    }

    /// Aborts only the exact pending attempt. A delayed failure must never
    /// lock a subsequently selected person or an explicitly resumed connection.
    @_spi(ProtectedOfflineStore) public func abandonProtectedLibraryUnlock(_ epoch: UUID) {
        guard downloadedOnly, downloadedOnlyFence.snapshot() == epoch else { return }
        lockProtectedOfflineAccess()
    }

    public func currentDownloadedOnlyLibrarySession() -> PlexDownloadedOnlyLibrarySession? {
        guard let session = downloadedLibrarySession,
              (try? validateDownloadedOnlyLibrarySession(session)) != nil else { return nil }
        return session
    }

    public func validateDownloadedOnlyLibrarySession(_ session: PlexDownloadedOnlyLibrarySession) throws {
        guard downloadedOnly, session.issuer == downloadedOnlyIssuer, session.fence === downloadedOnlyFence,
              downloadedLibrarySession?.id == session.id else { throw ProtectedOfflineError.sessionRetired }
        try session.withAnyCurrentAccess { }
    }
}
