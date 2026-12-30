import Foundation
import RevAMPedDomain
#if canImport(AVFoundation)
import AVFoundation
import UniformTypeIdentifiers
#else
import FoundationNetworking
#endif

/// Rejects redirects before URLSession can forward any authorization header.
private final class RejectMediaRedirects: NSObject, URLSessionTaskDelegate, Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) { completionHandler(nil) }
}

/// Parsed byte range, validated before any bytes enter AVFoundation.
struct MediaRange: Equatable, Sendable {
    let start: Int64
    let end: Int64
    let total: Int64
    init?(_ value: String) {
        let components = value.split(separator: " ")
        guard components.count == 2, components[0].lowercased() == "bytes" else { return nil }
        let parts = components[1].split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count == 2, let total = Int64(parts[1]), total > 0 else { return nil }
        let bounds = parts[0].split(separator: "-", omittingEmptySubsequences: false)
        guard ([parts[1]] + bounds).allSatisfy({ !$0.isEmpty && $0.utf8.allSatisfy { (48...57).contains($0) } }) else { return nil }
        guard bounds.count == 2, let start = Int64(bounds[0]), let end = Int64(bounds[1]), start >= 0, end >= start, end < total else { return nil }
        self.start = start; self.end = end; self.total = total
    }
}

/// A finite reply from the existing byte transport; never a persisted credential or URL.
struct MediaRangeResponse: Sendable {
    let statusCode: Int
    let contentRange: String?
    let entityTag: String?
    let mimeType: String?
    let data: Data
    var contentEncoding: String? = nil
}

/// The all-to-end form has no finite requested end. AVFoundation can supply a
/// sentinel length, so never add it to an offset before checking the request kind.
enum MediaRequestWindow {
    static func upperBound(offset: Int64, requestedLength: Int64, allToEnd: Bool, knownLength: Int64?) throws -> Int64 {
        guard offset >= 0, knownLength.map({ $0 > 0 && offset <= $0 }) ?? (offset < Int64.max) else {
            throw MusicError.invalidResponse
        }
        if allToEnd { return knownLength ?? Int64.max }
        let sum = offset.addingReportingOverflow(requestedLength)
        guard requestedLength > 0, !sum.overflow else { throw MusicError.invalidResponse }
        return min(sum.partialValue, knownLength ?? Int64.max)
    }
}

/// An admitted range, delivered synchronously with the representation-state update.
struct MediaRangeDelivery: Sendable {
    let range: MediaRange
    let mimeType: String?
    let data: Data
}

/// Server validator consistency is separate from independently verified content integrity.
enum MediaRangeConsistency: Equatable, Sendable {
    case notStarted, unverified, strongValidator
}

/// Tests substitute only finite byte transport, after the real safe request is constructed.
typealias MediaRangeTransport = @Sendable (URLRequest, Int64) async throws -> MediaRangeResponse

/// A bounded progressive byte source; credentials exist only in its ephemeral session.
@MainActor
final class AuthorizedMediaLoader: NSObject, PlaybackSourceByteBorrower {
    private let authorization: AuthorizedRequest
    private let session: URLSession
    private let assetURL: URL
    private let transport: MediaRangeTransport?
    // A fresh authorization creates a fresh loader. After a definitive denial
    // neither an already pending response nor a later request can revive it.
    private var authorizationFailure: MusicError?
    enum ValidatorPolicy { case requireStrong, reportUnverified }
    private let validatorPolicy: ValidatorPolicy
    private var tasks: [ObjectIdentifier: Task<Void, Never>] = [:]
    private var knownLength: Int64?
    // A declared size bounds even a tail-first request. Only an admitted
    // response establishes the actual length and the representation validator.
    private var lengthLimit: Int64? { knownLength ?? authorization.expectedOriginalBytes }
    private var pinnedValidator: String?
    private var hasAdmittedRange = false
    private var hasUnverifiedCoverage = false
    private var isRetired = false
    private var activeOperations = 0
    private var drainContinuation: CheckedContinuation<Void, Never>?
    private var drainTask: Task<Void, Never>?
    private static let chunkBytes: Int64 = 256 * 1024

    convenience init(authorization: AuthorizedRequest) throws {
        try self.init(authorization: authorization, transport: nil)
    }

