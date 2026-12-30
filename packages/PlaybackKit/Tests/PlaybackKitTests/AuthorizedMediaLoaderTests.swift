import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import RevAMPedDomain
import Testing
@testable import PlaybackKit

/// Actual loader/admission studies with finite injected replies. No asset/player/default send or media.
@MainActor
@Suite
struct AuthorizedMediaLoaderTests {
    @Test func strongRangesUseTheActualSafeConditionalRequest() async throws {
        let transport = ScriptedRangeReplies([
            rangeReply(offset: 0, total: 8, tag: "\"edition-A\"", bytes: [1, 2, 3, 4]),
            rangeReply(offset: 4, total: 8, tag: "\"edition-A\"", bytes: [5, 6, 7, 8])
        ])
        let loader = try fixtureLoader { request, limit in try await transport.send(request, limit: limit) }
        defer { loader.cancel() }
        let sink = RangeSink()
        #expect(loader.rangeConsistency == .notStarted)
        try await loader.readRange(offset: 0, count: 4, deliver: sink.append)
        try await loader.readRange(offset: 4, count: 4, deliver: sink.append)
        #expect(sink.bytes == Data([1, 2, 3, 4, 5, 6, 7, 8]))
        #expect(loader.rangeConsistency == .strongValidator)
        let requests = await transport.requests
        #expect(requests.count == 2)
        #expect(requests.map { $0.value(forHTTPHeaderField: "Range") } == ["bytes=0-3", "bytes=4-7"])
        #expect(requests.map { $0.value(forHTTPHeaderField: "If-Range") } == [nil, "\"edition-A\""])
        #expect(requests.allSatisfy { $0.value(forHTTPHeaderField: "Accept-Encoding") == "identity" })
        #expect(requests.allSatisfy { $0.value(forHTTPHeaderField: "X-RevAMPed-Fixture") == "finite-only" })
        #expect(await transport.limits == [4, 4])
    }

    @Test(arguments: [Int64(1), 8, Int64.max])
    func aDeclaredLengthIsLocalToThisReader(bytes: Int64) async throws {
        let authorization = AuthorizedRequest(url: URL(string: "https://range-fixture.invalid/original")!,
            headers: [:], expectedOriginalBytes: bytes, isCurrent: { true }, reject: { true })
        let replies = ScriptedRangeReplies([
            rangeReply(offset: 0, total: bytes == 1 ? 2 : 1, tag: nil, bytes: [9]),
            rangeReply(offset: 0, total: bytes, tag: "\"matched\"", bytes: [3])
        ])
        let loader = try AuthorizedMediaLoader(authorization: authorization, transport: { request, limit in
            try await replies.send(request, limit: limit)
        }, validatorPolicy: .reportUnverified)
        defer { loader.cancel() }
        let sink = RangeSink()
        #expect(await attempt(loader, sink: sink, count: 1) == .failure(.invalidResponse))
        #expect(loader.rangeConsistency == .notStarted && sink.deliveries.isEmpty)
        #expect(await attempt(loader, sink: sink, count: 1) == .success)
        #expect(loader.rangeConsistency == .strongValidator && sink.bytes == Data([3]))
        let sent = await replies.requests
        #expect(sent.count == 2)
        for request in sent {
            let names = Set((request.allHTTPHeaderFields ?? [:]).keys.map { $0.lowercased() })
            #expect(names == ["range", "accept-encoding"])
        }
        #expect(String(reflecting: authorization) == "AuthorizedRequest(redacted)")
        #expect(Mirror(reflecting: authorization).children.isEmpty)
    }

