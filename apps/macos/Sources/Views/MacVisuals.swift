import AppKit
import SwiftUI
import RevAMPedDomain
import DesignSystem

enum MacPalette {
    static let azure = Color(red: 0.14, green: 0.42, blue: 0.99)
    static let orchid = Color(red: 0.85, green: 0.21, blue: 0.67)
    static let amber = Color(red: 1, green: 0.71, blue: 0.18)
    static let glacier = Color(red: 0.50, green: 0.90, blue: 0.88)
}

struct MacTrackArtwork: View {
    let model: MacAppModel
    let track: Track?
    let size: CGFloat
    @Environment(\.displayScale) private var displayScale
    @State private var loadedArtwork: LoadedArtwork?

    private struct RequestIdentity: Hashable {
        let libraryPresentationID: UUID
        let deviceLibraryID: DeviceLibraryID?
        let mediaID: MediaID?
        let path: String?
        let originalSHA256: String?
        let localArtwork: LocalMusicEmbeddedReference?
        let pixels: Int

        var canLoadArtwork: Bool {
            if deviceLibraryID != nil { return localArtwork != nil }
            return path?.isEmpty == false
        }
    }

    private struct LoadedArtwork {
        let identity: RequestIdentity
        let image: NSImage
    }

    private var requestIdentity: RequestIdentity {
        let requested = Int(max(size, 1) * displayScale)
        let pixels = requested <= 128 ? 128 : requested <= 256 ? 256 : requested <= 512 ? 512 : 1_024
        let record = track.flatMap { model.localRecord(for: $0) }
        return RequestIdentity(libraryPresentationID: model.libraryPresentationID,
                               deviceLibraryID: model.deviceLibraryID,
                               mediaID: track?.id, path: track?.artworkPath,
                               originalSHA256: record?.originalSHA256,
                               localArtwork: record?.artwork, pixels: pixels)
    }

    var body: some View {
        let identity = requestIdentity
        ZStack {
            if let loadedArtwork, loadedArtwork.identity == identity {
                Image(nsImage: loadedArtwork.image)
                    .resizable()
                    .scaledToFit()
            } else {
                MacArtwork(seed: track?.albumID?.key ?? track?.id.key ?? "RevAMPed", size: size)
            }
        }
        .frame(width: size, height: size)
        .clipShape(.rect(cornerRadius: max(5, size * 0.055)))
        .accessibilityLabel(loadedArtwork?.identity == identity ? "Album artwork" : "Abstract artwork placeholder")
        .task(id: identity) {
            guard let track, identity.canLoadArtwork, identity == requestIdentity,
                  let image = await model.artwork(for: track, maxDimension: identity.pixels),
                  !Task.isCancelled, identity == requestIdentity else { return }
            loadedArtwork = LoadedArtwork(identity: identity, image: image)
        }
    }
}

/// A local illustration assembled from playlist albums, never provider playlist artwork.
struct MacPlaylistArtwork: View {
    let model: MacAppModel
    let tracks: [Track]
    let seed: String
    let size: CGFloat

    private enum ArtworkIdentity: Hashable {
        case local(DeviceLibraryID, LocalMusicEmbeddedReference)
        case plex(MediaID)
    }

    private var representativeTracks: [Track] {
        var albumIDs = Set<MediaID>()
        var artworkIDs = Set<ArtworkIdentity>()
        var result: [Track] = []
        for track in tracks {
            let artworkID: ArtworkIdentity
            let albumID: MediaID
            if model.isUsingDeviceLibrary {
                guard let record = model.localRecord(for: track), let artwork = record.artwork else { continue }
                artworkID = .local(record.id.libraryID, artwork)
                albumID = track.albumID ?? track.id
            } else {
                guard let path = track.artworkPath, !path.isEmpty else { continue }
                let remoteID = MediaID(account: track.id.account, server: track.id.server,
                                       library: track.id.library, key: path)
                artworkID = .plex(remoteID)
                albumID = track.albumID ?? remoteID
            }
            guard !albumIDs.contains(albumID), !artworkIDs.contains(artworkID) else { continue }
            albumIDs.insert(albumID)
            artworkIDs.insert(artworkID)
            result.append(track)
            if result.count == 4 { break }
        }
        return result
    }

    var body: some View {
        let covers = representativeTracks
        ZStack {
            MacArtwork(seed: seed, size: size)
            MacPlaylistCollage(model: model, covers: covers, size: size)
        }
        .frame(width: size, height: size)
        .clipShape(.rect(cornerRadius: max(5, size * 0.055)))
        .accessibilityElement(children: .ignore)
        .accessibilityAddTraits(.isImage)
        .accessibilityLabel(covers.isEmpty ? "Abstract playlist illustration" : "Playlist album collage")
        .accessibilityValue(covers.isEmpty ? "" : "Illustration assembled from playlist contents")
    }
}

private struct MacPlaylistCollage: View {
    let model: MacAppModel
    let covers: [Track]
    let size: CGFloat

