import Foundation

/// Synthetic codec harness only. Accept the two verified presentation sizes
/// on stdin. No file, device, credential or network path is accepted.
@main
enum PCMWindowProbe {
    private enum Invalid: Error { case input }

    private static func window() throws -> Data {
        let args = CommandLine.arguments
        guard args.count == 6,
              let rate = Int(args[1]), [44_100, 48_000, 88_200, 96_000, 192_000].contains(rate),
              let channels = Int(args[2]), (1...2).contains(channels),
              let frames = Int(args[3]), [8_191, 11_027].contains(frames),
              let start = UInt64(args[4]), let count = UInt64(args[5]) else { throw Invalid.input }
        let stride = 4 * channels
        let size = frames * stride
        var input = Data()
        while let next = try FileHandle.standardInput.read(upToCount: size + 1 - input.count), !next.isEmpty {
            input.append(next)
            guard input.count <= size else { throw Invalid.input }
        }
        guard input.count == size else { throw Invalid.input }

        let cuts = [0, 257, 1_024, 4_096, frames]
        let chunks = zip(cuts, cuts.dropFirst()).map { a, b in
            PreparedPCMChunk(startFrame: UInt64(a), frames: UInt64(b - a),
                             bytes: input[(a * stride)..<(b * stride)])
        }
        var output = Data()
        let success = PCMFrameReader.visit(chunks: chunks, frames: UInt64(frames), bytesPerFrame: UInt32(stride),
                                           start: start, count: count) { frame, bytes in
            guard UInt64(frame) == start + UInt64(output.count / stride) else { return false }
            output.append(contentsOf: bytes)
            return true
        }
        guard success, UInt64(output.count / stride) == count else { throw Invalid.input }
        return output
    }

    static func main() {
        do { try FileHandle.standardOutput.write(contentsOf: window()) }
        catch { exit(1) }
    }
}
