import AVFoundation
import CryptoKit
import Foundation

// C03.2: an offline scheduling experiment, deliberately outside production targets.
// No audio device is opened: capture comes directly from manual renderOffline calls.

enum ProbeError: Error { case invalid(String) }

struct CaseEvidence: Codable {
    let name: String
    let sampleRate: Double
    let channels: Int
    let renderBlockFrames: Int
    let expectedFrames: Int
    let capturedFrames: Int
    let maximumAbsoluteError: Double
    let differentSamples: Int
    let firstDifferentFrame: Int?
    let lastDifferentFrame: Int?
    let outputPeak: Double
    let referenceSHA256: String
    let capturedSHA256: String
    let passed: Bool
    let notes: String
}

struct Report: Codable {
    let packet: String
    let capturedAt: String
    let host: String
    let scope: String
    let cases: [CaseEvidence]
    let limitations: [String]
}

struct StereoPCM {
    var left: [Float]
    var right: [Float]
    var count: Int { left.count }

    static func silence(_ count: Int) -> Self {
        Self(left: Array(repeating: 0, count: count), right: Array(repeating: 0, count: count))
    }

    func slice(_ range: Range<Int>) -> Self {
        Self(left: Array(left[range]), right: Array(right[range]))
    }

    func appending(_ next: Self) -> Self {
        Self(left: left + next.left, right: right + next.right)
    }

    var serialized: Data {
        var samples = [Float]()
        samples.reserveCapacity(count * 2)
        for frame in 0..<count { samples.append(left[frame]); samples.append(right[frame]) }
        return samples.withUnsafeBytes { Data($0) }
    }

    var sha256: String { SHA256.hash(data: serialized).map { String(format: "%02x", $0) }.joined() }
}

@MainActor
final class OfflineGraph {
    let engine = AVAudioEngine()
    let voices: [AVAudioPlayerNode]
    let format: AVAudioFormat
    let blockFrames: Int
    private let renderBuffer: AVAudioPCMBuffer
    // Keep scheduled buffers alive for the entire experiment; production needs bounded leases.
    private var scheduledBuffers: [AVAudioPCMBuffer] = []

    init(sampleRate: Double, blockFrames: Int, voices: Int) throws {
        guard let format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 2),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(blockFrames)) else {
            throw ProbeError.invalid("Could not construct PCM format")
        }
        self.format = format
        self.blockFrames = blockFrames
        self.renderBuffer = buffer
        self.voices = (0..<voices).map { _ in AVAudioPlayerNode() }
        for voice in self.voices {
            engine.attach(voice)
            try engine.connectNode(voice, to: engine.mainMixerNode, format: format)
        }
        engine.mainMixerNode.outputVolume = 1
        try engine.enableManualRenderingMode(.offline, format: format, maximumFrameCount: AVAudioFrameCount(blockFrames))
        engine.prepare()
        try engine.start()
    }

    func schedule(_ pcm: StereoPCM, voice: Int = 0, sampleTime: Int? = nil) throws {
        guard pcm.count > 0, let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(pcm.count)),
              let data = buffer.floatChannelData else { throw ProbeError.invalid("Could not prepare PCM buffer") }
        buffer.frameLength = AVAudioFrameCount(pcm.count)
        pcm.left.withUnsafeBufferPointer { data[0].update(from: $0.baseAddress!, count: pcm.count) }
        pcm.right.withUnsafeBufferPointer { data[1].update(from: $0.baseAddress!, count: pcm.count) }
        scheduledBuffers.append(buffer)
        let time = sampleTime.map { AVAudioTime(sampleTime: AVAudioFramePosition($0), atRate: format.sampleRate) }
        voices[voice].scheduleBuffer(buffer, at: time, options: [], completionHandler: nil)
    }

    func startVoices() throws { for voice in voices { try voice.playAudio() } }

    func render(frames: Int) throws -> StereoPCM {
        var result = StereoPCM(left: [], right: [])
        result.left.reserveCapacity(frames)
        result.right.reserveCapacity(frames)
        var attempts = 0
        while result.count < frames {
            attempts += 1
            guard attempts <= frames + 100 else { throw ProbeError.invalid("Unbounded manual-render retry") }
            let count = AVAudioFrameCount(min(blockFrames, frames - result.count))
            let status = try engine.renderOffline(count, to: renderBuffer)
            switch status {
            case .success:
                guard let data = renderBuffer.floatChannelData,
                      renderBuffer.frameLength == count else { throw ProbeError.invalid("Short success buffer") }
                result.left.append(contentsOf: UnsafeBufferPointer(start: data[0], count: Int(count)))
                result.right.append(contentsOf: UnsafeBufferPointer(start: data[1], count: Int(count)))
            case .cannotDoInCurrentContext: continue
            case .insufficientDataFromInputNode: throw ProbeError.invalid("Unexpected input-node dependency")
            case .error: throw ProbeError.invalid("Manual rendering failed")
            @unknown default: throw ProbeError.invalid("Unknown manual-render status")
            }
        }
        return result
    }

    func stop() { for voice in voices { voice.stop() }; engine.stop() }
}

