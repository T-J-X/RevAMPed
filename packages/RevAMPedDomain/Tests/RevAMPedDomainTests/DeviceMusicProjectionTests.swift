import Foundation
import RevAMPedDomain
import Testing

@Suite("Immutable device music snapshots")
struct DeviceMusicProjectionTests {
    let library = DeviceLibraryID(rawValue: UUID())

    private func record(_ key: String, library: DeviceLibraryID? = nil, id: UUID = UUID(),
                        availability: LocalMusicAvailability = .ready, bytes: Int64 = 1,
                        name: String = "study.wav") -> LocalMusicRecord {
        .init(id: .init(libraryID: library ?? self.library, rawValue: id), artifactID: UUID(),
              originalSHA256: String(repeating: "a", count: 64), bytes: bytes, displayFilename: name,
              metadata: .init(title: key, artist: "Fixture", album: "One"), sourceFormat: .init(),
              decoder: .init(decodedFrames: 1, sampleRate: 48_000, channels: 2), availability: availability)
    }

    @Test func immutableProjectionRejectsAmbiguousStaleAndForeignRows() async throws {
        let one = record("One")
        let bad = [record("Foreign", library: .init(rawValue: UUID())), record("Gone", availability: .removed),
                   record("No data", bytes: 0), record("Repeated", id: one.id.rawValue),
                   record("   "), record("X\u{0001}"), record("Test", name: "../relative.wav"),
                   record("Test", name: ".."), record("Test", name: ".")]
        for invalid in bad {
            await #expect(throws: LocalMusicImportError.invalidLibrary) {
                _ = try await DeviceMusicProjection.prepare(library: library, records: [one, invalid])
            }
        }
    }

    @Test func missingRowsRemainVisibleAndNoSignalsPersistAcrossCalls() async throws {
        let a = record("A"), b = record("B"), c = record("C", availability: .missing)
        var source = [b, c, a]
        let p = try await DeviceMusicProjection.prepare(library: library, records: source)
        source[0].availability = .missing
        #expect(p.tracks == [b.track, c.track, a.track])
        #expect(p.record(for: c.id.mediaID) == c && p.playableTrack(for: c.id.mediaID) == nil)
        #expect(p.playableCount == 2 && p.playableTrack(for: b.id.mediaID) == b.track)
        let saved = await p.favouriteIDs([.device(a.id), .device(c.id), .device(record("Unknown").id)])
        #expect(saved == [a.id.mediaID])
        let prepared = await p.discoveryCatalog()
        let catalog = try #require(prepared)
        #expect(catalog.track(for: c.id.mediaID) == nil)
        #expect(PersonalDiscovery.recommendations(in: catalog, favourites: saved, excluding: saved).map(\.track) == [b.track])
        #expect(PersonalDiscovery.recommendations(in: catalog).isEmpty)
        let next = try await DeviceMusicProjection.prepare(library: library, records: source)
        #expect(next != p)
        let other = await next.discoveryCatalog()
        #expect(other?.track(for: b.id.mediaID) == nil)
        let repeatIndex = await p.discoveryCatalog()
        #expect(repeatIndex?.track(for: b.id.mediaID) == b.track)
        let sameRows = try await DeviceMusicProjection.prepare(library: library, records: source)
        #expect(next != sameRows)
    }

    @Test func cancellationCannotPublishOrPoisonAnIndex() async throws {
        let records = (0..<256).map { record("Item \($0)") }
        let projection = try await DeviceMusicProjection.prepare(library: library, records: records)
        let stopped = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            let rows = await projection.discoveryCatalog()
            return rows == nil
        }
        #expect(await stopped.value)
        async let first = projection.discoveryCatalog()
        async let second = projection.discoveryCatalog()
        let pair = await (first, second)
        #expect(pair.0?.tracks == projection.tracks && pair.1?.tracks == projection.tracks)
        let cancelled = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await DeviceMusicProjection.prepare(library: library, records: records)
        }
        await #expect(throws: CancellationError.self) { _ = try await cancelled.value }
    }
}
