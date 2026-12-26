import Foundation
import Testing
@testable import RevAMPedDomain

struct ListeningSourceIdentityTests {
    private let hash = String(repeating: "a", count: 64)

    private func content(bytes: Int64 = 128, hash: String? = nil) throws -> VerifiedOriginalContentID {
        try .init(sha256: hash ?? self.hash, bytes: bytes)
    }
    private func plex(account: String = "account", person: String = "person", server: String = "server",
                      library: String = "library", key: String = "recording") throws -> PlexListeningRecording {
        try .init(principal: .init(bootstrapAccountID: account, personID: person),
                  serverMachineID: server, libraryID: library, recordingKey: key)
    }
    private func device(_ id: LocalMusicID? = nil, evidence: ListeningRepresentationEvidence? = nil) throws -> ListeningRecordingReference {
        try .init(recordingID: .device(id ?? .init(libraryID: .init(rawValue: UUID()), rawValue: UUID())),
                  representation: .deviceOriginal(evidence: evidence ?? .originalContent(content())))
    }
    private func original(_ id: PlexListeningRecording? = nil, part: String = "part",
                          evidence: ListeningRepresentationEvidence? = nil) throws -> ListeningRecordingReference {
        try .init(recordingID: .plex(id ?? plex()),
                  representation: .plexOriginal(partID: part, evidence: evidence ?? .originalContent(content())))
    }
    private func encoding(profile: String = "aac-256", version: String = "v1") throws -> ListeningEncodingReference {
        try .init(encoderID: "encoder", profileID: profile, versionID: version)
    }
    private func witnessed(_ id: PlexListeningRecording? = nil, origin: UUID, part: String = "part",
                           version: String = "entity-v1", encoding: ListeningEncodingReference? = nil) throws -> ListeningRecordingReference {
        let recording = try id ?? plex()
        let witness = try ListeningOriginVersionWitness(recording: recording, originID: origin,
            partID: part, versionID: version, encoding: encoding)
        let evidence = ListeningRepresentationEvidence.originScopedStrongVersion(witness)
        let representation: ListeningRepresentationReference
        if let encoding { representation = try .plexEncoded(partID: part, encoding: encoding, evidence: evidence) }
        else { representation = try .plexOriginal(partID: part, evidence: evidence) }
        return try .init(recordingID: .plex(recording), representation: representation)
    }

