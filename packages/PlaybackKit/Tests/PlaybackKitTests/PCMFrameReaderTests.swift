import Foundation
import Testing
@testable import PlaybackKit

@Suite("Bounded PCM frame visits")
struct PCMFrameReaderTests {
    private func chunk(_ start: UInt64, _ frames: UInt64, bytes: Int) -> PreparedPCMChunk {
        .init(startFrame: start, frames: frames, bytes: Data(repeating: 0xA5, count: bytes))
    }

    private func reject(_ chunks: [PreparedPCMChunk], frames: UInt64, stride: UInt32 = 4,
                        start: UInt64 = 0, count: UInt64 = 1) {
        var calls = 0
        let accepted = PCMFrameReader.visit(chunks: chunks, frames: frames, bytesPerFrame: stride,
                                            start: start, count: count) { _, _ in
            calls += 1
            return true
        }
        #expect(!accepted && calls == 0, "frames \(frames), stride \(stride), start \(start), count \(count)")
    }

    @Test(arguments: [4, 8, 12, 16, 20, 24, 28, 32])
    func absoluteOffsetsAndOriginalBytesAcrossSlicedChunks(stride: Int) {
        let frames = 12_311
        var reference = Data(count: frames * stride)
        // Keep authored zeros at both ends and across a one-frame chunk.
        for frame in 3..<(frames - 2) where !(4_091..<4_097).contains(frame) {
            for lane in 0..<stride {
                let value = (frame * 37) ^ (frame >> 5) ^ (lane * 73)
                reference[frame * stride + lane] = UInt8(truncatingIfNeeded: value)
            }
        }
        let padded = Data(repeating: 0xC3, count: 19) + reference + Data(repeating: 0xDC, count: 7)
        let cuts = [0, 4_093, 4_094, 12_301, frames]
        let chunks = zip(cuts, cuts.dropFirst()).map { start, end in
            PreparedPCMChunk(startFrame: UInt64(start), frames: UInt64(end - start),
                             bytes: padded[(19 + start * stride)..<(19 + end * stride)])
        }
        #expect(chunks.allSatisfy { $0.bytes.startIndex > 0 })
        for range in [0..<frames, 4_089..<4_103, 4_093..<4_094, 4_095..<8_192,
                      12_300..<frames, 7..<7, frames..<frames] {
            var cursor = range.lowerBound
            let ok = PCMFrameReader.visit(chunks: chunks, frames: UInt64(frames), bytesPerFrame: UInt32(stride),
                                          start: UInt64(cursor), count: UInt64(range.count)) { offset, bytes in
                guard Int(offset) == cursor, !bytes.isEmpty, bytes.count.isMultiple(of: stride),
                      bytes.count <= 4_096 * stride else { return false }
                let next = cursor + bytes.count / stride
                guard next <= range.upperBound,
                      bytes.elementsEqual(reference[(cursor * stride)..<(next * stride)]) else { return false }
                cursor = next
                return true
            }
            #expect(ok && cursor == range.upperBound, "stride \(stride), frames \(range)")
        }
    }

    @Test func validatesTheWholeExtentBeforeVisitingEvenOneFrame() {
        let prefix = chunk(0, 2, bytes: 8)
        let tail = chunk(2, 2, bytes: 8)
        reject([], frames: 0, count: 0)
        reject([chunk(0, 0, bytes: 0)], frames: 0, count: 0)
        reject([chunk(1, 2, bytes: 8)], frames: 2)
        reject([prefix, chunk(2, 0, bytes: 0), tail], frames: 4)
        reject([prefix, tail], frames: 3)
        reject([prefix, tail], frames: 5)
        for last in [chunk(1, 2, bytes: 8), chunk(3, 2, bytes: 8), chunk(2, 2, bytes: 7),
                     chunk(2, 2, bytes: 9), chunk(2, .max, bytes: 8), chunk(.max, 2, bytes: 8)] {
            reject([prefix, last], frames: 4)
            reject([prefix, last], frames: 4, start: 4, count: 0)
        }
    }

