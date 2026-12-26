import Foundation
import Testing
@testable import RevAMPedDomain

@Suite("Playlist metadata acknowledgement identity")
struct PlaylistAcknowledgementModelTests {
    let scope = PlaylistMutationScope(account: "person", server: "server", target: .playlist("17"))
    let fingerprint = String(repeating: "a", count: 64)
    func track() -> Track {
        .init(id: .init(account: "person", server: "server", library: "7", key: "1"), title: "Track", artist: "Fixture", album: "Album")
    }
    func request(_ command: PlaylistMutationRequest.Command, fingerprint: String? = nil) -> PlaylistMutationRequest {
        .init(scope: scope, operationID: UUID(), attemptID: UUID(), command: command, preDispatchFingerprint: fingerprint)
    }
    func removing(_ key: String, from data: Data) throws -> Data {
        var object = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        object.removeValue(forKey: key)
        return try JSONSerialization.data(withJSONObject: object)
    }

    @Test func legacyOptionalFieldsDecodeWithoutInventingAcknowledgementOrBaseline() throws {
        let encoder = JSONEncoder(), decoder = JSONDecoder()
        let value = request(.append(localID: UUID(), track: track()))
        let oldRequest = try removing("preDispatchFingerprint", from: encoder.encode(value))
        #expect(try decoder.decode(PlaylistMutationRequest.self, from: oldRequest).preDispatchFingerprint == nil)
        let receipt = try removing("acknowledgement", from: encoder.encode(PlaylistMutationReceipt()))
        #expect(try decoder.decode(PlaylistMutationReceipt.self, from: receipt).acknowledgement == nil)
        let attempt = PlaylistMutationAttempt(id: value.attemptID, step: 0, request: value)
        let oldAttempt = try removing("preDispatchSnapshot", from: encoder.encode(attempt))
        #expect(try decoder.decode(PlaylistMutationAttempt.self, from: oldAttempt).preDispatchSnapshot == nil)
        var malformed = try #require(JSONSerialization.jsonObject(with: oldRequest) as? [String: Any])
        malformed["preDispatchFingerprint"] = 42
        #expect(throws: DecodingError.self) {
            try decoder.decode(PlaylistMutationRequest.self, from: JSONSerialization.data(withJSONObject: malformed))
        }
    }

    @Test func acknowledgementCannotAuthorizeAnotherTargetCommandOrMalformedBaseline() throws {
        let append = request(.append(localID: UUID(), track: track()), fingerprint: fingerprint)
        let good = PlaylistMutationReceipt(acknowledgement: .append(playlistKey: "17", leafCount: 2, baselineFingerprint: fingerprint))
        try good.validateAcknowledgement(for: append)
        for receipt in [
            PlaylistMutationReceipt(acknowledgement: .append(playlistKey: "18", leafCount: 2, baselineFingerprint: fingerprint)),
            .init(acknowledgement: .append(playlistKey: "17", leafCount: 0, baselineFingerprint: fingerprint)),
            .init(acknowledgement: .append(playlistKey: "17", leafCount: 10_001, baselineFingerprint: fingerprint)),
            .init(acknowledgement: .append(playlistKey: "17", leafCount: 2, baselineFingerprint: String(repeating: "b", count: 64))),
            .init(acknowledgement: .delete(playlistKey: "17")),
            .init(createdPlaylistKey: "17", acknowledgement: .append(playlistKey: "17", leafCount: 2, baselineFingerprint: fingerprint)),
            .init(occurrenceMappings: [UUID(): "23"], acknowledgement: .append(playlistKey: "17", leafCount: 2, baselineFingerprint: fingerprint))
        ] { #expect(throws: PlaylistMutationError.invalidIntent) { try receipt.validateAcknowledgement(for: append) } }
        for value in [nil, "", "AA", String(repeating: "A", count: 64)] as [String?] {
            #expect(throws: PlaylistMutationError.invalidIntent) {
                try good.validateAcknowledgement(for: request(.append(localID: UUID(), track: track()), fingerprint: value))
            }
        }
        #expect(throws: PlaylistMutationError.invalidIntent) { try good.validateAcknowledgement(for: request(.rename("Other"), fingerprint: fingerprint)) }
        try PlaylistMutationReceipt(acknowledgement: .delete(playlistKey: "17")).validateAcknowledgement(for: request(.delete))
        #expect(throws: PlaylistMutationError.invalidIntent) {
            try PlaylistMutationReceipt(acknowledgement: .delete(playlistKey: "18")).validateAcknowledgement(for: request(.delete))
        }
    }

    @Test func attemptRoundTripBindsTheCompletePerAttemptBaseline() throws {
        let baseline = PlaylistServerSnapshot(scope: scope, title: "Playlist", entries: [.init(id: "11", track: track())], evidence: .stableComplete)
        let entry = PlaylistMutationOccurrence(track: track())
        var record = PlaylistMutationRecord(scope: scope, base: baseline,
            baseProjection: .init(title: baseline.title, entries: [.init(serverID: "11", track: track())]), intent: .append([entry]))
        let value = PlaylistMutationRequest(scope: scope, operationID: record.id, attemptID: UUID(),
            command: .append(localID: entry.id, track: entry.track), preDispatchFingerprint: try baseline.fingerprint())
        let receipt = PlaylistMutationReceipt(acknowledgement: .append(playlistKey: "17", leafCount: 2, baselineFingerprint: try baseline.fingerprint()))
        record.status = .verifying
        record.attempts = [.init(id: value.attemptID, step: 0, request: value, state: .verifying, receipt: receipt, preDispatchSnapshot: baseline)]
        let reopened = try JSONDecoder().decode(PlaylistMutationRecord.self, from: JSONEncoder().encode(record))
        try reopened.validate(); #expect(reopened == record)
        for substitute in [nil, .init(scope: scope, title: "Changed", entries: baseline.entries, evidence: .stableComplete),
                           .init(scope: scope, title: baseline.title, entries: baseline.entries, evidence: .incomplete)] as [PlaylistServerSnapshot?] {
            record.attempts = [.init(id: value.attemptID, step: 0, request: value, state: .verifying, receipt: receipt, preDispatchSnapshot: substitute)]
            #expect(throws: (any Error).self) { try record.validate() }
        }
    }
}
