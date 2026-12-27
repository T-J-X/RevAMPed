import Foundation
import Testing
@testable import RevAMPedDomain

private func localRow(_ library: DeviceLibraryID = .init(rawValue: UUID())) throws -> ListeningOccurrence {
    let original = try VerifiedOriginalContentID(sha256: String(repeating: "a", count: 64), bytes: 3)
    let ref = try ListeningRecordingReference(recordingID: .device(.init(libraryID: library, rawValue: UUID())),
                                                representation: .deviceOriginal(evidence: .originalContent(original)))
    return .init(reference: ref)
}

private func remoteRow(_ bootstrap: String = "admin", library: String = "music") throws -> ListeningOccurrence {
    let person = try PlexListeningPrincipal(bootstrapAccountID: bootstrap, personID: "person")
    let id = try PlexListeningRecording(principal: person, serverMachineID: "server", libraryID: library, recordingKey: "18")
    let ref = try ListeningRecordingReference(recordingID: .plex(id),
                                                representation: .plexOriginal(partID: "20", evidence: .unknown))
    return .init(reference: ref)
}

struct ListeningCollectionTests {
    let library = DeviceLibraryID(rawValue: UUID())

    @Test func typedRowsIgnoreInventedDevicePrefixesAndPersonAliases() throws {
        let a = try localRow(library), b = try remoteRow(), repeatA = ListeningOccurrence(reference: a.reference)
        try ListeningOccurrence.validate([a, b, repeatA], owner: .device(library))
        let invalid = try [[a, a], [a, localRow()], [b, remoteRow("other")], [b, remoteRow(library: "different")]]
        for list in invalid {
            #expect(throws: ListeningCollectionError.invalid) {
                try ListeningOccurrence.validate(list, owner: .device(library))
            }
        }
        let person = try PlexListeningPrincipal(bootstrapAccountID: "admin", personID: "person")
        let access = try ListeningAccess(verified: person, selected: .init(account: "person", server: "server", library: "music"),
                                         including: library)
        #expect(access.includes(a.reference.recordingID))
        #expect(access.includes(b.reference.recordingID))
        #expect(try !access.includes(remoteRow("other").reference.recordingID))
        #expect(try !access.includes(remoteRow(library: "other").reference.recordingID))
        #expect(throws: ListeningCollectionError.unavailable) {
            try ListeningAccess(verified: person, selected: .init(account: "other", server: "server", library: "music"))
        }
    }

    @Test func lockedRowHasNoPrivatePresentationOrReference() throws {
        let hidden = try remoteRow()
        let privateTitle = Track(id: .init(account: "profile", server: "server", library: "music", key: "18"),
                                 title: "Private", artist: "Person", album: "Personal", artworkPath: "/private")
        let row = ListeningRow(hidden, availability: .locked, track: privateTitle)
        #expect(row.id == hidden.id)
        #expect(row.track == nil)
        #expect(row.reference == nil)
        #expect(ListeningRow(hidden, availability: .ready).availability == .missing)
    }

    @Test func pausedShuffleRoundTripKeepsRepeatedOccurrences() throws {
        let a = try localRow(library), b = try remoteRow(), c = ListeningOccurrence(reference: a.reference)
        let session = try ListeningSession(owner: .device(library), entries: [c, b, a], currentID: c.id,
                                           position: 2.125, repeatMode: .one, originalOrder: [a.id, b.id, c.id])
        let data = try JSONEncoder().encode(session)
        #expect(try JSONDecoder().decode(ListeningSession.self, from: data) == session)
        let json = String(decoding: data, as: UTF8.self)
        for prohibited in ["autoplay", "artwork", "track", "file:", "http:", "https:", "token"] {
            #expect(!json.contains(prohibited))
        }
        for position in [Double.nan, .infinity, -1, 31_536_001] {
            #expect(throws: ListeningCollectionError.invalid) {
                try ListeningSession(owner: .device(library), entries: [a], currentID: a.id, position: position)
            }
        }
        for ids in [[a.id, b.id, b.id], [a.id], [a.id, b.id, UUID()]] {
            #expect(throws: ListeningCollectionError.invalid) {
                try ListeningSession(owner: .device(library), entries: [a, b, c], currentID: a.id, originalOrder: ids)
            }
        }
        #expect(throws: ListeningCollectionError.invalid) {
            try ListeningSession(owner: .device(library), entries: [a, b, c], currentID: UUID())
        }
    }

    @Test func malformedSessionEnvelopeCannotDefaultToValid() throws {
        let a = try localRow(library)
        let session = try ListeningSession(owner: .device(library), entries: [a], currentID: a.id)
        let data = try JSONEncoder().encode(session)
        let fields = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        func check(_ mutation: (inout [String: Any]) -> Void) throws {
            var changed = fields
            mutation(&changed)
            let encoded = try JSONSerialization.data(withJSONObject: changed)
            #expect(throws: (any Error).self) {
                try JSONDecoder().decode(ListeningSession.self, from: encoded)
            }
        }
        try check { $0["original"] = NSNull() }
        try check { $0["repeat"] = "always" }
        try check { $0["resume"] = true }
        try check { $0["schema"] = 2 }
        try check { $0.removeValue(forKey: "current") }
        try check { $0["entries"] = [] }
        try check { $0["owner"] = NSNull() }
    }

    @Test func collectionIdentifiersRoundTripAndBoundDisplayOrders() throws {
        let owner = ListeningCollectionOwner.plex(try .init(bootstrapAccountID: "parent", personID: "adult"))
        for id in [ListeningCollectionID(owner: .device(library)), .init(owner: owner)] {
            let data = try JSONEncoder().encode(id)
            #expect(try JSONDecoder().decode(ListeningCollectionID.self, from: data) == id)
        }
        let row = try localRow(library)
        let tooMany = Array(repeating: row, count: ListeningOccurrence.maximumCount + 1)
        #expect(throws: ListeningCollectionError.invalid) {
            try ListeningOccurrence.validate(tooMany, owner: .device(library))
        }
        #expect(try ListeningCollectionSummary.normalizedTitle("  Dusk  ") == "Dusk")
        for title in ["", "  ", "a\nb", String(repeating: "🎹", count: 129)] {
            #expect(throws: ListeningCollectionError.invalid) {
                try ListeningCollectionSummary.normalizedTitle(title)
            }
        }
    }
}

