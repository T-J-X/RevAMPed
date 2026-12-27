import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import RevAMPedDomain
import Synchronization

/// Finite, bounded HTTP seam. Production never uses Plex authorization or a shared URLSession.
public protocol LyricsHTTPTransport: Sendable {
    func send(_ request: URLRequest, maximumBytes: Int) async throws -> LyricsHTTPResponse
}

public struct LyricsHTTPResponse: Sendable {
    public let data: Data
    public let status: Int
    public let url: URL
    public let headers: [String: String]
    public init(data: Data, status: Int, url: URL, headers: [String: String] = [:]) {
        self.data = data; self.status = status; self.url = url; self.headers = headers
    }
}

private final class LyricsNoRedirect: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest) async -> URLRequest? { nil }
}

private struct NativeLyricsHTTPTransport: LyricsHTTPTransport {
    func send(_ request: URLRequest, maximumBytes: Int) async throws -> LyricsHTTPResponse {
        try Task.checkCancellation()
        #if canImport(FoundationNetworking)
        // URLSession.AsyncBytes is unavailable here. Keep bounded responses
        // mandatory and permit only explicitly injected fixture transports.
        throw URLError(.unsupportedURL)
        #else
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil; configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil; configuration.httpShouldSetCookies = false
        configuration.timeoutIntervalForRequest = 10; configuration.timeoutIntervalForResource = 15
        configuration.httpMaximumConnectionsPerHost = 1
        let session = URLSession(configuration: configuration, delegate: LyricsNoRedirect(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        let (bytes, response) = try await session.bytes(for: request)
        defer { bytes.task.cancel() }
        guard let response = response as? HTTPURLResponse, let url = response.url,
              response.expectedContentLength <= maximumBytes else { throw URLError(.cannotParseResponse) }
        var data = Data()
        for try await byte in bytes {
            try Task.checkCancellation()
            guard data.count < maximumBytes else { throw URLError(.dataLengthExceedsMaximum) }
            data.append(byte)
        }
        var headers: [String: String] = [:]
        for (key, value) in response.allHeaderFields {
            if let key = key as? String { headers[key.lowercased()] = String(describing: value) }
        }
        return .init(data: data, status: response.statusCode, url: url, headers: headers)
        #endif
    }
}

/// Cancellation removes a caller synchronously; actor cleanup may follow without authorizing a late send.
private final class LyricsDispatchSubscribers: Sendable {
    private let active = Mutex(Set<UUID>())
    func insert(_ id: UUID) { active.withLock { _ = $0.insert(id) } }
    func remove(_ id: UUID) { active.withLock { _ = $0.remove(id) } }
    var hasActive: Bool { active.withLock { !$0.isEmpty } }
    func permits(_ currentEpoch: () -> Bool) -> Bool {
        active.withLock { !$0.isEmpty && !Task.isCancelled && currentEpoch() }
    }
}

/// One actor per process, supplied to the existing LyricsSession. Caches only session-local results.
public actor LRCLIBLyricsProvider {
    private struct Key: Hashable, Sendable { let descriptor: LyricsLookupDescriptor; let epoch: UUID }
    private struct Cached { let outcome: LyricsLookupOutcome; let expires: Date; let cost: Int; var used: UInt64 }
    private struct Work {
        let task: Task<LyricsLookupOutcome, Never>
        let admission: LyricsDispatchSubscribers
        var subscribers: Set<UUID>
    }
    private struct Record: Decodable {
        let id: Int64
        let trackName: String
        let artistName: String
        let albumName: String?
        let duration: Double
        let instrumental: Bool
        let plainLyrics: String?
        let syncedLyrics: String?
    }
    private nonisolated let epoch = Mutex(UUID())
    public nonisolated let isConfigured: Bool
    private let identity: LyricsClientIdentity?
    private let transport: any LyricsHTTPTransport
    private let now: @Sendable () -> Date
    private let sleep: @Sendable (Duration) async throws -> Void
    private let beforeDispatch: (@Sendable () async -> Void)?
    private let timeout: Duration
    private let spacing: Duration
    private let maximumEntries: Int
    private let maximumCacheBytes: Int
    private var cache: [Key: Cached] = [:]
    private var work: [Key: Work] = [:]
    private var tail: Task<Void, Never>?
    private var lastCompletion: Date?
    private var retryAfter: Date?
    private var usage: UInt64 = 0
    static let maximumResponseBytes = 3 * 1_024 * 1_024

    /// Nil identity reports notConfigured without constructing a native URLSession or making HTTP requests.
    public init(identity: LyricsClientIdentity?, transport: (any LyricsHTTPTransport)? = nil) {
        self.identity = identity; isConfigured = identity != nil
        self.transport = transport ?? NativeLyricsHTTPTransport()
        now = { .now }; sleep = { try await Task.sleep(for: $0) }
        beforeDispatch = nil
        timeout = .seconds(15); spacing = .milliseconds(500)
        maximumEntries = 32; maximumCacheBytes = 8 * 1_024 * 1_024
    }

    init(identity: LyricsClientIdentity?, transport: any LyricsHTTPTransport,
         now: @escaping @Sendable () -> Date = { .now },
         sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
         timeout: Duration = .seconds(15), spacing: Duration = .milliseconds(500),
         maximumEntries: Int = 32, maximumCacheBytes: Int = 8 * 1_024 * 1_024,
         beforeDispatch: (@Sendable () async -> Void)? = nil) {
        self.identity = identity; isConfigured = identity != nil; self.transport = transport
        self.now = now; self.sleep = sleep; self.timeout = timeout; self.spacing = spacing
        self.beforeDispatch = beforeDispatch
        self.maximumEntries = max(0, min(32, maximumEntries)); self.maximumCacheBytes = max(0, min(8 * 1_024 * 1_024, maximumCacheBytes))
    }

    /// Synchronous privacy fence: every old dispatch/cache/publication becomes inadmissible before any await.
    public nonisolated func retire() {
        epoch.withLock { $0 = UUID() }
        Task { [weak self] in await self?.purgeRetired() }
    }

    public func lookup(_ descriptor: LyricsLookupDescriptor) async -> LyricsLookupOutcome {
        guard !Task.isCancelled else { return .cancelled }
        guard identity != nil else { return .notConfigured }
        purgeRetired()
        let key = Key(descriptor: descriptor, epoch: epoch.withLock { $0 }), subscriber = UUID()
        let time = now()
        cache = cache.filter { $0.value.expires > time }
        if var entry = cache[key] {
            usage &+= 1; entry.used = usage; cache[key] = entry
            return live(key) ? entry.outcome : .cancelled
        }
        let task: Task<LyricsLookupOutcome, Never>
        let admission: LyricsDispatchSubscribers
        if var existing = work[key] {
            guard existing.subscribers.count < 32 else { return .failed(.busy) }
            admission = existing.admission; admission.insert(subscriber)
            existing.subscribers.insert(subscriber); work[key] = existing; task = existing.task
        } else {
            guard work.count < 32 else { return .failed(.busy) }
            admission = LyricsDispatchSubscribers(); admission.insert(subscriber)
            let previous = tail
            task = Task {
                if let previous { await previous.value }
                guard !Task.isCancelled else { return .cancelled }
                return await self.perform(key, admission: admission)
            }
            work[key] = Work(task: task, admission: admission, subscribers: [subscriber])
            tail = Task { _ = await task.value }
        }
        let result = await withTaskCancellationHandler { await LyricsLookupSubscriber.value(of: task) } onCancel: {
            admission.remove(subscriber)
            Task { await self.detach(subscriber, from: key) }
        }
        detach(subscriber, from: key)
        guard !Task.isCancelled, live(key) else { return .cancelled }
        return result
    }

    private func live(_ key: Key) -> Bool { epoch.withLock { $0 == key.epoch } }
    private func purgeRetired() {
        cache = cache.filter { live($0.key) }
        for (key, value) in work where !live(key) { value.task.cancel(); work.removeValue(forKey: key) }
    }
    private func detach(_ subscriber: UUID, from key: Key) {
        guard var value = work[key] else { return }
        value.admission.remove(subscriber)
        value.subscribers.remove(subscriber)
        if value.subscribers.isEmpty { value.task.cancel(); work.removeValue(forKey: key) }
        else { work[key] = value }
    }

    private func perform(_ key: Key, admission: LyricsDispatchSubscribers) async -> LyricsLookupOutcome {
        guard live(key), !Task.isCancelled, admission.hasActive, let identity else { return .cancelled }
        if let retryAfter, retryAfter > now() { return .failed(.deferred(until: retryAfter)) }
        if let lastCompletion {
            let components = spacing.components
            let interval = Double(components.seconds) + Double(components.attoseconds) / 1e18
            let remaining = interval - now().timeIntervalSince(lastCompletion)
            if remaining > 0 {
                do { try await sleep(.seconds(remaining)) } catch { return .cancelled }
            }
        }
        guard live(key), !Task.isCancelled, admission.hasActive else { return .cancelled }
        if let retryAfter, retryAfter > now() { return .failed(.deferred(until: retryAfter)) }
        var parts = URLComponents()
        parts.scheme = "https"; parts.host = "lrclib.net"; parts.path = "/api/get"
        parts.queryItems = [URLQueryItem(name: "track_name", value: key.descriptor.title),
                            URLQueryItem(name: "artist_name", value: key.descriptor.artist),
                            URLQueryItem(name: "duration", value: String(key.descriptor.durationSeconds))]
        if let album = key.descriptor.album { parts.queryItems?.append(.init(name: "album_name", value: album)) }
        guard let url = parts.url, url.absoluteString.utf8.count <= 24_576 else { return .failed(.invalidResponse) }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalAndRemoteCacheData, timeoutInterval: 10)
        request.httpMethod = "GET"; request.setValue(identity.headerValue, forHTTPHeaderField: "User-Agent")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let transport = transport, timeout = timeout, capturedRequest = request, beforeDispatch = beforeDispatch
        let response: LyricsHTTPResponse
        defer { lastCompletion = now() }
        do {
            response = try await LyricsHTTPDeadline.send(timeout: timeout) {
                if let beforeDispatch { await beforeDispatch() }
                // Send admission is synchronous; already admitted work may finish after retirement.
                guard admission.permits({ self.epoch.withLock { $0 == key.epoch } }) else { throw CancellationError() }
                return try await transport.send(capturedRequest, maximumBytes: Self.maximumResponseBytes)
            }
        } catch {
            guard live(key), !Task.isCancelled, admission.hasActive else { return .cancelled }
            if error is CancellationError { return .cancelled }
            if let error = error as? URLError, error.code == .timedOut { return .failed(.timeout) }
            return .failed(.unavailable)
        }
        guard live(key), !Task.isCancelled, admission.hasActive else { return .cancelled }
        guard response.data.count <= Self.maximumResponseBytes, response.headers.count <= 64,
              response.headers.allSatisfy({ $0.key.utf8.count <= 128 && $0.value.utf8.count <= 1024 }),
              response.url.scheme == "https", response.url.host?.lowercased() == "lrclib.net",
              response.url.port == nil || response.url.port == 443,
              response.url.user == nil, response.url.password == nil, response.url.fragment == nil,
              response.url == url else { return .failed(.invalidResponse) }
        let headers = Dictionary(response.headers.map { ($0.key.lowercased(), $0.value) }, uniquingKeysWith: { first, _ in first })
        let outcome: LyricsLookupOutcome
        switch response.status {
        case 404: outcome = .noMatch
        case 429, 503:
            let until = Self.retryDate(headers["retry-after"], now: now())
            retryAfter = max(retryAfter ?? until, until)
            return .failed(response.status == 429 ? .rateLimited(until: until) : .serverBusy(until: until))
        case 200:
            guard headers["content-type"].map({ $0.lowercased().hasPrefix("application/json") }) ?? true else { return .failed(.invalidResponse) }
            outcome = decode(response.data, descriptor: key.descriptor)
        default: return .failed(response.status >= 500 ? .unavailable : .invalidResponse)
        }
        guard live(key), !Task.isCancelled, admission.hasActive else { return .cancelled }
        switch outcome {
        case .available, .instrumental, .noMatch: insert(outcome, key: key)
        default: break
        }
        return outcome
    }

    private func decode(_ data: Data, descriptor: LyricsLookupDescriptor) -> LyricsLookupOutcome {
        guard let record = try? JSONDecoder().decode(Record.self, from: data), record.id > 0,
              LyricsLookupDescriptor(recording: descriptor.recording, title: record.trackName, artist: record.artistName,
                                     album: record.albumName.flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 },
                                     durationSeconds: record.duration) != nil,
              let provenance = LyricsProviderProvenance(recordID: record.id, fetchedAt: now(), descriptor: descriptor) else { return .failed(.invalidResponse) }
        guard descriptor.matches(title: record.trackName, artist: record.artistName, album: record.albumName,
                                 duration: record.duration) else { return .ambiguous }
        if record.instrumental {
            guard (record.plainLyrics?.isEmpty ?? true) && (record.syncedLyrics?.isEmpty ?? true) else { return .failed(.invalidResponse) }
            return .instrumental(provenance)
        }
        for (text, format) in [(record.syncedLyrics, LyricsFormat.lrc), (record.plainLyrics, .plain)] {
            guard let text, !text.isEmpty, text.utf8.count <= LyricsParser.maximumInputBytes else { continue }
            if let content = try? LyricsParser.parseProvider(text: text, descriptor: descriptor, format: format, provenance: provenance) {
                return .available(content)
            }
        }
        return .failed(.invalidResponse)
    }

