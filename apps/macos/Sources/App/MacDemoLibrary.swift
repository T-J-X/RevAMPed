import Foundation
import RevAMPedDomain

/// Fictional browsing fixtures. No artwork, audio, downloads, or quality facts are supplied.
enum MacDemoLibrary {
    static let accountID = "revamped-demo"

    static let tracks: [Track] = {
        let albums: [(key: String, title: String, artist: String, genre: String, songs: [String])] = [
            ("neon-orchard", "Neon Orchard", "Violet Circuit (Fictional)", "Synth-pop",
             ["Tangerine Skies", "Electric Petals", "Afterglow Arcade"]),
            ("tidal-bloom", "Tidal Bloom", "The Coral Hours (Fictional)", "Dream pop",
             ["Sea Glass Morning", "Ultramarine", "Watercolour Satellites"]),
            ("solar-parade", "Solar Parade", "Mango Meridian (Fictional)", "Afro-funk",
             ["Golden Hour Relay", "Papaya Moon", "Sunburst Steps"]),
            ("velvet-comet", "Velvet Comet", "Indigo Assembly (Fictional)", "Jazz fusion",
             ["Cobalt Conversations", "Midnight Marigold", "Orbit in Seven"]),
            ("paper-aurora", "Paper Aurora", "Juniper Lantern (Fictional)", "Ambient folk",
             ["Folded Horizons", "Mosslight", "Letters to the Dawn"]),
            ("chromatic-rush", "Chromatic Rush", "Prism Daybreak (Fictional)", "Electronic",
             ["Magenta Motion", "Limewire Skyline", "A Thousand Bright Sparks"])
        ]
        return albums.flatMap { album in
            album.songs.enumerated().map { index, title in
                Track(
                    id: mediaID("track/\(album.key)/\(index + 1)"),
                    title: title,
                    artist: album.artist,
                    album: album.title,
                    albumID: mediaID("album/\(album.key)"),
                    artistID: mediaID("artist/\(album.key)"),
                    duration: nil,
                    discNumber: 1,
                    trackNumber: index + 1,
                    genres: [album.genre],
                    artworkPath: nil,
                    parts: []
                )
            }
        }
    }()

    static let playlists: [MusicPlaylist] = [
        playlist("colour-current", title: "Colour Current", indices: [0, 6, 15, 3, 9, 12]),
        playlist("afterglow-repeat", title: "Afterglow, Again", indices: [2, 10, 2, 5, 14]),
        playlist("soft-spectrum", title: "Soft Spectrum", indices: [12, 4, 13, 11, 14])
    ]

    /// Stable FNV-1a seed for generated placeholder art; never a provider artwork identity.
    static func artworkSeed(for id: MediaID) -> Int {
        var hash: UInt64 = 14_695_981_039_346_656_037
        for component in [id.account, id.server, id.library, id.key] {
            for byte in component.utf8 {
                hash = (hash ^ UInt64(byte)) &* 1_099_511_628_211
            }
            hash = (hash ^ 0) &* 1_099_511_628_211
        }
        return Int(hash & 0x7fff_ffff)
    }

    private static func mediaID(_ key: String) -> MediaID {
        MediaID(account: accountID, server: "fixture-server", library: "fixture-music", key: key)
    }

    private static func playlist(_ key: String, title: String, indices: [Int]) -> MusicPlaylist {
        let entries = indices.enumerated().map { offset, index in
            PlaylistEntry(id: "demo/\(key)/occurrence/\(offset + 1)", track: tracks[index])
        }
        return MusicPlaylist(
            id: mediaID("playlist/\(key)"),
            title: title,
            summary: "Fictional demo collection. No audio files are included.",
            isSmart: false,
            entries: entries,
            totalCount: entries.count
        )
    }
}