    @Test(arguments: [Int64(0), -1, Int64.min])
    func invalidOriginalSizesAreRejectedAtConstruction(bytes: Int64) {
        let authorization = AuthorizedRequest(url: URL(string: "https://range-fixture.invalid/original")!,
            headers: [:], expectedOriginalBytes: bytes, isCurrent: { true }, reject: { true })
        #expect(throws: MusicError.invalidResponse) {
            _ = try AuthorizedMediaLoader(authorization: authorization, transport: { _, _ in
                Issue.record("Dispatched a request with an impossible size")
                throw MusicError.invalidResponse
            })
        }
    }

    @Test func equalLengthChangedValidatorNeverDeliversSplicedBytes() async throws {
        let transport = ScriptedRangeReplies([
            rangeReply(offset: 0, total: 8, tag: "\"edition-A\"", bytes: [1, 2, 3, 4]),
            rangeReply(offset: 4, total: 8, tag: "\"edition-B\"", bytes: [91, 92, 93, 94])
        ])
        let loader = try fixtureLoader { request, limit in try await transport.send(request, limit: limit) }
        defer { loader.cancel() }
        let sink = RangeSink()
        try await loader.readRange(offset: 0, count: 4, deliver: sink.append)
        let result = await attempt(loader, sink: sink, offset: 4)
        #expect(result == .failure(.invalidResponse))
        #expect(sink.deliveries.count == 1)
        #expect(sink.bytes == Data([1, 2, 3, 4]))
        #expect(loader.rangeConsistency == .strongValidator)
    }

    @Test func sameValidatorWithChangedLengthPreservesTheAcceptedRepresentation() async throws {
        let transport = ScriptedRangeReplies([
            rangeReply(offset: 0, total: 8, tag: "\"A\"", bytes: [1, 2, 3, 4]),
            rangeReply(offset: 4, total: 12, tag: "\"A\"", bytes: [5, 6, 7, 8]),
            rangeReply(offset: 4, total: 8, tag: "\"A\"", bytes: [5, 6, 7, 8])
        ])
        let loader = try fixtureLoader { request, limit in try await transport.send(request, limit: limit) }
        defer { loader.cancel() }
        let sink = RangeSink()
        try await loader.readRange(offset: 0, count: 4, deliver: sink.append)
        #expect(await attempt(loader, sink: sink, offset: 4) == .failure(.invalidResponse))
        #expect(sink.deliveries.count == 1)
        try await loader.readRange(offset: 4, count: 4, deliver: sink.append)
        #expect(sink.bytes == Data([1, 2, 3, 4, 5, 6, 7, 8]))
    }

    @Test(arguments: CanonicallyEquivalentTagPair.allCases)
    private func distinctOpaqueValidatorOctetsCannotUseUnicodeCanonicalEquality(_ pair: CanonicallyEquivalentTagPair) async throws {
        let transport = ScriptedRangeReplies([
            rangeReply(offset: 0, total: 8, tag: pair.pinned, bytes: [1, 2, 3, 4]),
            rangeReply(offset: 4, total: 8, tag: pair.other, bytes: [91, 92, 93, 94]),
            rangeReply(offset: 4, total: 8, tag: pair.pinned, bytes: [5, 6, 7, 8])
        ])
        let loader = try fixtureLoader { request, limit in try await transport.send(request, limit: limit) }
        defer { loader.cancel() }
        let sink = RangeSink()
        try await loader.readRange(offset: 0, count: 4, deliver: sink.append)
        #expect(await attempt(loader, sink: sink, offset: 4) == .failure(.invalidResponse))
        #expect(sink.bytes == Data([1, 2, 3, 4]))
        #expect(sink.deliveries.count == 1)
        #expect(loader.rangeConsistency == .strongValidator)
        try await loader.readRange(offset: 4, count: 4, deliver: sink.append)
        #expect(sink.bytes == Data([1, 2, 3, 4, 5, 6, 7, 8]))
        let requests = await transport.requests
        #expect(requests.count == 3)
        #expect(requests.dropFirst().allSatisfy { request in
            request.value(forHTTPHeaderField: "If-Range")?.utf8.elementsEqual(pair.pinned.utf8) == true
        })
    }

    @Test(arguments: PinnedTagFault.allCases)
    private func pinnedRangesCannotLoseOrDowngradeTheirValidator(_ fault: PinnedTagFault) async throws {
        let transport = ScriptedRangeReplies([
            rangeReply(offset: 0, total: 8, tag: "\"A\"", bytes: [1, 2, 3, 4]),
            rangeReply(offset: 4, total: 8, tag: fault.value, bytes: [9, 9, 9, 9]),
            rangeReply(offset: 4, total: 8, tag: "\"A\"", bytes: [5, 6, 7, 8])
        ])
        let loader = try fixtureLoader { request, limit in try await transport.send(request, limit: limit) }
        defer { loader.cancel() }
        let sink = RangeSink()
        try await loader.readRange(offset: 0, count: 4, deliver: sink.append)
        #expect(await attempt(loader, sink: sink, offset: 4) == .failure(.invalidResponse))
        #expect(sink.deliveries.count == 1)
        #expect(loader.rangeConsistency == .strongValidator)
        try await loader.readRange(offset: 4, count: 4, deliver: sink.append)
        #expect(sink.bytes == Data([1, 2, 3, 4, 5, 6, 7, 8]))
    }

    @Test(arguments: UnverifiedTag.allCases)
    private func laterStrongValidationNeverUpgradesEarlierUnverifiedCoverage(_ initial: UnverifiedTag) async throws {
        let transport = ScriptedRangeReplies([
            rangeReply(offset: 0, total: 12, tag: initial.value, bytes: [1, 2, 3, 4]),
            rangeReply(offset: 4, total: 12, tag: "\"later\"", bytes: [5, 6, 7, 8]),
            rangeReply(offset: 8, total: 12, tag: "\"later\"", bytes: [9, 10, 11, 12])
        ])
        let loader = try fixtureLoader(policy: .reportUnverified) { request, limit in try await transport.send(request, limit: limit) }
        defer { loader.cancel() }
        let sink = RangeSink()
        for offset in [Int64(0), 4, 8] {
            try await loader.readRange(offset: offset, count: 4, deliver: sink.append)
            #expect(loader.rangeConsistency == .unverified)
        }
        #expect(sink.bytes == Data((1...12).map { UInt8($0) }))
        #expect(await transport.requests.map { $0.value(forHTTPHeaderField: "If-Range") } == [nil, nil, "\"later\""])
    }

    @Test(arguments: MalformedTag.allCases)
    private func malformedPresentInitialTagsCannotMasqueradeAsMissing(_ tag: MalformedTag) async throws {
        let transport = ScriptedRangeReplies([
            rangeReply(offset: 0, total: 4, tag: tag.value, bytes: [1, 2, 3, 4]),
            rangeReply(offset: 0, total: 4, tag: "\"valid\"", bytes: [1, 2, 3, 4])
        ])
        let loader = try fixtureLoader { request, limit in try await transport.send(request, limit: limit) }
        defer { loader.cancel() }
        let sink = RangeSink()
        #expect(await attempt(loader, sink: sink) == .failure(.invalidResponse))
        #expect(sink.deliveries.isEmpty)
        #expect(loader.rangeConsistency == .notStarted)
        try await loader.readRange(offset: 0, count: 4, deliver: sink.append)
        #expect(loader.rangeConsistency == .strongValidator)
    }

    @Test(arguments: ValidStrongTag.allCases)
    private func validOpaqueStrongTagsAreComparedWithoutNormalizingTheirContent(_ tag: ValidStrongTag) async throws {
        let transport = ScriptedRangeReplies([
            rangeReply(offset: 0, total: 8, tag: tag.value, bytes: [1, 2, 3, 4]),
            rangeReply(offset: 4, total: 8, tag: tag.value, bytes: [5, 6, 7, 8])
        ])
        let loader = try fixtureLoader { request, limit in try await transport.send(request, limit: limit) }
        defer { loader.cancel() }
        let sink = RangeSink()
        try await loader.readRange(offset: 0, count: 4, deliver: sink.append)
        try await loader.readRange(offset: 4, count: 4, deliver: sink.append)
        #expect(loader.rangeConsistency == .strongValidator)
        #expect(sink.deliveries.count == 2)
        #expect(await transport.requests.last?.value(forHTTPHeaderField: "If-Range") == tag.conditionalValue)
    }

    @Test func alreadyDispatchedParallelRangeCannotReplaceTheFirstAcceptedPin() async throws {
        let first = HeldRangeReply(), second = HeldRangeReply()
        let loader = try fixtureLoader { request, limit in
            if request.value(forHTTPHeaderField: "Range") == "bytes=0-3" { return try await first.send(request, limit: limit) }
            return try await second.send(request, limit: limit)
        }
        defer { loader.cancel() }
        let sink = RangeSink()
        let firstTask = Task { await attempt(loader, sink: sink) }
        let secondTask = Task { await attempt(loader, sink: sink, offset: 4) }
        await first.waitUntilHeld(); await second.waitUntilHeld()
        try await first.respond(rangeReply(offset: 0, total: 8, tag: "\"first\"", bytes: [1, 2, 3, 4]))
        #expect(await firstTask.value == .success)
        try await second.respond(rangeReply(offset: 4, total: 8, tag: "\"other\"", bytes: [8, 8, 8, 8]))
        #expect(await secondTask.value == .failure(.invalidResponse))
        #expect(sink.bytes == Data([1, 2, 3, 4]))
        #expect(await second.request?.value(forHTTPHeaderField: "If-Range") == nil)
        #expect(loader.rangeConsistency == .strongValidator)
    }

    @Test func reverseParallelCompletionUsesTheActualFirstAcceptedReply() async throws {
        let first = HeldRangeReply(), second = HeldRangeReply()
        let loader = try fixtureLoader { request, limit in
            if request.value(forHTTPHeaderField: "Range") == "bytes=0-3" { return try await first.send(request, limit: limit) }
            return try await second.send(request, limit: limit)
        }
        defer { loader.cancel() }
        let sink = RangeSink()
        let a = Task { await attempt(loader, sink: sink) }, b = Task { await attempt(loader, sink: sink, offset: 4) }
        await first.waitUntilHeld(); await second.waitUntilHeld()
        try await second.respond(rangeReply(offset: 4, total: 8, tag: "\"same\"", bytes: [5, 6, 7, 8]))
        #expect(await b.value == .success)
        try await first.respond(rangeReply(offset: 0, total: 8, tag: "\"same\"", bytes: [1, 2, 3, 4]))
        #expect(await a.value == .success)
        #expect(sink.deliveries.map(\.range.start) == [4, 0])
        #expect(loader.rangeConsistency == .strongValidator)
    }

    @Test func cancelledTaskCannotPublishAReplyFromCancellationIgnoringTransport() async throws {
        let held = HeldRangeReply()
        let loader = try fixtureLoader { request, limit in try await held.send(request, limit: limit) }
        defer { loader.cancel() }
        let sink = RangeSink(), task = Task { await attempt(loader, sink: sink) }
        await held.waitUntilHeld()
        task.cancel()
        try await held.respond(rangeReply(offset: 0, total: 4, tag: "\"late\"", bytes: [1, 2, 3, 4]))
        #expect(await task.value == .cancelled)
        #expect(sink.deliveries.isEmpty)
        #expect(loader.rangeConsistency == .notStarted)
    }

    @Test func synchronousRetirementRejectsHeldReplyAndEveryNewRead() async throws {
        let held = HeldRangeReply()
        let loader = try fixtureLoader { request, limit in try await held.send(request, limit: limit) }
        let sink = RangeSink(), task = Task { await attempt(loader, sink: sink) }
        await held.waitUntilHeld()
        loader.cancel()
        try await held.respond(rangeReply(offset: 0, total: 4, tag: "\"late\"", bytes: [1, 2, 3, 4]))
        #expect(await task.value == .cancelled)
        #expect(await attempt(loader, sink: sink) == .cancelled)
        #expect(await held.requestCount == 1)
        #expect(sink.deliveries.isEmpty)
        #expect(loader.rangeConsistency == .notStarted)
        loader.cancel()
    }

    @Test func currentRequestCancellationIsCheckedAfterTheFetchAwait() async throws {
        let held = HeldRangeReply()
        let loader = try fixtureLoader { request, limit in try await held.send(request, limit: limit) }
        defer { loader.cancel() }
        let sink = RangeSink()
        let task = Task { await attempt(loader, sink: sink, requestIsCancelled: { sink.requestIsCancelled }) }
        await held.waitUntilHeld()
        sink.requestIsCancelled = true
        try await held.respond(rangeReply(offset: 0, total: 4, tag: "\"late\"", bytes: [1, 2, 3, 4]))
        #expect(await task.value == .cancelled)
        #expect(sink.deliveries.isEmpty)
        #expect(loader.rangeConsistency == .notStarted)
    }

    @Test func retirementSuppressesAnObsoleteThrownTransportError() async throws {
        let held = HeldRangeReply()
        let loader = try fixtureLoader { request, limit in try await held.send(request, limit: limit) }
        let sink = RangeSink(), task = Task { await attempt(loader, sink: sink) }
        await held.waitUntilHeld()
        loader.cancel()
        try await held.fail(.serverUnavailable)
        #expect(await task.value == .cancelled)
        #expect(sink.deliveries.isEmpty)
        #expect(loader.rangeConsistency == .notStarted)
    }

    @Test(arguments: [200, 302, 401, 403, 500])
    func unsuccessfulStatusCannotDeliverOrPin(_ status: Int) async throws {
        let transport = ScriptedRangeReplies([.init(statusCode: status, contentRange: "bytes 0-3/4", entityTag: "\"A\"", mimeType: "audio/wav", data: Data([1, 2, 3, 4]))])
        let loader = try fixtureLoader { request, limit in try await transport.send(request, limit: limit) }
        defer { loader.cancel() }
        let sink = RangeSink()
        let expected: MusicError = status == 401 ? .authenticationRequired : (status == 403 ? .forbidden : .invalidResponse)
        #expect(await attempt(loader, sink: sink) == .failure(expected))
        #expect(sink.deliveries.isEmpty)
        #expect(loader.rangeConsistency == .notStarted)
        #expect(await transport.requests.count == 1)
    }

    @Test func conditionalFullBodyResponseCannotBeSplicedIntoPinnedRanges() async throws {
        let transport = ScriptedRangeReplies([
            rangeReply(offset: 0, total: 8, tag: "\"A\"", bytes: [1, 2, 3, 4]),
            .init(statusCode: 200, contentRange: nil, entityTag: "\"B\"", mimeType: "audio/wav", data: Data([9, 9, 9, 9, 9, 9, 9, 9]))
        ])
        let loader = try fixtureLoader { request, limit in try await transport.send(request, limit: limit) }
        defer { loader.cancel() }
        let sink = RangeSink()
        try await loader.readRange(offset: 0, count: 4, deliver: sink.append)
        #expect(await attempt(loader, sink: sink, offset: 4) == .failure(.invalidResponse))
        #expect(sink.bytes == Data([1, 2, 3, 4]))
        #expect(await transport.requests.last?.value(forHTTPHeaderField: "If-Range") == "\"A\"")
    }

    @Test(arguments: RangeReplyFault.allCases)
    private func malformedRangeOrBodyCannotReachDelivery(_ fault: RangeReplyFault) async throws {
        let transport = ScriptedRangeReplies([fault.reply,
            rangeReply(offset: 0, total: 4, tag: "\"A\"", bytes: [1, 2, 3, 4])])
        let loader = try fixtureLoader { request, limit in try await transport.send(request, limit: limit) }
        defer { loader.cancel() }
        let sink = RangeSink()
        #expect(await attempt(loader, sink: sink) == .failure(.invalidResponse))
        #expect(sink.deliveries.isEmpty)
        #expect(loader.rangeConsistency == .notStarted)
        try await loader.readRange(offset: 0, count: 4, deliver: sink.append)
        #expect(sink.bytes == Data([1, 2, 3, 4]))
        #expect(loader.rangeConsistency == .strongValidator)
    }

    @Test(arguments: InvalidRangeBounds.allCases)
    private func invalidArithmeticNeverDispatchesTransport(_ bounds: InvalidRangeBounds) async throws {
        let transport = ScriptedRangeReplies([])
        let loader = try fixtureLoader { request, limit in try await transport.send(request, limit: limit) }
        defer { loader.cancel() }
        let sink = RangeSink()
        #expect(await attempt(loader, sink: sink, offset: bounds.offset, count: bounds.count) == .failure(.invalidResponse))
        #expect(await transport.requests.isEmpty)
        #expect(sink.deliveries.isEmpty)
    }

    @Test(arguments: UnsafeMediaURL.allCases)
    private func injectedTransportCannotBypassTheActualConstructorSafetyGate(_ unsafe: UnsafeMediaURL) {
        #expect(throws: MusicError.unsafeURL) {
            _ = try AuthorizedMediaLoader(authorization: .init(url: unsafe.url, headers: [:]), transport: { _, _ in throw MusicError.serverUnavailable })
        }
    }

    private func fixtureLoader(policy: AuthorizedMediaLoader.ValidatorPolicy = .requireStrong,
                               _ transport: @escaping MediaRangeTransport) throws -> AuthorizedMediaLoader {
        // Deliberately synthetic non-credential header; there is never a default transport send.
        try AuthorizedMediaLoader(authorization: .init(url: URL(string: "https://range-fixture.invalid/original")!, headers: ["X-RevAMPed-Fixture": "finite-only", "If-Range": "untrusted-caller-value"]), transport: transport, validatorPolicy: policy)
    }

    private func attempt(_ loader: AuthorizedMediaLoader, sink: RangeSink, offset: Int64 = 0, count: Int64 = 4,
                         requestIsCancelled: @MainActor () -> Bool = { false }) async -> RangeAttempt {
        do {
            try await loader.readRange(offset: offset, count: count, requestIsCancelled: requestIsCancelled, deliver: sink.append)
            return .success
        } catch is CancellationError { return .cancelled }
        catch let error as MusicError { return .failure(error) }
        catch { return .unexpected }
    }
}

