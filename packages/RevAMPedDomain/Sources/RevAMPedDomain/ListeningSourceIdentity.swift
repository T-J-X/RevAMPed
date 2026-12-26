import Foundation

/// Structural identity failures; no credential, media URL or provider message is included.
public enum ListeningSourceIdentityError: Error, Hashable, Sendable {
    case invalidIdentifier, invalidContent, unsupportedSchema, invalidRepresentation, incompatibleMapping, invalidEnvelope
}

/// Token-free identity, not a credential or permission to act as this Plex person.
public struct PlexListeningPrincipal: Codable, Hashable, Sendable {
    public let bootstrapAccountID: String
    public let personID: String

    public init(bootstrapAccountID: String, personID: String) throws {
        try ListeningIdentityWire.identifier(bootstrapAccountID)
        try ListeningIdentityWire.identifier(personID)
        self.bootstrapAccountID = bootstrapAccountID; self.personID = personID
    }

    public init(from decoder: any Decoder) throws {
        let c = try ListeningIdentityWire.fields(decoder, keys: ["bootstrapAccountID", "personID"])
        try self.init(bootstrapAccountID: c.decode(String.self, forKey: .init("bootstrapAccountID")),
                      personID: c.decode(String.self, forKey: .init("personID")))
    }
    public func encode(to encoder: any Encoder) throws {
        var c = try ListeningIdentityWire.container(encoder)
        try c.encode(bootstrapAccountID, forKey: .init("bootstrapAccountID"))
        try c.encode(personID, forKey: .init("personID"))
    }
}

/// An explicit logical Plex recording. Addresses, parts, titles and bytes are separate facts.
public struct PlexListeningRecording: Codable, Hashable, Sendable {
    public let principal: PlexListeningPrincipal
    public let serverMachineID: String
    public let libraryID: String
    public let recordingKey: String

    public init(principal: PlexListeningPrincipal, serverMachineID: String,
                libraryID: String, recordingKey: String) throws {
        try [serverMachineID, libraryID, recordingKey].forEach(ListeningIdentityWire.identifier)
        self.principal = principal; self.serverMachineID = serverMachineID
        self.libraryID = libraryID; self.recordingKey = recordingKey
    }
    public init(from decoder: any Decoder) throws {
        let c = try ListeningIdentityWire.fields(decoder, keys: ["principal", "serverMachineID", "libraryID", "recordingKey"])
        try self.init(principal: c.decode(PlexListeningPrincipal.self, forKey: .init("principal")),
                      serverMachineID: c.decode(String.self, forKey: .init("serverMachineID")),
                      libraryID: c.decode(String.self, forKey: .init("libraryID")),
                      recordingKey: c.decode(String.self, forKey: .init("recordingKey")))
    }
    public func encode(to encoder: any Encoder) throws {
        var c = try ListeningIdentityWire.container(encoder)
        try c.encode(principal, forKey: .init("principal")); try c.encode(serverMachineID, forKey: .init("serverMachineID"))
        try c.encode(libraryID, forKey: .init("libraryID")); try c.encode(recordingKey, forKey: .init("recordingKey"))
    }
}

/// Logical recording identity, independent of occurrences and physical retained assets.
public enum ListeningRecordingID: Codable, Hashable, Sendable {
    case device(LocalMusicID)
    case plex(PlexListeningRecording)

    public init(from decoder: any Decoder) throws {
        let c = try ListeningIdentityWire.fields(decoder, keys: ["kind", "recording"])
        switch try c.decode(String.self, forKey: .init("kind")) {
        case "device":
            let d = try c.superDecoder(forKey: .init("recording"))
            let local = try ListeningIdentityWire.fields(d, keys: ["libraryID", "recordingID"])
            self = .device(.init(libraryID: .init(rawValue: try local.decode(UUID.self, forKey: .init("libraryID"))),
                                 rawValue: try local.decode(UUID.self, forKey: .init("recordingID"))))
        case "plex": self = .plex(try c.decode(PlexListeningRecording.self, forKey: .init("recording")))
        default: throw ListeningSourceIdentityError.invalidRepresentation
        }
    }
    public func encode(to encoder: any Encoder) throws {
        var c = try ListeningIdentityWire.container(encoder)
        switch self {
        case .device(let id):
            try c.encode("device", forKey: .init("kind"))
            var local = try ListeningIdentityWire.container(c.superEncoder(forKey: .init("recording")))
            try local.encode(id.libraryID.rawValue, forKey: .init("libraryID"))
            try local.encode(id.rawValue, forKey: .init("recordingID"))
        case .plex(let id): try c.encode("plex", forKey: .init("kind")); try c.encode(id, forKey: .init("recording"))
        }
    }
}

