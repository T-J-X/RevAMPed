import AppKit
import SwiftUI
import RevAMPedDomain
import DesignSystem

enum MacPalette {
    static let action = Prism.actionTint
    static let azure = Color(red: 0.14, green: 0.42, blue: 0.99)
    static let orchid = Color(red: 0.85, green: 0.21, blue: 0.67)
    static let amber = Color(red: 1, green: 0.71, blue: 0.18)
    static let glacier = Color(red: 0.50, green: 0.90, blue: 0.88)
}

struct MacTrackArtwork: View {
    let model: MacAppModel
    let track: Track?
    let size: CGFloat
    var personalReference: ListeningRecordingReference? = nil
    @Environment(\.displayScale) private var displayScale
    @Environment(\.macPlaybackPolicy) private var playbackPolicy
    @State private var loadedArtwork: LoadedArtwork?

    // The same cover may be requested at several pixel sizes during a resize.
    // Keep the displayed bitmap only while its source and access still match.
    struct ArtworkSource: Equatable {
        struct Resource: Equatable {
            let id: MediaID
            let path: String?

            static func == (lhs: Self, rhs: Self) -> Bool {
                guard lhs.id.hasSameSource(as: rhs.id) else { return false }
                if let a = lhs.path, let b = rhs.path { return a.utf8.elementsEqual(b.utf8) }
                return lhs.path == rhs.path
            }
        }

        let libraryPresentationID: UUID
        let canUseLibrary: Bool
        let deviceLibraryID: DeviceLibraryID?
        let resource: Resource?
        let artifactID: UUID?
        let availability: LocalMusicAvailability?
        let originalSHA256: String?
        let localArtwork: LocalMusicEmbeddedReference?
        let cacheOnly: Bool
        let reference: ListeningRecordingReference?
        let lifetime: UUID?

        var canLoadArtwork: Bool {
            guard canUseLibrary, availability != .removed, let resource else { return false }
            if reference != nil { return lifetime != nil }
            if deviceLibraryID != nil { return localArtwork != nil }
            return resource.path?.isEmpty == false
        }

        // A personal list can reference an import outside the selected registry.
        // A failed read may mean the retained edition no longer validates.
        var invalidatesOnLoadFailure: Bool {
            guard let reference, case .device = reference.recordingID else { return false }
            return true
        }
    }

    struct RequestIdentity: Equatable {
        let source: ArtworkSource
        let pixels: Int

        func canDisplay(_ loaded: Self) -> Bool {
            source.canLoadArtwork && source == loaded.source
        }
    }

    private struct LoadedArtwork {
        let identity: RequestIdentity
        let image: NSImage
    }

    private func artworkLifetime(for reference: ListeningRecordingReference?) -> UUID? {
        guard let reference, let track, let context = model.personalPlaylistContext,
              model.personal.lists.access(for: context)?.includes(reference.recordingID) == true,
              reference.representsRetainedEdition(of: track) else { return nil }
        return context.profileID
    }

    private var requestIdentity: RequestIdentity {
        let requested = Int(max(size, 1) * displayScale)
        let pixels = requested <= 128 ? 128 : requested <= 256 ? 256 : requested <= 512 ? 512 : 1_024
        let record = track.flatMap { model.localRecord(for: $0) }
        let reference = personalReference ?? model.playingPersonalReference(for: track)
        let source = ArtworkSource(
            libraryPresentationID: model.libraryPresentationID, canUseLibrary: model.canUseSelectedLibrary,
            deviceLibraryID: model.deviceLibraryID, resource: track.map { .init(id: $0.id, path: $0.artworkPath) },
            artifactID: record?.artifactID, availability: record?.availability,
            originalSHA256: record?.originalSHA256, localArtwork: record?.artwork,
            cacheOnly: playbackPolicy == .downloadedOnly, reference: reference,
            lifetime: artworkLifetime(for: reference)
        )
        return RequestIdentity(source: source, pixels: pixels)
    }

    var body: some View {
        let identity = requestIdentity
        let displayed = loadedArtwork.flatMap { identity.canDisplay($0.identity) ? $0.image : nil }
        ZStack {
            if let displayed {
                Image(nsImage: displayed)
                    .resizable()
                    .scaledToFit()
            } else {
                MacArtwork(seed: track?.albumID?.key ?? track?.id.key ?? "RevAMPed", size: size)
            }
        }
        .frame(width: size, height: size)
        .clipShape(.rect(cornerRadius: max(5, size * 0.055)))
        .accessibilityLabel(displayed != nil ? "Album artwork" : "Abstract artwork placeholder")
        .task(id: identity) {
            guard let track, identity.source.canLoadArtwork, identity == requestIdentity else { return }
            let image: NSImage?
            if let reference = identity.source.reference {
                guard let context = model.personalPlaylistContext, context.profileID == identity.source.lifetime else { return }
                let data = await model.personalArtwork(for: track, reference: reference,
                                                       in: context, pixels: identity.pixels)
                image = data.flatMap { NSImage(data: $0) }
            } else {
                image = await model.artwork(for: track, maxDimension: identity.pixels, cacheOnly: identity.source.cacheOnly)
            }
            guard !Task.isCancelled, identity == requestIdentity else { return }
            if let image {
                loadedArtwork = LoadedArtwork(identity: identity, image: image)
            } else if identity.source.invalidatesOnLoadFailure {
                loadedArtwork = nil
            }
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
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        Group {
            if reduceTransparency {
                Color(nsColor: .windowBackgroundColor)
            } else {
                ZStack {
                    PrismBackground()
                    Color(nsColor: .windowBackgroundColor)
                        .opacity(contrast == .increased ? 0.72 : 0)
                }
            }
        }
        .accessibilityHidden(true)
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
