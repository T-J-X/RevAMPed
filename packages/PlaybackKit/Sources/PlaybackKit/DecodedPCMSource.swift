import AVFoundation
import AudioToolbox
import CoreMedia
import Foundation
import RevAMPedDomain

/// Confines the actual nonsendable Reader/Provider. Only copied PCM leaves the
/// native sample access scope; this owner has no player, renderer or raw URL.
@MainActor
final class DecodedPCMSource {
    private struct Declined: Error { let reason: PreparedPCMDecline }
    private let asset: AVURLAsset
    private let receipt: UUID
    private let budget: PreparedPCMResidencyBudget
    private var reader: AVAssetReader?
    private var operation: Task<PreparedPCMHeadOutcome, any Error>?
    private var admittedCapture: PlaybackLookaheadCapture?
    private var drain: Task<Void, Never>?
    private var retired = false
    private(set) var window: PreparedPCMWindow?
    private(set) var decline: PreparedPCMDecline?
    private(set) var hasActiveOperation = false

    init(asset: AVURLAsset, receipt: UUID, budget: PreparedPCMResidencyBudget) {
        self.asset = asset; self.receipt = receipt; self.budget = budget
    }

    func prepareHead(capture: PlaybackLookaheadCapture, request: PreparedPCMHeadRequest,
                     isCurrent: @escaping @MainActor () -> Bool) async throws -> PreparedPCMHeadOutcome {
        try checkAdmission(isCurrent)
        let task: Task<PreparedPCMHeadOutcome, any Error>
        if let operation {
            guard admittedCapture == capture else { throw PlaybackSourceAcquisitionError.alreadyConsumed }
            task = operation
        } else {
            admittedCapture = capture
            let started = Task { @MainActor [self] in
                hasActiveOperation = true
                defer { hasActiveOperation = false }
                let result = try await decode(capture: capture, request: request, isCurrent: isCurrent)
                try checkAdmission(isCurrent)
                switch result {
                case .decoded(let value): window = value
                case .declined(let reason): decline = reason
                }
                return result
            }
            operation = started; task = started
        }
        let result = try await withTaskCancellationHandler {
            try await task.value
        } onCancel: {
            task.cancel()
            Task { @MainActor [self] in retire() }
        }
        try checkAdmission(isCurrent)
        return result
    }

    func retire() {
        guard !retired else { return }
        retired = true; operation?.cancel()
        // The SDK prohibits concurrent legacy copyNextSampleBuffer, which is
        // never used here. The actual suspended Provider is still joined below.
        reader?.cancelReading()
    }

    func retireAndDrain() async {
        retire()
        if let drain { await drain.value; return }
        let task = Task { @MainActor [self] in
            if let operation { _ = try? await operation.value }
            reader?.cancelReading(); reader = nil
            window = nil; operation = nil
        }
        drain = task; await task.value
    }

    private func checkAdmission(_ isCurrent: @MainActor () -> Bool) throws {
        try Task.checkCancellation()
        guard !retired, isCurrent() else { throw CancellationError() }
    }

