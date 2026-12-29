import Foundation
import RevAMPedDomain
#if canImport(AVFoundation)
import AVFoundation
import CryptoKit
import Darwin
import UniformTypeIdentifiers
#else
import Crypto
import Glibc
#endif

/// A native byte adapter for one managed original. Only a generated URL and
/// independently allocated chunks reach AVFoundation; the original path never does.
@MainActor
final class ManagedLocalMediaLoader: NSObject, PlaybackSourceByteBorrower {
    private let assetURL = URL(string: "revamped-local://asset/\(UUID().uuidString)")!
    private var file: ManagedLocalMediaFile?
    #if canImport(AVFoundation)
    private var contentType = UTType.data.identifier
    #endif
    private var isRetired = false
    private var isPreparing = false
    private var activeOperations = 0
    private var drainContinuation: CheckedContinuation<Void, Never>?
    private var drainTask: Task<Void, any Error>?
    private var tasks: [ObjectIdentifier: Task<Void, Never>] = [:]
    private let readCompletionHook: (@Sendable (Data) throws -> Void)?
    private let beforeReadHook: (@Sendable () throws -> Void)?
    nonisolated static let chunkBytes: Int64 = 256 * 1024

    /// A finite fixture may hold the genuine copied read before its completion;
    /// production has no hook and always performs the same FD/range validations.
    init(readCompletionHook: (@Sendable (Data) throws -> Void)? = nil,
         beforeReadHook: (@Sendable () throws -> Void)? = nil) {
        self.readCompletionHook = readCompletionHook
        self.beforeReadHook = beforeReadHook
        super.init()
    }

    /// The owner registers this loader before this genuine off-Main open suspends.
    func prepare(fileURL: URL, expectedContent: VerifiedOriginalContentID? = nil) async throws {
        try checkAdmission { false }
        guard file == nil, !isPreparing else { throw PlaybackSourceAcquisitionError.alreadyConsumed }
        isPreparing = true
        activeOperations += 1
        defer { isPreparing = false; finishOperation() }
        let opened = try await ManagedLocalMediaFile.open(fileURL, readCompletionHook: readCompletionHook, beforeReadHook: beforeReadHook)
        file = opened
        #if canImport(AVFoundation)
        contentType = UTType(filenameExtension: fileURL.pathExtension)?.identifier ?? UTType.data.identifier
        #endif
        do {
            try opened.validateOpening()
            if let expectedContent { try await opened.validateOriginalContent(expectedContent) }
            try checkAdmission { false }
        }
        catch { opened.retire(); throw error }
    }

    #if canImport(AVFoundation)
    func makeAsset() throws -> AVURLAsset {
        try checkAdmission { false }
        guard file != nil, !isPreparing else { throw PlaybackSourceAcquisitionError.invalidLocalFile }
        let asset = AVURLAsset(url: assetURL)
        asset.resourceLoader.setDelegate(self, queue: .main)
        return asset
    }
    #endif

    func retire() {
        isRetired = true
        tasks.values.forEach { $0.cancel() }
        tasks.removeAll()
        file?.retire()
    }

    func retireAndDrain() async throws {
        retire()
        if let drainTask { try await drainTask.value; return }
        let task = Task { @MainActor [self] in
            if activeOperations > 0 { await withCheckedContinuation { drainContinuation = $0 } }
            // A prepare operation may have returned its FD after retirement. All
            // admitted prepares/ranges/fills have now actually reached their defer.
            try await file?.retireAndDrain()
        }
        drainTask = task
        try await task.value
    }

    var hasActiveByteOperations: Bool { activeOperations > 0 }
    var isFileClosed: Bool { file?.isClosed ?? false }
    var pendingReadCount: Int { file?.pendingReadCount ?? 0 }
    private func finishOperation() {
        activeOperations -= 1
        if isRetired, activeOperations == 0 {
            let completion = drainContinuation
            drainContinuation = nil
            completion?.resume()
        }
    }
    private func checkAdmission(_ requestIsCancelled: @MainActor () -> Bool) throws {
        try Task.checkCancellation()
        guard !isRetired, !requestIsCancelled() else { throw CancellationError() }
    }

