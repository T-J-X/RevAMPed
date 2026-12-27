import AVFoundation
import Foundation
import RevAMPedDomain
import Testing
@testable import PlaybackKit

/// Actual native Reader/Provider on managed loaders. Execution belongs to Root;
/// these finite encoded fixtures do not open HTTP, a player or an output device.
@MainActor @Suite
struct DecodedPCMSourceTests {
    @Test func genuineManagedNativeDecodeCopiesEveryFixtureSampleAndProvesOnlyActualEOF() async throws {
        let fixture = try PCMDecodeFile(); defer { fixture.remove() }
        let factory = PreparedPlaybackAssetFactory(), owner = PlaybackSourceLifecycle()
        let releases = PCMDecodeCounter(), capture = pcmDecodeCapture()
        let source = PlaybackSourceAcquisition(source: .local(fixture.url)) { await releases.increment() }
        let (claim, asset) = try await pcmDecodeAsset(source, capture: capture, owner: owner, factory: factory)
        let result = try await pcmDecodeHead(asset, capture: capture, owner: owner)
        guard case .decoded(let window) = result else { Issue.record("Genuine WAV native decode did not produce PCM"); await pcmDecodeClose(owner); return }
        #expect(window.capture == capture && window.receipt == claim.receipt)
        #expect(window.format.sampleRate == 48_000 && window.format.channels == 2)
        #expect(window.format.bitsPerChannel == 32 && window.windowStartFrame == 0)
        #expect(window.windowFrames == UInt64(fixture.frames))
        #expect(window.observedDecodedEndFrame == UInt64(fixture.frames))
        #expect(window.length == .verifiedPostTrimFrames(UInt64(fixture.frames)))
        #expect(window.coordinates == .verifiedLinearPCM)
        let measurement = try #require(try await PreparedBoundaryMeasurement.inspect(window))
        #expect(measurement.receipt == claim.receipt && measurement.tail != nil)
        #expect(measurement.head.frames == UInt32(fixture.frames))
        #expect(pcmDecodeSamples(window) == fixture.samples)
        #expect(factory.retainedPCMBytes == fixture.samples.count * 4)
        await pcmDecodeClose(owner)
        let releaseCount = await releases.value
        #expect(source.state == .released && releaseCount == 1)
        // Data remains safe after the genuine native/byte borrower has drained.
        #expect(pcmDecodeSamples(window) == fixture.samples)
        withExtendedLifetime(window) { #expect(factory.retainedPCMBytes == fixture.samples.count * 4) }
    }

    @Test func boundedHeadIsResidentPCMAndDoesNotInventWholeLengthFromMetadata() async throws {
        let fixture = try PCMDecodeFile(); defer { fixture.remove() }
        let factory = PreparedPlaybackAssetFactory(headRequest: .init(seconds: 0.01))
        let owner = PlaybackSourceLifecycle(), capture = pcmDecodeCapture()
        let source = PlaybackSourceAcquisition(source: .local(fixture.url)) {}
        let (_, asset) = try await pcmDecodeAsset(source, capture: capture, owner: owner, factory: factory)
        guard case .decoded(let window) = try await pcmDecodeHead(asset, capture: capture, owner: owner) else {
            Issue.record("Bounded genuine head was absent"); await pcmDecodeClose(owner); return
        }
        #expect(window.windowFrames == 480 && window.length == .unknown)
        #expect(window.observedDecodedEndFrame == nil && window.coordinates == .verifiedLinearPCM)
        let measurement = try #require(try await PreparedBoundaryMeasurement.inspect(window))
        #expect(measurement.tail == nil && measurement.sourceFrames == nil)
        #expect(pcmDecodeSamples(window) == Array(fixture.samples.prefix(960)))
        #expect(window.copiedBytes == 480 * 8)
        await pcmDecodeClose(owner)
        #expect(source.state == .released)
    }

    @Test func nativeRemoteDecodeRequestsRealAuthorizedRangesAndReconstructsSamples() async throws {
        let fixture = try PCMDecodeFile(); defer { fixture.remove() }
        let remote = PCMDecodeRanges(bytes: fixture.bytes)
        let factory = PreparedPlaybackAssetFactory(makeRemote: { request in
            try AuthorizedMediaLoader(authorization: request, transport: { request, count in
                try await remote.send(request, count: count)
            })
        })
        let owner = PlaybackSourceLifecycle(), capture = pcmDecodeCapture()
        let source = PlaybackSourceAcquisition(source: .remote(pcmDecodeAuthorization())) {}
        let (_, asset) = try await pcmDecodeAsset(source, capture: capture, owner: owner, factory: factory)
        #expect(asset.consistency == .remote(.notStarted))
        guard case .decoded(let window) = try await pcmDecodeHead(asset, capture: capture, owner: owner) else {
            Issue.record("Actual remote native Reader did not decode fixture"); await pcmDecodeClose(owner); return
        }
        #expect(await remote.requests > 0)
        let authorized = await remote.allRequestsAuthorized, bounded = await remote.allRangesBounded
        #expect(authorized && bounded)
        #expect(asset.consistency == .remote(.strongValidator))
        #expect(pcmDecodeSamples(window) == fixture.samples)
        await pcmDecodeClose(owner)
        #expect(source.state == .released)
    }

    @Test func retainedCopiedWindowKeepsSharedBudgetAcrossSourceRelease() async throws {
        let fixture = try PCMDecodeFile(); defer { fixture.remove() }
        let budget = fixture.samples.count * 4
        let factory = PreparedPlaybackAssetFactory(maximumRetainedPCMBytes: budget)
        let capture = pcmDecodeCapture(), firstOwner = PlaybackSourceLifecycle()
        let first = PlaybackSourceAcquisition(source: .local(fixture.url)) {}
        let (_, asset) = try await pcmDecodeAsset(first, capture: capture, owner: firstOwner, factory: factory)
        var retained: PreparedPCMWindow?
        do {
            guard case .decoded(let window) = try await pcmDecodeHead(asset, capture: capture, owner: firstOwner) else {
                Issue.record("First budgeted decoder window absent"); await pcmDecodeClose(firstOwner); return
            }
            retained = window
        }
        await pcmDecodeClose(firstOwner)
        #expect(retained?.copiedBytes == budget && factory.retainedPCMBytes == budget)
        let secondOwner = PlaybackSourceLifecycle(), second = PlaybackSourceAcquisition(source: .local(fixture.url)) {}
        let (_, next) = try await pcmDecodeAsset(second, capture: capture, owner: secondOwner, factory: factory)
        guard case .declined(.residencyBudget) = try await pcmDecodeHead(next, capture: capture, owner: secondOwner) else {
            Issue.record("Retained PCM bypassed shared budget"); await pcmDecodeClose(secondOwner); return
        }
        #expect(retained?.windowFrames == UInt64(fixture.frames))
        await pcmDecodeClose(secondOwner)
        retained = nil
        #expect(factory.retainedPCMBytes == 0)
    }

    @Test func insufficientByteBudgetDeclinesWithoutDiscardingNativeAssetCustody() async throws {
        let fixture = try PCMDecodeFile(); defer { fixture.remove() }
        let factory = PreparedPlaybackAssetFactory(headRequest: .init(maximumBytes: 1))
        let owner = PlaybackSourceLifecycle(), capture = pcmDecodeCapture()
        let source = PlaybackSourceAcquisition(source: .local(fixture.url)) {}
        let (_, asset) = try await pcmDecodeAsset(source, capture: capture, owner: owner, factory: factory)
        guard case .declined(.residencyBudget) = try await pcmDecodeHead(asset, capture: capture, owner: owner) else {
            Issue.record("Sub-frame budget was admitted"); await pcmDecodeClose(owner); return
        }
        #expect(asset.decodedHead == nil && asset.decodedHeadDecline == .residencyBudget)
        #expect(source.state == .consumed && asset.asset.url.scheme == "revamped-local")
        #expect(factory.retainedPCMBytes == 0)
        await pcmDecodeClose(owner)
    }

    @Test func corruptNativeRequestedRangeIsFatalEvenWhileCaptureRemainsCurrent() async throws {
        let fixture = try PCMDecodeFile(); defer { fixture.remove() }
        let ranges = PCMDecodeRanges(bytes: fixture.bytes, corruptRange: true)
        let releases = PCMDecodeCounter(), owner = PlaybackSourceLifecycle(), capture = pcmDecodeCapture()
        let factory = PreparedPlaybackAssetFactory(makeRemote: { request in
            try AuthorizedMediaLoader(authorization: request, transport: { request, count in
                try await ranges.send(request, count: count)
            })
        })
        let source = PlaybackSourceAcquisition(source: .remote(pcmDecodeAuthorization())) { await releases.increment() }
        let (_, asset) = try await pcmDecodeAsset(source, capture: capture, owner: owner, factory: factory)
        #expect(await pcmDecodeRejectsCorruptHead(asset, capture: capture, owner: owner))
        #expect(asset.decodedHead == nil && asset.decodedHeadDecline == nil)
        #expect(source.state == .released && factory.retainedPCMBytes == 0)
        #expect(await ranges.requests > 0)
        #expect(await releases.value == 1)
    }

    @Test func deepUnderlyingReadFailureCannotBecomeUnsupportedFallback() {
        var error = NSError(domain: NSPOSIXErrorDomain, code: 5)
        for _ in 0..<8 {
            error = NSError(domain: AVFoundationErrorDomain, code: AVError.Code.decoderNotFound.rawValue,
                            userInfo: [NSUnderlyingErrorKey: error])
        }
        #expect(!DecodedPCMSource.isNativeUnsupported(error))
    }
}

@MainActor
struct PCMDecodeFile {
    let directory: URL
    let url: URL
    let frames = 4_097
    let samples: [Float]
    let bytes: Data

