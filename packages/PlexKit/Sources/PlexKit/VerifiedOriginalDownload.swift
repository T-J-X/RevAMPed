#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
#if canImport(os)
import os
#endif
import RevAMPedDomain

/// Safe acquisition failures shared by the ordinary and verified Original paths.
public enum PlexOriginalAcquisitionError: Error, Sendable, Equatable {
    case transferFailed, transferTooLarge, sizeMismatch, corruptFile, busy, invalidCompletion
}

/// A Client-issued, process-local receipt for one permitted, complete Original delivery.
/// It is neither persisted authorization nor proof of decoded or output fidelity.
public struct PlexVerifiedOriginalDownload: Sendable, Identifiable,
    CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    public let id: UUID
    public let enrollmentID: UUID
    public let recording: PlexListeningRecording
    public let partID: String
    public let content: VerifiedOriginalContentID
    let issuer: UUID
    let fence: PlexOriginalPublicationFence
    let grant: PlexServerGrants.Observation
    let epoch: UUID

    init(enrollment: PlexVerifiedHomeEnrollment, recording: PlexListeningRecording,
         partID: String, content: VerifiedOriginalContentID, issuer: UUID,
         fence: PlexOriginalPublicationFence, grant: PlexServerGrants.Observation, epoch: UUID) {
        id = UUID(); enrollmentID = enrollment.id; self.recording = recording
        self.grant = grant
        self.partID = partID; self.content = content; self.issuer = issuer
        self.fence = fence; self.epoch = epoch
    }

    public var description: String { "PlexVerifiedOriginalDownload(process-local; details redacted)" }
    public var debugDescription: String { description }
    public var customMirror: Mirror { Mirror(self, children: ["state": description]) }

    /// Runs one synchronous publication while the issuing Client's current enrollment
    /// is fenced against retirement. Never suspend, access Client methods or retain a
    /// borrowed temporary path inside this closure. Success conveys no offline unlock.
    /// Do not reenter this receipt while the closure holds its retirement fence.
    public func withCurrentEnrollment<Result>(_ operation: () throws -> Result) throws -> Result {
        try fence.withPublication(id, epoch: epoch) {
            // Admit under the enrollment fence. A later rejection stops new
            // operations without holding a network lock across synchronous I/O.
            guard grant.isCurrent else { throw CancellationError() }
            return try operation()
        }
    }
}

/// The same foreground acquisition used by ordinary Store downloads. This operation
/// returns untrusted acquisition data; it never issues an enrollment or completion.
public enum PlexOriginalAcquisition {
    /// Neither an ordinary playback request, a test grant nor a hand-edited
    /// selector may be dispatched by the live download transport.
    public static func validateTransferRequest(_ request: AuthorizedRequest) throws {
        try SecureOrigin.validate(request.url)
        guard request.url.path.hasPrefix("/library/parts/"),
              URLComponents(url: request.url, resolvingAgainstBaseURL: false)?.percentEncodedQuery == "download=1"
            else { throw MusicError.unsafeURL }
        guard request.purpose == .originalDownload else { throw PlexError.downloadEligibilityUnverified }
        guard request.isCurrent else { throw CancellationError() }
    }

    @concurrent public static func transfer(_ request: AuthorizedRequest, _ wifiOnly: Bool,
        _ maximumBytes: Int64, _ progress: (@Sendable (Int64, Int64?) -> Void)?) async throws -> (URL, URLResponse) {
        try await perform(request, wifiOnly, maximumBytes, progress, admission: nil)
    }

    @concurrent static func transferVerified(_ request: AuthorizedRequest, _ wifiOnly: Bool,
        _ maximumBytes: Int64, _ progress: (@Sendable (Int64, Int64?) -> Void)?,
        fence: PlexOriginalPublicationFence, epoch: UUID) async throws -> (URL, URLResponse) {
        try await perform(request, wifiOnly, maximumBytes, progress, admission: { try fence.admit(epoch) })
    }

