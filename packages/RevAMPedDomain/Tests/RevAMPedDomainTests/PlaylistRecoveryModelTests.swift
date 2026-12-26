import Foundation
import Testing
@testable import RevAMPedDomain

@Suite("Explicit playlist recovery values")
struct PlaylistRecoveryModelTests {
    private let scope = PlaylistMutationScope(account: "person", server: "server", target: .playlist("list"))
    private var track: Track { .init(id: .init(account: "person", server: "server", library: "music", key: "song"),
                                    title: "Song", artist: "Artist", album: "Album") }

    @Test func repeatedSongsRemainIndependentlyAddressableInNewSemanticEditPlan() throws {
        let first = PlaylistMutationOccurrence(serverID: "11", track: track)
        let second = PlaylistMutationOccurrence(serverID: "12", track: track)
        let external = PlaylistMutationOccurrence(serverID: "external", track: track)
        let remote = PlaylistMutationProjection(title: "Remote", entries: [first, external, second])
        let choice = PlaylistRecoveryChoice.rebase([.move([second.id], after: nil), .remove([first.id])])
        try choice.validate(scope: scope, remote: remote)
        let moved = try remote.applying(.move([second.id], after: nil), scope: scope)
        let result = try moved.applying(.remove([first.id]), scope: scope)
        #expect(result.entries.map(\.id) == [second.id, external.id])
    }

    @Test(arguments: ["create", "empty", "mixedDelete", "tooManySteps", "missingAnchor", "reusedUUID", "foreignScope"])
    func rejectsUnboundedOrAmbiguousPlan(kind: String) throws {
        let occurrence = PlaylistMutationOccurrence(serverID: "11", track: track)
        let remote = PlaylistMutationProjection(title: "Remote", entries: [occurrence])
        let intents: [PlaylistMutationIntent]
        switch kind {
        case "create": intents = [.create(title: "Replacement", entries: [])]
        case "empty": intents = []
        case "mixedDelete": intents = [.rename("Changed"), .delete]
        case "tooManySteps": intents = [.append((0..<129).map { _ in .init(track: track) })]
        case "missingAnchor": intents = [.move([occurrence.id], after: UUID())]
        case "reusedUUID": intents = [.append([.init(id: occurrence.id, track: track)])]
        default:
            let other = Track(id: .init(account: "other", server: "server", library: "music", key: "song"),
                              title: "Other", artist: "Artist", album: "Album")
            intents = [.append([.init(track: other)])]
        }
        #expect(throws: (any Error).self) { try PlaylistRecoveryChoice.rebase(intents).validate(scope: scope, remote: remote) }
    }

    @Test func archiveRoundTripPreservesUnknownReceiptAndOriginalLocalCopy() throws {
        let occurrence = PlaylistMutationOccurrence(track: track)
        var record = PlaylistMutationRecord(scope: scope, base: nil, baseProjection: .init(title: "Base", entries: []),
                                            intent: .append([occurrence]))
        let request = PlaylistMutationRequest(scope: scope, operationID: record.id, attemptID: UUID(),
                                             command: .append(localID: occurrence.id, track: track))
        record.attempts = [.init(id: request.attemptID, step: 0, request: request)]
        record.attempts[0].state = .uncertain; record.status = .conflicted; record.issue = .ambiguousApplication
        let snapshot = PlaylistServerSnapshot(scope: scope, title: "Base", entries: [], evidence: .stableComplete)
        let copy = PlaylistMutationProjection(title: "Base", entries: [occurrence])
        let archive = PlaylistRecoveryArchive(scope: scope, revisionBefore: UUID(), acknowledged: snapshot,
            projection: copy, conflictedCopy: copy, occurrenceMappings: [:], ownedCreateSnapshots: [:],
            records: [record], affectedOperationIDs: [record.id], decision: .usePlex, observed: snapshot)
        try archive.validate()
        let decoded = try JSONDecoder().decode(PlaylistRecoveryArchive.self, from: JSONEncoder().encode(archive))
        #expect(decoded == archive)
        #expect(decoded.records[0].attempts[0].state == .uncertain)
        #expect(decoded.conflictedCopy?.entries[0].id == occurrence.id)
    }

