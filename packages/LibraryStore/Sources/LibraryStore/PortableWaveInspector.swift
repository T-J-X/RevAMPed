#if os(Linux)
import Foundation
import Glibc
import RevAMPedDomain

/// A deliberately narrow decoder for synthetic, uncompressed RIFF PCM16/24/32 in
/// cloud verification. Apple continues to use its native inspector and probes.
/// Unknown, compressed, protected, extended or truncated files are rejected.
struct PortableWaveInspector: LocalMusicInspecting {
    @concurrent func inspect(_ url: URL, control: ManagedOriginalControl) async throws -> LocalMusicInspectionResult {
        try control.check()
        guard url.isFileURL, !url.path.utf8.contains(0) else { throw LocalMusicImportError.accessUnavailable }
        let fd = open(url.path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
        guard fd >= 0 else { throw LocalMusicImportError.accessUnavailable }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG, info.st_size >= 46 else {
            throw LocalMusicImportError.unsupportedDecoder
        }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: false)
        let header = try handle.read(upToCount: 44) ?? Data()
        func u16(_ start: Int) -> Int { Int(header[start]) | Int(header[start + 1]) << 8 }
        func u32(_ start: Int) -> Int { u16(start) | u16(start + 2) << 16 }
        guard header.count == 44, header[0..<4].elementsEqual("RIFF".utf8),
              u32(4) == info.st_size - 8, header[8..<16].elementsEqual("WAVEfmt ".utf8),
              u32(16) == 16, u16(20) == 1, [16, 24, 32].contains(u16(34)), header[36..<40].elementsEqual("data".utf8),
              u32(40) == info.st_size - 44 else { throw LocalMusicImportError.unsupportedDecoder }
        let channels = u16(22), rate = u32(24), stride = u16(32), bytes = u32(40)
        let depth = u16(34), bytesPerSample = depth / 8
        guard (1...8).contains(channels), (8_000...384_000).contains(rate), stride == bytesPerSample * channels,
              u32(28) == rate * stride, bytes.isMultiple(of: stride) else { throw LocalMusicImportError.invalidMedia }
        let frames = min(bytes / stride, 4_096)
        let body = try handle.read(upToCount: frames * stride) ?? Data()
        guard frames > 0, body.count == frames * stride else { throw LocalMusicImportError.invalidMedia }
        // Decode a bounded prefix into normalized samples. No output device is opened.
        var peak: Double = 0
        for offset in Swift.stride(from: 0, to: body.count, by: bytesPerSample) {
            if offset.isMultiple(of: 1_024 * bytesPerSample) { try control.check() }
            let sample = Self.sample(body, at: offset, bytes: bytesPerSample)
            peak = max(peak, abs(sample))
        }
        var final = stat()
        guard peak.isFinite, peak <= 1, fstat(fd, &final) == 0, ManagedOriginal.sameFile(info, final) else {
            throw LocalMusicImportError.changedInput
        }
        return .init(metadata: .init(), sourceFormat: .init(codec: "lpcm", container: "WAVE",
                     sampleRate: Double(rate), bitDepth: depth, channels: channels, bitrateKbps: 8 * rate * stride / 1_000),
                     decoder: .init(backend: "RevAMPedPCM\(depth)", decodedFrames: frames, sampleRate: Double(rate), channels: channels),
                     duration: Double(bytes / stride) / Double(rate), artwork: nil, lyrics: nil)
    }

    /// A packed 24-bit value need not be aligned to any Swift integer width.
    /// Shift its sign bit into bit 31 before normalizing in Double precision.
    static func sample(_ data: Data, at offset: Int, bytes: Int) -> Double {
        precondition((2...4).contains(bytes) && offset >= data.startIndex && offset <= data.endIndex - bytes)
        var aligned = UInt32(0)
        for index in 0..<bytes {
            aligned |= UInt32(data[offset + index]) << (8 * (index + 4 - bytes))
        }
        return Double(Int32(bitPattern: aligned)) / 2_147_483_648
    }

    @concurrent func embedded(_ url: URL, control: ManagedOriginalControl) async throws -> (artwork: Data?, lyrics: String?) {
        _ = try await inspect(url, control: control)
        return (nil, nil)
    }
}
#endif
