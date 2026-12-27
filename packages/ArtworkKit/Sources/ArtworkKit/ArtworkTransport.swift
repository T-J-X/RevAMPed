import Foundation
import RevAMPedDomain

/// An immutable per-request delegate never forwards authorization across an origin boundary.
final class ArtworkRedirectDelegate: NSObject, URLSessionTaskDelegate, Sendable {
    let origin: ArtworkOrigin

    init(origin: ArtworkOrigin) { self.origin = origin }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(request.url.flatMap { origin.allows($0) ? request : nil })
    }
}

/// Four workers cap aggregate network buffers and ImageIO decoding, across all origins.
actor ArtworkWorkers {
    private let maximum = 4
    private var active = 0
    private var waiting: [(id: UUID, continuation: CheckedContinuation<Bool, Never>)] = []

    /// Internal diagnostics for verifying cancellation after an operation actually queues.
    var queuedOperationCount: Int { waiting.count }

    func run(request: AuthorizedRequest, pixelSize: Int) async -> Data? {
        await run { await ArtworkTransport.load(request: request, pixelSize: pixelSize) }
    }

    /// Local images share the network pipeline's four-worker decode limit.
    func run(data: Data, pixelSize: Int, expectedRevision: String) async -> Data? {
        await run { await ArtworkTransport.decode(data: data, pixelSize: pixelSize, expectedRevision: expectedRevision) }
    }

    /// Shared operation gate; the request and local-byte paths both enter this same limit.
    func run(operation: @Sendable () async -> Data?) async -> Data? {
        guard await acquire() else { return nil }
        defer { release() }
        guard !Task.isCancelled else { return nil }
        return await operation()
    }

    private func acquire() async -> Bool {
        guard !Task.isCancelled else { return false }
        if active < maximum { active += 1; return true }
        let id = UUID()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                if Task.isCancelled { continuation.resume(returning: false) }
                else { waiting.append((id, continuation)) }
            }
        } onCancel: {
            Task { await self.cancel(id) }
        }
    }

    private func cancel(_ id: UUID) {
        guard let index = waiting.firstIndex(where: { $0.id == id }) else { return }
        waiting.remove(at: index).continuation.resume(returning: false)
    }

    private func release() {
        if waiting.isEmpty { active -= 1 }
        else { waiting.removeFirst().continuation.resume(returning: true) }
    }
}

enum ArtworkTransport {
    /// Verifies the original image before normalization on the concurrent executor.
    @concurrent static func decode(data: Data, pixelSize: Int, expectedRevision: String) async -> Data? {
        guard await LocalArtworkIdentity.matches(data, expectedRevision: expectedRevision), !Task.isCancelled else { return nil }
        return ArtworkDecoder.thumbnail(data, pixelSize: pixelSize)
    }

    /// The generic executor keeps decoding independent of callers' UI isolation.
    @concurrent static func load(request: AuthorizedRequest, pixelSize: Int, configuration: URLSessionConfiguration = .ephemeral) async -> Data? {
        guard request.isCurrent, !Task.isCancelled, let origin = ArtworkOrigin(request.url),
              ArtworkIdentity.isSafeResourcePath(request.url.path) else { return nil }
        configuration.urlCache = nil
        configuration.urlCredentialStorage = nil
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.timeoutIntervalForRequest = 15
        configuration.timeoutIntervalForResource = 30
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        var urlRequest = URLRequest(url: request.url)
        urlRequest.allHTTPHeaderFields = request.headers
        urlRequest.httpMethod = "GET"
        urlRequest.setValue("image/*", forHTTPHeaderField: "Accept")
        let redirectDelegate = ArtworkRedirectDelegate(origin: origin)
        do {
            let (bytes, response) = try await session.bytes(for: urlRequest, delegate: redirectDelegate)
            guard let response = response as? HTTPURLResponse,
                  response.url.map(origin.allows) == true,
                  request.observeResponse(status: response.statusCode),
                  response.statusCode == 200,
                  response.expectedContentLength <= ArtworkDecoder.maximumInputBytes else { return nil }
            var data = Data()
            data.reserveCapacity(Int(min(max(response.expectedContentLength, 0), 512 * 1024)))
            for try await byte in bytes {
                guard data.count < ArtworkDecoder.maximumInputBytes, !Task.isCancelled else { return nil }
                if data.count.isMultiple(of: 16_384), !request.isCurrent { return nil }
                data.append(byte)
            }
            try Task.checkCancellation()
            guard request.isCurrent else { return nil }
            let thumbnail = ArtworkDecoder.thumbnail(data, pixelSize: pixelSize)
            return request.isCurrent && !Task.isCancelled ? thumbnail : nil
        } catch {
            // Network errors can carry authenticated URLs. They never leave this boundary.
            return nil
        }
    }
}