    private func insert(_ outcome: LyricsLookupOutcome, key: Key) {
        let cost: Int
        if case .available(let content) = outcome {
            cost = content.rawText.utf8.count * 2 + content.lines.reduce(0) { $0 + $1.text.utf8.count + 512 }
                + content.metadata.reduce(0) { $0 + $1.key.utf8.count + $1.value.utf8.count + 512 } + 16_384
        } else { cost = 16_384 }
        guard maximumEntries > 0, cost <= maximumCacheBytes else { return }
        usage &+= 1
        let ttl: TimeInterval = outcome == .noMatch ? 300 : 1800
        cache[key] = Cached(outcome: outcome, expires: now().addingTimeInterval(ttl), cost: cost, used: usage)
        while cache.count > maximumEntries || cache.values.reduce(0, { $0 + $1.cost }) > maximumCacheBytes {
            guard let oldest = cache.min(by: { $0.value.used < $1.value.used })?.key else { break }
            cache.removeValue(forKey: oldest)
        }
    }

    private static func retryDate(_ value: String?, now: Date) -> Date {
        if let value, let seconds = Double(value), seconds.isFinite, seconds >= 0 {
            return seconds <= 31_536_000 ? now.addingTimeInterval(seconds) : .distantFuture
        }
        if let value {
            let formatter = DateFormatter(); formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.timeZone = TimeZone(secondsFromGMT: 0); formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
            if let date = formatter.date(from: value) { return max(now, date) }
        }
        return now.addingTimeInterval(60)
    }
}