    init() throws {
        directory = FileManager.default.temporaryDirectory.appending(path: "revamped-native-decode-\(UUID().uuidString)")
        url = directory.appending(path: "finite.wav")
        samples = (0..<4_097).flatMap { (index: Int) -> [Float] in
            let left: Float = Float(index % 31 - 15) / 128
            let right: Float = Float(index % 23 - 11) / 64
            return [left, right]
        }
        var data = Data("RIFF".utf8)
        func append(_ value: UInt32) { var little = value.littleEndian; withUnsafeBytes(of: &little) { data.append(contentsOf: $0) } }
        func append16(_ value: UInt16) { var little = value.littleEndian; withUnsafeBytes(of: &little) { data.append(contentsOf: $0) } }
        append(UInt32(36 + samples.count * 2)); data.append(contentsOf: "WAVEfmt ".utf8)
        append(16); append16(1); append16(2); append(48_000); append(48_000 * 4); append16(4); append16(16)
        data.append(contentsOf: "data".utf8); append(UInt32(samples.count * 2))
        for sample in samples { append16(UInt16(bitPattern: Int16(sample * 32_768))) }
        bytes = data
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        do { try bytes.write(to: url) }
        catch { try? FileManager.default.removeItem(at: directory); throw error }
    }
    func remove() { try? FileManager.default.removeItem(at: directory) }
}

func pcmDecodeCapture(replacing value: PlaybackLookaheadCapture? = nil,
                      policy: QueueEntryPlaybackPolicy? = nil) -> PlaybackLookaheadCapture {
    let outgoing = value?.outgoing ?? QueueEntry(track: Track(id: .init(account: "fixture", server: "finite", library: "music", key: "a"), title: "A", artist: "Fixture", album: "Synthetic"))
    let incoming = value?.incoming ?? QueueEntry(track: Track(id: .init(account: "fixture", server: "finite", library: "music", key: "b"), title: "B", artist: "Fixture", album: "Synthetic"))
    return .init(generation: value?.generation ?? UUID(), registrationID: value?.registrationID ?? UUID(),
                 queueRevision: value?.queueRevision ?? 1, queueRevisionID: UUID(),
                 completionCycle: value?.completionCycle ?? UUID(), outgoing: outgoing,
                 incoming: policy.map { .init(id: incoming.id, track: incoming.track, playbackPolicy: $0) } ?? incoming,
                 repeatMode: value?.repeatMode ?? .off, outputGeneration: value?.outputGeneration ?? UUID(),
                 routeGeneration: value?.routeGeneration ?? UUID(), routeContext: value?.routeContext)
}

func pcmDecodeAuthorization() -> AuthorizedRequest {
    .init(url: URL(string: "https://native-decode-fixture.invalid/finite.wav")!, headers: ["X-RevAMPed-Fixture": "closed-bytes-only"])
}

@MainActor
func pcmDecodeAsset(_ source: PlaybackSourceAcquisition, capture: PlaybackLookaheadCapture,
                    owner: PlaybackSourceLifecycle, factory: PreparedPlaybackAssetFactory,
                    entry: QueueEntry? = nil) async throws -> (PlaybackSourceClaim, PreparedPlaybackAsset) {
    let ticket = PlaybackSourceResolutionTicket(generation: capture.generation, entry: entry ?? capture.incoming)
    do {
        return try await owner.prepare(ticket: ticket, using: .acquisition { _ in source },
                                       currentTicket: { ticket }) { claim in
            try await factory.prepare(claim: claim, isCurrent: { true })
        }
    } catch { await pcmDecodeClose(owner); throw error }
}

@MainActor
func pcmDecodeHead(_ asset: PreparedPlaybackAsset, capture: PlaybackLookaheadCapture,
                   owner: PlaybackSourceLifecycle) async throws -> PreparedPCMHeadOutcome {
    do { return try await asset.prepareDecodedHead(capture: capture, isCurrent: { true }) }
    catch { await pcmDecodeClose(owner); throw error }
}

@MainActor
func pcmDecodeRejectsCorruptHead(_ asset: PreparedPlaybackAsset, capture: PlaybackLookaheadCapture,
                               owner: PlaybackSourceLifecycle) async -> Bool {
    do {
        _ = try await pcmDecodeHead(asset, capture: capture, owner: owner)
        await pcmDecodeClose(owner); return false
    } catch DecodedPCMPreparationError.mediaReadFailed { return true }
    catch { return false }
}
@MainActor
func pcmDecodeClose(_ owner: PlaybackSourceLifecycle) async {
    owner.retireCurrent()
    do { try await owner.waitUntilAvailable(context: owner.contextID) }
    catch { Issue.record("Genuine native decode fixture failed to drain") }
}

func pcmDecodeSamples(_ window: PreparedPCMWindow) -> [Float] {
    window.chunks.flatMap { chunk in
        chunk.bytes.withUnsafeBytes { memory in
            stride(from: 0, to: memory.count, by: 4).map { memory.loadUnaligned(fromByteOffset: $0, as: Float.self) }
        }
    }
}

actor PCMDecodeCounter {
    private(set) var value = 0
    func increment() { value += 1 }
}

@MainActor
final class PCMDecodeEvent {
    private var result: Result<Void, any Error>?
    private var waiter: CheckedContinuation<Void, any Error>?
    private var timer: Task<Void, Never>?
    private let stage: String
    init(_ stage: String) { self.stage = stage }
    func signal() { complete(.success(())) }
    private func complete(_ result: Result<Void, any Error>) {
        guard self.result == nil else { return }
        self.result = result; timer?.cancel(); timer = nil
        let waiting = waiter; waiter = nil; waiting?.resume(with: result)
    }
    func wait() async throws {
        if let result { return try result.get() }
        try Task.checkCancellation()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                if let result { continuation.resume(with: result); return }
                waiter = continuation
                timer = Task { @MainActor [weak self] in
                    do { try await Task.sleep(for: .seconds(10)) } catch { return }
                    guard let self else { return }
                    complete(.failure(PCMDecodeFixtureError.stage(stage)))
                }
            }
        } onCancel: { Task { @MainActor [self] in complete(.failure(CancellationError())) } }
    }
}

