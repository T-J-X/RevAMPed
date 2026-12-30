import AVFoundation
import AudioToolbox
import CoreMedia
import Foundation

/// Inspect only the asset already owned by the occurrence. No URL resolution,
/// new reader, unbounded PCM decode or background sensor access occurs here.
@MainActor
enum PlaybackSpatialProbe {
    static func inspect(_ asset: AVURLAsset, isCurrent: @MainActor () -> Bool) async throws -> PlaybackSignalPath {
        func verify() throws {
            try Task.checkCancellation()
            guard isCurrent() else { throw CancellationError() }
        }
        do {
            try verify()
            let protected = try await asset.load(.hasProtectedContent)
            try verify()
            guard !protected else { return .protectedContent }
            let tracks = try await asset.load(.tracks)
            try verify()
            let audio = tracks.filter { $0.mediaType == .audio }
            guard audio.count == 1, let track = audio.first else { return .unverified }
            let descriptions = try await track.load(.formatDescriptions)
            try verify()
            guard descriptions.count == 1, let description = descriptions.first else { return .unverified }
            return inspect(description)
        } catch {
            try verify()
            // Bad source bytes and broken leases must still fail acquisition.
            if DecodedPCMSource.isNativeUnsupported(error) { return .unverified }
            throw error
        }
    }

    /// Core Media owns these pointers. Convert to bounded scalar evidence
    /// before leaving this synchronous scope or suspending.
    static func inspect(_ description: CMAudioFormatDescription) -> PlaybackSignalPath {
        withExtendedLifetime(description) {
            guard let stream = CMAudioFormatDescriptionGetStreamBasicDescription(description)?.pointee
            else { return .unverified }

            var layoutSize = 0
            let layout = CMAudioFormatDescriptionGetChannelLayout(description, sizeOut: &layoutSize)
            let tag: AudioChannelLayoutTag?
            if let layout {
                // A channel layout has a variable-length description tail.
                guard layoutSize >= 3 * MemoryLayout<UInt32>.stride else { return .unverified }
                tag = UnsafeRawPointer(layout).loadUnaligned(as: AudioChannelLayoutTag.self)
            } else {
                guard layoutSize == 0 else { return .unverified }
                tag = nil
            }
            let base = row(stream, tag: tag)
            var formatSize = 0
            let list = CMAudioFormatDescriptionGetFormatList(description, sizeOut: &formatSize)
            guard let count = PlaybackSignalPath.formatCount(bytes: formatSize,
                stride: MemoryLayout<AudioFormatListItem>.stride, hasPointer: list != nil) else {
                return .unverified
            }
            let alternatives = UnsafeBufferPointer(start: list, count: count).map { item in
                row(item.mASBD, tag: item.mChannelLayoutTag == 0 ? tag : item.mChannelLayoutTag)
            }
            let richest = CMAudioFormatDescriptionGetRichestDecodableFormat(description).map { pointer in
                let item = pointer.pointee
                return row(item.mASBD, tag: item.mChannelLayoutTag == 0 ? tag : item.mChannelLayoutTag)
            }
            return .inspect(base, alternatives: alternatives, richest: richest)
        }
    }

    private static func row(_ stream: AudioStreamBasicDescription,
                            tag: AudioChannelLayoutTag?) -> PlaybackStreamDescription {
        let layout: PlaybackStreamDescription.Layout
        switch tag {
        case nil: layout = .conventional
        case kAudioChannelLayoutTag_Binaural: layout = .binaural
        case kAudioChannelLayoutTag_Mono where stream.mChannelsPerFrame == 1,
             kAudioChannelLayoutTag_Stereo where stream.mChannelsPerFrame == 2: layout = .conventional
        default: layout = .other
        }
        return .init(format: stream.mFormatID, channels: stream.mChannelsPerFrame,
                     rate: stream.mSampleRate, layout: layout)
    }
}

/// Build the real player item in one place so a system-managed path cannot
/// inadvertently pick up even a bypassed MTAudioProcessingTap or visualizer.
@MainActor
struct PlaybackSpatialItem {
    let item: AVPlayerItem
    let systemFormats: AVAudioSpatializationFormats
    let tap: EqualizerTap?
    let tapFailed: Bool

    init(asset: AVURLAsset, path: PlaybackSignalPath, preference: SpatialAudioPreference,
         settings: EqualizerSettings) {
        let item = AVPlayerItem(asset: asset)
        let systemFormats = item.allowedAudioSpatializationFormats
        Self.apply(preference, path: path, to: item, systemFormats: systemFormats)
        let tap = path.allowsPCM ? try? EqualizerTap(settings: settings) : nil
        if let tap { item.audioMix = tap.makeAudioMix() }
        self.item = item
        self.systemFormats = systemFormats
        self.tap = tap
        tapFailed = path.allowsPCM && tap == nil
    }

    static func apply(_ preference: SpatialAudioPreference, path: PlaybackSignalPath,
                      to item: AVPlayerItem, systemFormats: AVAudioSpatializationFormats) {
        let formats: AVAudioSpatializationFormats
        switch path.spatialization(for: preference) {
        case .systemDefault: formats = systemFormats
        case .includeStereo: formats = .monoStereoAndMultichannel
        case .off: formats = []
        }
        if item.allowedAudioSpatializationFormats != formats {
            item.allowedAudioSpatializationFormats = formats
        }
    }
}