/// Declared identity of the entire original. Construction checks syntax only and performs no hashing.
/// A trusted Store/provider must verify actual complete bytes before issuing or adopting this value.
public struct VerifiedOriginalContentID: Codable, Hashable, Sendable {
    public let sha256: String
    public let bytes: Int64
    public init(sha256: String, bytes: Int64) throws {
        guard LocalMusicRecord.isSHA256(sha256), bytes > 0 else { throw ListeningSourceIdentityError.invalidContent }
        self.sha256 = sha256; self.bytes = bytes
    }
    public init(from decoder: any Decoder) throws {
        let c = try ListeningIdentityWire.fields(decoder, keys: ["sha256", "bytes"])
        try self.init(sha256: c.decode(String.self, forKey: .init("sha256")), bytes: c.decode(Int64.self, forKey: .init("bytes")))
    }
    public func encode(to encoder: any Encoder) throws {
        var c = try ListeningIdentityWire.container(encoder)
        try c.encode(sha256, forKey: .init("sha256")); try c.encode(bytes, forKey: .init("bytes"))
    }
}

/// Declared encoder/profile/version identity, not evidence that encoding has executed or preserved fidelity.
public struct ListeningEncodingReference: Codable, Hashable, Sendable {
    public let encoderID: String
    public let profileID: String
    public let versionID: String
    public init(encoderID: String, profileID: String, versionID: String) throws {
        try [encoderID, profileID, versionID].forEach(ListeningIdentityWire.identifier)
        self.encoderID = encoderID; self.profileID = profileID; self.versionID = versionID
    }
    public init(from decoder: any Decoder) throws {
        let c = try ListeningIdentityWire.fields(decoder, keys: ["encoderID", "profileID", "versionID"])
        try self.init(encoderID: c.decode(String.self, forKey: .init("encoderID")),
                      profileID: c.decode(String.self, forKey: .init("profileID")),
                      versionID: c.decode(String.self, forKey: .init("versionID")))
    }
    public func encode(to encoder: any Encoder) throws {
        var c = try ListeningIdentityWire.container(encoder)
        try c.encode(encoderID, forKey: .init("encoderID")); try c.encode(profileID, forKey: .init("profileID"))
        try c.encode(versionID, forKey: .init("versionID"))
    }
}

/// Future provider-issued strong version declaration scoped to one origin/part/person/rendition.
/// Construction validates structure only. This is never a global digest or cross-server byte proof.
public struct ListeningOriginVersionWitness: Codable, Hashable, Sendable {
    public let recording: PlexListeningRecording
    public let originID: UUID
    public let partID: String
    public let versionID: String
    public let encoding: ListeningEncodingReference?
    public init(recording: PlexListeningRecording, originID: UUID, partID: String,
                versionID: String, encoding: ListeningEncodingReference? = nil) throws {
        try ListeningIdentityWire.identifier(partID); try ListeningIdentityWire.identifier(versionID)
        self.recording = recording; self.originID = originID; self.partID = partID
        self.versionID = versionID; self.encoding = encoding
    }
    public init(from decoder: any Decoder) throws {
        let base = try ListeningIdentityWire.fields(decoder, required: ["kind", "recording", "originID", "partID", "versionID"], optional: ["encoding"])
        let kind = try base.decode(String.self, forKey: .init("kind"))
        let encoding: ListeningEncodingReference?
        switch kind {
        case "original": guard !base.contains(.init("encoding")) else { throw ListeningSourceIdentityError.invalidRepresentation }; encoding = nil
        case "encoded": encoding = try base.decode(ListeningEncodingReference.self, forKey: .init("encoding"))
        default: throw ListeningSourceIdentityError.invalidRepresentation
        }
        try self.init(recording: base.decode(PlexListeningRecording.self, forKey: .init("recording")),
                      originID: base.decode(UUID.self, forKey: .init("originID")), partID: base.decode(String.self, forKey: .init("partID")),
                      versionID: base.decode(String.self, forKey: .init("versionID")), encoding: encoding)
    }
    public func encode(to encoder: any Encoder) throws {
        var c = try ListeningIdentityWire.container(encoder)
        try c.encode(encoding == nil ? "original" : "encoded", forKey: .init("kind"))
        try c.encode(recording, forKey: .init("recording")); try c.encode(originID, forKey: .init("originID"))
        try c.encode(partID, forKey: .init("partID")); try c.encode(versionID, forKey: .init("versionID"))
        if let encoding { try c.encode(encoding, forKey: .init("encoding")) }
    }
}