private enum RangeAttempt: Equatable, Sendable { case success, cancelled, failure(MusicError), unexpected }

@MainActor
private final class RangeSink {
    var deliveries: [MediaRangeDelivery] = []
    var requestIsCancelled = false
    var bytes: Data { deliveries.reduce(into: Data()) { $0.append($1.data) } }
    func append(_ reply: MediaRangeDelivery) { deliveries.append(reply) }
}

private actor ScriptedRangeReplies {
    private let replies: [MediaRangeResponse]
    private(set) var requests: [URLRequest] = []
    private(set) var limits: [Int64] = []
    init(_ replies: [MediaRangeResponse]) { self.replies = replies }
    func send(_ request: URLRequest, limit: Int64) throws -> MediaRangeResponse {
        guard requests.count < 16 else { throw MusicError.invalidResponse }
        requests.append(request); limits.append(limit)
        guard requests.count <= replies.count else { throw MusicError.serverUnavailable }
        return replies[requests.count - 1]
    }
}

/// Deliberately ignores task cancellation until the test supplies one finite result.
private actor HeldRangeReply {
    private var pending: CheckedContinuation<MediaRangeResponse, any Error>?
    private var waiters: [CheckedContinuation<Void, Never>] = []
    private(set) var request: URLRequest?
    private(set) var requestCount = 0
    func send(_ request: URLRequest, limit: Int64) async throws -> MediaRangeResponse {
        guard requestCount == 0, limit <= 256 * 1024 else { throw MusicError.invalidResponse }
        self.request = request; requestCount += 1
        return try await withCheckedThrowingContinuation { continuation in
            pending = continuation
            let ready = waiters; waiters.removeAll()
            ready.forEach { $0.resume() }
        }
    }
    func waitUntilHeld() async {
        if pending != nil { return }
        await withCheckedContinuation { waiters.append($0) }
    }
    func respond(_ reply: MediaRangeResponse) throws {
        guard let continuation = pending else { throw MusicError.invalidResponse }
        pending = nil; continuation.resume(returning: reply)
    }
    func fail(_ error: MusicError) throws {
        guard let continuation = pending else { throw MusicError.invalidResponse }
        pending = nil; continuation.resume(throwing: error)
    }
}