/// A cancelled subscriber stops waiting immediately while other subscribers retain the shared work.
private actor LyricsLookupSubscriber {
    private var continuation: CheckedContinuation<LyricsLookupOutcome, Never>?
    private var watcher: Task<Void, Never>?
    private var finished = false

    static func value(of task: Task<LyricsLookupOutcome, Never>) async -> LyricsLookupOutcome {
        let subscriber = LyricsLookupSubscriber()
        return await withTaskCancellationHandler {
            guard !Task.isCancelled else { return .cancelled }
            return await withCheckedContinuation { continuation in
                Task { await subscriber.begin(continuation, task: task) }
            }
        } onCancel: { Task { await subscriber.complete(.cancelled) } }
    }

    private func begin(_ continuation: CheckedContinuation<LyricsLookupOutcome, Never>,
                       task: Task<LyricsLookupOutcome, Never>) {
        guard !finished else { continuation.resume(returning: .cancelled); return }
        self.continuation = continuation
        watcher = Task { let outcome = await task.value; self.complete(outcome) }
    }

    private func complete(_ outcome: LyricsLookupOutcome) {
        guard !finished else { return }; finished = true
        continuation?.resume(returning: outcome); continuation = nil
        watcher?.cancel(); watcher = nil
    }
}

/// Bounds the caller's wait even if a fixture transport finishes late; the losing task is cancelled.
private actor LyricsHTTPDeadline {
    private var continuation: CheckedContinuation<LyricsHTTPResponse, any Error>?
    private var workers: [Task<Void, Never>] = []
    private var finished = false
    static func send(timeout: Duration, operation: @escaping @Sendable () async throws -> LyricsHTTPResponse) async throws -> LyricsHTTPResponse {
        let race = LyricsHTTPDeadline()
        return try await withTaskCancellationHandler {
            try Task.checkCancellation()
            return try await withCheckedThrowingContinuation { continuation in
                Task { await race.begin(continuation, timeout: timeout, operation: operation) }
            }
        } onCancel: { Task { await race.complete(.failure(CancellationError())) } }
    }
    private func begin(_ continuation: CheckedContinuation<LyricsHTTPResponse, any Error>, timeout: Duration,
                       operation: @escaping @Sendable () async throws -> LyricsHTTPResponse) {
        guard !finished else { continuation.resume(throwing: CancellationError()); return }
        self.continuation = continuation
        workers = [Task {
            do { let response = try await operation(); self.complete(.success(response)) }
            catch { self.complete(.failure(error)) }
        }, Task {
            do { try await Task.sleep(for: timeout); self.complete(.failure(URLError(.timedOut))) }
            catch { }
        }]
    }
    private func complete(_ result: Result<LyricsHTTPResponse, any Error>) {
        guard !finished else { return }; finished = true
        continuation?.resume(with: result); continuation = nil
        workers.forEach { $0.cancel() }; workers = []
    }
}
