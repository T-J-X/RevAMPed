import Foundation
import Testing
@testable import RevAMPedDomain

@Test func identitySeparatesAccountsServersAndLibraries() {
    let a = MediaID(account: "one", server: "s", library: "l", key: "1")
    #expect(a != MediaID(account: "two", server: "s", library: "l", key: "1"))
    #expect(a != MediaID(account: "one", server: "other", library: "l", key: "1"))
    #expect(a != MediaID(account: "one", server: "s", library: "other", key: "1"))
}
@Test func duplicateQueueOccurrencesSurvivePersistence() throws {
    let track = Track(id: .init(account: "a", server: "s", library: "l", key: "1"), title: "A", artist: "B", album: "C")
    let entries = [QueueEntry(track: track), QueueEntry(track: track)]
    let snapshot = QueueSnapshot(entries: entries, currentID: entries[1].id, position: 12.5)
    let restored = try JSONDecoder().decode(QueueSnapshot.self, from: JSONEncoder().encode(snapshot))
    #expect(restored == snapshot)
    #expect(restored.entries[0].id != restored.entries[1].id)
    #expect(restored.currentID == entries[1].id)
}
@Test func ratingRejectsInvalidPersistedScores() throws {
    #expect(Rating(halfStars: 0) == nil)
    #expect(Rating(halfStars: 11) == nil)
    #expect(throws: DecodingError.self) { try JSONDecoder().decode(Rating.self, from: Data("0".utf8)) }
    for n in 1...10 {
        let rating = try #require(Rating(halfStars: n))
        #expect(try JSONDecoder().decode(Rating.self, from: JSONEncoder().encode(rating)) == rating)
    }
}

@Test func paletteColorIsFiniteAndNormalizedAcrossPersistence() throws {
    let color = ArtworkColor(red: .nan, green: 2, blue: -1)
    #expect(color == ArtworkColor(red: 0, green: 1, blue: 0))
    let decoded = try JSONDecoder().decode(ArtworkColor.self, from: Data(#"{"red":-50,"green":0.4,"blue":30}"#.utf8))
    #expect(decoded == ArtworkColor(red: 0, green: 0.4, blue: 1))
    #expect(try JSONDecoder().decode(ArtworkColor.self, from: JSONEncoder().encode(decoded)) == decoded)
}