    @concurrent private static func perform(_ request: AuthorizedRequest, _ wifiOnly: Bool,
        _ maximumBytes: Int64, _ progress: (@Sendable (Int64, Int64?) -> Void)?,
        admission: (@Sendable () throws -> Void)?) async throws -> (URL, URLResponse) {
        try validateTransferRequest(request)
        guard maximumBytes > 0 else { throw PlexOriginalAcquisitionError.transferTooLarge }
        #if canImport(FoundationNetworking)
        // Portable checks can supply only an injected, finite transfer.
        // Never degrade a Wi-Fi-only download to unrestricted networking.
        throw PlexOriginalAcquisitionError.transferFailed
        #else
        let delegate = PlexOriginalTransferDelegate(origin: request.url, maximumBytes: maximumBytes, progress: progress)
        let config = URLSessionConfiguration.ephemeral
        config.httpMaximumConnectionsPerHost = 2
        config.timeoutIntervalForRequest = 60
        config.timeoutIntervalForResource = 3_600
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.urlCache = nil; config.httpCookieStorage = nil; config.httpShouldSetCookies = false
        config.urlCredentialStorage = nil
        config.allowsCellularAccess = !wifiOnly
        config.allowsExpensiveNetworkAccess = !wifiOnly
        config.allowsConstrainedNetworkAccess = !wifiOnly
        let session = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        var networkRequest = URLRequest(url: request.url)
        networkRequest.allHTTPHeaderFields = request.headers
        networkRequest.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        try Task.checkCancellation()
        try admission?()
        guard request.isCurrent else { throw CancellationError() }
        do { return try await session.download(for: networkRequest, delegate: delegate) }
        catch {
            if delegate.exceededLimit { throw PlexOriginalAcquisitionError.transferTooLarge }
            if Task.isCancelled || error is CancellationError || (error as? URLError)?.code == .cancelled {
                throw CancellationError()
            }
            // Native errors can include credential-bearing URLs; export only a typed failure.
            throw PlexOriginalAcquisitionError.transferFailed
        }
        #endif
    }

    /// Compares secure origin and the complete encoded path/query, including duplicate selectors.
    public static func matchesTarget(_ candidate: URL?, _ original: URL) -> Bool {
        guard let candidate, (try? SecureOrigin.validate(candidate)) != nil,
              (try? SecureOrigin.validate(original)) != nil,
              SecureOrigin.matches(candidate, original),
              let left = URLComponents(url: candidate, resolvingAgainstBaseURL: false),
              let right = URLComponents(url: original, resolvingAgainstBaseURL: false) else { return false }
        return left.percentEncodedPath == right.percentEncodedPath && left.percentEncodedQuery == right.percentEncodedQuery
    }
}

/// One native transfer policy shared by both public acquisition paths.
final class PlexOriginalTransferDelegate: NSObject, URLSessionDownloadDelegate, Sendable {
    let origin: URL
    let maximumBytes: Int64
    let progress: (@Sendable (Int64, Int64?) -> Void)?
    private let limitReached = PlexStateLock(initialState: false)
    var exceededLimit: Bool { limitReached.withLock { $0 } }
    init(origin: URL, maximumBytes: Int64, progress: (@Sendable (Int64, Int64?) -> Void)?) {
        self.origin = origin; self.maximumBytes = maximumBytes; self.progress = progress
    }
    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) { }
    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
                           totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        guard totalBytesWritten <= maximumBytes, totalBytesExpectedToWrite <= maximumBytes else {
            limitReached.withLock { $0 = true }; downloadTask.cancel(); return
        }
        progress?(totalBytesWritten, totalBytesExpectedToWrite >= 0 ? totalBytesExpectedToWrite : nil)
    }
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                           newRequest request: URLRequest) async -> URLRequest? {
        guard PlexOriginalAcquisition.matchesTarget(request.url, origin) else { return nil }
        return request
    }
}