    /// CPU fixtures and native fill share the complete read, revalidation and
    /// synchronous delivery path. EOF is a zero-byte range only at exact length.
    func readRange(offset: Int64, count: Int64, requestIsCancelled: @MainActor () -> Bool = { false },
                   deliver: @MainActor (Data, Int64) -> Void) async throws {
        try checkAdmission(requestIsCancelled)
        guard let file, !isPreparing, offset >= 0, count > 0, count <= Self.chunkBytes,
              offset <= file.length else { throw PlaybackSourceAcquisitionError.invalidRange }
        activeOperations += 1
        defer { finishOperation() }
        let data: Data
        do { data = try await file.read(offset: offset, count: min(count, file.length - offset)) }
        catch { try checkAdmission(requestIsCancelled); throw error }
        try checkAdmission(requestIsCancelled)
        deliver(data, file.length)
    }

    /// The native path uses this same bounded loop; all-to-end never allocates the
    /// whole original and exact EOF needs no speculative read past its length.
    func read(offset: Int64, length: Int64, allToEnd: Bool,
              requestIsCancelled: @MainActor () -> Bool = { false },
              deliver: @MainActor (Data, Int64) -> Void) async throws {
        try checkAdmission(requestIsCancelled)
        guard let file, offset >= 0, offset <= file.length, allToEnd || length > 0 else {
            throw PlaybackSourceAcquisitionError.invalidRange
        }
        let end: Int64
        if allToEnd { end = file.length }
        else {
            let (requestedEnd, overflow) = offset.addingReportingOverflow(length)
            guard !overflow else { throw PlaybackSourceAcquisitionError.invalidRange }
            end = min(requestedEnd, file.length)
        }
        activeOperations += 1
        defer { finishOperation() }
        if offset == end {
            try await readRange(offset: offset, count: 1, requestIsCancelled: requestIsCancelled, deliver: deliver)
            return
        }
        var current = offset
        while current < end {
            try await readRange(offset: current, count: min(Self.chunkBytes, end - current),
                                requestIsCancelled: requestIsCancelled) { bytes, total in
                deliver(bytes, total)
                current += Int64(bytes.count)
            }
        }
    }

}