/// Explicit declared evidence. Neither construction nor decoding verifies bytes, server state or permission.
public enum ListeningRepresentationEvidence: Codable, Hashable, Sendable {
    case unknown
    case originalContent(VerifiedOriginalContentID)
    case originScopedStrongVersion(ListeningOriginVersionWitness)
    public init(from decoder: any Decoder) throws {
        let c = try ListeningIdentityWire.fields(decoder, required: ["kind"], optional: ["content", "witness"])
        switch try c.decode(String.self, forKey: .init("kind")) {
        case "unknown": guard c.allKeys.count == 2 else { throw ListeningSourceIdentityError.invalidRepresentation }; self = .unknown
        case "originalContent":
            guard !c.contains(.init("witness")) else { throw ListeningSourceIdentityError.invalidRepresentation }
            self = .originalContent(try c.decode(VerifiedOriginalContentID.self, forKey: .init("content")))
        case "originScopedStrongVersion":
            guard !c.contains(.init("content")) else { throw ListeningSourceIdentityError.invalidRepresentation }
            self = .originScopedStrongVersion(try c.decode(ListeningOriginVersionWitness.self, forKey: .init("witness")))
        default: throw ListeningSourceIdentityError.invalidRepresentation
        }
    }
    public func encode(to encoder: any Encoder) throws {
        var c = try ListeningIdentityWire.container(encoder)
        switch self {
        case .unknown: try c.encode("unknown", forKey: .init("kind"))
        case .originalContent(let content): try c.encode("originalContent", forKey: .init("kind")); try c.encode(content, forKey: .init("content"))
        case .originScopedStrongVersion(let witness):
            try c.encode("originScopedStrongVersion", forKey: .init("kind")); try c.encode(witness, forKey: .init("witness"))
        }
    }
}

/// Selected representation independent of its logical recording. Only explicit original-byte proof can
/// describe Original compatibility; a transcoded selection always keeps its encoder/profile/version.
public struct ListeningRepresentationReference: Codable, Hashable, Sendable {
    public enum Kind: String, Codable, Hashable, Sendable { case deviceOriginal, plexOriginal, plexEncoded }
    public let kind: Kind
    public let partID: String?
    public let encoding: ListeningEncodingReference?
    public let evidence: ListeningRepresentationEvidence