    /// The finite test seam cannot replace URL safety, request construction or range admission.
    init(authorization: AuthorizedRequest, transport: MediaRangeTransport?,
         validatorPolicy: ValidatorPolicy = .requireStrong) throws {
        guard authorization.purpose == .read, Self.isSafe(authorization.url) else { throw MusicError.unsafeURL }
        if let expected = authorization.expectedOriginalBytes, expected <= 0 { throw MusicError.invalidResponse }
        self.authorization = authorization
        self.transport = transport
        self.validatorPolicy = validatorPolicy
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.timeoutIntervalForRequest = 30
        configuration.timeoutIntervalForResource = 90
        configuration.httpMaximumConnectionsPerHost = 4
        session = URLSession(configuration: configuration, delegate: RejectMediaRedirects(), delegateQueue: nil)
        assetURL = URL(string: "revamped-media://asset/\(UUID().uuidString)")!
        super.init()
    }
    #if canImport(AVFoundation)
    func makeAsset() -> AVURLAsset {
        let asset = AVURLAsset(url: assetURL)
        asset.resourceLoader.setDelegate(self, queue: .main)
        return asset
    }
    #endif
    func cancel() {
        isRetired = true
        tasks.values.forEach { $0.cancel() }; tasks.removeAll()
        session.invalidateAndCancel()
    }
    func retire() { cancel() }

    /// Request bookkeeping removal is not completion. Every entered fill/range
    /// retains this loader until its terminal defer, including ignored cancellation.
    func retireAndDrain() async {
        cancel()
        if let drainTask { await drainTask.value; return }
        let task = Task { @MainActor [self] in
            guard activeOperations > 0 else { return }
            await withCheckedContinuation { drainContinuation = $0 }
        }
        drainTask = task
        await task.value
    }

    var hasActiveByteOperations: Bool { activeOperations > 0 }
    private func finishOperation() {
        activeOperations -= 1
        if isRetired, activeOperations == 0 {
            let completion = drainContinuation
            drainContinuation = nil
            completion?.resume()
        }
    }

    /// A nonsecret observation; later validation never upgrades earlier unverified coverage.
    var rangeConsistency: MediaRangeConsistency {
        guard hasAdmittedRange else { return .notStarted }
        return hasUnverifiedCoverage ? .unverified : .strongValidator
    }
    static func isSafe(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == "https", url.host != nil, url.user == nil, url.password == nil, url.fragment == nil else { return false }
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        return !items.contains { ["x-plex-token", "token", "access_token", "authorization"].contains($0.name.lowercased()) }
    }
    private func checkAdmission(_ requestIsCancelled: @MainActor () -> Bool) throws {
        try Task.checkCancellation()
        guard !isRetired, !requestIsCancelled() else { throw CancellationError() }
        if let authorizationFailure { throw authorizationFailure }
        guard authorization.isCurrent else { throw CancellationError() }
    }

    /// AVFoundation can resume partway through a finite request. Its end is
    /// relative to the requested offset, not the next byte to deliver.
    func readWindow(requestedOffset: Int64, currentOffset: Int64, requestedLength: Int64, allToEnd: Bool,
                    requestIsCancelled: @MainActor () -> Bool = { false },
                    deliver: @MainActor (MediaRangeDelivery) -> Void) async throws {
        try checkAdmission(requestIsCancelled)
        // A zero cursor can mean that no bytes have yet been provided.
        // A nonzero cursor is a continuation and may not precede this range.
        guard currentOffset == 0 || currentOffset >= requestedOffset else { throw MusicError.invalidResponse }
        var offset = currentOffset == 0 ? requestedOffset : currentOffset
        var end = try MediaRequestWindow.upperBound(offset: requestedOffset, requestedLength: requestedLength,
                                                    allToEnd: allToEnd, knownLength: lengthLimit)
        guard offset <= end, !allToEnd || lengthLimit != nil || offset < Int64.max else {
            throw MusicError.invalidResponse
        }
        activeOperations += 1
        defer { finishOperation() }
        while offset < end {
            try await readRange(offset: offset, count: min(Self.chunkBytes, end - offset),
                                requestIsCancelled: requestIsCancelled) { reply in
                // A valid 206 may cover only part of the requested span.
                // Its inclusive last byte is strictly below the parsed total.
                offset = reply.range.end + 1
                end = min(end, reply.range.total)
                deliver(reply)
            }
        }
        try checkAdmission(requestIsCancelled)
    }