@main
@MainActor
struct TransitionProbe {
    static func main() throws {
        let output = URL(fileURLWithPath: CommandLine.arguments.dropFirst().first ?? ".build/transition-evidence", isDirectory: true)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        var cases: [CaseEvidence] = []
        for sampleRate in [44_100.0, 48_000.0, 96_000.0] {
            for blockFrames in [64, 257, 1_024] {
                cases.append(try contiguous(sampleRate: sampleRate, blockFrames: blockFrames, output: output))
            }
        }
        cases.append(try chunked(output: output))
        cases.append(try adjacentVoices(output: output))
        cases.append(try overlap(output: output, protectHeadroom: true, correlated: false))
        cases.append(try overlap(output: output, protectHeadroom: true, correlated: true))
        cases.append(try overlap(output: output, protectHeadroom: false, correlated: true))
        cases.append(try pauseResume(output: output))
        cases.append(try stalledNextSource(output: output, resetAfterStall: false))
        cases.append(try stalledNextSource(output: output, resetAfterStall: false, prepareBeforeRender: true))
        cases.append(try stalledNextSource(output: output, resetAfterStall: true))
        let report = Report(packet: "C03.2 native PCM transition scheduling spike",
            capturedAt: ISO8601DateFormatter().string(from: Date()),
            host: ProcessInfo.processInfo.operatingSystemVersionString,
            scope: "Offline AVAudioEngine output buffers; generated stereo Float32 PCM; no device output, codec decode, network, or production integration",
            cases: cases,
            limitations: [
                "Generated and fully prebuffered PCM is not a streaming or codec-trim qualification.",
                "No physical output, iOS runtime, background/lock, route change, or power/CPU qualification.",
                "All sources in each case share a known rate and channel layout; mixed-rate conversion is unqualified.",
                "Envelopes are prepared in buffers outside rendering; production needs a bounded scheduling and source-lease layer.",
                "The fixed -3.01 dB overlap headroom candidate is applied across both entire test voices; adaptive headroom ramps and interaction with EQ/normalization are unqualified.",
                "Captured CAF files and native Float32 hashes are local evidence, not bit-perfect hardware claims.",
                "AVPlayer resource-loader streaming remains the production path; this spike changes no app playback behavior."
            ])
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(report).write(to: output.appendingPathComponent("results.json"), options: .atomic)
        for result in cases {
            print("\(result.passed ? "PASS" : "FAIL") \(result.name): frames=\(result.capturedFrames), error=\(result.maximumAbsoluteError), differing=\(result.differentSamples), peak=\(result.outputPeak)")
        }
        let required = cases.filter { !$0.name.hasPrefix("unsafe-") }
        guard required.allSatisfy(\.passed) else { throw ProbeError.invalid("One or more required capture comparisons failed") }
    }

    static func reference(frames: Int, seed: UInt32 = 0x12345678) -> StereoPCM {
        // Deterministic, independently identifiable samples expose insertions, drops and repeats.
        var state = seed
        var pcm = StereoPCM(left: [], right: [])
        for _ in 0..<frames {
            state = 1_664_525 &* state &+ 1_013_904_223
            pcm.left.append(Float(Int32(bitPattern: state)) / Float(Int32.max) * 0.4)
            state = 1_664_525 &* state &+ 1_013_904_223
            pcm.right.append(Float(Int32(bitPattern: state)) / Float(Int32.max) * 0.4)
        }
        return pcm
    }

    static func contiguous(sampleRate: Double, blockFrames: Int, output: URL) throws -> CaseEvidence {
        let source = reference(frames: 96_013)
        let boundary = 47_993
        let graph = try OfflineGraph(sampleRate: sampleRate, blockFrames: blockFrames, voices: 1)
        defer { graph.stop() }
        try graph.schedule(source.slice(0..<boundary))
        try graph.schedule(source.slice(boundary..<source.count))
        try graph.startVoices()
        let captured = try graph.render(frames: source.count + 512)
        return try compare(name: "adjacent-\(Int(sampleRate))-block\(blockFrames)", expected: source.appending(.silence(512)),
            captured: captured, rate: sampleRate, block: blockFrames, output: output,
            notes: "Two separately scheduled buffers, nil continuation timestamp, boundary 47993; exact reference plus 512-frame silent tail.")
    }

