#if canImport(AudioToolbox)
import AudioToolbox
#endif
#if canImport(AVFoundation)
import AVFoundation
#endif
#if canImport(CoreMedia)
import CoreMedia
#endif
#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif
import Foundation
#if canImport(ImageIO)
import ImageIO
#endif
import RevAMPedDomain

struct LocalMusicInspectionResult: Sendable {
    let metadata: LocalMusicMetadata
    let sourceFormat: AudioQuality
    let decoder: LocalMusicDecoderEvidence
    let duration: Double?
    let artwork: Data?
    let lyrics: String?
}

protocol LocalMusicInspecting: Sendable {
    func inspect(_ url: URL, control: ManagedOriginalControl) async throws -> LocalMusicInspectionResult
    func embedded(_ url: URL, control: ManagedOriginalControl) async throws -> (artwork: Data?, lyrics: String?)
}

#if canImport(AVFoundation)
/// AVFoundation objects stay on this worker. No output device or playback driver is created.
struct NativeLocalMusicInspector: LocalMusicInspecting {
    @concurrent func inspect(_ url: URL, control: ManagedOriginalControl) async throws -> LocalMusicInspectionResult {
        try control.check()
        let asset = AVURLAsset(url: url)
        do {
            guard try await !asset.load(.hasProtectedContent) else { throw LocalMusicImportError.protectedContent }
            guard try await asset.load(.isPlayable), let track = try await asset.loadTracks(withMediaType: .audio).first else {
                throw LocalMusicImportError.unsupportedDecoder
            }
            try control.check()
            let descriptions = try await track.load(.formatDescriptions)
            guard let description = descriptions.first,
                  let stream = CMAudioFormatDescriptionGetStreamBasicDescription(description)?.pointee,
                  stream.mSampleRate.isFinite, stream.mSampleRate > 0,
                  (1...64).contains(stream.mChannelsPerFrame) else { throw LocalMusicImportError.invalidMedia }
            var quality = AudioQuality(codec: Self.fourCC(stream.mFormatID), sampleRate: stream.mSampleRate,
                                       bitDepth: stream.mBitsPerChannel > 0 ? Int(stream.mBitsPerChannel) : nil,
                                       channels: Int(stream.mChannelsPerFrame))
            var audioFile: AudioFileID?
            if AudioFileOpenURL(url as CFURL, .readPermission, 0, &audioFile) == noErr, let file = audioFile {
                defer { AudioFileClose(file) }
                var format: UInt32 = 0; var size = UInt32(MemoryLayout<UInt32>.size)
                if AudioFileGetProperty(file, kAudioFilePropertyFileFormat, &size, &format) == noErr { quality.container = Self.fourCC(format) }
                var bitrate: UInt32 = 0; size = UInt32(MemoryLayout<UInt32>.size)
                if AudioFileGetProperty(file, kAudioFilePropertyBitRate, &size, &bitrate) == noErr, bitrate > 0 { quality.bitrateKbps = Int(bitrate / 1_000) }
            }
            let evidence = try await Self.probe(asset: asset, track: track, control: control)
            let seconds = try await asset.load(.duration).seconds
            let tags = try await Self.tags(asset, control: control)
            return LocalMusicInspectionResult(metadata: tags.metadata, sourceFormat: quality, decoder: evidence,
                                              duration: seconds.isFinite && seconds >= 0 ? seconds : nil, artwork: tags.artwork, lyrics: tags.lyrics)
        } catch {
            try control.check()
            if let safe = error as? LocalMusicImportError { throw safe }
            if error is CancellationError { throw LocalMusicImportError.cancelled }
            throw LocalMusicImportError.unsupportedDecoder
        }
    }

    @concurrent func embedded(_ url: URL, control: ManagedOriginalControl) async throws -> (artwork: Data?, lyrics: String?) {
        try control.check()
        let tags = try await Self.tags(AVURLAsset(url: url), control: control)
        return (tags.artwork, tags.lyrics)
    }