private func rangeReply(offset: Int64, total: Int64, tag: String?, bytes: [UInt8]) -> MediaRangeResponse {
    .init(statusCode: 206, contentRange: "bytes \(offset)-\(offset + Int64(bytes.count) - 1)/\(total)", entityTag: tag, mimeType: "audio/wav", data: Data(bytes))
}

private enum PinnedTagFault: CaseIterable, Sendable {
    case absent, weak, malformed
    var value: String? { switch self { case .absent: nil; case .weak: "W/\"A\""; case .malformed: "unquoted" } }
}
private enum UnverifiedTag: CaseIterable, Sendable {
    case absent, weak
    var value: String? { self == .absent ? nil : "W/\"initial\"" }
}
private enum CanonicallyEquivalentTagPair: CaseIterable, Sendable {
    case composedFirst, decomposedFirst
    var pinned: String { self == .composedFirst ? "\"é\"" : "\"e\u{301}\"" }
    var other: String { self == .composedFirst ? "\"e\u{301}\"" : "\"é\"" }
}
private enum MalformedTag: CaseIterable, Sendable {
    case empty, bare, lowercaseWeak, innerQuote, innerSpace, control, delete, overlong
    var value: String {
        switch self {
        case .empty: ""
        case .bare: "A"
        case .lowercaseWeak: "w/\"A\""
        case .innerQuote: "\"A\"B\""
        case .innerSpace: "\"A B\""
        case .control: "\"A\nB\""
        case .delete: "\"A\u{7f}B\""
        case .overlong: "\"" + String(repeating: "a", count: 1_025) + "\""
        }
    }
}
private enum ValidStrongTag: CaseIterable, Sendable {
    case emptyOpaque, backslash, caseSensitive, opaqueUTF8, outerWhitespace
    var value: String { switch self { case .outerWhitespace: " \t\"A\"\t "; default: conditionalValue } }
    var conditionalValue: String {
        switch self {
        case .emptyOpaque: "\"\""
        case .backslash: "\"a\\b\""
        case .caseSensitive: "\"MiXeD\""
        case .opaqueUTF8: "\"é\""
        case .outerWhitespace: "\"A\""
        }
    }
}
private enum RangeReplyFault: CaseIterable, Sendable {
    case missingRange, repeatedSlash, trailingSlash, signedStart, wrongOffset, excessiveSpan, unknownTotal, zeroTotal, shortBody, extraBody, oversizedBody
    var reply: MediaRangeResponse {
        let range: String?
        let bytes: Data
        switch self {
        case .missingRange: range = nil; bytes = Data([1, 2, 3, 4])
        case .repeatedSlash: range = "bytes 0-3//4"; bytes = Data([1, 2, 3, 4])
        case .trailingSlash: range = "bytes 0-3/4/"; bytes = Data([1, 2, 3, 4])
        case .signedStart: range = "bytes +0-3/4"; bytes = Data([1, 2, 3, 4])
        case .wrongOffset: range = "bytes 1-4/8"; bytes = Data([1, 2, 3, 4])
        case .excessiveSpan: range = "bytes 0-4/8"; bytes = Data([1, 2, 3, 4, 5])
        case .unknownTotal: range = "bytes 0-3/*"; bytes = Data([1, 2, 3, 4])
        case .zeroTotal: range = "bytes 0-3/0"; bytes = Data([1, 2, 3, 4])
        case .shortBody: range = "bytes 0-3/4"; bytes = Data([1, 2, 3])
        case .extraBody: range = "bytes 0-3/4"; bytes = Data([1, 2, 3, 4, 5])
        case .oversizedBody: range = "bytes 0-3/4"; bytes = Data(repeating: 1, count: 256 * 1024 + 1)
        }
        return .init(statusCode: 206, contentRange: range, entityTag: "\"A\"", mimeType: "audio/wav", data: bytes)
    }
}
private enum InvalidRangeBounds: CaseIterable, Sendable {
    case negativeOffset, zeroCount, negativeCount, oversizedCount, overflowingEnd
    var offset: Int64 { switch self { case .negativeOffset: -1; case .overflowingEnd: .max; default: 0 } }
    var count: Int64 { switch self { case .zeroCount: 0; case .negativeCount: -1; case .oversizedCount: 256 * 1024 + 1; case .overflowingEnd: 2; default: 4 } }
}
private enum UnsafeMediaURL: CaseIterable, Sendable {
    case insecure, tokenQuery, userInfo, fragment
    var url: URL {
        switch self {
        case .insecure: URL(string: "http://range-fixture.invalid/original")!
        case .tokenQuery: URL(string: "https://range-fixture.invalid/original?token=synthetic-not-a-credential")!
        case .userInfo: URL(string: "https://fixture-user@range-fixture.invalid/original")!
        case .fragment: URL(string: "https://range-fixture.invalid/original#fragment")!
        }
    }
}