extension ListeningCollectionTests {
    @Test func onlyExactOriginalCanEnterTypedQueueAndLegacyIntentsRoundTrip() throws {
        let row = try localRow(library)
        guard case .device(let id) = row.reference.recordingID else { Issue.record("Expected device occurrence"); return }
        let track = Track(id: id.mediaID, title: "First", artist: "Synth", album: "One")
        let e = try QueueEntry(occurrence: row, track: track)
        #expect(e.playbackPolicy == .downloadedOnly)
        #expect(e.listeningOccurrence == row)
        let repeatA = e.repeatedOccurrence()
        #expect(repeatA.id != e.id)
        #expect(repeatA.listeningReference == row.reference)
        let data = try JSONEncoder().encode(e)
        #expect(try JSONDecoder().decode(QueueEntry.self, from: data) == e)
        let legacy = QueueEntry(track: track)
        #expect(legacy.listeningReference == nil)
        let oldData = try JSONEncoder().encode(legacy)
        #expect(!String(decoding: oldData, as: UTF8.self).contains("listeningReference"))
        var fields = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        for bad in [NSNull(), "automatic", "other"] as [Any] {
            fields["playbackPolicy"] = bad
            let changed = try JSONSerialization.data(withJSONObject: fields)
            #expect(throws: (any Error).self) { try JSONDecoder().decode(QueueEntry.self, from: changed) }
        }
        fields.removeValue(forKey: "playbackPolicy")
        let missing = try JSONSerialization.data(withJSONObject: fields)
        #expect(throws: (any Error).self) { try JSONDecoder().decode(QueueEntry.self, from: missing) }
        fields["listeningReference"] = NSNull()
        fields["playbackPolicy"] = "downloadedOnly"
        let null = try JSONSerialization.data(withJSONObject: fields)
        #expect(throws: (any Error).self) { try JSONDecoder().decode(QueueEntry.self, from: null) }
    }

    @Test func retainedPlexEditionRequiresTheRightPersonLibraryAndPart() throws {
        let undecided = try remoteRow()
        let part = MediaPart(id: "20", path: "/library/parts/20/test.wav", size: 3)
        var track = Track(id: .init(account: "person", server: "server", library: "music", key: "18"),
                          title: "Test", artist: "Synth", album: "One", parts: [part])
        #expect(throws: ListeningCollectionError.invalid) { try QueueEntry(occurrence: undecided, track: track) }
        let proof = try VerifiedOriginalContentID(sha256: String(repeating: "a", count: 64), bytes: 3)
        let ref = try ListeningRecordingReference(recordingID: undecided.reference.recordingID,
                                                  representation: .plexOriginal(partID: "20", evidence: .originalContent(proof)))
        let row = ListeningOccurrence(reference: ref)
        #expect(try QueueEntry(occurrence: row, track: track).listeningReference == ref)
        var foreign = Track(id: .init(account: "different", server: "server", library: "music", key: "18"),
                            title: "Test", artist: "Synth", album: "One", parts: [part])
        #expect(!ref.representsRetainedEdition(of: foreign))
        foreign.title = "Other"
        #expect(!ref.representsRetainedEdition(of: foreign))
        for parts in [[], [part, part], [.init(id: "21", path: part.path, size: 3)],
                      [.init(id: "20", path: part.path, size: 4)], [.init(id: "20", path: "", size: 3)]] {
            track.parts = parts
            #expect(!ref.representsRetainedEdition(of: track))
        }
    }
}

extension ListeningCollectionTests {
    @Test func stoppedQueueHasExplicitEndAndNoInventedSelection() throws {
        let a = try localRow(library)
        let value = try ListeningSession(owner: .device(library), entries: [a], currentID: nil)
        let encoded = try JSONEncoder().encode(value)
        #expect(try JSONDecoder().decode(ListeningSession.self, from: encoded) == value)
        var fields = try #require(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        #expect(fields["stopped"] as? Bool == true && fields["current"] == nil)
        fields["current"] = a.id.uuidString
        let collision = try JSONSerialization.data(withJSONObject: fields)
        #expect(throws: (any Error).self) { try JSONDecoder().decode(ListeningSession.self, from: collision) }
        #expect(throws: ListeningCollectionError.invalid) {
            try ListeningSession(owner: .device(library), entries: [a], currentID: nil, position: 1)
        }
        #expect(throws: ListeningCollectionError.invalid) {
            try ListeningSession(owner: .device(library), entries: [], currentID: nil)
        }
    }
}