    /// The actual fill path and finite fixtures share this complete request/admission/delivery operation.
    /// Delivery cannot suspend between the final cancellation guard and publication.
    func readRange(offset: Int64, count: Int64,
                   requestIsCancelled: @MainActor () -> Bool = { false },
                   deliver: @MainActor (MediaRangeDelivery) -> Void) async throws {
        try checkAdmission(requestIsCancelled)
        activeOperations += 1
        defer { finishOperation() }
        guard count <= Self.chunkBytes else { throw MusicError.invalidResponse }
        let end = try MediaRequestWindow.upperBound(offset: offset, requestedLength: count,
                                                    allToEnd: false, knownLength: lengthLimit)
        guard offset < end else { throw MusicError.invalidResponse }
        let requestedBytes = end - offset
        var request = URLRequest(url: authorization.url)
        request.allHTTPHeaderFields = authorization.headers
        request.setValue("bytes=\(offset)-\(end - 1)", forHTTPHeaderField: "Range")
        request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        request.setValue(pinnedValidator, forHTTPHeaderField: "If-Range")
        let response: MediaRangeResponse
        do {
            if let transport {
                response = try await transport(request, requestedBytes)
            } else {
                response = try await Self.fetch(session: session, request: request, offset: offset, count: requestedBytes)
            }
        } catch {
            if let denial = error as? MusicError, denial == .authenticationRequired || denial == .forbidden {
                // URLSession can report a denial before reading the body.
                // A simultaneous cancellation must not keep that grant alive.
                if authorization.observeResponse(status: denial == .authenticationRequired ? 401 : 403) {
                    authorizationFailure = denial
                }
            }
            try checkAdmission(requestIsCancelled)
            throw error
        }
        if authorization.observeResponse(status: response.statusCode), let denial = Self.denial(response.statusCode) {
            authorizationFailure = denial
        }
        try checkAdmission(requestIsCancelled)
        let range = try Self.validatedRange(statusCode: response.statusCode,
                                           contentRange: response.contentRange, offset: offset, count: requestedBytes)
        guard Self.isIdentity(response.contentEncoding),
              response.data.count == Int(range.end - range.start + 1) else { throw MusicError.invalidResponse }
        // A strong validator is only useful for the selected original. The
        // first reply may arrive out of order and must not pin another size.
        if let expected = authorization.expectedOriginalBytes, range.total != expected { throw MusicError.invalidResponse }
        if let knownLength, knownLength != range.total { throw MusicError.invalidResponse }
        let entityTag = try Self.parseEntityTag(response.entityTag)
        // Real playback cannot splice independently fetched ranges without
        // version continuity. The compatibility policy still reports earlier
        // unverified coverage accurately and is never selected by the player.
        guard validatorPolicy == .reportUnverified || entityTag.isStrong else { throw MusicError.invalidResponse }
        if let pinnedValidator {
            guard case .strong(let value) = entityTag, value.utf8.elementsEqual(pinnedValidator.utf8) else { throw MusicError.invalidResponse }
        }
        let unverified = hasUnverifiedCoverage || (!hasAdmittedRange && !entityTag.isStrong)
        let nextValidator = pinnedValidator ?? entityTag.strongValue
        try checkAdmission(requestIsCancelled)
        knownLength = range.total
        pinnedValidator = nextValidator
        hasUnverifiedCoverage = unverified
        hasAdmittedRange = true
        deliver(.init(range: range, mimeType: response.mimeType, data: response.data))
    }

    private enum EntityTag {
        case absent, weak, strong(String)
        var strongValue: String? { if case .strong(let value) = self { value } else { nil } }
        var isStrong: Bool { strongValue != nil }
    }

    nonisolated private static func parseEntityTag(_ raw: String?) throws -> EntityTag {
        guard let raw else { return .absent }
        guard raw.utf8.count <= 1_024 else { throw MusicError.invalidResponse }
        let value = raw.trimmingCharacters(in: CharacterSet(charactersIn: " \t"))
        let isWeak = value.hasPrefix("W/")
        let quoted = isWeak ? String(value.dropFirst(2)) : value
        let bytes = Array(quoted.utf8)
        guard bytes.count >= 2, bytes.first == 34, bytes.last == 34,
              bytes.dropFirst().dropLast().allSatisfy({ $0 == 0x21 || (0x23...0x7e).contains($0) || $0 >= 0x80 }) else { throw MusicError.invalidResponse }
        return isWeak ? .weak : .strong(value)
    }

    nonisolated private static func denial(_ status: Int) -> MusicError? {
        switch status {
        case 401, 498: .authenticationRequired
        case 403: .forbidden
        default: nil
        }
    }