    static func chunked(output: URL) throws -> CaseEvidence {
        let source = reference(frames: 96_013)
        let graph = try OfflineGraph(sampleRate: 48_000, blockFrames: 257, voices: 1)
        defer { graph.stop() }
        var start = 0
        let chunks = [37, 1_009, 257, 4_096]
        var index = 0
        while start < source.count {
            let end = min(source.count, start + chunks[index % chunks.count])
            try graph.schedule(source.slice(start..<end), sampleTime: start)
            index += 1; start = end
        }
        try graph.startVoices()
        return try compare(name: "explicit-clock-chunks", expected: source, captured: graph.render(frames: source.count),
            rate: 48_000, block: 257, output: output, notes: "Many nonaligned PCM chunks scheduled at explicit player sample times.")
    }

    static func adjacentVoices(output: URL) throws -> CaseEvidence {
        let source = reference(frames: 96_013)
        let boundary = 47_993
        let graph = try OfflineGraph(sampleRate: 48_000, blockFrames: 257, voices: 2)
        defer { graph.stop() }
        try graph.schedule(source.slice(0..<boundary), voice: 0, sampleTime: 0)
        try graph.schedule(source.slice(boundary..<source.count), voice: 1, sampleTime: boundary)
        try graph.startVoices()
        return try compare(name: "two-voice-adjacent", expected: source, captured: graph.render(frames: source.count),
            rate: 48_000, block: 257, output: output, notes: "Separate voices on one engine clock; second starts at sample47993; no overlapping samples.")
    }

    static func overlap(output: URL, protectHeadroom: Bool, correlated: Bool) throws -> CaseEvidence {
        let lengthA = 48_000, lengthB = 40_007, overlap = 6_001
        let startB = lengthA - overlap, outputLength = startB + lengthB
        let sourceA = correlated ? StereoPCM(left: Array(repeating: 0.95, count: lengthA), right: Array(repeating: 0.95, count: lengthA)) : reference(frames: lengthA)
        let sourceB = correlated ? StereoPCM(left: Array(repeating: 0.95, count: lengthB), right: Array(repeating: 0.95, count: lengthB)) : reference(frames: lengthB, seed: 0x87654321)
        let headroom = protectHeadroom ? 1 / sqrt(2.0) : 1
        var outgoing = sourceA, incoming = sourceB
        for frame in 0..<lengthA {
            let position = Double(frame - startB) / Double(overlap - 1)
            let gain = headroom * (frame >= startB ? cos(.pi / 2 * position) : 1)
            outgoing.left[frame] *= Float(gain); outgoing.right[frame] *= Float(gain)
        }
        for frame in 0..<lengthB {
            let gain = headroom * (frame < overlap ? sin(.pi / 2 * Double(frame) / Double(overlap - 1)) : 1)
            incoming.left[frame] *= Float(gain); incoming.right[frame] *= Float(gain)
        }
        // Independently construct the expected timeline from unmodified source samples.
        var expected = StereoPCM.silence(outputLength)
        for frame in 0..<outputLength {
            let inOverlap = frame >= startB && frame < lengthA
            let theta = inOverlap ? .pi * Double(frame - startB) / Double(2 * (overlap - 1)) : 0
            let gainA = Float(headroom * (inOverlap ? cos(theta) : 1))
            let gainB = Float(headroom * (inOverlap ? sin(theta) : 1))
            if frame < lengthA {
                expected.left[frame] += sourceA.left[frame] * gainA
                expected.right[frame] += sourceA.right[frame] * gainA
            }
            if frame >= startB {
                expected.left[frame] += sourceB.left[frame - startB] * gainB
                expected.right[frame] += sourceB.right[frame - startB] * gainB
            }
        }
        let graph = try OfflineGraph(sampleRate: 48_000, blockFrames: 257, voices: 2)
        defer { graph.stop() }
        try graph.schedule(outgoing, voice: 0, sampleTime: 0)
        try graph.schedule(incoming, voice: 1, sampleTime: startB)
        try graph.startVoices()
        let captured = try graph.render(frames: outputLength)
        let peak = (captured.left + captured.right).map { abs(Double($0)) }.max() ?? 0
        guard !correlated || (protectHeadroom ? peak <= 0.951 : peak > 1.34) else {
            throw ProbeError.invalid("Correlated-signal headroom check failed")
        }
        return try compare(name: "overlap-\(correlated ? "correlated" : "independent")-\(protectHeadroom ? "protected" : "unprotected")",
            expected: expected, captured: captured, rate: 48_000, block: 257, output: output,
            notes: "6001 sample equal-power overlap; incoming start41999; entire voices gain\(headroom). Unprotected case intentionally proves coherent equal-power sum exceeds full scale.", tolerance: 0.0000002)
    }