    @Test func rejectsInvalidWidthsRangesAndArithmeticOverflow() {
        for width in 0...36 where width == 0 || width > 32 || !width.isMultiple(of: 4) {
            reject([chunk(0, 1, bytes: width)], frames: 1, stride: UInt32(width))
        }
        let valid = [chunk(0, 4, bytes: 16)]
        reject(valid, frames: 4, stride: .max)
        reject(valid, frames: 4, start: 5, count: 0)
        reject(valid, frames: 4, start: 4)
        reject(valid, frames: 4, start: 2, count: 3)
        reject(valid, frames: 4, start: .max, count: 2)
        reject(valid, frames: 4, start: 1, count: .max)
        let overflow = UInt64.max / 4 + 1
        reject([chunk(0, overflow, bytes: 0)], frames: overflow)
        reject([chunk(0, .max, bytes: 4)], frames: .max)
    }

    @Test(arguments: [4, 32])
    func exactByteAndChunkLimitsApplyToTheWholeInput(stride: Int) {
        // Shared backing keeps the fixture small while its logical extent is 32 MiB.
        let payload = Data(repeating: 0xA5, count: 32 * 1_024 * 1_024 / 256)
        let perChunk = UInt64(payload.count / stride)
        let frames = 256 * perChunk
        var chunks = (0..<256).map {
            PreparedPCMChunk(startFrame: UInt64($0) * perChunk, frames: perChunk, bytes: payload)
        }
        var calls = 0
        let ok = PCMFrameReader.visit(chunks: chunks, frames: frames, bytesPerFrame: UInt32(stride),
                                      start: frames - 1, count: 1) { offset, bytes in
            calls += 1
            return UInt64(offset) == frames - 1 && bytes.count == stride && bytes.allSatisfy { $0 == 0xA5 }
        }
        #expect(ok && calls == 1)
        chunks[255] = chunk(255 * perChunk, perChunk + 1, bytes: payload.count + stride)
        reject(chunks, frames: frames + 1, stride: UInt32(stride))
        let small = (0..<257).map { chunk(UInt64($0), 1, bytes: stride) }
        reject(small, frames: 257, stride: UInt32(stride))
    }

    @Test func visitorRefusalAndThrownErrorsStopImmediately() {
        enum Refusal: Error, Equatable { case sink(Int) }
        let input = [chunk(0, 8_193, bytes: 8_193 * 4)]
        var calls = 0
        let accepted = PCMFrameReader.visit(chunks: input, frames: 8_193, bytesPerFrame: 4,
                                            start: 0, count: 8_193) { _, _ in
            calls += 1
            return calls < 2
        }
        #expect(!accepted && calls == 2)
        calls = 0
        #expect(throws: Refusal.sink(2)) {
            _ = try PCMFrameReader.visit(chunks: input, frames: 8_193, bytesPerFrame: 4,
                                         start: 0, count: 8_193) { _, _ in
                calls += 1
                if calls == 2 { throw Refusal.sink(calls) }
                return true
            }
        }
        #expect(calls == 2)
    }

    @Test func cancellationBeforeDuringAndAtTheFinalVisit() async {
        let input = [chunk(0, 4_097, bytes: 4_097 * 4)]
        for (before, count) in [(true, 1), (false, 4_097), (false, 1)] {
            // Cancel only the child, synchronously on the requested side of the callback.
            let (ok, calls) = await Task {
                if before { withUnsafeCurrentTask { $0?.cancel() } }
                var visited = 0
                let accepted = PCMFrameReader.visit(chunks: input, frames: 4_097, bytesPerFrame: 4,
                                                    start: 0, count: UInt64(count)) { _, _ in
                    visited += 1
                    withUnsafeCurrentTask { $0?.cancel() }
                    return true
                }
                return (accepted, visited)
            }.value
            #expect(!ok && calls == (before ? 0 : 1))
        }
    }
}