    nonisolated(nonsending) private static func probe(asset: AVAsset, track: AVAssetTrack, control: ManagedOriginalControl) async throws -> LocalMusicDecoderEvidence {
        let reader = try AVAssetReader(asset: asset)
        defer { reader.cancelReading() }
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsFloatKey: true, AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false
        ])
        guard reader.canAdd(output) else { throw LocalMusicImportError.unsupportedDecoder }
        let provider = reader.outputProvider(for: output)
        reader.timeRange = CMTimeRange(start: .zero, duration: CMTime(seconds: 1, preferredTimescale: 600))
        try reader.start()
        var frames = 0; var rate: Double = 0; var channels = 0
        while frames < 4_096 {
            try control.check()
            guard let readySample = try await provider.next() else { break }
            try control.check()
            try readySample.withUnsafeSampleBuffer { sample in
                guard let description = CMSampleBufferGetFormatDescription(sample),
                      let stream = CMAudioFormatDescriptionGetStreamBasicDescription(description)?.pointee,
                      stream.mFormatID == kAudioFormatLinearPCM, stream.mBitsPerChannel == 32,
                      (1...64).contains(stream.mChannelsPerFrame), stream.mSampleRate.isFinite && stream.mSampleRate > 0,
                      let block = CMSampleBufferGetDataBuffer(sample) else { throw LocalMusicImportError.invalidMedia }
                if frames > 0, (rate != stream.mSampleRate || channels != Int(stream.mChannelsPerFrame)) { throw LocalMusicImportError.invalidMedia }
                rate = stream.mSampleRate; channels = Int(stream.mChannelsPerFrame)
                let length = CMBlockBufferGetDataLength(block)
                let available = CMSampleBufferGetNumSamples(sample)
                let selected = min(4_096 - frames, available)
                guard available > 0, length <= 524_288, length >= selected * channels * 4 else { throw LocalMusicImportError.invalidMedia }
                let bytes = selected * channels * 4
                var decoded = Data(count: bytes)
                let status = decoded.withUnsafeMutableBytes { raw in CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: bytes, destination: raw.baseAddress!) }
                guard status == kCMBlockBufferNoErr else { throw LocalMusicImportError.invalidMedia }
                let valid = decoded.withUnsafeBytes { raw in
                    stride(from: 0, to: bytes, by: 4).allSatisfy { raw.loadUnaligned(fromByteOffset: $0, as: Float.self).isFinite }
                }
                guard valid else { throw LocalMusicImportError.invalidMedia }
                frames += selected
            }
        }
        try control.check()
        guard frames > 0, reader.status != .failed else { throw LocalMusicImportError.unsupportedDecoder }
        return .init(decodedFrames: frames, sampleRate: rate, channels: channels)
    }

    private static func tags(_ asset: AVAsset, control: ManagedOriginalControl) async throws -> (metadata: LocalMusicMetadata, artwork: Data?, lyrics: String?) {
        let common = try await asset.load(.commonMetadata)
        let all = try await asset.load(.metadata)
        // Accessors may allocate before returning. These caps bound processing/persistence,
        // and do not claim a bound on AVFoundation's earlier provider allocation.
        guard common.count <= 256, all.count <= 256 else { throw LocalMusicImportError.invalidMedia }
        var metadata = LocalMusicMetadata(); var artwork: Data?; var metadataLyrics: String?
        for item in common + all {
            try control.check()
            guard let identifier = item.identifier else { continue }
            if (identifier == .commonIdentifierArtwork || item.commonKey == .commonKeyArtwork), artwork == nil,
               let data = try await item.load(.dataValue), Self.validArtwork(data) { artwork = data; continue }
            guard let value = try await item.load(.stringValue) else { continue }
            if identifier == .iTunesMetadataLyrics {
                if !value.isEmpty, value.utf8.count <= 1_048_576 { metadataLyrics = metadataLyrics ?? value }
                continue
            }
            guard let text = Self.text(value) else { continue }
            if item.commonKey == .commonKeyTitle { metadata.title = metadata.title ?? text }
            if item.commonKey == .commonKeyArtist { metadata.artist = metadata.artist ?? text }
            if item.commonKey == .commonKeyAlbumName { metadata.album = metadata.album ?? text }
            switch identifier {
            case .commonIdentifierTitle: if metadata.title == nil { metadata.title = text }
            case .commonIdentifierArtist: if metadata.artist == nil { metadata.artist = text }
            case .commonIdentifierAlbumName: if metadata.album == nil { metadata.album = text }
            case .iTunesMetadataAlbumArtist, .id3MetadataBand: if metadata.albumArtist == nil { metadata.albumArtist = text }
            case .iTunesMetadataTrackNumber, .id3MetadataTrackNumber: metadata.trackNumber = metadata.trackNumber ?? Self.number(text)
            case .iTunesMetadataDiscNumber, .id3MetadataPartOfASet: metadata.discNumber = metadata.discNumber ?? Self.number(text)
            case .iTunesMetadataReleaseDate, .id3MetadataYear: metadata.year = metadata.year ?? Int(text.prefix(4))
            case .iTunesMetadataContentRating:
                if let advisory = ContentAdvisory(declaredText: text), metadata.advisory != .explicit {
                    metadata.advisory = advisory
                }
            case .iTunesMetadataUserGenre, .id3MetadataContentType: if !metadata.genres.contains(text) { metadata.genres.append(text) }
            default: break
            }
        }
        if let year = metadata.year, !(1...9_999).contains(year) { metadata.year = nil }
        let rawLyrics = try await asset.load(.lyrics) ?? metadataLyrics
        let lyrics: String?
        if let rawLyrics, !rawLyrics.isEmpty, rawLyrics.utf8.count <= 1_048_576,
           !rawLyrics.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) && $0 != "\n" && $0 != "\r" && $0 != "\t" }) { lyrics = rawLyrics }
        else { lyrics = nil }
        try control.check()
        guard metadata.isValid else { throw LocalMusicImportError.invalidMedia }
        return (metadata, artwork, lyrics)
    }
    private static func text(_ value: String) -> String? {
        let value = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return !value.isEmpty && value.utf8.count <= 65_536 && !value.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) ? value : nil
    }
    private static func number(_ value: String) -> Int? {
        guard let first = value.split(separator: "/").first, let number = Int(first), (1...1_000_000).contains(number) else { return nil }
        return number
    }
    private static func validArtwork(_ data: Data) -> Bool {
        guard !data.isEmpty, data.count <= 12 * 1_024 * 1_024,
              let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int, let height = properties[kCGImagePropertyPixelHeight] as? Int,
              width > 0, height > 0, width <= 16_384, height <= 16_384, Int64(width) * Int64(height) <= 64_000_000 else { return false }
        return true
    }
    private static func fourCC(_ value: UInt32) -> String? {
        String(bytes: [UInt8((value >> 24) & 255), UInt8((value >> 16) & 255), UInt8((value >> 8) & 255), UInt8(value & 255)], encoding: .ascii)?.trimmingCharacters(in: .whitespaces)
    }
}
#endif
