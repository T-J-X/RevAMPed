#if os(Linux)
import Foundation
import RevAMPedDomain
@testable import DailyListening

/// Runs the same value-only model used by the phone and tablet. No disk
/// library, source paths, playback, credentials or observed history.
@main struct LongDeviceDiscovery {
    static func milliseconds(since start: ContinuousClock.Instant) -> Int {
        let span = start.duration(to: .now).components
        return Int(span.seconds) * 1_000 + Int(span.attoseconds / 1_000_000_000_000_000)
    }

    static func main() async throws {
        let count = 50_000
        let id = DeviceLibraryID(rawValue: UUID())
        let records = (0..<count).map { i in
            LocalMusicRecord(id: .init(libraryID: id, rawValue: UUID()), artifactID: UUID(),
                originalSHA256: String(repeating: "0", count: 64), bytes: 1024,
                displayFilename: "sample-\(i).wav",
                metadata: .init(title: "Study \(i)", artist: "Artist \(i % 1_024)", album: "Group \(i / 12)",
                               albumArtist: "Study", year: 2001, genres: ["Group \(i % 7)"]),
                sourceFormat: .init(), decoder: .init(decodedFrames: 16, sampleRate: 48_000, channels: 2),
                duration: 10)
        }
        var start = ContinuousClock.now
        let projection = try await DeviceMusicProjection.prepare(library: id, records: records)
        let projectMS = milliseconds(since: start)
        let first = projection.tracks[0].id
        func library(_ items: [QueueEntry]) -> DailyLibrary {
            .init(scope: .device(id), tracks: [], records: [], retained: [], playlists: [],
                  devicePlaylists: [], queue: items, current: first, downloadsOnly: false,
                  day: 20_000, deviceProjection: projection)
        }
        start = .now
        var selection = await library([]).prepare(favourites: [first])
        let coldMS = milliseconds(since: start)
        var items = [QueueEntry]()
        var seen = Set<MediaID>()
        var warmMS = 0
        for _ in 0..<3 {
            precondition(selection.picks.count == 12)
            items += selection.picks.map { QueueEntry(track: $0.track) }
            seen.formUnion(selection.picks.map(\.id))
            start = .now
            selection = await library(items).prepare(favourites: [first])
            warmMS += milliseconds(since: start)
            precondition(selection.picks.count == 12 && seen.isDisjoint(with: selection.picks.map(\.id)))
        }
        seen.formUnion(selection.picks.map(\.id))
        precondition(seen.count == 48)
        let facts = ["songs": count, "queueEdits": 3, "distinctPicks": seen.count,
                     "projectMS": projectMS, "coldMS": coldMS, "threeRefreshesMS": warmMS]
        print(String(decoding: try JSONEncoder().encode(facts), as: UTF8.self))
    }
}
#endif