#if canImport(AVFoundation)
extension ManagedLocalMediaLoader: @preconcurrency AVAssetResourceLoaderDelegate {
    func resourceLoader(_ resourceLoader: AVAssetResourceLoader,
                        shouldWaitForLoadingOfRequestedResource request: AVAssetResourceLoadingRequest) -> Bool {
        guard !isRetired, !request.isCancelled, request.request.url == assetURL, file != nil else { return false }
        let id = ObjectIdentifier(request)
        guard tasks[id] == nil else { return true }
        guard tasks.count < 4 else {
            request.finishLoading(with: PlaybackSourceAcquisitionError.tooManyRequests)
            return true
        }
        tasks[id] = Task { @MainActor [weak self] in
            guard let self else { return }
            defer { tasks.removeValue(forKey: id) }
            do {
                let dataRequest = request.dataRequest
                let offset = dataRequest.map { max($0.requestedOffset, $0.currentOffset) } ?? 0
                let requestedOffset = dataRequest?.requestedOffset ?? 0
                let requestedLength = Int64(dataRequest?.requestedLength ?? 1)
                let allToEnd = dataRequest?.requestsAllDataToEndOfResource == true
                let end: Int64
                guard requestedOffset >= 0 else { throw PlaybackSourceAcquisitionError.invalidRange }
                if allToEnd { end = file?.length ?? 0 }
                else {
                    let (requestedEnd, overflow) = requestedOffset.addingReportingOverflow(requestedLength)
                    guard requestedLength > 0, !overflow, requestedEnd >= offset else {
                        throw PlaybackSourceAcquisitionError.invalidRange
                    }
                    end = requestedEnd
                }
                if let information = request.contentInformationRequest, let file {
                    if let allowed = information.allowedContentTypes, !allowed.isEmpty, !allowed.contains(contentType) {
                        throw PlaybackSourceAcquisitionError.readFailed
                    }
                    information.contentLength = file.length
                    information.contentType = contentType
                    information.isByteRangeAccessSupported = true
                }
                if dataRequest != nil, !allToEnd, offset == end {
                    try checkAdmission { request.isCancelled }
                    if mayComplete(request, id: id) { request.finishLoading() }
                    return
                }
                try await read(offset: offset, length: allToEnd ? 1 : max(1, end - offset),
                               allToEnd: allToEnd,
                               requestIsCancelled: { request.isCancelled }) { bytes, total in
                    if let information = request.contentInformationRequest {
                        information.contentLength = total
                        information.contentType = contentType
                        information.isByteRangeAccessSupported = true
                    }
                    dataRequest?.respond(with: bytes)
                }
                if mayComplete(request, id: id) { request.finishLoading() }
            } catch {
                if mayComplete(request, id: id) {
                    request.finishLoading(with: error is CancellationError ? PlaybackSourceAcquisitionError.retired : error)
                }
            }
        }
        return true
    }
    func resourceLoader(_ resourceLoader: AVAssetResourceLoader, didCancel request: AVAssetResourceLoadingRequest) {
        tasks.removeValue(forKey: ObjectIdentifier(request))?.cancel()
    }
    private func mayComplete(_ request: AVAssetResourceLoadingRequest, id: ObjectIdentifier) -> Bool {
        !isRetired && !Task.isCancelled && !request.isCancelled && tasks[id] != nil
    }
}

#endif

/// NSLock owns admission/count/close status; one serial queue exclusively reads
/// and closes the FD. Captured queue jobs retain the instance until IO completes.
private final class ManagedLocalMediaFile: @unchecked Sendable {
    let length: Int64
    private let descriptor: Int32
    private let identity: FileIdentity?
    private let readCompletionHook: (@Sendable (Data) throws -> Void)?
    private let beforeReadHook: (@Sendable () throws -> Void)?
    private let queue = DispatchQueue(label: "RevAMPed.managed-original.\(UUID().uuidString)", qos: .userInitiated)
    private let lock = NSLock()
    private var retired = false
    // The file lock owns each ticket, including cancellation before admission.
    // Only the worker can finish a read it has taken. A waiting read can instead
    // be removed synchronously, without leaving a work item on the IO queue.
    private final class ReadTicket: @unchecked Sendable { var cancelled = false }
    private struct PendingRead: Sendable {
        let ticket: ReadTicket
        let offset: Int64
        let count: Int
        let reply: CheckedContinuation<Data, any Error>
    }
    private var waiting: [PendingRead] = []
    private var workerScheduled = false
    private var reading = false
    private var admittedCount: Int { waiting.count + (reading ? 1 : 0) }
    private var closeAttempted = false
    private var closed = false
    private var closeError: (any Error)?
    private var closeContinuation: CheckedContinuation<Void, any Error>?
    private var drainTask: Task<Void, any Error>?