    public static func deviceOriginal(evidence: ListeningRepresentationEvidence) throws -> Self {
        try .init(kind: .deviceOriginal, partID: nil, encoding: nil, evidence: evidence)
    }
    public static func plexOriginal(partID: String, evidence: ListeningRepresentationEvidence) throws -> Self {
        try .init(kind: .plexOriginal, partID: partID, encoding: nil, evidence: evidence)
    }
    public static func plexEncoded(partID: String, encoding: ListeningEncodingReference,
                                   evidence: ListeningRepresentationEvidence) throws -> Self {
        try .init(kind: .plexEncoded, partID: partID, encoding: encoding, evidence: evidence)
    }
    private init(kind: Kind, partID: String?, encoding: ListeningEncodingReference?, evidence: ListeningRepresentationEvidence) throws {
        if let partID { try ListeningIdentityWire.identifier(partID) }
        switch evidence {
        case .unknown: break
        case .originalContent: guard kind != .plexEncoded else { throw ListeningSourceIdentityError.invalidRepresentation }
        case .originScopedStrongVersion(let witness):
            guard kind != .deviceOriginal, partID == witness.partID, encoding == witness.encoding else {
                throw ListeningSourceIdentityError.invalidRepresentation
            }
        }
        self.kind = kind; self.partID = partID; self.encoding = encoding; self.evidence = evidence
    }
    public init(from decoder: any Decoder) throws {
        let c = try ListeningIdentityWire.fields(decoder, required: ["kind", "evidence"], optional: ["partID", "encoding"])
        switch try c.decode(Kind.self, forKey: .init("kind")) {
        case .deviceOriginal:
            guard !c.contains(.init("partID")), !c.contains(.init("encoding")) else { throw ListeningSourceIdentityError.invalidRepresentation }
            self = try .deviceOriginal(evidence: c.decode(ListeningRepresentationEvidence.self, forKey: .init("evidence")))
        case .plexOriginal:
            guard !c.contains(.init("encoding")) else { throw ListeningSourceIdentityError.invalidRepresentation }
            self = try .plexOriginal(partID: c.decode(String.self, forKey: .init("partID")), evidence: c.decode(ListeningRepresentationEvidence.self, forKey: .init("evidence")))
        case .plexEncoded:
            self = try .plexEncoded(partID: c.decode(String.self, forKey: .init("partID")),
                                   encoding: c.decode(ListeningEncodingReference.self, forKey: .init("encoding")),
                                   evidence: c.decode(ListeningRepresentationEvidence.self, forKey: .init("evidence")))
        }
    }
    public func encode(to encoder: any Encoder) throws {
        var c = try ListeningIdentityWire.container(encoder)
        try c.encode(kind, forKey: .init("kind")); try c.encode(evidence, forKey: .init("evidence"))
        if let partID { try c.encode(partID, forKey: .init("partID")) }
        if let encoding { try c.encode(encoding, forKey: .init("encoding")) }
    }
}

/// Token/path/metadata-free declared source. Values never authorize access or execute media verification.
public struct ListeningRecordingReference: Codable, Hashable, Sendable {
    public static let maximumEncodedBytes = 16_384
    public let recordingID: ListeningRecordingID
    public let representation: ListeningRepresentationReference
    public init(recordingID: ListeningRecordingID, representation: ListeningRepresentationReference) throws {
        switch recordingID {
        case .device: guard representation.kind == .deviceOriginal else { throw ListeningSourceIdentityError.invalidRepresentation }
        case .plex(let id):
            guard representation.kind != .deviceOriginal else { throw ListeningSourceIdentityError.invalidRepresentation }
            if case .originScopedStrongVersion(let witness) = representation.evidence {
                guard witness.recording == id else { throw ListeningSourceIdentityError.invalidRepresentation }
            }
        }
        self.recordingID = recordingID; self.representation = representation
    }

    /// Declared evidence availability only. A Store/provider must still verify it and current permission.
    public var hasDeclaredExactRepresentationEvidence: Bool { representation.evidence != .unknown }

    /// Candidate byte-identity comparison, not logical identity, physical adoption or authorization.
    public func declaresSameOriginalBytes(as other: Self) -> Bool {
        guard representation.kind != .plexEncoded, other.representation.kind != .plexEncoded,
              case .originalContent(let a) = representation.evidence,
              case .originalContent(let b) = other.representation.evidence else { return false }
        return a == b
    }

    /// Only the same declared origin/person/recording/part/rendition/version can match this witness.
    /// It cannot establish cross-server or original-byte equivalence.
    public func declaresSameOriginVersion(as other: Self) -> Bool {
        guard recordingID == other.recordingID, representation.kind == other.representation.kind,
              case .originScopedStrongVersion(let a) = representation.evidence,
              case .originScopedStrongVersion(let b) = other.representation.evidence else { return false }
        return a == b
    }

