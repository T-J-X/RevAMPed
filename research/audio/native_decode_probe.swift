import AVFoundation
import Foundation

struct Result: Codable {
    let path: String
    var status: String
    var frames: Int64?
    var sampleRate: Double?
    var channels: UInt32?
    var allFinite: Bool?
    var seekVerified: Bool?
    var maxReferenceError: Double?
}
let directory = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
let referenceURL = directory.appendingPathComponent("reference.wav")
func decode(_ url: URL) throws -> (AVAudioFile, [Float]) {
    let file = try AVAudioFile(forReading: url)
    guard file.processingFormat.channelCount == 1, file.length < 1_000_000,
          let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 4096) else { throw NSError(domain: "probe", code: 1) }
    var samples: [Float] = []
    while file.framePosition < file.length {
        try file.read(into: buffer)
        guard buffer.frameLength > 0, let values = buffer.floatChannelData?[0] else { break }
        samples.append(contentsOf: UnsafeBufferPointer(start: values, count: Int(buffer.frameLength)))
    }
    return (file, samples)
}
let (_, reference) = try decode(referenceURL)
var results: [Result] = []
for path in CommandLine.arguments.dropFirst(2) {
    do {
        let (file, samples) = try decode(directory.appendingPathComponent(path))
        var seekVerified = false
        if samples.count > 2000, let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 32) {
            file.framePosition = 1000
            try file.read(into: buffer, frameCount: 32)
            if let values = buffer.floatChannelData?[0], buffer.frameLength == 32 {
                seekVerified = (0..<32).allSatisfy { abs(values[$0] - samples[1000 + $0]) < 0.0001 }
            }
        }
        let error: Double? = samples.count == reference.count && file.processingFormat.sampleRate == 44_100 ? zip(samples, reference).map { abs(Double($0)-Double($1)) }.max() : nil
        results.append(.init(path: path, status: "decoded", frames: Int64(samples.count), sampleRate: file.processingFormat.sampleRate, channels: file.processingFormat.channelCount, allFinite: samples.allSatisfy(\.isFinite), seekVerified: seekVerified, maxReferenceError: error))
    } catch {
        results.append(.init(path: path, status: "native decode failed (\((error as NSError).domain):\((error as NSError).code))"))
    }
}
let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
try encoder.encode(results).write(to: directory.appendingPathComponent("results.json"))
