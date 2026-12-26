import Foundation
import Testing
@testable import RevAMPedDomain

struct DeviceMusicCurationTests {
    private func playlist() -> DevicePlaylist {
        let library = DeviceLibraryID(rawValue: UUID())
        let a = LocalMusicID(libraryID: library, rawValue: UUID())
        let b = LocalMusicID(libraryID: library, rawValue: UUID())
        return .init(id: .init(libraryID: library, rawValue: UUID()), title: "Device playlist",
                     entries: [a, b, a, b].map { .init(recordingID: $0) }, updatedAt: Date(timeIntervalSinceReferenceDate: 1))
    }
    @Test func typedScopesAndOccurrenceMultiplicitySurviveCoding() throws {
        let value = playlist()
        #expect(value.entries[0].recordingID == value.entries[2].recordingID)
        #expect(value.entries[0].id != value.entries[2].id)
        #expect(try JSONDecoder().decode(DevicePlaylist.self, from: JSONEncoder().encode(value)) == value)
        let another = DevicePlaylistID(libraryID: .init(rawValue: UUID()), rawValue: value.id.rawValue)
        #expect(another != value.id)
        let operation = DevicePlaylistOperation(playlistID: value.id, base: value, baseIndex: 2,
                                               intent: .move([value.entries[3].id, value.entries[0].id], after: value.entries[1].id))
        #expect(try JSONDecoder().decode(DevicePlaylistOperation.self, from: JSONEncoder().encode(operation)) == operation)
        let creation = DevicePlaylistOperation(playlistID: value.id, base: nil, baseIndex: nil, intent: .create,
                                               createdAt: value.updatedAt, createdPlaylist: value)
        #expect(try JSONDecoder().decode(DevicePlaylistOperation.self, from: JSONEncoder().encode(creation)) == creation)
    }
    @Test func canonicalMultiMoveIgnoresIncomingSelectionOrderAndPreservesDuplicates() throws {
        let value = playlist(); let ids = value.entries.map(\.id)
        let moved = try #require(try value.applying(.move([ids[3], ids[0]], after: ids[1]), at: .now))
        #expect(moved.entries.map(\.id) == [ids[1], ids[0], ids[3], ids[2]])
        #expect(moved.entries.map(\.recordingID) == [value.entries[1].recordingID, value.entries[0].recordingID, value.entries[3].recordingID, value.entries[2].recordingID])
        let front = try #require(try value.applying(.move([ids[3], ids[2]], after: nil), at: .now))
        #expect(front.entries.map(\.id) == [ids[2], ids[3], ids[0], ids[1]])
    }
    @Test func removingOneRepeatedOccurrenceKeepsOtherAndInvalidSelectionsFailAtomically() throws {
        let value = playlist(); let ids = value.entries.map(\.id)
        let removed = try #require(try value.applying(.remove([ids[2]]), at: .now))
        #expect(removed.entries.map(\.id) == [ids[0], ids[1], ids[3]])
        #expect(throws: DevicePlaylistError.missingOccurrence) { try value.applying(.remove([ids[0], UUID()]), at: .now) }
        #expect(throws: DevicePlaylistError.invalidAnchor) { try value.applying(.move([ids[0]], after: ids[0]), at: .now) }
        #expect(throws: DevicePlaylistError.invalidAnchor) { try value.applying(.move([ids[0]], after: UUID()), at: .now) }
        #expect(throws: DevicePlaylistError.invalidPlaylist) { try value.applying(.move([ids[0], ids[0]], after: nil), at: .now) }
        #expect(value.entries.map(\.id) == ids)
    }
    @Test func noOpBatchesTitleAndCanonicalMoveKeepExactSnapshot() throws {
        let value = playlist(); let now = Date.now
        for intent: DevicePlaylistIntent in [.append([]), .remove([]), .move([], after: UUID()), .rename("  Device playlist  "), .move([value.entries[1].id], after: value.entries[0].id)] {
            #expect(try value.applying(intent, at: now) == value)
        }
        #expect(try value.applying(.delete, at: now) == nil)
        #expect(throws: DevicePlaylistError.invalidPlaylist) { try value.applying(.create, at: now) }
    }
    @Test(arguments: ["", "   ", "Bad\nname", "Bad\u{0}name", String(repeating: "a", count: 201), String(repeating: "👨‍👩‍👧‍👦", count: 40)])
    func titlePolicyRejectsEmptyControlCharacterAndUnboundedUTF8(_ title: String) {
        #expect(throws: DevicePlaylistError.invalidTitle) { try DevicePlaylist.normalizedTitle(title) }
    }
    @Test func titleBoundaryScopeAndEntryBoundsAreValidated() throws {
        #expect(try DevicePlaylist.normalizedTitle("  café 🎶  ") == "café 🎶")
        #expect(try DevicePlaylist.normalizedTitle(String(repeating: "a", count: 200)).count == 200)
        var value = playlist()
        value.entries.append(value.entries[0])
        #expect(throws: DevicePlaylistError.invalidPlaylist) { try value.validate() }
        value = playlist()
        value.entries.append(.init(recordingID: .init(libraryID: .init(rawValue: UUID()), rawValue: UUID())))
        #expect(throws: DevicePlaylistError.invalidPlaylist) { try value.validate() }
        value = playlist()
        value.entries = (0...DevicePlaylist.maximumEntries).map { _ in .init(recordingID: value.entries[0].recordingID) }
        #expect(throws: DevicePlaylistError.invalidPlaylist) { try value.validate() }
    }
}
