import Foundation

struct PreparedPCMChunk: Sendable {
    let startFrame: UInt64
    let frames: UInt64
    let bytes: Data
}

/// Control-side access to a bounded, interleaved 32-bit PCM window. Offsets
/// count frames from the start of this window. Callers own its reservation,
/// source lease, and evidence of presentation origin and length.
enum PCMFrameReader {
    private static let maximumBytes: UInt64 = 32 * 1_024 * 1_024

    /// Validate all chunks before touching even a prefix. Subtraction bounds
    /// the following additions and byte products, including on 32-bit hosts.
    static func validatedSize(chunks: [PreparedPCMChunk], frames: UInt64, bytesPerFrame: UInt32) -> Int? {
        let stride = UInt64(bytesPerFrame)
        guard (1...256).contains(chunks.count), (4...32).contains(stride), stride.isMultiple(of: 4),
              frames > 0, frames <= maximumBytes / stride else { return nil }
        var next: UInt64 = 0
        for chunk in chunks {
            guard chunk.startFrame == next, chunk.frames > 0, chunk.frames <= frames - next,
                  chunk.bytes.count == Int(chunk.frames * stride) else { return nil }
            next += chunk.frames
        }
        return next == frames ? Int(frames * stride) : nil
    }

    /// Visit [start, start + count) in frame order without copying or retaining
    /// samples. A sink must discard its partial work on refusal or cancellation.
    static func visit(chunks: [PreparedPCMChunk], frames: UInt64, bytesPerFrame: UInt32,
                      start: UInt64, count: UInt64,
                      _ body: (UInt32, UnsafeRawBufferPointer) throws -> Bool) rethrows -> Bool {
        guard !Task.isCancelled, start <= frames, count <= frames - start,
              validatedSize(chunks: chunks, frames: frames, bytesPerFrame: bytesPerFrame) != nil else { return false }
        let end = start + count
        let stride = Int(bytesPerFrame)
        var cursor = start
        for chunk in chunks {
            if cursor == end { break }
            let limit = min(end, chunk.startFrame + chunk.frames)
            if cursor >= limit { continue }
            let accepted = try chunk.bytes.withUnsafeBytes { (source: UnsafeRawBufferPointer) in
                while cursor < limit {
                    let n = min(limit - cursor, 4_096)
                    let first = Int(cursor - chunk.startFrame) * stride
                    let last = first + Int(n) * stride
                    guard !Task.isCancelled,
                          try body(UInt32(cursor), UnsafeRawBufferPointer(rebasing: source[first..<last])) else {
                        return false
                    }
                    cursor += n
                }
                return true
            }
            if !accepted { return false }
        }
        return cursor == end && !Task.isCancelled
    }
}