    private struct FileIdentity: Equatable, Sendable {
        let device: dev_t
        let inode: ino_t
        let mode: mode_t
        let size: off_t
        let modifiedSeconds: Int
        let modifiedNanoseconds: Int
        let changedSeconds: Int
        let changedNanoseconds: Int
        init(_ value: stat) {
            device = value.st_dev; inode = value.st_ino; mode = value.st_mode; size = value.st_size
            #if canImport(Darwin)
            modifiedSeconds = value.st_mtimespec.tv_sec; modifiedNanoseconds = value.st_mtimespec.tv_nsec
            changedSeconds = value.st_ctimespec.tv_sec; changedNanoseconds = value.st_ctimespec.tv_nsec
            #else
            modifiedSeconds = value.st_mtim.tv_sec; modifiedNanoseconds = value.st_mtim.tv_nsec
            changedSeconds = value.st_ctim.tv_sec; changedNanoseconds = value.st_ctim.tv_nsec
            #endif
        }
    }
    private init(descriptor: Int32, identity: FileIdentity?, readCompletionHook: (@Sendable (Data) throws -> Void)?,
                 beforeReadHook: (@Sendable () throws -> Void)?) {
        self.descriptor = descriptor
        self.identity = identity
        self.readCompletionHook = readCompletionHook
        self.beforeReadHook = beforeReadHook
        length = Int64(identity?.size ?? 0)
    }
    deinit {
        // No queued IO can outlive self (each job retains it). Never retry an
        // uncertain close: an FD number may have been reused after that attempt.
        if !closeAttempted { _ = close(descriptor) }
    }

    @concurrent
    static func open(_ url: URL, readCompletionHook: (@Sendable (Data) throws -> Void)?,
                     beforeReadHook: (@Sendable () throws -> Void)?) async throws -> ManagedLocalMediaFile {
        try Task.checkCancellation()
        guard url.isFileURL, !url.path.utf8.contains(0) else { throw PlaybackSourceAcquisitionError.invalidLocalFile }
        let descriptor = url.withUnsafeFileSystemRepresentation { path in
            guard let path else { return Int32(-1) }
            #if canImport(Darwin)
            return Darwin.open(path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
            #else
            return Glibc.open(path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
            #endif
        }
        guard descriptor >= 0 else { throw PlaybackSourceAcquisitionError.invalidLocalFile }
        var value = stat()
        let valid = fstat(descriptor, &value) == 0 && value.st_mode & S_IFMT == S_IFREG && value.st_size > 0
        // Every successful open returns an owned FD, even if validation/cancellation
        // will reject it. The registered loader then proves its close before release.
        return ManagedLocalMediaFile(descriptor: descriptor, identity: valid ? .init(value) : nil,
                                     readCompletionHook: readCompletionHook, beforeReadHook: beforeReadHook)
    }

    var isClosed: Bool { lock.withLock { closed } }
    var pendingReadCount: Int { lock.withLock { admittedCount } }
    func validateOpening() throws {
        guard identity != nil else { throw PlaybackSourceAcquisitionError.invalidLocalFile }
    }

    /// Hashes this already opened FD through its existing admitted, serial reads.
    /// The loader's preparation operation remains counted for this entire await.
    @concurrent
    func validateOriginalContent(_ expected: VerifiedOriginalContentID) async throws {
        try Task.checkCancellation()
        guard length == expected.bytes else { throw PlaybackOriginalByteReaderError.contentMismatch }
        var digest = SHA256()
        var offset: Int64 = 0
        while offset < length {
            try Task.checkCancellation()
            let count = min(ManagedLocalMediaLoader.chunkBytes, length - offset)
            let bytes = try await read(offset: offset, count: count)
            digest.update(data: bytes)
            offset += Int64(bytes.count)
        }
        // This real zero-byte operation revalidates the same FD on the serial IO
        // queue after hashing; retirement cannot race an untracked fstat here.
        _ = try await read(offset: length, count: 0)
        try Task.checkCancellation()
        let actual = digest.finalize().map { String(format: "%02x", $0) }.joined()
        guard actual == expected.sha256 else { throw PlaybackOriginalByteReaderError.contentMismatch }
    }
    private func validateIdentity() throws {
        var value = stat()
        guard let identity, fstat(descriptor, &value) == 0, FileIdentity(value) == identity else {
            throw PlaybackSourceAcquisitionError.changedLocalFile
        }
    }

    func read(offset: Int64, count: Int64) async throws -> Data {
        try Task.checkCancellation()
        guard offset >= 0, count >= 0, count <= ManagedLocalMediaLoader.chunkBytes,
              offset <= length, count <= length - offset else { throw PlaybackSourceAcquisitionError.invalidRange }
        let ticket = ReadTicket()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let failure: (any Error)? = lock.withLock {
                    guard !ticket.cancelled, !retired else { return CancellationError() }
                    guard admittedCount < 4 else { return PlaybackSourceAcquisitionError.tooManyRequests }
                    waiting.append(PendingRead(ticket: ticket, offset: offset, count: Int(count), reply: continuation))
                    if !workerScheduled {
                        workerScheduled = true
                        queue.async { [self] in drainReads() }
                    }
                    return nil
                }
                if let failure { continuation.resume(throwing: failure) }
            }
        } onCancel: { [self] in
            let removed = lock.withLock { () -> PendingRead? in
                ticket.cancelled = true
                guard let index = waiting.firstIndex(where: { $0.ticket === ticket }) else { return nil }
                return waiting.remove(at: index)
            }
            removed?.reply.resume(throwing: CancellationError())
        }
    }