    var body: some View {
        switch covers.count {
        case 1:
            MacTrackArtwork(model: model, track: covers[0], size: size)
        case 2:
            ZStack {
                MacTrackArtwork(model: model, track: covers[0], size: size * 0.70)
                    .offset(x: -size * 0.12, y: -size * 0.12)
                MacTrackArtwork(model: model, track: covers[1], size: size * 0.70)
                    .shadow(color: .black.opacity(0.24), radius: size * 0.025, y: size * 0.012)
                    .offset(x: size * 0.12, y: size * 0.12)
            }
        case 3:
            ZStack {
                MacTrackArtwork(model: model, track: covers[0], size: size * 0.52)
                    .offset(x: -size * 0.22, y: -size * 0.22)
                MacTrackArtwork(model: model, track: covers[1], size: size * 0.52)
                    .offset(x: size * 0.22, y: -size * 0.22)
                MacTrackArtwork(model: model, track: covers[2], size: size * 0.62)
                    .shadow(color: .black.opacity(0.24), radius: size * 0.025, y: size * 0.012)
                    .offset(y: size * 0.18)
            }
        case 4:
            let spacing = size * 0.015
            let tileSize = (size - spacing) / 2
            VStack(spacing: spacing) {
                HStack(spacing: spacing) {
                    MacTrackArtwork(model: model, track: covers[0], size: tileSize)
                    MacTrackArtwork(model: model, track: covers[1], size: tileSize)
                }
                HStack(spacing: spacing) {
                    MacTrackArtwork(model: model, track: covers[2], size: tileSize)
                    MacTrackArtwork(model: model, track: covers[3], size: tileSize)
                }
            }
        default:
            EmptyView()
        }
    }
}

/// An abstract fallback; never presented as an artist photograph or official cover.
struct MacArtwork: View {
    let seed: String
    var size: CGFloat = 160

    private var colors: [Color] {
        let palettes: [[Color]] = [
            [MacPalette.azure, MacPalette.orchid, .indigo],
            [MacPalette.orchid, MacPalette.amber, .purple],
            [.teal, MacPalette.glacier, MacPalette.azure],
            [MacPalette.amber, .red, MacPalette.orchid]
        ]
        let index = seed.utf8.reduce(0) { ($0 &* 31 &+ Int($1)) & 0xffff }
        return palettes[index % palettes.count]
    }

    var body: some View {
        ZStack {
            LinearGradient(colors: colors, startPoint: .topLeading, endPoint: .bottomTrailing)
            MacRibbon()
                .stroke(.white.opacity(0.28), style: StrokeStyle(lineWidth: size * 0.14, lineCap: .round))
                .rotationEffect(.degrees(-22))
                .padding(-size * 0.12)
            Circle()
                .stroke(.white.opacity(0.25), lineWidth: 1)
                .padding(size * 0.14)
            Image(systemName: "waveform")
                .font(.system(size: size * 0.19, weight: .light))
                .foregroundStyle(.white.opacity(0.92))
        }
        .frame(width: size, height: size)
        .clipShape(.rect(cornerRadius: max(5, size * 0.055)))
        .accessibilityLabel("Abstract artwork placeholder")
    }
}

struct MacRibbon: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: -rect.width * 0.12, y: rect.height * 0.70))
        path.addCurve(
            to: CGPoint(x: rect.width * 1.1, y: rect.height * 0.23),
            control1: CGPoint(x: rect.width * 0.52, y: -rect.height * 0.42),
            control2: CGPoint(x: rect.width * 0.42, y: rect.height * 1.39)
        )
        return path
    }
}

struct MacContentBackground: View {
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        ZStack {
            PrismBackground()
            Color(nsColor: .windowBackgroundColor)
                .opacity(contrast == .increased ? 0.72 : 0)
        }
        .accessibilityHidden(true)
    }
}

struct MacAlbum: Identifiable, Hashable {
    let id: MediaID
    let title: String
    let artist: String
    let year: Int?
    let tracks: [Track]

    static func grouped(_ tracks: [Track]) -> [MacAlbum] {
        Dictionary(grouping: tracks, by: { $0.albumID ?? $0.id }).map { id, members in
            let ordered = members.sorted {
                if $0.discNumber != $1.discNumber { return ($0.discNumber ?? 1) < ($1.discNumber ?? 1) }
                if $0.trackNumber != $1.trackNumber { return ($0.trackNumber ?? .max) < ($1.trackNumber ?? .max) }
                return $0.title.localizedStandardCompare($1.title) == .orderedAscending
            }
            let first = ordered[0]
            return MacAlbum(id: id, title: first.album.isEmpty ? "Unknown album" : first.album,
                            artist: first.artist, year: first.year, tracks: ordered)
        }.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
    }
}

struct MacArtist: Identifiable {
    let id: MediaID
    let name: String
    let tracks: [Track]

    static func grouped(_ tracks: [Track]) -> [MacArtist] {
        Dictionary(grouping: tracks, by: { $0.artistID ?? $0.id }).map { id, members in
            MacArtist(id: id, name: members[0].artist.isEmpty ? "Unknown artist" : members[0].artist, tracks: members)
        }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
}

enum MacTime {
    static func string(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds >= 0, seconds < Double(Int.max) else { return "—" }
        let value = Int(seconds)
        return "\(value / 60):\(String(format: "%02d", value % 60))"
    }
}

struct MacEmptyState: View {
    let title: String
    let symbol: String
    let message: String

    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: symbol)
                .font(.system(size: 28, weight: .medium))
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            VStack(spacing: 7) {
                Text(title)
                    .font(.system(.title3, design: .rounded, weight: .bold))
                    .accessibilityAddTraits(.isHeader)
                Text(message)
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            .fixedSize(horizontal: false, vertical: true)
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: 380)
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement(children: .combine)
    }
}