typealias PlexOriginalTransfer = @Sendable (AuthorizedRequest, Bool, Int64,
    (@Sendable (Int64, Int64?) -> Void)?) async throws -> (URL, URLResponse)

/// Serializes only the final synchronous publication against Client retirement.
/// It owns no credential, transport, Store, queue or independent account clock.
final class PlexOriginalPublicationFence: Sendable {
    private struct State: Sendable { var epoch = UUID(); var receipt: UUID? }
    private let state = PlexStateLock(initialState: State())
    func snapshot() -> UUID { state.withLock { $0.epoch } }
    func retire() { state.withLock { $0.epoch = UUID(); $0.receipt = nil } }
    func contains(_ epoch: UUID) -> Bool { state.withLock { $0.epoch == epoch } }
    func admit(_ epoch: UUID) throws {
        try state.withLock {
            guard $0.epoch == epoch, !Task.isCancelled else { throw CancellationError() }
        }
    }
    func publish(_ id: UUID, epoch: UUID) throws {
        try state.withLock {
            guard $0.epoch == epoch, !Task.isCancelled else { throw CancellationError() }
            $0.receipt = id
        }
    }
    func release(_ id: UUID) { state.withLock { if $0.receipt == id { $0.receipt = nil } } }
    func withPublication<Result>(_ id: UUID, epoch: UUID, operation: () throws -> Result) throws -> Result {
        // This nonescaping synchronous callback stays on the caller's actor/executor.
        // SDK withLock requires Sendable closure/result; its unchecked closure overload
        // is appropriate here because no callback/result is sent, stored or suspended.
        try state.withLockUnchecked {
            guard $0.epoch == epoch, $0.receipt == id, !Task.isCancelled else { throw CancellationError() }
            return try operation()
        }
    }
}

/// Holds the verified file identity; cleanup preserves replacements observed before removal.
/// POSIX path removal is not an atomic unlink-if-inode operation. Accepted borrowers must
/// drain pathname work before returning; hostile concurrent rename during removal is outside custody.
final class PlexOriginalTemporaryFile: Sendable {
    let url: URL
    let content: VerifiedOriginalContentID
    private let device: dev_t
    private let inode: ino_t
    init(url: URL, content: VerifiedOriginalContentID, identity: stat) {
        self.url = url; self.content = content; device = identity.st_dev; inode = identity.st_ino
    }
    deinit { remove() }
    func remove() {
        var current = stat()
        if lstat(url.path, &current) == 0, current.st_dev == device, current.st_ino == inode,
           (current.st_mode & S_IFMT) == S_IFREG { unlink(url.path) }
    }