    nonisolated private static func isIdentity(_ value: String?) -> Bool {
        value.map { $0.trimmingCharacters(in: .whitespaces).lowercased() == "identity" } ?? true
    }

    nonisolated private static func validatedRange(statusCode: Int, contentRange: String?, offset: Int64, count: Int64) throws -> MediaRange {
        if let denied = denial(statusCode) { throw denied }
        guard statusCode == 206, let contentRange, let range = MediaRange(contentRange),
              range.start == offset, range.end - range.start + 1 <= count else { throw MusicError.invalidResponse }
        return range
    }

    @concurrent private static func fetch(session: URLSession, request: URLRequest, offset: Int64, count: Int64) async throws -> MediaRangeResponse {
        #if canImport(FoundationNetworking)
        // Never issue a live range request in portable checks. Fixtures inject
        // a bounded reply after the same URL, cancellation and request checks.
        throw URLError(.unsupportedURL)
        #else
        let (bytes, response) = try await session.bytes(for: request)
        defer { bytes.task.cancel() }
        guard let http = response as? HTTPURLResponse, http.url == request.url else { throw MusicError.invalidResponse }
        let rangeValue = http.value(forHTTPHeaderField: "Content-Range")
        let range = try validatedRange(statusCode: http.statusCode, contentRange: rangeValue, offset: offset, count: count)
        guard isIdentity(http.value(forHTTPHeaderField: "Content-Encoding")) else { throw MusicError.invalidResponse }
        let expected = Int(range.end - range.start + 1)
        var data = Data(); data.reserveCapacity(expected)
        for try await byte in bytes {
            if data.count % 4096 == 0 { try Task.checkCancellation() }
            guard data.count < expected else { throw MusicError.invalidResponse }
            data.append(byte)
        }
        guard data.count == expected else { throw MusicError.invalidResponse }
        return .init(statusCode: http.statusCode, contentRange: rangeValue,
                     entityTag: http.value(forHTTPHeaderField: "ETag"), mimeType: response.mimeType, data: data)
        #endif
    }
}

#if canImport(AVFoundation)
extension AuthorizedMediaLoader: @preconcurrency AVAssetResourceLoaderDelegate {
    func resourceLoader(_ resourceLoader: AVAssetResourceLoader, shouldWaitForLoadingOfRequestedResource request: AVAssetResourceLoadingRequest) -> Bool {
        guard !isRetired, !request.isCancelled, request.request.url == assetURL else { return false }
        let id = ObjectIdentifier(request)
        guard tasks[id] == nil else { return true }
        guard tasks.count < 4 else { request.finishLoading(with: MusicError.serverUnavailable); return true }
        tasks[id] = Task { [weak self] in
            guard let self else { return }
            defer { tasks.removeValue(forKey: id) }
            do {
                try await fill(request)
                if mayComplete(request, id: id) { request.finishLoading() }
            } catch {
                if mayComplete(request, id: id) { request.finishLoading(with: error is CancellationError ? MusicError.cancelled : (error as? MusicError ?? MusicError.serverUnavailable)) }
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

    private func provideInformation(_ reply: MediaRangeDelivery, to request: AVAssetResourceLoadingRequest) {
        guard let information = request.contentInformationRequest else { return }
        information.contentLength = reply.range.total
        information.isByteRangeAccessSupported = true
        information.contentType = reply.mimeType.flatMap { UTType(mimeType: $0)?.identifier }
            ?? UTType(filenameExtension: authorization.url.pathExtension)?.identifier
            ?? UTType.data.identifier
    }

    private func fill(_ request: AVAssetResourceLoadingRequest) async throws {
        try checkAdmission { request.isCancelled }
        var deliveredData = false
        if let dataRequest = request.dataRequest {
            try await readWindow(requestedOffset: dataRequest.requestedOffset, currentOffset: dataRequest.currentOffset,
                                 requestedLength: Int64(dataRequest.requestedLength),
                                 allToEnd: dataRequest.requestsAllDataToEndOfResource,
                                 requestIsCancelled: { request.isCancelled }) { reply in
                if !deliveredData { provideInformation(reply, to: request) }
                deliveredData = true
                dataRequest.respond(with: reply.data)
            }
        }
        // An information-only request or an already-complete window still
        // needs verified metadata. Never deliver probe bytes as requested data.
        if !deliveredData, request.contentInformationRequest != nil {
            try await readRange(offset: 0, count: 2, requestIsCancelled: { request.isCancelled }) { reply in
                provideInformation(reply, to: request)
            }
        }
    }
}
#endif
