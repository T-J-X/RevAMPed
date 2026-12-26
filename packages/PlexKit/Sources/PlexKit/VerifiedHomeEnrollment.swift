import Foundation

/// Process-local evidence that this Client verified a Home person online.
/// It is an enrollment input, not a server grant, download entitlement, offline unlock,
/// local-authentication result or permission to publish protected metadata or media.
/// Only PlexKit can construct it. It contains no credential and is never Codable.
public struct PlexVerifiedHomeEnrollment: Sendable, Equatable, Identifiable,
    CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    /// Opaque issuance identity; it is not a persistent person or device identifier.
    public let id: UUID
    /// The browser-authorizing account, kept separate from the selected person.
    public let authorizationAccountID: String
    /// The exact person verified by the Home identity response.
    public let profileID: String
    /// Protection reported by the account-bound Home directory for this selection.
    public let isProtected: Bool
    let issuer: UUID
    let generation: UUID
    let selectionGeneration: UUID

    init(session: PlexProfileSession, issuer: UUID, generation: UUID, selectionGeneration: UUID) {
        id = UUID()
        authorizationAccountID = session.authorizationAccountID
        profileID = session.profileID
        isProtected = session.isProtected
        self.issuer = issuer
        self.generation = generation
        self.selectionGeneration = selectionGeneration
    }

    public var description: String { "PlexVerifiedHomeEnrollment(process-local; details redacted)" }
    public var debugDescription: String { description }
    public var customMirror: Mirror { Mirror(self, children: ["state": description]) }
}