    private func takeNext() -> PendingRead? {
        lock.withLock {
            guard !waiting.isEmpty else {
                workerScheduled = false
                return nil
            }
            reading = true
            return waiting.removeFirst()
        }
    }

    private func drainReads() {
        while let job = takeNext() {
            let result = Result { try performRead(job) }
            let cancelled = lock.withLock {
                reading = false
                return job.ticket.cancelled || retired
            }
            if cancelled { job.reply.resume(throwing: CancellationError()) }
            else { job.reply.resume(with: result) }
        }
    }

    private func performRead(_ job: PendingRead) throws -> Data {
        func checkCurrent() throws {
            guard lock.withLock({ !job.ticket.cancelled && !retired }) else { throw CancellationError() }
        }
        try checkCurrent()
        try validateIdentity()
        try beforeReadHook?()
        var data = Data(count: job.count)
        try data.withUnsafeMutableBytes { bytes in
            guard job.count > 0, let base = bytes.baseAddress else { return }
            var filled = 0
            var interruptions = 0
            while filled < job.count {
                try checkCurrent()
                let received = pread(descriptor, base.advanced(by: filled), job.count - filled, off_t(job.offset + Int64(filled)))
                if received < 0, errno == EINTR, interruptions < 8 {
                    interruptions += 1
                    continue
                }
                guard received > 0 else { throw PlaybackSourceAcquisitionError.readFailed }
                filled += received
            }
        }
        try checkCurrent()
        try readCompletionHook?(data)
        try validateIdentity()
        return data
    }

    func retire() {
        let removed = lock.withLock { () -> [PendingRead] in
            guard !retired else { return [] }
            retired = true
            defer { waiting.removeAll() }
            // The serial worker was scheduled under this lock. Closing behind
            // it keeps an in-flight pread counted and its FD alive until return.
            queue.async { [self] in
                let result = close(descriptor)
                let completion: CheckedContinuation<Void, any Error>? = lock.withLock {
                    closeAttempted = true
                    closed = result == 0
                    closeError = closed ? nil : PlaybackSourceAcquisitionError.readFailed
                    let completion = closeContinuation
                    closeContinuation = nil
                    return completion
                }
                if result == 0 { completion?.resume() }
                else { completion?.resume(throwing: PlaybackSourceAcquisitionError.readFailed) }
            }
            return waiting
        }
        for job in removed { job.reply.resume(throwing: CancellationError()) }
    }
    func retireAndDrain() async throws {
        retire()
        let task = lock.withLock { () -> Task<Void, any Error> in
            if let drainTask { return drainTask }
            let task = Task<Void, any Error> { [self] in
                try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                    lock.withLock {
                        if closeAttempted {
                            if let closeError { continuation.resume(throwing: closeError) }
                            else { continuation.resume() }
                        } else { closeContinuation = continuation }
                    }
                }
            }
            drainTask = task
            return task
        }
        try await task.value
    }
}