    static func pauseResume(output: URL) throws -> CaseEvidence {
        let source = reference(frames: 48_013)
        let graph = try OfflineGraph(sampleRate: 48_000, blockFrames: 257, voices: 1)
        defer { graph.stop() }
        try graph.schedule(source.slice(0..<24_007))
        try graph.schedule(source.slice(24_007..<source.count))
        try graph.startVoices()
        let first = try graph.render(frames: 12_001)
        let before = graph.engine.manualRenderingSampleTime
        graph.engine.pause()
        guard graph.engine.manualRenderingSampleTime == before else { throw ProbeError.invalid("Pause moved render clock") }
        try graph.engine.start()
        let remainder = try graph.render(frames: source.count - first.count)
        return try compare(name: "engine-pause-resume", expected: source, captured: first.appending(remainder),
            rate: 48_000, block: 257, output: output,
            notes: "Whole-engine pause after sample12001; render sample clock and prepared following buffer retained on resume; wall-clock output untested.")
    }

    static func stalledNextSource(output: URL, resetAfterStall: Bool, prepareBeforeRender: Bool = false) throws -> CaseEvidence {
        let first = reference(frames: 24_007), second = reference(frames: 12_001, seed: 0x654321)
        let stall = 777
        let graph = try OfflineGraph(sampleRate: 48_000, blockFrames: 257, voices: 1)
        defer { graph.stop() }
        try graph.schedule(first, sampleTime: 0)
        try graph.startVoices()
        let prefix = try graph.render(frames: first.count + stall)
        if resetAfterStall {
            graph.engine.pause()
            graph.voices[0].stop()
            graph.engine.reset()
            try graph.schedule(second, sampleTime: 0)
            try graph.engine.start()
            try graph.startVoices()
        } else {
            try graph.schedule(second, sampleTime: first.count + stall)
            if prepareBeforeRender { graph.voices[0].prepare(withFrameCount: AVAudioFrameCount(second.count)) }
        }
        let suffix = try graph.render(frames: second.count)
        return try compare(name: resetAfterStall ? "late-source-reset-recovery" : (prepareBeforeRender ? "unsafe-late-source-explicit-prepare" : "unsafe-late-source-current-time-requeue"), expected: first.appending(.silence(stall)).appending(second),
            captured: prefix.appending(suffix), rate: 48_000, block: 257, output: output,
            notes: resetAfterStall
                ? "Preserve current track, declare777-frame buffering silence, pause/stop/reset whole graph and reanchor incoming source at new player time0. Discontinuity recovery, not gapless."
                : (prepareBeforeRender ? "After starvation, explicitly prepare the scheduled source before resuming manual rendering; preparation is on control thread."
                    : "Negative control: schedule at current manualRenderingSampleTime after starvation without explicit preparation. Scheduling/readiness latency can lose incoming frames in fast offline rendering. A reported FAIL is preserved evidence against this approach; precise internal cause is unproven."))
    }

    static func compare(name: String, expected: StereoPCM, captured: StereoPCM, rate: Double, block: Int,
                        output: URL, notes: String, tolerance: Double = 0) throws -> CaseEvidence {
        guard expected.count == captured.count else { throw ProbeError.invalid("Capture frame count mismatch") }
        var maximumError = 0.0, peak = 0.0
        var differences = 0
        var firstDifference: Int?
        var lastDifference: Int?
        for (reference, result) in [(expected.left, captured.left), (expected.right, captured.right)] {
            for index in reference.indices {
                maximumError = max(maximumError, abs(Double(reference[index]) - Double(result[index])))
                peak = max(peak, abs(Double(result[index])))
                if reference[index].bitPattern != result[index].bitPattern {
                    differences += 1
                    firstDifference = min(firstDifference ?? index, index)
                    lastDifference = max(lastDifference ?? index, index)
                }
            }
        }
        guard let format = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 2),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(captured.count)),
              let data = buffer.floatChannelData else { throw ProbeError.invalid("Capture serialization allocation failed") }
        buffer.frameLength = AVAudioFrameCount(captured.count)
        captured.left.withUnsafeBufferPointer { data[0].update(from: $0.baseAddress!, count: captured.count) }
        captured.right.withUnsafeBufferPointer { data[1].update(from: $0.baseAddress!, count: captured.count) }
        var settings = format.settings; settings[AVLinearPCMIsNonInterleaved] = false
        let file = try AVAudioFile(forWriting: output.appendingPathComponent(name + ".caf"), settings: settings)
        try file.write(from: buffer)
        return CaseEvidence(name: name, sampleRate: rate, channels: 2, renderBlockFrames: block,
            expectedFrames: expected.count, capturedFrames: captured.count, maximumAbsoluteError: maximumError,
            differentSamples: differences, firstDifferentFrame: firstDifference, lastDifferentFrame: lastDifference,
            outputPeak: peak, referenceSHA256: expected.sha256, capturedSHA256: captured.sha256,
            passed: maximumError <= tolerance, notes: notes)
    }
}
