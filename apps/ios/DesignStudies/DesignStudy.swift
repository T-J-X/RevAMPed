#if DEBUG
import Foundation
import RevAMPedDomain
import SwiftUI

/// Explicitly invoked design fixture. These invented titles never enter the real account store.
enum DesignStudy {
    static let account = "design-study"
    static let server = PlexServer(id: "design-study-server", name: "Synthetic collection", connections: [])
    static let library = MusicLibrary(id: "design-study-library", title: "Design study")

    /// Samples the same original vector sleeve displayed in the DEBUG study.
    @MainActor static func artworkData(for track: Track) -> Data? {
        guard let key = track.albumID?.key, let seed = Int(key.replacingOccurrences(of: "album-", with: "")) else { return nil }
        let renderer = ImageRenderer(content: StudyArtwork(seed: seed).frame(width: 96, height: 96))
        renderer.scale = 1
        return renderer.uiImage?.pngData()
    }

    static func makeMedia(at root: URL) throws -> (url: URL, tracks: [Track]) {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let url = root.appendingPathComponent("synthetic-tone.wav")
        let rate = 48_000
        let seconds = 12
        let frameCount = rate * seconds
        let byteCount = frameCount * 2
        var data = Data()
        func ascii(_ value: String) { data.append(contentsOf: value.utf8) }
        func u16(_ value: UInt16) { var v = value.littleEndian; withUnsafeBytes(of: &v) { data.append(contentsOf: $0) } }
        func u32(_ value: UInt32) { var v = value.littleEndian; withUnsafeBytes(of: &v) { data.append(contentsOf: $0) } }
        ascii("RIFF"); u32(UInt32(byteCount + 36)); ascii("WAVEfmt "); u32(16)
        u16(1); u16(1); u32(UInt32(rate)); u32(UInt32(rate * 2)); u16(2); u16(16)
        ascii("data"); u32(UInt32(byteCount))
        for i in 0..<frameCount {
            let time = Double(i) / Double(rate)
            let envelope = min(1, time / 0.1, (Double(seconds) - time) / 0.1)
            let value = Int16(1600 * envelope * (sin(2 * .pi * 220 * time) + 0.3 * sin(2 * .pi * 330 * time)))
            u16(UInt16(bitPattern: value))
        }
        try data.write(to: url, options: .atomic)
        let albums = ["After the light", "Tidal geometry", "Soft machinery", "A room full of weather", "Orange nights", "Piano studies for the last train home"]
        let songs = ["First light", "The shape of a quiet morning", "Colour after midnight"]
        var tracks: [Track] = []
        for (albumIndex, album) in albums.enumerated() {
            for (trackIndex, title) in songs.enumerated() {
                let id = MediaID(account: account, server: server.id, library: library.id, key: "track-\(albumIndex)-\(trackIndex)")
                let part = MediaPart(id: id.key, path: "/library/parts/\(id.key)/1/synthetic.wav", size: Int64(data.count), quality: .init(codec: "pcm_s16le", container: "wav", sampleRate: 48_000, bitDepth: 16, channels: 1))
                tracks.append(Track(id: id, title: title, artist: "Study Ensemble \(albumIndex + 1)", album: album,
                    albumID: .init(account: account, server: server.id, library: library.id, key: "album-\(albumIndex)"),
                    artistID: .init(account: account, server: server.id, library: library.id, key: "artist-\(albumIndex)"),
                    duration: Double(seconds), discNumber: 1, trackNumber: trackIndex + 1, year: 2026,
                    genres: ["Synthetic study"], parts: [part]))
            }
        }
        return (url, tracks)
    }
}
#endif