    private func decode(capture: PlaybackLookaheadCapture, request: PreparedPCMHeadRequest,
                        isCurrent: @MainActor () -> Bool) async throws -> PreparedPCMHeadOutcome {
        guard request.seconds > 0, request.maximumBytes > 0, request.maximumChunks > 0,
              request.maximumNativeBufferBytes > 0 else { return .declined(.residencyBudget) }
        do {
            try checkAdmission(isCurrent)
            let tracks = try await asset.loadTracks(withMediaType: .audio)
            try checkAdmission(isCurrent)
            guard tracks.count == 1, let track = tracks.first else { return .declined(.ambiguousAudioTracks) }
            let descriptions = try await track.load(.formatDescriptions)
            try checkAdmission(isCurrent)
            let range = try await track.load(.timeRange)
            try checkAdmission(isCurrent)
            let sourcePCM = descriptions.count == 1 && descriptions.first.map {
                CMAudioFormatDescriptionGetStreamBasicDescription($0)?.pointee.mFormatID == kAudioFormatLinearPCM
            } == true
            let native = try AVAssetReader(asset: asset)
            reader = native
            defer { native.cancelReading(); if reader === native { reader = nil } }
            let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
                AVFormatIDKey: kAudioFormatLinearPCM,
                AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true,
                AVLinearPCMIsNonInterleaved: false, AVLinearPCMIsBigEndianKey: false
            ])
            let provider = native.outputProvider(for: output)
            try checkAdmission(isCurrent)
            try native.start()
            let reservation = PreparedPCMReservation(budget: budget, maximumBytes: request.maximumBytes)
            var chunks: [PreparedPCMChunk] = []
            var format: PreparedPCMFormat?
            var origin: Int64?
            var decodedFrames: UInt64 = 0
            var copiedFrames: UInt64 = 0
            var targetFrames: UInt64?
            var sawTrimAttachment = false
            var reachedEnd = false
            var nativeBuffers = 0
            while true {
                try checkAdmission(isCurrent)
                guard let sample = try await provider.next() else { reachedEnd = true; break }
                try checkAdmission(isCurrent)
                guard nativeBuffers < request.maximumChunks else { throw Declined(reason: .excessiveChunks) }
                nativeBuffers += 1
                try sample.withUnsafeSampleBuffer { buffer in
                    let count = CMSampleBufferGetNumSamples(buffer)
                    guard count > 0 else { return }
                    guard let description = CMSampleBufferGetFormatDescription(buffer),
                          let pointer = CMAudioFormatDescriptionGetStreamBasicDescription(description),
                          let observed = PreparedPCMFormat(pointer.pointee) else {
                        throw Declined(reason: .unsupportedPCMFormat)
                    }
                    if let format, format != observed { throw DecodedPCMPreparationError.changedFormat }
                    format = observed
                    let rate = Int32(observed.sampleRate)
                    let time = CMSampleBufferGetPresentationTimeStamp(buffer)
                    let position = CMTimeConvertScale(time, timescale: rate, method: .roundHalfAwayFromZero)
                    guard time.isNumeric, position.isNumeric, CMTimeCompare(time, position) == 0 else {
                        throw DecodedPCMPreparationError.invalidTimeline
                    }
                    if origin == nil { origin = position.value }
                    guard let origin, decodedFrames <= UInt64(Int64.max) else {
                        throw DecodedPCMPreparationError.invalidTimeline
                    }
                    let (expected, positionOverflow) = origin.addingReportingOverflow(Int64(decodedFrames))
                    guard !positionOverflow, position.value == expected else {
                        throw DecodedPCMPreparationError.invalidTimeline
                    }
                    sawTrimAttachment = sawTrimAttachment
                        || CMGetAttachment(buffer, key: kCMSampleBufferAttachmentKey_TrimDurationAtStart, attachmentModeOut: nil) != nil
                        || CMGetAttachment(buffer, key: kCMSampleBufferAttachmentKey_TrimDurationAtEnd, attachmentModeOut: nil) != nil
                    if targetFrames == nil {
                        let requested = UInt64((request.seconds * observed.sampleRate).rounded(.down))
                        targetFrames = min(requested, UInt64(request.maximumBytes) / UInt64(observed.bytesPerFrame))
                    }
                    guard let targetFrames, targetFrames > 0 else { throw Declined(reason: .residencyBudget) }
                    let sampleFrames = UInt64(count)
                    let (nextDecoded, countOverflow) = decodedFrames.addingReportingOverflow(sampleFrames)
                    guard !countOverflow else { throw DecodedPCMPreparationError.invalidTimeline }
                    guard let block = CMSampleBufferGetDataBuffer(buffer) else { throw DecodedPCMPreparationError.invalidPCM }
                    let nativeBytes = CMBlockBufferGetDataLength(block)
                    guard nativeBytes <= request.maximumNativeBufferBytes else { throw Declined(reason: .excessiveNativeBuffer) }
                    let (required, requiredOverflow) = sampleFrames.multipliedReportingOverflow(by: UInt64(observed.bytesPerFrame))
                    guard !requiredOverflow, required <= UInt64(nativeBytes) else { throw DecodedPCMPreparationError.invalidPCM }
                    let frames = min(sampleFrames, targetFrames - copiedFrames)
                    let (byteCount, byteOverflow) = frames.multipliedReportingOverflow(by: UInt64(observed.bytesPerFrame))
                    guard frames > 0, !byteOverflow, byteCount <= UInt64(Int.max) else {
                        throw DecodedPCMPreparationError.invalidPCM
                    }
                    guard chunks.count < request.maximumChunks else { throw Declined(reason: .excessiveChunks) }
                    guard reservation.reserve(Int(byteCount)) else { throw Declined(reason: .residencyBudget) }
                    var bytes = Data(count: Int(byteCount))
                    let status = bytes.withUnsafeMutableBytes { memory in
                        CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: memory.count,
                                                   destination: memory.baseAddress!)
                    }
                    guard status == noErr else { throw DecodedPCMPreparationError.invalidPCM }
                    let finite = bytes.withUnsafeBytes { memory in
                        stride(from: 0, to: memory.count, by: 4).allSatisfy {
                            memory.loadUnaligned(fromByteOffset: $0, as: Float.self).isFinite
                        }
                    }
                    guard finite else { throw DecodedPCMPreparationError.invalidPCM }
                    chunks.append(.init(startFrame: copiedFrames, frames: frames, bytes: bytes))
                    copiedFrames += frames; decodedFrames = nextDecoded
                }
                if let targetFrames, copiedFrames >= targetFrames { break }
                if nativeBuffers >= request.maximumChunks { break }
            }
            try checkAdmission(isCurrent)
            if reachedEnd, native.status != .completed {
                if let error = native.error { throw error }
                throw DecodedPCMPreparationError.mediaReadFailed
            }
            guard let format, let origin, copiedFrames > 0 else { return .declined(.noSamples) }
            // Compressed delay/padding and edited timelines stay unqualified.
            // Whole length is established only by actual native EOF, never duration.
            let linearPCM = sourcePCM && origin == 0 && !sawTrimAttachment
                && range.start.isNumeric && CMTimeCompare(range.start, .zero) == 0
            let coordinates: PreparedPCMWindow.Coordinates = linearPCM ? .verifiedLinearPCM
                : .unqualifiedDecoded(originValue: origin, originTimescale: Int32(format.sampleRate))
            let length: PreparedPCMWindow.Length = linearPCM && reachedEnd
                ? .verifiedPostTrimFrames(decodedFrames) : .unknown
            return .decoded(.init(capture: capture, receipt: receipt, format: format,
                                  coordinates: coordinates, length: length, frames: copiedFrames,
                                  chunks: chunks, observedDecodedEndFrame: reachedEnd ? decodedFrames : nil,
                                  reservation: reservation))
        } catch let error as Declined {
            try checkAdmission(isCurrent)
            return .declined(error.reason)
        } catch let error as DecodedPCMPreparationError {
            try checkAdmission(isCurrent)
            switch error {
            case .invalidTimeline: return .declined(.unqualifiedTimeline)
            case .changedFormat: return .declined(.changingPCMFormat)
            case .invalidPCM, .mediaReadFailed: throw error
            }
        }
        catch {
            try checkAdmission(isCurrent)
            if Self.isNativeUnsupported(error) { return .declined(.nativeDecoderUnavailable) }
            throw DecodedPCMPreparationError.mediaReadFailed
        }
    }

    /// A native unsupported decoder may retain valid asset custody; byte/source
    /// failure must retire instead. Unknown errors are conservatively fatal.
    static func isNativeUnsupported(_ error: any Error) -> Bool {
        var pending: [any Error] = [error]
        var visited = 0
        while visited < 8, let current = pending.popLast() {
            visited += 1
            if current is PlaybackSourceAcquisitionError || current is MusicError { return false }
            let native = current as NSError
            if [NSPOSIXErrorDomain, NSCocoaErrorDomain, NSURLErrorDomain,
                (MusicError.invalidResponse as NSError).domain,
                (PlaybackSourceAcquisitionError.readFailed as NSError).domain].contains(native.domain) { return false }
            guard native.domain == AVFoundationErrorDomain else { return false }
            switch native.code {
            case AVError.Code.fileFormatNotRecognized.rawValue,
                 AVError.Code.decoderNotFound.rawValue,
                 AVError.Code.decoderTemporarilyUnavailable.rawValue,
                 AVError.Code.operationNotSupportedForAsset.rawValue,
                 AVError.Code.unsupportedOutputSettings.rawValue,
                 AVError.Code.formatUnsupported.rawValue:
                break
            default: return false
            }
            if let underlying = native.userInfo[NSUnderlyingErrorKey] as? any Error { pending.append(underlying) }
        }
        return visited > 0 && pending.isEmpty
    }
}