extension AuthorizedMediaLoaderTests {
    @Test(arguments: [false, true])
    func aLargeTailCanArriveBeforeTheHeader(declared: Bool) async throws {
        let total: Int64 = 4_294_967_312
        let start = total - 8
        let authorization = AuthorizedRequest(url: URL(string: "https://range-fixture.invalid/original.m4a")!,
            headers: [:], expectedOriginalBytes: declared ? total : nil, isCurrent: { true }, reject: { true })
        let replies = ScriptedRangeReplies([
            rangeReply(offset: start, total: total, tag: "\"tail\"", bytes: [1, 2, 3]),
            rangeReply(offset: start + 3, total: total, tag: "\"tail\"", bytes: [4, 5, 6, 7, 8]),
            rangeReply(offset: 0, total: total, tag: "\"tail\"", bytes: [9, 10])
        ])
        let loader = try AuthorizedMediaLoader(authorization: authorization, transport: { request, limit in
            try await replies.send(request, limit: limit)
        })
        defer { loader.cancel() }
        let sink = RangeSink()
        #expect(loader.rangeConsistency == .notStarted)
        try await loader.readWindow(requestedOffset: start, currentOffset: 0, requestedLength: .max,
                                    allToEnd: true, deliver: sink.append)
        try await loader.readWindow(requestedOffset: 0, currentOffset: 0, requestedLength: 2,
                                    allToEnd: false, deliver: sink.append)
        #expect(sink.bytes == Data([1, 2, 3, 4, 5, 6, 7, 8, 9, 10]))
        let firstCount: Int64 = declared ? 8 : 256 * 1024
        let sent = await replies.requests
        #expect(await replies.limits == [firstCount, 5, 2])
        #expect(sent.map { $0.value(forHTTPHeaderField: "Range") } == [
            "bytes=\(start)-\(start + firstCount - 1)", "bytes=\(start + 3)-\(total - 1)", "bytes=0-1"
        ])
        #expect(sent.map { $0.value(forHTTPHeaderField: "If-Range") } == [nil, "\"tail\"", "\"tail\""])
        #expect(loader.rangeConsistency == .strongValidator && !loader.hasActiveByteOperations)
    }

    @Test func resumingAFiniteWindowKeepsItsOriginalEndAcrossChunks() async throws {
        let chunk = 256 * 1024
        let replies = ScriptedRangeReplies([
            rangeReply(offset: 17, total: 500_000, tag: "\"A\"", bytes: Array(repeating: 1, count: chunk)),
            rangeReply(offset: 17 + Int64(chunk), total: 500_000, tag: "\"A\"", bytes: [2, 3, 4])
        ])
        let loader = try fixtureLoader { request, limit in try await replies.send(request, limit: limit) }
        defer { loader.cancel() }
        let sink = RangeSink()
        try await loader.readWindow(requestedOffset: 10, currentOffset: 17, requestedLength: Int64(chunk + 10),
                                    allToEnd: false, deliver: sink.append)
        #expect(await replies.limits == [Int64(chunk), 3])
        #expect(sink.deliveries.map(\.range.start) == [17, 17 + Int64(chunk)])
        #expect(sink.bytes == Data(repeating: 1, count: chunk) + Data([2, 3, 4]))
    }

    @Test func completedAndImpossibleWindowsDoNotDispatchAnUnsatisfiableRange() async throws {
        let replies = ScriptedRangeReplies([rangeReply(offset: 7, total: 8, tag: "\"A\"", bytes: [8])])
        let authorization = AuthorizedRequest(url: URL(string: "https://range-fixture.invalid/original")!,
            headers: [:], expectedOriginalBytes: 8, isCurrent: { true }, reject: { true })
        let loader = try AuthorizedMediaLoader(authorization: authorization, transport: { request, limit in
            try await replies.send(request, limit: limit)
        })
        defer { loader.cancel() }
        let sink = RangeSink()
        try await loader.readWindow(requestedOffset: 8, currentOffset: 8, requestedLength: .max,
                                    allToEnd: true, deliver: sink.append)
        try await loader.readWindow(requestedOffset: 2, currentOffset: 6, requestedLength: 4,
                                    allToEnd: false, deliver: sink.append)
        for current: Int64 in [-1, 1, 7, 9] {
            await #expect(throws: MusicError.invalidResponse) {
                try await loader.readWindow(requestedOffset: 2, currentOffset: current, requestedLength: 4,
                                            allToEnd: false, deliver: sink.append)
            }
        }
        #expect(await attempt(loader, sink: sink, offset: 9) == .failure(.invalidResponse))
        #expect(await attempt(loader, sink: sink, offset: .max, count: 1) == .failure(.invalidResponse))
        #expect(await replies.requests.isEmpty)
        #expect(sink.deliveries.isEmpty && loader.rangeConsistency == .notStarted)
        try await loader.readRange(offset: 7, count: 4, deliver: sink.append)
        #expect(await attempt(loader, sink: sink, offset: 8) == .failure(.invalidResponse))
        #expect(await replies.limits == [1])
        #expect(await replies.requests.first?.value(forHTTPHeaderField: "Range") == "bytes=7-7")
        #expect(sink.bytes == Data([8]))
    }

    @Test func unboundedCursorCannotProveAnUnknownEndOfFile() async throws {
        let replies = ScriptedRangeReplies([])
        let authorization = AuthorizedRequest(url: URL(string: "https://range-fixture.invalid/original")!,
            headers: [:], isCurrent: { true }, reject: { true })
        let loader = try AuthorizedMediaLoader(authorization: authorization, transport: { request, limit in
            try await replies.send(request, limit: limit)
        })
        defer { loader.cancel() }
        let sink = RangeSink()
        await #expect(throws: MusicError.invalidResponse) {
            try await loader.readWindow(requestedOffset: 4, currentOffset: .max, requestedLength: .max,
                                        allToEnd: true, deliver: sink.append)
        }
        #expect(await replies.requests.isEmpty)
        #expect(sink.deliveries.isEmpty && !loader.hasActiveByteOperations)
        #expect(loader.rangeConsistency == .notStarted)
    }

    @Test func anEmptyContinuationCannotFinishTheWindowOrDisplaceThePin() async throws {
        let replies = ScriptedRangeReplies([
            rangeReply(offset: 4, total: 8, tag: "\"A\"", bytes: [5, 6]),
            .init(statusCode: 206, contentRange: "bytes 6-7/8", entityTag: "\"A\"", mimeType: nil, data: Data()),
            rangeReply(offset: 6, total: 8, tag: "\"A\"", bytes: [7, 8])
        ])
        let loader = try fixtureLoader { request, limit in try await replies.send(request, limit: limit) }
        defer { loader.cancel() }
        let sink = RangeSink()
        await #expect(throws: MusicError.invalidResponse) {
            try await loader.readWindow(requestedOffset: 4, currentOffset: 4, requestedLength: 4,
                                        allToEnd: false, deliver: sink.append)
        }
        #expect(sink.bytes == Data([5, 6]) && !loader.hasActiveByteOperations)
        #expect(await replies.requests.count == 2)
        try await loader.readWindow(requestedOffset: 4, currentOffset: 6, requestedLength: 4,
                                    allToEnd: false, deliver: sink.append)
        #expect(await replies.limits == [4, 2, 2])
        #expect(await replies.requests.last?.value(forHTTPHeaderField: "If-Range") == "\"A\"")
        #expect(sink.bytes == Data([5, 6, 7, 8]))
    }

    @Test func cancelledWindowStopsBeforeTheNextPartialRead() async throws {
        let replies = ScriptedRangeReplies([rangeReply(offset: 4, total: 8, tag: "\"A\"", bytes: [5])])
        let loader = try fixtureLoader { request, limit in try await replies.send(request, limit: limit) }
        defer { loader.cancel() }
        let sink = RangeSink()
        await #expect(throws: CancellationError.self) {
            try await loader.readWindow(requestedOffset: 4, currentOffset: 4, requestedLength: .max,
                                        allToEnd: true, requestIsCancelled: { sink.requestIsCancelled }) { reply in
                sink.append(reply)
                sink.requestIsCancelled = true
            }
        }
        #expect(await replies.requests.count == 1)
        #expect(sink.bytes == Data([5]) && !loader.hasActiveByteOperations)
    }

    @Test func allDataToEndNeverAddsASentinelLength() throws {
        let unknown = try MediaRequestWindow.upperBound(offset: 5, requestedLength: .max, allToEnd: true, knownLength: nil)
        #expect(unknown == Int64.max)
        let known = try MediaRequestWindow.upperBound(offset: 5, requestedLength: .max, allToEnd: true, knownLength: 64)
        #expect(known == 64)
        let atEnd = try MediaRequestWindow.upperBound(offset: 64, requestedLength: 0, allToEnd: true, knownLength: 64)
        #expect(atEnd == 64)
        #expect(throws: MusicError.invalidResponse) {
            _ = try MediaRequestWindow.upperBound(offset: 5, requestedLength: .max, allToEnd: false, knownLength: 64)
        }
        #expect(throws: MusicError.invalidResponse) {
            _ = try MediaRequestWindow.upperBound(offset: 65, requestedLength: 5, allToEnd: true, knownLength: 64)
        }
        #expect(throws: MusicError.invalidResponse) {
            _ = try MediaRequestWindow.upperBound(offset: .max, requestedLength: .max, allToEnd: true, knownLength: nil)
        }
    }

    @Test(arguments: UnverifiedTag.allCases)
    private func defaultPlayerCannotPublishAnUnversionedRange(_ tag: UnverifiedTag) async throws {
        let replies = ScriptedRangeReplies([rangeReply(offset: 0, total: 8, tag: tag.value, bytes: [0, 1, 2, 3])])
        let loader = try fixtureLoader { request, limit in try await replies.send(request, limit: limit) }
        defer { loader.cancel() }
        let sink = RangeSink()
        #expect(await attempt(loader, sink: sink) == .failure(.invalidResponse))
        #expect(loader.rangeConsistency == .notStarted)
        #expect(sink.deliveries.isEmpty)
    }

    @Test(arguments: [401, 403, 498])
    func rejectionRetiresInflightAndSubsequentDeliveryOnThisAuthorization(_ status: Int) async throws {
        let first = HeldRangeReply()
        let replies = ScriptedRangeReplies([
            .init(statusCode: status, contentRange: nil, entityTag: nil, mimeType: nil, data: Data()),
            rangeReply(offset: 4, total: 8, tag: "\"old\"", bytes: [5, 6, 7, 8])
        ])
        let loader = try fixtureLoader { request, limit in
            if request.value(forHTTPHeaderField: "Range") == "bytes=0-3" {
                return try await first.send(request, limit: limit)
            }
            return try await replies.send(request, limit: limit)
        }
        defer { loader.cancel() }
        let sink = RangeSink()
        let initial = Task { await attempt(loader, sink: sink) }
        await first.waitUntilHeld()
        let denial: MusicError = status == 403 ? .forbidden : .authenticationRequired
        #expect(await attempt(loader, sink: sink, offset: 4) == .failure(denial))
        try await first.respond(rangeReply(offset: 0, total: 8, tag: "\"old\"", bytes: [1, 2, 3, 4]))
        #expect(await initial.value == .failure(denial))
        #expect(await attempt(loader, sink: sink, offset: 4) == .failure(denial))
        #expect(await replies.requests.count == 1)
        #expect(sink.deliveries.isEmpty && loader.rangeConsistency == .notStarted)
    }

    @Test(arguments: ["gzip", "br", "identity, deflate", ""])
    func aTransformedRangeCannotBeInterpretedAsSourceBytes(_ encoding: String) async throws {
        var response = rangeReply(offset: 0, total: 4, tag: "\"same\"", bytes: [1, 2, 3, 4])
        response.contentEncoding = encoding
        let replies = ScriptedRangeReplies([response])
        let loader = try fixtureLoader { request, limit in try await replies.send(request, limit: limit) }
        defer { loader.cancel() }
        let sink = RangeSink()
        #expect(await attempt(loader, sink: sink) == .failure(.invalidResponse))
        #expect(sink.deliveries.isEmpty && loader.rangeConsistency == .notStarted)
    }
}
