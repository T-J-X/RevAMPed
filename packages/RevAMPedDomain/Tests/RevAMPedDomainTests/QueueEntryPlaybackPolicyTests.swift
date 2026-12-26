import Foundation
import Testing
@testable import RevAMPedDomain

@Suite
struct QueueEntryPlaybackPolicyTests {
    @Test func absentLegacyPolicyDefaultsAutomaticWithoutChangingOccurrence() throws {
        let expected = QueueEntry(track: policyTrack())
        var object = try encodedObject(expected)
        object.removeValue(forKey: "playbackPolicy")
        let old = try JSONSerialization.data(withJSONObject: object)
        let decoded = try JSONDecoder().decode(QueueEntry.self, from: old)
        #expect(decoded == expected)
        #expect(decoded.playbackPolicy == .automatic && decoded.id == expected.id)
    }

    @Test func explicitPoliciesRoundTripAtEachDuplicateOccurrence() throws {
        let track = policyTrack()
        let entries = [QueueEntry(track: track), QueueEntry(track: track, playbackPolicy: .downloadedOnly),
                       QueueEntry(track: track, playbackPolicy: .downloadedOnly)]
        let snapshot = QueueSnapshot(entries: entries, currentID: entries[1].id, position: 18.5)
        let data = try JSONEncoder().encode(snapshot)
        let restored = try JSONDecoder().decode(QueueSnapshot.self, from: data)
        #expect(restored == snapshot)
        #expect(Set(restored.entries.map(\.id)).count == 3)
        #expect(restored.entries.map(\.playbackPolicy) == [.automatic, .downloadedOnly, .downloadedOnly])
        let object = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let rows = try #require(object["entries"] as? [[String: Any]])
        #expect(rows.map { $0["playbackPolicy"] as? String } == ["automatic", "downloadedOnly", "downloadedOnly"])
        #expect(!String(decoding: data, as: UTF8.self).contains("file://"))
    }

    @Test func presentNullUnknownAndMalformedPolicyNeverDefaultAutomatic() throws {
        let invalid: [Any] = [NSNull(), "remoteOnly", "", 1, false, ["downloadedOnly"], ["kind": "automatic"]]
        for value in invalid {
            var object = try encodedObject(QueueEntry(track: policyTrack(), playbackPolicy: .downloadedOnly))
            object["playbackPolicy"] = value
            let data = try JSONSerialization.data(withJSONObject: object)
            #expect(throws: DecodingError.self) { try JSONDecoder().decode(QueueEntry.self, from: data) }
        }
    }

    @Test func oldMixedSnapshotDefaultsOnlyAbsentEntries() throws {
        let entries = [QueueEntry(track: policyTrack()), QueueEntry(track: policyTrack(), playbackPolicy: .downloadedOnly)]
        let snapshot = QueueSnapshot(entries: entries, currentID: entries[1].id, position: 7)
        var object = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(snapshot)) as? [String: Any])
        var rows = try #require(object["entries"] as? [[String: Any]])
        rows[0].removeValue(forKey: "playbackPolicy")
        object["entries"] = rows
        let restored = try JSONDecoder().decode(QueueSnapshot.self, from: JSONSerialization.data(withJSONObject: object))
        #expect(restored == snapshot)
        rows[1]["playbackPolicy"] = NSNull()
        object["entries"] = rows
        let invalid = try JSONSerialization.data(withJSONObject: object)
        #expect(throws: DecodingError.self) { try JSONDecoder().decode(QueueSnapshot.self, from: invalid) }
    }

    @Test func sourceIntentIsOccurrenceValueNotTrackIdentity() {
        let track = policyTrack(), id = UUID()
        let automatic = QueueEntry(id: id, track: track)
        let offline = QueueEntry(id: id, track: track, playbackPolicy: .downloadedOnly)
        #expect(automatic != offline)
        #expect(Set([automatic, offline]).count == 2)
        #expect(automatic.track == offline.track && automatic.id == offline.id)
    }

    @Test func repeatedHistoryOccurrenceKeepsPolicyAndMetadataWithNewID() {
        for policy in [QueueEntryPlaybackPolicy.automatic, .downloadedOnly] {
            let original = QueueEntry(track: policyTrack(), playbackPolicy: policy)
            let repeated = original.repeatedOccurrence(), nextRepeat = original.repeatedOccurrence()
            #expect(repeated.track == original.track && repeated.playbackPolicy == policy)
            #expect(Set([original.id, repeated.id, nextRepeat.id]).count == 3)
        }
    }
}

private func policyTrack() -> Track {
    .init(id: .init(account: "queue-policy-fixture", server: "fixture", library: "music", key: "A"),
          title: "A", artist: "Fixture", album: "Album", duration: 30)
}
private func encodedObject(_ entry: QueueEntry) throws -> [String: Any] {
    try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(entry)) as? [String: Any])
}