enum PCMDecodeFixtureError: Error, Sendable { case stage(String), invalidRange, lateFailure }

/// Closed native-requested ranges; no manual readRange call stands in for decode.
actor PCMDecodeRanges {
    private let bytes: Data
    private let hold: Bool
    private let corruptRange: Bool
    private let entered: PCMDecodeEvent?
    private var finished = false
    private var fail = false
    private var holds: [CheckedContinuation<Void, any Error>] = []
    private(set) var requests = 0
    private(set) var allRequestsAuthorized = true
    private(set) var allRangesBounded = true

    init(bytes: Data, hold: Bool = false, entered: PCMDecodeEvent? = nil, corruptRange: Bool = false) {
        self.bytes = bytes; self.hold = hold; self.entered = entered; self.corruptRange = corruptRange
    }
    func send(_ request: URLRequest, count: Int64) async throws -> MediaRangeResponse {
        requests += 1
        allRequestsAuthorized = allRequestsAuthorized && request.url?.host == "native-decode-fixture.invalid"
            && request.value(forHTTPHeaderField: "X-RevAMPed-Fixture") == "closed-bytes-only"
        allRangesBounded = allRangesBounded && count > 0 && count <= 256 * 1_024
        guard let header = request.value(forHTTPHeaderField: "Range"), header.hasPrefix("bytes="),
              let start = Int(header.dropFirst(6).split(separator: "-").first ?? ""),
              start >= 0, start < bytes.count, count > 0, count <= 256 * 1_024 else {
            throw PCMDecodeFixtureError.invalidRange
        }
        if hold, !finished {
            try await withCheckedThrowingContinuation { continuation in
                holds.append(continuation)
                if let entered { Task { @MainActor in entered.signal() } }
            }
        }
        if fail { throw PCMDecodeFixtureError.lateFailure }
        let end = min(bytes.count, start + Int(count))
        let admittedStart = corruptRange ? start + 1 : start
        return .init(statusCode: 206, contentRange: "bytes \(admittedStart)-\(end - 1)/\(bytes.count)",
                     entityTag: "\"native-fixture-v1\"", mimeType: "audio/wav", data: bytes.subdata(in: start..<end))
    }
    func finish(error: Bool = false) {
        guard !finished else { return }
        finished = true; fail = error
        let waiting = holds; holds = []
        for continuation in waiting {
            if error { continuation.resume(throwing: PCMDecodeFixtureError.lateFailure) }
            else { continuation.resume() }
        }
    }
}