    @concurrent static func verify(_ url: URL, acquiredIdentity: PlexOriginalFileIdentity, maximumBytes: Int64,
                                   beforeHash: (@Sendable () async throws -> Void)? = nil) async throws -> PlexOriginalTemporaryFile {
        try Task.checkCancellation()
        try await beforeHash?()
        try Task.checkCancellation()
        guard url.isFileURL else { throw PlexOriginalAcquisitionError.corruptFile }
        var initial = stat()
        guard lstat(url.path, &initial) == 0, acquiredIdentity.matches(initial), (initial.st_mode & S_IFMT) == S_IFREG else {
            throw PlexOriginalAcquisitionError.corruptFile
        }
        guard initial.st_size > 0, initial.st_size <= maximumBytes else { throw PlexOriginalAcquisitionError.transferTooLarge }
        let descriptor = open(url.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        guard descriptor >= 0 else { throw PlexOriginalAcquisitionError.corruptFile }
        defer { close(descriptor) }
        var opened = stat()
        guard fstat(descriptor, &opened) == 0, same(initial, opened) else { throw PlexOriginalAcquisitionError.corruptFile }
        var hash = SHA256(); var buffer = Data(count: 1_048_576); var count: Int64 = 0
        while true {
            try Task.checkCancellation()
            let amount = buffer.withUnsafeMutableBytes {
                #if canImport(Darwin)
                Darwin.read(descriptor, $0.baseAddress, $0.count)
                #else
                Glibc.read(descriptor, $0.baseAddress, $0.count)
                #endif
            }
            guard amount >= 0 else { throw PlexOriginalAcquisitionError.corruptFile }
            if amount == 0 { break }
            guard Int64(amount) <= maximumBytes - count else { throw PlexOriginalAcquisitionError.transferTooLarge }
            count += Int64(amount); hash.update(data: buffer.prefix(amount))
        }
        var final = stat(); var finalPath = stat()
        guard fstat(descriptor, &final) == 0, lstat(url.path, &finalPath) == 0,
              same(opened, final), same(opened, finalPath), count == opened.st_size else {
            throw PlexOriginalAcquisitionError.corruptFile
        }
        try Task.checkCancellation()
        let content = try VerifiedOriginalContentID(sha256: hash.finalize().map { String(format: "%02x", $0) }.joined(), bytes: count)
        return .init(url: url, content: content, identity: final)
    }
    private static func same(_ first: stat, _ second: stat) -> Bool {
        (second.st_mode & S_IFMT) == S_IFREG && PlexOriginalFileIdentity(first).matches(second)
    }
}

struct PlexOriginalPendingCompletion: Sendable {
    let receipt: PlexVerifiedOriginalDownload
    let enrollment: PlexVerifiedHomeEnrollment
    let file: PlexOriginalTemporaryFile
    var borrowed = false
}

/// Captures acquisition ownership before hashing, including an invalid owned symlink.
/// A replacement observed by cleanup is ineligible for this operation's removal.
final class PlexOriginalTemporaryOwnership {
    let url: URL
    let acquiredIdentity: PlexOriginalFileIdentity?
    private var device: dev_t?
    private var inode: ino_t?
    init(_ url: URL) {
        self.url = url
        var value = stat()
        if url.isFileURL, lstat(url.path, &value) == 0 {
            device = value.st_dev; inode = value.st_ino; acquiredIdentity = .init(value)
        } else { device = nil; inode = nil; acquiredIdentity = nil }
    }
    func relinquish() { device = nil; inode = nil }
    deinit {
        var current = stat()
        if let device, let inode, lstat(url.path, &current) == 0,
           current.st_dev == device, current.st_ino == inode { unlink(url.path) }
    }
}

/// Token-free same-inode facts captured immediately when acquisition returns ownership.
struct PlexOriginalFileIdentity: Sendable {
    private let device: dev_t
    private let inode: ino_t
    private let size: off_t
    private let mode: mode_t
    private let modifiedSeconds: Int
    private let modifiedNanos: Int
    private let changedSeconds: Int
    private let changedNanos: Int
    init(_ value: stat) {
        device = value.st_dev; inode = value.st_ino; size = value.st_size; mode = value.st_mode & S_IFMT
        #if canImport(Darwin)
        modifiedSeconds = value.st_mtimespec.tv_sec; modifiedNanos = value.st_mtimespec.tv_nsec
        changedSeconds = value.st_ctimespec.tv_sec; changedNanos = value.st_ctimespec.tv_nsec
        #else
        modifiedSeconds = value.st_mtim.tv_sec; modifiedNanos = value.st_mtim.tv_nsec
        changedSeconds = value.st_ctim.tv_sec; changedNanos = value.st_ctim.tv_nsec
        #endif
    }
    func matches(_ value: stat) -> Bool {
        let current = Self(value)
        return device == current.device && inode == current.inode && size == current.size && mode == current.mode
            && modifiedSeconds == current.modifiedSeconds && modifiedNanos == current.modifiedNanos
            && changedSeconds == current.changedSeconds && changedNanos == current.changedNanos
    }
}