    @Test func archiveFutureVersionIsRejectedRatherThanDefaulted() throws {
        let snapshot = PlaylistServerSnapshot(scope: scope, title: "Base", entries: [], evidence: .stableComplete)
        let archive = PlaylistRecoveryArchive(scope: scope, revisionBefore: UUID(), acknowledged: snapshot,
            projection: .init(title: "Base", entries: []), conflictedCopy: nil, occurrenceMappings: [:], ownedCreateSnapshots: [:],
            records: [], affectedOperationIDs: [], decision: .usePlex, observed: snapshot)
        var object = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(archive)) as? [String: Any])
        object["version"] = 2
        let bytes = try JSONSerialization.data(withJSONObject: object)
        #expect(throws: PlaylistRecoveryError.unsupportedVersion) { try JSONDecoder().decode(PlaylistRecoveryArchive.self, from: bytes) }
        object["projection"] = NSNull()
        let malformedFuture = try JSONSerialization.data(withJSONObject: object)
        #expect(throws: PlaylistRecoveryError.unsupportedVersion) { try JSONDecoder().decode(PlaylistRecoveryArchive.self, from: malformedFuture) }
    }

    @Test func archiveDoesNotPermitCrossPersonOrForgedAffectedRecord() throws {
        let foreign = PlaylistMutationScope(account: "other", server: "server", target: .playlist("list"))
        let record = PlaylistMutationRecord(scope: foreign, base: nil, baseProjection: .init(title: "Base", entries: []), intent: .rename("New"))
        let snapshot = PlaylistServerSnapshot(scope: scope, title: "Base", entries: [], evidence: .stableComplete)
        let archive = PlaylistRecoveryArchive(scope: scope, revisionBefore: UUID(), acknowledged: snapshot,
            projection: .init(title: "Base", entries: []), conflictedCopy: nil, occurrenceMappings: [:], ownedCreateSnapshots: [:],
            records: [record], affectedOperationIDs: [record.id], decision: .usePlex, observed: snapshot)
        #expect(throws: PlaylistRecoveryError.invalidChoice) { try archive.validate() }
    }
    @Test(arguments: ["version", "revisionBefore", "records", "affectedOperationIDs", "reviewOccurrenceMappings", "replacementIntents", "newOperationIDs"], [true, false])
    func mandatoryArchiveFieldsRejectMissingAndPresentNull(field: String, missing: Bool) throws {
        let snapshot = PlaylistServerSnapshot(scope: scope, title: "Base", entries: [], evidence: .stableComplete)
        let archive = PlaylistRecoveryArchive(scope: scope, revisionBefore: UUID(), acknowledged: nil,
            projection: .init(title: "Base", entries: []), conflictedCopy: nil, occurrenceMappings: [:], ownedCreateSnapshots: [:],
            records: [], affectedOperationIDs: [], decision: .usePlex, observed: snapshot)
        var object = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(archive)) as? [String: Any])
        if missing { object.removeValue(forKey: field) } else { object[field] = NSNull() }
        let bytes = try JSONSerialization.data(withJSONObject: object)
        #expect(throws: (any Error).self) { try JSONDecoder().decode(PlaylistRecoveryArchive.self, from: bytes) }
    }

    @Test func optionalArchiveSnapshotsAcceptNullWithoutDroppingMandatoryJournal() throws {
        let snapshot = PlaylistServerSnapshot(scope: scope, title: "Base", entries: [], evidence: .stableComplete)
        let archive = PlaylistRecoveryArchive(scope: scope, revisionBefore: UUID(), acknowledged: nil,
            projection: .init(title: "Base", entries: []), conflictedCopy: nil, occurrenceMappings: [:], ownedCreateSnapshots: [:],
            records: [], affectedOperationIDs: [], decision: .usePlex, observed: snapshot)
        var object = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(archive)) as? [String: Any])
        object["acknowledged"] = NSNull(); object["conflictedCopy"] = NSNull()
        let decoded = try JSONDecoder().decode(PlaylistRecoveryArchive.self, from: JSONSerialization.data(withJSONObject: object))
        try decoded.validate(); #expect(decoded == archive)
    }
}
