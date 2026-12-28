#if os(Linux)
import AudioDSP
import Foundation
import RevAMPedDomain
@testable import PlaybackKit

// Linux fixture only. The original managed file loader remains the sole
// registered byte borrower. Decode the tiny WAVs created by PCMFiniteProof
// with the system reference tool. This code never ships in a player target.
@MainActor final class PreparedPlaybackAssetFactory {
    private let budget = PreparedPCMResidencyBudget()
    var retainedPCMBytes: Int { budget.retainedBytes }

    func prepare(claim: PlaybackSourceClaim, isCurrent: @MainActor () -> Bool) async throws -> PreparedPlaybackAsset {
        guard isCurrent(), claim.acquisition.holdsManagedClaim(claim),
              case .local(let file) = claim.acquisition.source else { throw PCMFiniteProof.Failure.admit }
        let loader = ManagedLocalMediaLoader()
        try claim.acquisition.register(loader, receipt: claim.receipt)
        try await loader.prepare(fileURL: file, expectedContent: claim.acquisition.expectedOriginal)
        guard isCurrent() else { throw CancellationError() }
        return PreparedPlaybackAsset(loader: loader, budget: budget, receipt: claim.receipt)
    }
}

@MainActor final class PreparedPlaybackAsset {
    private let loader: ManagedLocalMediaLoader
    private let budget: PreparedPCMResidencyBudget
    private let receipt: UUID
    private(set) var decodedHead: PreparedPCMWindow?

    init(loader: ManagedLocalMediaLoader, budget: PreparedPCMResidencyBudget, receipt: UUID) {
        self.loader = loader
        self.budget = budget
        self.receipt = receipt
    }

    func prepareDecodedHead(capture: PlaybackLookaheadCapture,
                            isCurrent: @escaping @MainActor () -> Bool) async throws -> PreparedPCMHeadOutcome {
        guard isCurrent(), decodedHead == nil, CommandLine.arguments.count == 2 else {
            throw PCMFiniteProof.Failure.admit
        }
        var wav = Data(), length: Int64 = 0
        try await loader.readRange(offset: 0, count: 20_000) { bytes, size in wav = bytes; length = size }
        guard isCurrent(), wav.count == length, [44 + 4_093 * 4, 44 + 4_109 * 4].contains(wav.count),
              wav.starts(with: Data("RIFF".utf8)), wav[8..<16] == Data("WAVEfmt ".utf8),
              wav[20..<36] == Data([1, 0, 2, 0, 128, 187, 0, 0, 0, 238, 2, 0, 4, 0, 16, 0]),
              wav[36..<40] == Data("data".utf8) else { throw PCMFiniteProof.Failure.fixture }
        let frames = UInt64((wav.count - 44) / 4)
        let reservation = PreparedPCMReservation(budget: budget, maximumBytes: 32 * 1_024 * 1_024)
        guard reservation.reserve(Int(frames * 8)) else { throw PCMFiniteProof.Failure.prepare }
        let copy = FileManager.default.temporaryDirectory.appending(path: "finite-stdin-\(UUID())")
        try wav.write(to: copy, options: .withoutOverwriting)
        defer { try? FileManager.default.removeItem(at: copy) }
        let file = try FileHandle(forReadingFrom: copy)
        defer { try? file.close() }
        let process = Process(), pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: CommandLine.arguments[1])
        process.arguments = ["-hide_banner", "-v", "error", "-nostdin", "-xerror",
            "-protocol_whitelist", "pipe", "-f", "wav", "-i", "pipe:0", "-map", "0:a:0",
            "-vn", "-sn", "-dn", "-threads", "1", "-f", "f32le", "pipe:1"]
        process.standardInput = file
        process.standardOutput = pipe
        try process.run()
        let samples = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0, samples.count == frames * 8, isCurrent(),
              let format = PreparedPCMFormat(.init(mSampleRate: 48_000, mFormatID: kAudioFormatLinearPCM,
                mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked,
                mBytesPerPacket: 8, mFramesPerPacket: 1, mBytesPerFrame: 8,
                mChannelsPerFrame: 2, mBitsPerChannel: 32, mReserved: 0)) else {
            throw PCMFiniteProof.Failure.prepare
        }
        let window = PreparedPCMWindow(capture: capture, receipt: receipt, format: format,
            coordinates: .verifiedLinearPCM, length: .verifiedPostTrimFrames(frames), frames: frames,
            chunks: [.init(startFrame: 0, frames: frames, bytes: samples)],
            observedDecodedEndFrame: frames, reservation: reservation)
        decodedHead = window
        return .decoded(window)
    }
}

extension PCMPlaybackTransport {
    static func prepare(_ ticket: PCMManualAdmission, current: (PlaybackSourceClaim, PreparedPlaybackAsset),
                        next: (PlaybackSourceClaim, PreparedPlaybackAsset),
                        settings: EqualizerSettings) -> PCMPlaybackTransport? {
        guard let a = current.1.decodedHead, let b = next.1.decodedHead else { return nil }
        return prepareFixture(ticket, current: (current.0, a), next: (next.0, b), settings: settings)
    }
}

@main enum FiniteRenderJourney {
    @MainActor static func main() async throws {
        let played = try await PCMFiniteProof.run(skip: false)
        let skip = try await PCMFiniteProof.run(skip: true)
        let marked = try await PCMFiniteProof.run(skip: false, signal: .splitImpulses)
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        var custody = [PCMFiniteProof.Result]()
        for exercise in PCMFiniteProof.Exercise.allCases {
            custody.append(try await PCMFiniteProof.run(skip: false, exercise: exercise))
        }
        let replacement = try await PCMFiniteProof.rejectReplacedIncoming()
        let data = try encoder.encode(["journeys": [played, skip, marked], "custody": custody,
                                       "replacedIncoming": [replacement]])
        print(String(decoding: data, as: UTF8.self))
    }
}
#endif