    /// Bound the complete JSON frame before decoding. Standard Codable also validates structure,
    /// but a caller handling untrusted input must impose a byte/frame bound before JSONDecoder.
    public static func decodeValidatedJSON(_ data: Data) throws -> Self {
        guard !data.isEmpty, data.count <= maximumEncodedBytes else { throw ListeningSourceIdentityError.invalidEnvelope }
        return try JSONDecoder().decode(Self.self, from: data)
    }
    public init(from decoder: any Decoder) throws {
        let c = try ListeningIdentityWire.fields(decoder, keys: ["recordingID", "representation"])
        try self.init(recordingID: c.decode(ListeningRecordingID.self, forKey: .init("recordingID")),
                      representation: c.decode(ListeningRepresentationReference.self, forKey: .init("representation")))
    }
    public func encode(to encoder: any Encoder) throws {
        var c = try ListeningIdentityWire.container(encoder)
        try c.encode(recordingID, forKey: .init("recordingID")); try c.encode(representation, forKey: .init("representation"))
    }
}

/// Explicit caller-chosen receiver mapping. No search, prefix inference or automatic Keep Both choice.
/// Construction checks declared Original compatibility only; actual receiver registry/bytes/permission
/// must be admitted by the existing Store/provider before this mapping is used for playback or reuse.
public struct ListeningRecordingMapping: Codable, Hashable, Sendable {
    public static let maximumEncodedBytes = 32_768
    public let donor: ListeningRecordingReference
    public let receiver: ListeningRecordingReference
    public let receiverRecordingID: LocalMusicID
    public init(donor: ListeningRecordingReference, receiver: ListeningRecordingReference) throws {
        guard case .device(let id) = receiver.recordingID, donor.declaresSameOriginalBytes(as: receiver) else {
            throw ListeningSourceIdentityError.incompatibleMapping
        }
        self.donor = donor; self.receiver = receiver; self.receiverRecordingID = id
    }
    public static func decodeValidatedJSON(_ data: Data) throws -> Self {
        guard !data.isEmpty, data.count <= maximumEncodedBytes else { throw ListeningSourceIdentityError.invalidEnvelope }
        return try JSONDecoder().decode(Self.self, from: data)
    }
    public init(from decoder: any Decoder) throws {
        let c = try ListeningIdentityWire.fields(decoder, keys: ["donor", "receiver"])
        try self.init(donor: c.decode(ListeningRecordingReference.self, forKey: .init("donor")),
                      receiver: c.decode(ListeningRecordingReference.self, forKey: .init("receiver")))
    }
    public func encode(to encoder: any Encoder) throws {
        var c = try ListeningIdentityWire.container(encoder)
        try c.encode(donor, forKey: .init("donor")); try c.encode(receiver, forKey: .init("receiver"))
    }
}

private struct ListeningIdentityKey: CodingKey, Hashable {
    let stringValue: String
    var intValue: Int? { nil }
    init(_ value: String) { stringValue = value }
    init?(stringValue: String) { self.init(stringValue) }
    init?(intValue: Int) { return nil }
}
private enum ListeningIdentityWire {
    static func identifier(_ value: String) throws {
        guard !value.isEmpty, value.utf8.count <= 256, value != ".", value != "..",
              value.utf8.allSatisfy({ (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || [45, 46, 95].contains($0) }) else {
            throw ListeningSourceIdentityError.invalidIdentifier
        }
    }
    static func fields(_ decoder: any Decoder, keys: Set<String>) throws -> KeyedDecodingContainer<ListeningIdentityKey> {
        try fields(decoder, required: keys, optional: [])
    }
    static func fields(_ decoder: any Decoder, required: Set<String>, optional: Set<String>) throws -> KeyedDecodingContainer<ListeningIdentityKey> {
        let c = try decoder.container(keyedBy: ListeningIdentityKey.self)
        let actual = Set(c.allKeys.map(\.stringValue)), mandatory = required.union(["schema"])
        guard mandatory.isSubset(of: actual), actual.isSubset(of: mandatory.union(optional)) else { throw ListeningSourceIdentityError.invalidRepresentation }
        guard try c.decode(Int.self, forKey: .init("schema")) == 1 else { throw ListeningSourceIdentityError.unsupportedSchema }
        return c
    }
    static func container(_ encoder: any Encoder) throws -> KeyedEncodingContainer<ListeningIdentityKey> {
        var c = encoder.container(keyedBy: ListeningIdentityKey.self)
        try c.encode(1, forKey: .init("schema")); return c
    }
}