    /// Mutates the actual wire value, rather than reproducing a validation predicate in the test.
    private func changed<T: Encodable>(_ value: T, at path: [String], to replacement: Any?) throws -> Data {
        var object = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(value)) as? [String: Any])
        func replace(_ object: inout [String: Any], path: ArraySlice<String>) throws {
            let key = try #require(path.first)
            if path.count == 1 { object[key] = replacement; return }
            var child = try #require(object[key] as? [String: Any])
            try replace(&child, path: path.dropFirst())
            object[key] = child
        }
        try replace(&object, path: path[...])
        return try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
    }

    @Test func roundTripsKeepLogicalRecordingAndOriginalContentDistinct() throws {
        let first = try device(), keepBoth = try device()
        #expect(first.recordingID != keepBoth.recordingID)
        #expect(first.declaresSameOriginalBytes(as: keepBoth))
        #expect(Set([first, keepBoth]).count == 2)
        for value in [first, keepBoth, try original(), try original(part: "another-part"), try device(evidence: .unknown)] {
            #expect(try ListeningRecordingReference.decodeValidatedJSON(JSONEncoder().encode(value)) == value)
        }
        let fullID = LocalMusicID(libraryID: .init(rawValue: UUID()), rawValue: UUID())
        let otherLibrary = LocalMusicID(libraryID: .init(rawValue: UUID()), rawValue: fullID.rawValue)
        #expect(try device(fullID).recordingID != device(otherLibrary).recordingID)
    }

    @Test func profileBootstrapServerLibraryAndKeyAreIndependentProvenance() throws {
        let baseline = try original(), origin = UUID()
        let witness = try witnessed(origin: origin)
        let variants = try [plex(account: "another-account"), plex(person: "another-person"),
                            plex(server: "another-server"), plex(library: "another-library"), plex(key: "another-recording")]
        for id in variants {
            let variant = try original(id)
            #expect(variant.recordingID != baseline.recordingID)
            // Equal declared complete bytes do not merge logical identities or permissions.
            #expect(variant.declaresSameOriginalBytes(as: baseline))
            #expect(try !witness.declaresSameOriginVersion(as: witnessed(id, origin: origin)))
        }
    }

    @Test func unknownCanDescribeCurationButCannotClaimExactContinuityOrMapping() throws {
        let unknown = try device(evidence: .unknown), known = try device()
        #expect(!unknown.hasDeclaredExactRepresentationEvidence)
        #expect(!unknown.declaresSameOriginalBytes(as: unknown))
        #expect(!unknown.declaresSameOriginalBytes(as: known))
        #expect(!unknown.declaresSameOriginVersion(as: unknown))
        #expect(throws: ListeningSourceIdentityError.incompatibleMapping) {
            try ListeningRecordingMapping(donor: unknown, receiver: known)
        }
        #expect(throws: ListeningSourceIdentityError.incompatibleMapping) {
            try ListeningRecordingMapping(donor: known, receiver: unknown)
        }
    }

    @Test func canonicalFullHashAndPositiveIntegerBytesAreRequired() throws {
        for invalid in ["", String(repeating: "a", count: 63), String(repeating: "a", count: 65),
                        String(repeating: "A", count: 64), String(repeating: "g", count: 64), "sha256:" + hash] {
            #expect(throws: ListeningSourceIdentityError.invalidContent) { try content(hash: invalid) }
        }
        for bytes: Int64 in [0, -1, .min] {
            #expect(throws: ListeningSourceIdentityError.invalidContent) { try content(bytes: bytes) }
        }
        #expect(try content(bytes: .max).bytes == .max)
        for scalar in ["0", "-1", "128.5", "9223372036854775808", "null", "\"128\""] {
            let data = Data("{\"schema\":1,\"sha256\":\"\(hash)\",\"bytes\":\(scalar)}".utf8)
            #expect(throws: (any Error).self) { try JSONDecoder().decode(VerifiedOriginalContentID.self, from: data) }
        }
    }

    @Test func explicitReceiverMappingPreservesDonorAndEachChosenKeepBothIdentity() throws {
        let donor = try original(), first = try device(), second = try device()
        let firstMapping = try ListeningRecordingMapping(donor: donor, receiver: first)
        let secondMapping = try ListeningRecordingMapping(donor: donor, receiver: second)
        #expect(firstMapping.donor == donor && secondMapping.donor == donor)
        #expect(firstMapping.receiverRecordingID != secondMapping.receiverRecordingID)
        #expect(firstMapping != secondMapping)
        #expect(firstMapping.receiver.recordingID == .device(firstMapping.receiverRecordingID))
        #expect(try ListeningRecordingMapping.decodeValidatedJSON(JSONEncoder().encode(firstMapping)) == firstMapping)
        #expect(throws: ListeningSourceIdentityError.incompatibleMapping) {
            try ListeningRecordingMapping(donor: first, receiver: donor)
        }
    }

    @Test func differentBytesRemasterOrMissingProofNeverAdoptsAnOriginal() throws {
        let donor = try original()
        for receiver in [try device(evidence: .originalContent(content(bytes: 129))),
                         try device(evidence: .originalContent(content(hash: String(repeating: "b", count: 64)))),
                         try device(evidence: .unknown)] {
            #expect(!donor.declaresSameOriginalBytes(as: receiver))
            #expect(throws: ListeningSourceIdentityError.incompatibleMapping) {
                try ListeningRecordingMapping(donor: donor, receiver: receiver)
            }
        }
    }

    @Test func originWitnessCannotBecomeCrossServerOrDeviceByteProof() throws {
        let origin = UUID(), donor = try witnessed(origin: origin), receiver = try device()
        #expect(donor.hasDeclaredExactRepresentationEvidence)
        #expect(try donor.declaresSameOriginVersion(as: witnessed(origin: origin)))
        #expect(!donor.declaresSameOriginalBytes(as: donor))
        #expect(!donor.declaresSameOriginalBytes(as: receiver))
        #expect(throws: ListeningSourceIdentityError.incompatibleMapping) {
            try ListeningRecordingMapping(donor: donor, receiver: receiver)
        }
        for variant in [try witnessed(origin: UUID()), try witnessed(origin: origin, part: "other-part"),
                        try witnessed(origin: origin, version: "entity-v2"), try witnessed(plex(server: "other"), origin: origin)] {
            #expect(!donor.declaresSameOriginVersion(as: variant))
        }
    }

    @Test func encodedRenditionNeverSatisfiesOriginalAndRequiresExactEncoderProfileVersion() throws {
        let origin = UUID(), rendition = try encoding()
        let encoded = try witnessed(origin: origin, encoding: rendition)
        #expect(try ListeningRecordingReference.decodeValidatedJSON(JSONEncoder().encode(encoded)) == encoded)
        #expect(try encoded.declaresSameOriginVersion(as: witnessed(origin: origin, encoding: rendition)))
        for variant in [try witnessed(origin: origin), try witnessed(origin: origin, encoding: encoding(profile: "aac-128")),
                        try witnessed(origin: origin, encoding: encoding(version: "v2")),
                        try witnessed(origin: origin, encoding: .init(encoderID: "other-encoder", profileID: "aac-256", versionID: "v1"))] {
            #expect(!encoded.declaresSameOriginVersion(as: variant))
        }
        #expect(try !encoded.declaresSameOriginalBytes(as: device()))
        #expect(throws: ListeningSourceIdentityError.invalidRepresentation) {
            try ListeningRepresentationReference.plexEncoded(partID: "part", encoding: rendition, evidence: .originalContent(content()))
        }
    }

    @Test func selectedPartLogicalSourceAndRenditionMustMatchTheirWitness() throws {
        let recording = try plex()
        let witness = try ListeningOriginVersionWitness(recording: recording, originID: UUID(), partID: "part", versionID: "v1")
        let evidence = ListeningRepresentationEvidence.originScopedStrongVersion(witness)
        #expect(throws: ListeningSourceIdentityError.invalidRepresentation) { try ListeningRepresentationReference.deviceOriginal(evidence: evidence) }
        #expect(throws: ListeningSourceIdentityError.invalidRepresentation) {
            try ListeningRepresentationReference.plexOriginal(partID: "other", evidence: evidence)
        }
        #expect(throws: ListeningSourceIdentityError.invalidRepresentation) {
            try ListeningRepresentationReference.plexEncoded(partID: "part", encoding: encoding(), evidence: evidence)
        }
        #expect(throws: ListeningSourceIdentityError.invalidRepresentation) {
            try ListeningRecordingReference(recordingID: .plex(plex(person: "other")),
                                            representation: .plexOriginal(partID: "part", evidence: evidence))
        }
        #expect(throws: ListeningSourceIdentityError.invalidRepresentation) {
            try ListeningRecordingReference(recordingID: .plex(recording), representation: .deviceOriginal(evidence: .unknown))
        }
        #expect(throws: ListeningSourceIdentityError.invalidRepresentation) {
            try ListeningRecordingReference(recordingID: device().recordingID, representation: .plexOriginal(partID: "part", evidence: .unknown))
        }
    }

    @Test func identifiersRejectPathsURLsControlsAndExcessLengthWithoutChangingLegacyConstructors() throws {
        for invalid in ["", ".", "..", " person", "person\n", "person\u{0}", "café", "a/b", "a\\b", "https://host", "part?token=x", String(repeating: "a", count: 257)] {
            #expect(throws: ListeningSourceIdentityError.invalidIdentifier) { try PlexListeningPrincipal(bootstrapAccountID: invalid, personID: "person") }
            #expect(throws: ListeningSourceIdentityError.invalidIdentifier) { try plex(key: invalid) }
            #expect(throws: ListeningSourceIdentityError.invalidIdentifier) { try ListeningRepresentationReference.plexOriginal(partID: invalid, evidence: .unknown) }
            #expect(throws: ListeningSourceIdentityError.invalidIdentifier) { try ListeningEncodingReference(encoderID: "encoder", profileID: invalid, versionID: "v1") }
        }
        #expect(try PlexListeningPrincipal(bootstrapAccountID: String(repeating: "a", count: 256), personID: "UUID-like_123.4").bootstrapAccountID.count == 256)
        // The additive wire policy does not retroactively restrict existing legacy MediaID construction.
        let legacy = MediaID(account: "legacy/account", server: "https://legacy", library: "library", key: "key/path")
        #expect(legacy.account == "legacy/account" && legacy.key == "key/path")
    }

    @Test func missingNullUnknownAndContradictoryProofNeverDecodeAsVerified() throws {
        let value = try original()
        for replacement: Any? in [nil, NSNull(), ["schema": 1, "kind": "future-proof"],
                                  ["schema": 1, "kind": "originalContent", "content": NSNull()],
                                  ["schema": 1, "kind": "unknown", "content": NSNull()]] {
            let data = try changed(value, at: ["representation", "evidence"], to: replacement)
            #expect(throws: (any Error).self) { try ListeningRecordingReference.decodeValidatedJSON(data) }
        }
        for replacement: Any? in [nil, NSNull(), "Original", "plexEncoded"] {
            let data = try changed(value, at: ["representation", "kind"], to: replacement)
            #expect(throws: (any Error).self) { try ListeningRecordingReference.decodeValidatedJSON(data) }
        }
    }

    @Test func everyNestedSchemaIsRequiredAndStrictlyVersioned() throws {
        let value = try witnessed(origin: UUID(), encoding: encoding())
        let paths = [[], ["recordingID"], ["recordingID", "recording"], ["recordingID", "recording", "principal"],
                     ["representation"], ["representation", "encoding"], ["representation", "evidence"],
                     ["representation", "evidence", "witness"], ["representation", "evidence", "witness", "recording"],
                     ["representation", "evidence", "witness", "recording", "principal"], ["representation", "evidence", "witness", "encoding"]]
        for path in paths {
            for invalid: Any? in [nil, NSNull(), 0, 2, "1"] {
                let data = try changed(value, at: path + ["schema"], to: invalid)
                #expect(throws: (any Error).self) { try ListeningRecordingReference.decodeValidatedJSON(data) }
            }
        }
        for value in [try device(), try original()] {
            let path = value.representation.kind == .deviceOriginal ? ["recordingID", "recording", "schema"] : ["representation", "evidence", "content", "schema"]
            #expect(throws: (any Error).self) { try ListeningRecordingReference.decodeValidatedJSON(changed(value, at: path, to: NSNull())) }
        }
    }

    @Test func extraMetadataCredentialsAndNullableForbiddenFieldsAreRejected() throws {
        let value = try original()
        for key in ["token", "pin", "url", "path", "title", "artwork", "occurrenceID", "assetID"] {
            #expect(throws: (any Error).self) {
                try ListeningRecordingReference.decodeValidatedJSON(changed(value, at: [key], to: "fixture"))
            }
        }
        for (value, path) in [(try device(), ["representation", "partID"]),
                              (try device(), ["representation", "encoding"]),
                              (try original(), ["representation", "encoding"]),
                              (try witnessed(origin: UUID()), ["representation", "evidence", "witness", "encoding"])] {
            #expect(throws: (any Error).self) { try ListeningRecordingReference.decodeValidatedJSON(changed(value, at: path, to: NSNull())) }
        }
        let unknown = try device(evidence: .unknown)
        #expect(throws: (any Error).self) { try ListeningRecordingReference.decodeValidatedJSON(changed(unknown, at: ["representation", "evidence", "witness"], to: NSNull())) }
    }

    @Test func hostileWireCannotBypassRepresentationOrMappingSemantics() throws {
        let encoded = try witnessed(origin: UUID(), encoding: encoding())
        for path in [["representation", "encoding"], ["representation", "partID"], ["representation", "evidence", "witness", "encoding"]] {
            for invalid: Any? in [nil, NSNull()] {
                #expect(throws: (any Error).self) { try ListeningRecordingReference.decodeValidatedJSON(changed(encoded, at: path, to: invalid)) }
            }
        }
        #expect(throws: (any Error).self) { try ListeningRecordingReference.decodeValidatedJSON(changed(encoded, at: ["representation", "evidence", "witness", "recording", "principal", "personID"], to: "other")) }
        let mapping = try ListeningRecordingMapping(donor: original(), receiver: device())
        for path in [["receiver", "representation", "evidence", "content", "sha256"], ["donor", "representation", "evidence", "content", "sha256"]] {
            #expect(throws: ListeningSourceIdentityError.incompatibleMapping) {
                try ListeningRecordingMapping.decodeValidatedJSON(changed(mapping, at: path, to: String(repeating: "b", count: 64)))
            }
        }
        #expect(throws: (any Error).self) { try ListeningRecordingReference.decodeValidatedJSON(changed(device(), at: ["recordingID", "recording", "libraryID"], to: "not-a-uuid")) }
    }

    @Test func completeFramesHaveAnEnforcedByteBoundBeforeDecoding() throws {
        let value = try original(), mapping = try ListeningRecordingMapping(donor: value, receiver: device())
        var referenceData = try JSONEncoder().encode(value)
        referenceData.append(Data(repeating: 32, count: ListeningRecordingReference.maximumEncodedBytes - referenceData.count))
        #expect(try ListeningRecordingReference.decodeValidatedJSON(referenceData) == value)
        referenceData.append(32)
        #expect(throws: ListeningSourceIdentityError.invalidEnvelope) { try ListeningRecordingReference.decodeValidatedJSON(referenceData) }
        var mappingData = try JSONEncoder().encode(mapping)
        mappingData.append(Data(repeating: 32, count: ListeningRecordingMapping.maximumEncodedBytes - mappingData.count))
        #expect(try ListeningRecordingMapping.decodeValidatedJSON(mappingData) == mapping)
        mappingData.append(32)
        #expect(throws: ListeningSourceIdentityError.invalidEnvelope) { try ListeningRecordingMapping.decodeValidatedJSON(mappingData) }
        #expect(throws: ListeningSourceIdentityError.invalidEnvelope) { try ListeningRecordingReference.decodeValidatedJSON(Data()) }
        #expect(throws: ListeningSourceIdentityError.invalidEnvelope) { try ListeningRecordingMapping.decodeValidatedJSON(Data()) }
        #expect(throws: (any Error).self) { try ListeningRecordingReference.decodeValidatedJSON(Data("{".utf8)) }
    }

    @Test func valueConstructionIsOnlyADeclarationAndWireHasNoAssetOrOccurrenceAuthority() throws {
        // Fictional canonical bytes identity is structurally accepted. No file, server or hash is inspected.
        let declared = try original(evidence: .originalContent(content(hash: String(repeating: "f", count: 64))))
        #expect(declared.hasDeclaredExactRepresentationEvidence)
        let data = try JSONEncoder().encode(declared)
        let object = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(Set(object.keys) == ["schema", "recordingID", "representation"])
        #expect(!String(decoding: data, as: UTF8.self).contains("mediaID"))
        #expect(try ListeningRecordingReference.decodeValidatedJSON(data) == declared)
        // Issuing/adopting this declaration must still verify complete retained bytes and current permission.
    }
}
