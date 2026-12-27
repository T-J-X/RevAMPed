import Foundation
#if canImport(RevAMPedDomain)
import RevAMPedDomain
#endif

/// Pressure-test the production index only. Elapsed times are measurements
/// for this host and build mode. They do not qualify native UI latency.
@main enum LongSearch {
    private struct Contract: Decodable {
        struct Row: Decodable {
            let id: String, title: String
            let artist: String?, album: String?, genre: String?, codec: String?, container: String?
            let year: Int?
            var track: Track {
                let key = MediaID(account: "test", server: "fixture", library: "two", key: id)
                let quality = AudioQuality(codec: codec, container: container)
                return Track(id: key, title: title, artist: artist ?? "Unknown artist", album: album ?? "Unknown album",
                             year: year, genres: genre.map { [$0] } ?? [],
                             parts: [.init(id: "part", path: "/unused", quality: quality)])
            }
        }
        struct Vector: Decodable { let query: String, matches: [String] }
        let schemaVersion: Int, maxTerms: Int, maxUTF8Bytes: Int
        let tracks: [Row], vectors: [Vector]
    }

    private static func validateVectors() async throws -> Int {
        let file = URL(fileURLWithPath: CommandLine.arguments.dropFirst().first ?? "contracts/search-v1.json")
        let contract = try JSONDecoder().decode(Contract.self, from: Data(contentsOf: file))
        precondition(contract.schemaVersion == 1 && contract.maxTerms == 32 && contract.maxUTF8Bytes == 512)
        let scope = UUID(), index = MusicSearchIndex()
        let songs = contract.tracks.map(\.track)
        for vector in contract.vectors {
            let query = MusicSearchQuery(vector.query)
            let found = try await index.matching(songs, query: query, scope: scope)
            precondition(found.map(\.id.key) == vector.matches)
            precondition(songs.filter { query.matches($0) } == found)
        }
        return contract.vectors.count
    }

    static func main() async throws {
        let vectors = try await validateVectors()
        let scope = UUID(), index = MusicSearchIndex()
        let n = 50_000
        var songs = [Track]()
        songs.reserveCapacity(n)
        for i in 0..<n {
            let id = MediaID(account: "test", server: "fixture", library: "one", key: String(i))
            let part = MediaPart(id: "p-\(i)", path: "/unsearchable-location", quality: .init(codec: "FLAC", container: "ogg"))
            songs.append(Track(id: id, title: "Dawn \(i)", artist: "Café Ensemble \(i % 100)",
                               album: "Rooms \(i / 10)", year: 1990 + i % 25,
                               genres: [i.isMultiple(of: 2) ? "Jazz" : "Folk"], parts: [part]))
        }
        let clock = ContinuousClock()
        func elapsed(_ start: ContinuousClock.Instant) -> Int {
            let value = start.duration(to: clock.now).components
            return Int(value.seconds * 1_000 + value.attoseconds / 1_000_000_000_000_000)
        }
        let start = clock.now
        let cold = try await index.matching(songs, query: .init("artist:cafe genre:jazz year:1990-1999 codec:flac"), scope: scope)
        let coldTime = elapsed(start)
        precondition(cold.count == 10_000 && cold.first == songs.first && cold.last == songs[49_984])
        let ready = clock.now
        let warm = try await index.matching(songs, query: .init("cafe 49999"), scope: scope)
        let warmTime = elapsed(ready)
        precondition(warm.count == 1 && warm.first == songs.last)
        let before = songs[0]
        songs[0].genres = ["Métal"]
        let refresh = try await index.matching(songs, query: .init("genre:metal"), scope: scope)
        precondition(refresh.count == 1 && refresh[0] != before && refresh[0] == songs[0])
        let absent = try await index.matching(songs, query: .init("unsearchable-location"), scope: scope)
        precondition(absent.isEmpty)
        await index.reset()
        let report = ["vectors": vectors, "songs": n, "coldMatches": cold.count, "warmMatches": warm.count, "changed": refresh.count,
                      "locatorMatches": absent.count, "coldMilliseconds": coldTime, "warmMilliseconds": warmTime]
        print(String(decoding: try JSONEncoder().encode(report), as: UTF8.self))
    }
}
