import Foundation
import RevAMPedDomain
import Testing
@testable import PlaybackKit

/// Genuine retained assets/loaders with finite byte fixtures. No AVPlayerItem,
/// playback, native decoding, default HTTP transport or hardware is exercised.
@MainActor @Suite(.serialized)
struct PreparedPlaybackAssetTests {
    @Test func localAssetRetainsActualCopiedReadAndClosesBeforeRelease() async throws {
        let file = try PreparedAssetFile()
        defer { file.remove() }
        let owner = PlaybackSourceLifecycle(), releases = PreparedAssetCounter()
        var local: ManagedLocalMediaLoader?
        let factory = PreparedPlaybackAssetFactory(makeLocal: {
            let loader = ManagedLocalMediaLoader(); local = loader; return loader
        })
        let ticket = preparedAssetTicket()
        let source = PlaybackSourceAcquisition(source: .local(file.url)) {
            await releases.increment()
        }
        let (_, asset) = try await owner.prepare(ticket: ticket, using: .acquisition { _ in source },
                                                currentTicket: { ticket }) { claim in
            try await factory.prepare(claim: claim, isCurrent: { true })
        }
        let loader = try #require(local)
        #expect(asset.asset.url.scheme == "revamped-local")
        #expect(asset.consistency == .localCopiedBytes && source.state == .consumed)
        var bytes = Data(), length: Int64 = 0
        try await loader.readRange(offset: 4, count: 16) { data, total in bytes = data; length = total }
        #expect(bytes == file.bytes.subdata(in: 4..<20) && length == Int64(file.bytes.count))
        owner.retireCurrent()
        try await owner.waitUntilAvailable(context: owner.contextID)
        #expect(loader.isFileClosed && !loader.hasActiveByteOperations && loader.pendingReadCount == 0)
        #expect(await releases.value == 1 && source.state == .released)
        #expect(asset.asset.url.scheme == "revamped-local") // retained asset does not keep bytes admitted
        do { try await loader.readRange(offset: 0, count: 1) { _, _ in Issue.record("Retired asset delivered bytes") } }
        catch { #expect(error is CancellationError) }
    }

    @Test func retiringARealCopiedLocalReadJoinsIOBeforeRelease() async throws {
        let file = try PreparedAssetFile()
        defer { file.remove() }
        let entered = PreparedAssetEvent(), hold = PreparedAssetIOHold(entered: entered)
        defer { hold.release() }
        let owner = PlaybackSourceLifecycle(), releases = PreparedAssetCounter()
        var local: ManagedLocalMediaLoader?
        let factory = PreparedPlaybackAssetFactory(makeLocal: {
            let loader = ManagedLocalMediaLoader(readCompletionHook: hold.hold)
            local = loader; return loader
        })
        let ticket = preparedAssetTicket()
        let source = PlaybackSourceAcquisition(source: .local(file.url)) { await releases.increment() }
        let (_, asset) = try await owner.prepare(ticket: ticket, using: .acquisition { _ in source },
                                                currentTicket: { ticket }) { claim in
            try await factory.prepare(claim: claim, isCurrent: { true })
        }
        let loader = try #require(local)
        var deliveries = 0
        let read = Task { @MainActor in
            do { try await loader.readRange(offset: 0, count: 32) { _, _ in deliveries += 1 }; return false }
            catch { return error is CancellationError }
        }
        do { try await entered.wait() }
        catch {
            hold.release(); _ = await read.value
            owner.retireCurrent(); try await owner.waitUntilAvailable(context: owner.contextID)
            throw error
        }
        #expect(hold.bytes == file.bytes.prefix(32))
        owner.retireCurrent()
        #expect(source.state == .retiring && loader.hasActiveByteOperations && !loader.isFileClosed)
        #expect(await releases.value == 0)
        hold.release()
        #expect(await read.value)
        try await owner.waitUntilAvailable(context: owner.contextID)
        #expect(deliveries == 0 && loader.isFileClosed && loader.pendingReadCount == 0)
        #expect(await releases.value == 1 && source.state == .released)
        #expect(asset.consistency == .localCopiedBytes)
    }

    @Test(arguments: [false, true])
    func realRemoteRangeRetirementRejectsCancellationIgnoringReply(lateError: Bool) async throws {
        let reply = PreparedAssetHeldReply(), releases = PreparedAssetCounter(), owner = PlaybackSourceLifecycle()
        defer { reply.finish(lateError: true) }
        var remote: AuthorizedMediaLoader?
        let factory = PreparedPlaybackAssetFactory(makeRemote: { request in
            let loader = try AuthorizedMediaLoader(authorization: request, transport: { request, limit in
                try await reply.send(request, limit: limit)
            })
            remote = loader; return loader
        })
        let ticket = preparedAssetTicket()
        let source = PlaybackSourceAcquisition(source: .remote(preparedAssetAuthorization())) { await releases.increment() }
        let (_, asset) = try await owner.prepare(ticket: ticket, using: .acquisition { _ in source },
                                                currentTicket: { ticket }) { claim in
            try await factory.prepare(claim: claim, isCurrent: { true })
        }
        let loader = try #require(remote)
        #expect(asset.asset.url.scheme == "revamped-media" && asset.consistency == .remote(.notStarted))
        var delivered = 0
        let read = Task { @MainActor in
            do { try await loader.readRange(offset: 0, count: 4) { _ in delivered += 1 }; return false }
            catch { return error is CancellationError }
        }
        do { try await reply.entered.wait() }
        catch {
            reply.finish(lateError: true); _ = await read.value
            owner.retireCurrent(); try await owner.waitUntilAvailable(context: owner.contextID)
            throw error
        }
        #expect(reply.request?.value(forHTTPHeaderField: "Range") == "bytes=0-3")
        owner.retireCurrent()
        #expect(loader.hasActiveByteOperations && source.state == .retiring)
        #expect(await releases.value == 0)
        reply.finish(lateError: lateError)
        #expect(await read.value)
        try await owner.waitUntilAvailable(context: owner.contextID)
        #expect(delivered == 0 && !loader.hasActiveByteOperations)
        #expect(asset.consistency == .remote(.notStarted) && source.state == .released)
        #expect(await releases.value == 1)
    }

    @Test func realRemoteRangeUpdatesOnlyActualRepresentationConsistency() async throws {
        let owner = PlaybackSourceLifecycle(), releases = PreparedAssetCounter()
        var remote: AuthorizedMediaLoader?
        let factory = PreparedPlaybackAssetFactory(makeRemote: { request in
            let loader = try AuthorizedMediaLoader(authorization: request, transport: { _, limit in
                guard limit == 4 else { throw MusicError.invalidResponse }
                return .init(statusCode: 206, contentRange: "bytes 0-3/4", entityTag: "\"fixture\"", mimeType: "audio/aac", data: Data([1, 2, 3, 4]))
            })
            remote = loader; return loader
        })
        let ticket = preparedAssetTicket()
        let source = PlaybackSourceAcquisition(source: .remote(preparedAssetAuthorization())) { await releases.increment() }
        let (_, asset) = try await owner.prepare(ticket: ticket, using: .acquisition { _ in source }, currentTicket: { ticket }) { claim in
            try await factory.prepare(claim: claim, isCurrent: { true })
        }
        var bytes = Data()
        let loader = try #require(remote)
        try await loader.readRange(offset: 0, count: 4) { bytes = $0.data }
        #expect(bytes == Data([1, 2, 3, 4]) && asset.consistency == .remote(.strongValidator))
        owner.retireCurrent(); try await owner.waitUntilAvailable(context: owner.contextID)
        #expect(await releases.value == 1)
    }

    @Test func failedRealLocalOpenRetiresRegisteredBorrowerAndReleasesOnce() async throws {
        let owner = PlaybackSourceLifecycle(), releases = PreparedAssetCounter(), ticket = preparedAssetTicket()
        var local: ManagedLocalMediaLoader?
        let factory = PreparedPlaybackAssetFactory(makeLocal: {
            let loader = ManagedLocalMediaLoader(); local = loader; return loader
        })
        let source = PlaybackSourceAcquisition(source: .local(FileManager.default.temporaryDirectory.appendingPathComponent("absent-\(UUID()).bin"))) {
            await releases.increment()
        }
        do {
            _ = try await owner.prepare(ticket: ticket, using: .acquisition { _ in source }, currentTicket: { ticket }) { claim in
                try await factory.prepare(claim: claim, isCurrent: { true })
            }
            Issue.record("Missing original returned a prepared asset")
        } catch { #expect(error as? PlaybackSourceAcquisitionError == .invalidLocalFile) }
        try await owner.waitUntilAvailable(context: owner.contextID)
        #expect(local != nil && local?.hasActiveByteOperations == false)
        #expect(source.state == .released && source.isByteDrainComplete)
        #expect(await releases.value == 1)
    }
}

private actor PreparedAssetCounter {
    private(set) var value = 0
    func increment() { value += 1 }
}
private enum PreparedAssetFailure: Error { case deadline }

/// Continuation event with a finite failure backstop; never polls scheduling time.
@MainActor private final class PreparedAssetEvent {
    private var signalled = false
    private var waiter: CheckedContinuation<Void, any Error>?
    private var deadline: Task<Void, Never>?
    func signal() {
        signalled = true; deadline?.cancel(); deadline = nil
        let completion = waiter; waiter = nil; completion?.resume()
    }
    func wait() async throws {
        if signalled { return }
        try await withCheckedThrowingContinuation { continuation in
            waiter = continuation
            deadline = Task { @MainActor [weak self] in
                do { try await Task.sleep(for: .seconds(10)) } catch { return }
                guard let self else { return }
                let completion = waiter; waiter = nil
                completion?.resume(throwing: PreparedAssetFailure.deadline)
            }
        }
    }
}

/// Runs only on the real file worker after pread copied its finite payload.
private final class PreparedAssetIOHold: @unchecked Sendable {
    private let condition = NSCondition()
    private var released = false
    private var payload = Data()
    private let entered: PreparedAssetEvent
    init(entered: PreparedAssetEvent) { self.entered = entered }
    var bytes: Data { condition.withLock { payload } }
    func hold(_ data: Data) throws {
        condition.lock(); defer { condition.unlock() }
        payload = data
        Task { @MainActor [entered] in entered.signal() }
        let deadline = Date().addingTimeInterval(10)
        while !released {
            guard condition.wait(until: deadline) else { throw PreparedAssetFailure.deadline }
        }
    }
    func release() { condition.withLock { released = true; condition.broadcast() } }
}

/// One real transport request, ignoring cancellation until an explicit finite reply.
@MainActor private final class PreparedAssetHeldReply {
    let entered = PreparedAssetEvent()
    private var pending: CheckedContinuation<MediaRangeResponse, any Error>?
    private var deadline: Task<Void, Never>?
    private(set) var request: URLRequest?
    func send(_ request: URLRequest, limit: Int64) async throws -> MediaRangeResponse {
        guard self.request == nil, limit == 4 else { throw MusicError.invalidResponse }
        self.request = request
        return try await withCheckedThrowingContinuation { continuation in
            pending = continuation; entered.signal()
            deadline = Task { @MainActor [weak self] in
                do { try await Task.sleep(for: .seconds(10)) } catch { return }
                self?.finish(lateError: true)
            }
        }
    }
    func finish(lateError: Bool) {
        deadline?.cancel(); deadline = nil
        let completion = pending; pending = nil
        if lateError { completion?.resume(throwing: MusicError.serverUnavailable) }
        else { completion?.resume(returning: .init(statusCode: 206, contentRange: "bytes 0-3/4", entityTag: "\"late\"", mimeType: "audio/aac", data: Data([1, 2, 3, 4]))) }
    }
}

private struct PreparedAssetFile {
    let root: URL
    let url: URL
    let bytes = Data((0..<128).map { UInt8($0 % 251) })
    init() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("RevAMPed-prepared-asset-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        url = root.appendingPathComponent("unencoded.bin")
        try bytes.write(to: url)
    }
    func remove() { try? FileManager.default.removeItem(at: root) }
}
private func preparedAssetTicket() -> PlaybackSourceResolutionTicket {
    .init(generation: UUID(), entry: .init(track: .init(id: .init(account: "fixture", server: "finite", library: "music", key: "one"), title: "One", artist: "Fixture", album: "Synthetic")))
}
private func preparedAssetAuthorization() -> AuthorizedRequest {
    .init(url: URL(string: "https://prepared-fixture.invalid/original")!, headers: ["X-RevAMPed-Fixture": "finite-only"])
}
