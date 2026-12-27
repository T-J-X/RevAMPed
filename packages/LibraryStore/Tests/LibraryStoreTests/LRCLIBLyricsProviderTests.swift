import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Synchronization
import Testing
@testable import LibraryStore
import RevAMPedDomain

/// Injected finite script, not a native URLSession or a mirror of provider admission.
actor LyricsHTTPFixture: LyricsHTTPTransport {
    enum Step: Sendable {
        case reply(status: Int, headers: [String: String], body: Data?, redirect: Bool)
        case held
        case failure(URLError.Code)
    }
    var steps: [Step]
    private(set) var requests: [URLRequest] = []
    private(set) var limits: [Int] = []
    private var held: [Int: CheckedContinuation<LyricsHTTPResponse, any Error>] = [:]
    private enum Release: Sendable { case reply(status: Int, line: String), failure(URLError.Code) }
    private var earlyReleases: [Int: Release] = [:]
    private var closed = false
    var waitState: String { "requests=\(requests.count), held=\(held.keys.sorted()), closed=\(closed)" }
    init(_ steps: [Step] = []) { self.steps = steps }
    func send(_ request: URLRequest, maximumBytes: Int) async throws -> LyricsHTTPResponse {
        guard !closed else { throw CancellationError() }
        let index = requests.count; requests.append(request); limits.append(maximumBytes)
        let step = steps.isEmpty ? .reply(status: 200, headers: [:], body: nil, redirect: false) : steps.removeFirst()
        switch step {
        case .failure(let code): throw URLError(code)
        case .held:
            return try await withCheckedThrowingContinuation { continuation in
                held[index] = continuation
                if let release = earlyReleases.removeValue(forKey: index) {
                    do { try complete(index, release: release) }
                    catch { /* complete has resumed the same held continuation with this error. */ }
                }
            }
        case .reply(let status, let headers, let body, let redirect):
            return .init(data: try body ?? Self.body(for: request), status: status,
                         url: redirect ? URL(string: "https://example.invalid/stolen")! : request.url!, headers: headers)
        }
    }
    private func complete(_ index: Int, release: Release) throws {
        guard let continuation = held.removeValue(forKey: index) else {
            if !closed, index >= requests.count, earlyReleases[index] == nil { earlyReleases[index] = release }
            return
        }
        switch release {
        case .failure(let code): continuation.resume(throwing: URLError(code))
        case .reply(let status, let line):
            do {
                let body = try Self.body(for: requests[index], plain: line)
                continuation.resume(returning: .init(data: body, status: status, url: requests[index].url!))
            } catch {
                continuation.resume(throwing: error)
                throw error
            }
        }
    }
    func release(_ index: Int, status: Int = 200, line: String = "Synthetic fixture line") throws {
        try complete(index, release: .reply(status: status, line: line))
    }
    func fail(_ index: Int, code: URLError.Code) {
        try? complete(index, release: .failure(code))
    }
    func close() {
        closed = true
        let continuations = Array(held.values)
        held.removeAll(); earlyReleases.removeAll()
        for continuation in continuations { continuation.resume(throwing: CancellationError()) }
    }
    static func body(for request: URLRequest, plain: String? = "Synthetic fixture line", timed: String? = nil,
                     instrumental: Bool = false, overrides: [String: String] = [:]) throws -> Data {
        let query = Dictionary((URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems ?? []).map { ($0.name, $0.value ?? "") }, uniquingKeysWith: { a, _ in a })
        let record: [String: Any] = ["id": 42, "trackName": overrides["trackName"] ?? query["track_name"]!,
            "artistName": overrides["artistName"] ?? query["artist_name"]!, "albumName": query["album_name"] as Any? ?? NSNull(),
            "duration": Double(overrides["duration"] ?? query["duration"]!)!, "instrumental": instrumental,
            "plainLyrics": plain as Any? ?? NSNull(), "syncedLyrics": timed as Any? ?? NSNull(),
            "unknownExtra": "ignored synthetic fixture"]
        return try JSONSerialization.data(withJSONObject: record)
    }
}

func lyricsFixtureDescriptor(_ key: String = "a", title: String = "Synthetic Song (Live)", album: String? = "Synthetic Album") -> LyricsLookupDescriptor {
    LyricsLookupDescriptor(recording: .init(mediaID: .init(account: "fictional", server: "fixture", library: "music", key: key), sourcePartID: "version1"), title: title, artist: "Synthetic Artist", album: album, durationSeconds: 120)!
}
func lyricsFixtureIdentity() -> LyricsClientIdentity {
    LyricsClientIdentity(name: "SyntheticFixture", version: "1", contactURI: URL(string: "https://example.invalid/fixture")!)!
}
func lyricsEventually(_ predicate: @escaping @Sendable () async -> Bool) async throws {
    let limit = ContinuousClock.now.advanced(by: .seconds(3))
    while !(await predicate()) {
        guard ContinuousClock.now < limit else { throw URLError(.timedOut) }
        try await Task.sleep(for: .milliseconds(2))
    }
}

/// A test-owned stage identity; this is distinct from a production provider deadline.
struct LyricsFixtureWaitTimeout: Error, Sendable, CustomStringConvertible {
    let stage: String
    let observed: String
    var description: String { "Lyrics fixture wait timed out at \(stage): \(observed)" }
}
func lyricsEventually(stage: String, snapshot: @escaping @Sendable () async -> String,
                      _ predicate: @escaping @Sendable () async -> Bool) async throws {
    let limit = ContinuousClock.now.advanced(by: .seconds(3))
    while !(await predicate()) {
        guard ContinuousClock.now < limit else {
            throw LyricsFixtureWaitTimeout(stage: stage, observed: await snapshot())
        }
        try await Task.sleep(for: .milliseconds(2))
    }
}

/// Retains the actual caller tasks without adding replacement producer tasks.
final class LyricsFixtureTaskCustody: Sendable {
    private struct Owned: Sendable {
        let cancel: @Sendable () -> Void
        let join: @Sendable () async -> Void
    }
    private let owned = Mutex<[Owned]>([])
    func retain<Value: Sendable>(_ task: Task<Value, Never>) -> Task<Value, Never> {
        owned.withLock { $0.append(.init(cancel: { task.cancel() }, join: { _ = await task.value })) }
        return task
    }
    func cancelAndJoin() async {
        let tasks = owned.withLock { $0 }
        for task in tasks { task.cancel() }
        for task in tasks { await task.join() }
    }
}

/// Finite controlled suspension immediately before the genuine production send-admission guard.
private actor LyricsDispatchGate {
    private var continuation: CheckedContinuation<Void, Never>?
    private var released = false
    private(set) var entered = false
    private(set) var left = false
    func hold() async {
        guard !released else { return }
        await withCheckedContinuation {
            continuation = $0
            entered = true // Entry follows registration in the same fixture actor turn.
        }
        left = true
    }
    func release() { released = true; continuation?.resume(); continuation = nil }
}

@Suite struct LRCLIBLyricsProviderTests {
    @Test(arguments: [false, true])
    func retiredOrCancelledBeforeActualSendAdmissionNeverInvokesTransport(cancel: Bool) async throws {
        let gate = LyricsDispatchGate(), http = LyricsHTTPFixture()
        let provider = LRCLIBLyricsProvider(identity: lyricsFixtureIdentity(), transport: http, spacing: .zero,
                                            beforeDispatch: { await gate.hold() })
        let custody = LyricsFixtureTaskCustody()
        func cleanup() async {
            provider.retire()
            await gate.release()
            await http.close()
            await custody.cancelAndJoin()
        }
        do {
            let lookup = custody.retain(Task { await provider.lookup(lyricsFixtureDescriptor()) })
            do { try await lyricsEventually(stage: "provider.preSend.dispatchEntry.cancel=\(cancel)", snapshot: { "entered=\(await gate.entered), left=\(await gate.left)" }) { await gate.entered } }
            catch { await gate.release(); lookup.cancel(); _ = await lookup.value; throw error }
            #expect(await http.requests.isEmpty)
            if cancel { lookup.cancel() } else { provider.retire() }
            await gate.release()
            #expect(await lookup.value == .cancelled)
            try await lyricsEventually(stage: "provider.preSend.dispatchExit.cancel=\(cancel)", snapshot: { "entered=\(await gate.entered), left=\(await gate.left)" }) { await gate.left }
            // Finite late-callback observation, not a claim that caller completion means task quiescence.
            try await Task.sleep(for: .milliseconds(50))
            let actualSendCount = await http.requests.count
            #expect(actualSendCount == 0)
        } catch {
            await cleanup()
            throw error
        }
        await cleanup()
    }
    @Test func retirementBeforeAdmissionAllowsAFreshEqualDescriptorInTheNewEpoch() async throws {
        let gate = LyricsDispatchGate(), http = LyricsHTTPFixture()
        let provider = LRCLIBLyricsProvider(identity: lyricsFixtureIdentity(), transport: http, spacing: .zero,
                                            beforeDispatch: { await gate.hold() })
        let descriptor = lyricsFixtureDescriptor()
        let custody = LyricsFixtureTaskCustody()
        func cleanup() async {
            provider.retire()
            await gate.release()
            await http.close()
            await custody.cancelAndJoin()
        }
        do {
            let old = custody.retain(Task { await provider.lookup(descriptor) })
            do { try await lyricsEventually(stage: "provider.newEpoch.dispatchEntry", snapshot: { "entered=\(await gate.entered), left=\(await gate.left)" }) { await gate.entered } }
            catch { await gate.release(); old.cancel(); _ = await old.value; throw error }
            provider.retire(); await gate.release()
            #expect(await old.value == .cancelled)
            guard case .available(let content) = await provider.lookup(descriptor) else {
                Issue.record("Fresh epoch was blocked by retired admission"); await cleanup(); return
            }
            #expect(content.rawText == "Synthetic fixture line")
            #expect(await http.requests.count == 1)
        } catch {
            await cleanup()
            throw error
        }
        await cleanup()
    }
    @Test func unconfiguredIdentitySendsNoRequest() async {
        let http = LyricsHTTPFixture(), provider = LRCLIBLyricsProvider(identity: nil, transport: http)
        #expect(await provider.lookup(lyricsFixtureDescriptor()) == .notConfigured)
        #expect(await http.requests.isEmpty)
    }
    @Test func actualRequestUsesOnlyMusicalQueryAndExplicitHeaderAndCachesTheParsedResult() async throws {
        let http = LyricsHTTPFixture(), provider = LRCLIBLyricsProvider(identity: lyricsFixtureIdentity(), transport: http)
        let descriptor = lyricsFixtureDescriptor(title: "Synthetic & ? # + / 🎵 (Live)")
        let result = await provider.lookup(descriptor)
        guard case .available(let content) = result else { Issue.record("Expected actual provider content"); return }
        #expect(content.lines.first?.text == "Synthetic fixture line")
        #expect(content.provenance != .supplied(.embedded) && content.provenance != .supplied(.userImport))
        let request = try #require(await http.requests.first)
        let query = try #require(URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems)
        #expect(Set(query.map(\.name)) == ["track_name", "artist_name", "album_name", "duration"])
        #expect(query.first(where: { $0.name == "track_name" })?.value == descriptor.title)
        #expect(request.httpMethod == "GET" && request.httpBody == nil)
        #expect(request.value(forHTTPHeaderField: "User-Agent") == lyricsFixtureIdentity().headerValue)
        #expect(request.value(forHTTPHeaderField: "Authorization") == nil)
        #expect(request.value(forHTTPHeaderField: "Cookie") == nil)
        #expect(request.url?.host == "lrclib.net" && request.url?.path == "/api/get")
        #expect(await provider.lookup(descriptor) == result)
        #expect(await http.requests.count == 1)
    }
    @Test func concurrentSameQueryCoalescesButCancellingOneSubscriberPreservesTheOther() async throws {
        let http = LyricsHTTPFixture([.held]), provider = LRCLIBLyricsProvider(identity: lyricsFixtureIdentity(), transport: http)
        let descriptor = lyricsFixtureDescriptor()
        let custody = LyricsFixtureTaskCustody()
        func cleanup() async {
            provider.retire()
            await http.close()
            await custody.cancelAndJoin()
        }
        do {
            let first = custody.retain(Task { await provider.lookup(descriptor) })
            try await lyricsEventually(stage: "provider.coalescing.firstTransport", snapshot: { await http.waitState }) { await http.requests.count == 1 }
            let second = custody.retain(Task { await provider.lookup(descriptor) })
            try await Task.sleep(for: .milliseconds(20)); first.cancel()
            try await Task.sleep(for: .milliseconds(20)); try await http.release(0)
            #expect(await first.value == .cancelled)
            guard case .available = await second.value else { Issue.record("Remaining subscriber lost reply"); await cleanup(); return }
            #expect(await http.requests.count == 1)
        } catch {
            await cleanup()
            throw error
        }
        await cleanup()
    }
    @Test func retirementRejectsHeldReplyAndDoesNotCacheItForAReactivatedEqualDescriptor() async throws {
        let http = LyricsHTTPFixture([.held]), provider = LRCLIBLyricsProvider(identity: lyricsFixtureIdentity(), transport: http, spacing: .zero)
        let descriptor = lyricsFixtureDescriptor()
        let custody = LyricsFixtureTaskCustody()
        func cleanup() async {
            provider.retire()
            await http.close()
            await custody.cancelAndJoin()
        }
        do {
            let first = custody.retain(Task { await provider.lookup(lyricsFixtureDescriptor()) })
            try await lyricsEventually(stage: "provider.retirement.firstTransport", snapshot: { await http.waitState }) { await http.requests.count == 1 }
            provider.retire(); try await http.release(0, line: "Old reply")
            #expect(await first.value == .cancelled)
            guard case .available(let content) = await provider.lookup(descriptor) else { Issue.record("Fresh lookup absent"); await cleanup(); return }
            #expect(content.rawText == "Synthetic fixture line")
            #expect(await http.requests.count == 2)
        } catch {
            await cleanup()
            throw error
        }
        await cleanup()
    }
    @Test func timedDataAndMalformedTimedPlainFallbackUseTheActualParser() async throws {
        let descriptor = lyricsFixtureDescriptor(), url = URL(string: "https://lrclib.net/api/get?track_name=Synthetic%20Song%20(Live)&artist_name=Synthetic%20Artist&album_name=Synthetic%20Album&duration=120")!
        let request = URLRequest(url: url)
        for (timed, plain, expected) in [("[00:02][00:01]Synthetic line", "Plain fallback", true), ("[00:NaN]Bad", "Plain fallback", false)] {
            let body = try LyricsHTTPFixture.body(for: request, plain: plain, timed: timed)
            let http = LyricsHTTPFixture([.reply(status: 200, headers: [:], body: body, redirect: false)])
            let result = await LRCLIBLyricsProvider(identity: lyricsFixtureIdentity(), transport: http).lookup(descriptor)
            guard case .available(let content) = result else { Issue.record("Valid parser result absent"); continue }
            #expect(content.isTimed == expected)
        }
    }
    @Test func instrumentalMissingAndContradictoryOrMismatchedRecordsRemainDistinct() async throws {
        let descriptor = lyricsFixtureDescriptor(), request = URLRequest(url: URL(string: "https://lrclib.net/api/get?track_name=Synthetic%20Song%20(Live)&artist_name=Synthetic%20Artist&album_name=Synthetic%20Album&duration=120")!)
        let instrumental = try LyricsHTTPFixture.body(for: request, plain: nil, instrumental: true)
        let contradiction = try LyricsHTTPFixture.body(for: request, instrumental: true)
        let mismatch = try LyricsHTTPFixture.body(for: request, overrides: ["trackName":"Synthetic Song"])
        for body in [contradiction, Data("bad".utf8), Data(repeating: 65, count: LRCLIBLyricsProvider.maximumResponseBytes + 1)] {
            let http = LyricsHTTPFixture([.reply(status: 200, headers: [:], body: body, redirect: false)])
            #expect(await LRCLIBLyricsProvider(identity: lyricsFixtureIdentity(), transport: http).lookup(descriptor) == .failed(.invalidResponse))
        }
        let ambiguous = LyricsHTTPFixture([.reply(status: 200, headers: [:], body: mismatch, redirect: false)])
        #expect(await LRCLIBLyricsProvider(identity: lyricsFixtureIdentity(), transport: ambiguous).lookup(descriptor) == .ambiguous)
        let http = LyricsHTTPFixture([.reply(status: 200, headers: [:], body: instrumental, redirect: false)])
        guard case .instrumental(let provenance) = await LRCLIBLyricsProvider(identity: lyricsFixtureIdentity(), transport: http).lookup(descriptor) else { Issue.record("Instrumental absent"); return }
        #expect(provenance.recordID == 42)
        let missing = LyricsHTTPFixture([.reply(status: 404, headers: [:], body: Data("Not found".utf8), redirect: false)])
        let provider = LRCLIBLyricsProvider(identity: lyricsFixtureIdentity(), transport: missing)
        #expect(await provider.lookup(descriptor) == .noMatch); #expect(await provider.lookup(descriptor) == .noMatch)
        #expect(await missing.requests.count == 1)
    }
    @Test(arguments: [400, 401, 302, 500])
    func nonJSONErrorsAndRedirectsAreNotNoMatch(status: Int) async {
        let http = LyricsHTTPFixture([.reply(status: status, headers: [:], body: Data("not json".utf8), redirect: status == 302)])
        let result = await LRCLIBLyricsProvider(identity: lyricsFixtureIdentity(), transport: http).lookup(lyricsFixtureDescriptor())
        #expect(result == .failed(status == 500 ? .unavailable : .invalidResponse))
    }
    @Test func retryAfterAppliesToEveryQueryAndDoesNotEnterTheNegativeCache() async {
        let date = Date(timeIntervalSince1970: 1000), clock = Mutex(date)
        let http = LyricsHTTPFixture([.reply(status: 429, headers: ["Retry-After":"30"], body: Data("limited".utf8), redirect: false)])
        let provider = LRCLIBLyricsProvider(identity: lyricsFixtureIdentity(), transport: http, now: { clock.withLock { $0 } }, spacing: .zero)
        #expect(await provider.lookup(lyricsFixtureDescriptor()) == .failed(.rateLimited(until: date.addingTimeInterval(30))))
        #expect(await provider.lookup(lyricsFixtureDescriptor("b")) == .failed(.deferred(until: date.addingTimeInterval(30))))
        #expect(await http.requests.count == 1)
        clock.withLock { $0 = date.addingTimeInterval(31) }
        guard case .available = await provider.lookup(lyricsFixtureDescriptor()) else { Issue.record("Retry after deadline failed"); return }
        #expect(await http.requests.count == 2)
    }
    @Test func deadlineReturnsBeforeAnIgnoredCancellationReplyAndLateReplyCannotCache() async throws {
        let http = LyricsHTTPFixture([.held]), provider = LRCLIBLyricsProvider(identity: lyricsFixtureIdentity(), transport: http, timeout: .milliseconds(30), spacing: .zero)
        #expect(await provider.lookup(lyricsFixtureDescriptor()) == .failed(.timeout))
        try await http.release(0, line: "Late timeout reply")
        guard case .available(let content) = await provider.lookup(lyricsFixtureDescriptor()) else { Issue.record("Retry absent"); return }
        #expect(content.rawText == "Synthetic fixture line" && content.rawText != "Late timeout reply")
        #expect(await http.requests.count == 2)
    }
    @Test func cacheEntryBytesTTLAndScopeAreBoundedByProductionEviction() async throws {
        let clock = Mutex(Date(timeIntervalSince1970: 1000)), http = LyricsHTTPFixture()
        let provider = LRCLIBLyricsProvider(identity: lyricsFixtureIdentity(), transport: http, now: { clock.withLock { $0 } }, spacing: .zero, maximumEntries: 1)
        _ = await provider.lookup(lyricsFixtureDescriptor("a")); _ = await provider.lookup(lyricsFixtureDescriptor("b"))
        _ = await provider.lookup(lyricsFixtureDescriptor("a")); #expect(await http.requests.count == 3)
        clock.withLock { $0 = $0.addingTimeInterval(1801) }
        _ = await provider.lookup(lyricsFixtureDescriptor("a")); #expect(await http.requests.count == 4)
        let noBytes = LRCLIBLyricsProvider(identity: lyricsFixtureIdentity(), transport: http, spacing: .zero, maximumCacheBytes: 1)
        _ = await noBytes.lookup(lyricsFixtureDescriptor()); _ = await noBytes.lookup(lyricsFixtureDescriptor())
        #expect(await http.requests.count == 6)
    }
    @Test func sequentialRequestsWaitForCompletionAndRequiredSpacing() async throws {
        let http = LyricsHTTPFixture([.held])
        let provider = LRCLIBLyricsProvider(identity: lyricsFixtureIdentity(), transport: http, spacing: .milliseconds(80))
        let custody = LyricsFixtureTaskCustody()
        func cleanup() async {
            provider.retire()
            await http.close()
            await custody.cancelAndJoin()
        }
        do {
            let first = custody.retain(Task { await provider.lookup(lyricsFixtureDescriptor("a")) })
            try await lyricsEventually(stage: "provider.spacing.firstTransport", snapshot: { await http.waitState }) { await http.requests.count == 1 }
            let second = custody.retain(Task { await provider.lookup(lyricsFixtureDescriptor("b")) })
            try await Task.sleep(for: .milliseconds(20)); #expect(await http.requests.count == 1)
            try await http.release(0); _ = await first.value
            try await Task.sleep(for: .milliseconds(20)); #expect(await http.requests.count == 1)
            _ = await second.value; #expect(await http.requests.count == 2)
        } catch {
            await cleanup()
            throw error
        }
        await cleanup()
    }

    @Test func cancelledCoalescedLookupReturnsBeforeEarlierTransport() async throws {
        let http = LyricsHTTPFixture([.held]), completed = Mutex(false)
        let provider = LRCLIBLyricsProvider(identity: lyricsFixtureIdentity(), transport: http, spacing: .zero)
        let custody = LyricsFixtureTaskCustody()
        func cleanup() async {
            provider.retire()
            await http.close()
            await custody.cancelAndJoin()
        }
        do {
            let first = custody.retain(Task {
                let result = await provider.lookup(lyricsFixtureDescriptor())
                completed.withLock { $0 = true }; return result
            })
            try await lyricsEventually(stage: "provider.cancelCoalesced.firstTransport", snapshot: { await http.waitState }) { await http.requests.count == 1 }
            let second = custody.retain(Task { await provider.lookup(lyricsFixtureDescriptor()) })
            try await Task.sleep(for: .milliseconds(20)); first.cancel()
            do { try await lyricsEventually(stage: "provider.cancelCoalesced.callerCompletion", snapshot: { "completed=\(completed.withLock { $0 }); \(await http.waitState)" }) { completed.withLock { $0 } } }
            catch {
                try await http.release(0); _ = await first.value; _ = await second.value
                throw error
            }
            #expect(await first.value == .cancelled)
            #expect(await http.requests.count == 1)
            try await http.release(0)
            guard case .available = await second.value else { Issue.record("Uncancelled subscriber lost its held reply"); await cleanup(); return }
        } catch {
            await cleanup()
            throw error
        }
        await cleanup()
    }

    @Test func cancelledQueuedLookupReturnsBeforeEarlierTransport() async throws {
        let http = LyricsHTTPFixture([.held]), completed = Mutex(false)
        let provider = LRCLIBLyricsProvider(identity: lyricsFixtureIdentity(), transport: http, spacing: .zero)
        let custody = LyricsFixtureTaskCustody()
        func cleanup() async {
            provider.retire()
            await http.close()
            await custody.cancelAndJoin()
        }
        do {
            let first = custody.retain(Task { await provider.lookup(lyricsFixtureDescriptor("first")) })
            try await lyricsEventually(stage: "provider.cancelQueued.firstTransport", snapshot: { await http.waitState }) { await http.requests.count == 1 }
            let second = custody.retain(Task {
                let result = await provider.lookup(lyricsFixtureDescriptor("queued"))
                completed.withLock { $0 = true }; return result
            })
            try await Task.sleep(for: .milliseconds(20)); second.cancel()
            do { try await lyricsEventually(stage: "provider.cancelQueued.callerCompletion", snapshot: { "completed=\(completed.withLock { $0 }); \(await http.waitState)" }) { completed.withLock { $0 } } }
            catch {
                try await http.release(0); _ = await first.value; _ = await second.value
                throw error
            }
            #expect(await second.value == .cancelled)
            #expect(await http.requests.count == 1)
            try await http.release(0)
            guard case .available = await first.value else { Issue.record("Earlier request was cancelled by queued subscriber"); await cleanup(); return }
            #expect(await http.requests.count == 1)
        } catch {
            await cleanup()
            throw error
        }
        await cleanup()
    }

    @Test func malformedRequiredNullTruncatedOrOversizedHeaderResponsesCannotSupplyLyrics() async throws {
        let request = URLRequest(url: URL(string: "https://lrclib.net/api/get?track_name=Synthetic%20Song%20(Live)&artist_name=Synthetic%20Artist&album_name=Synthetic%20Album&duration=120")!)
        let valid = try LyricsHTTPFixture.body(for: request)
        var object = try #require(JSONSerialization.jsonObject(with: valid) as? [String: Any])
        object["instrumental"] = NSNull()
        let requiredNull = try JSONSerialization.data(withJSONObject: object)
        object["instrumental"] = false; object["id"] = -1
        let invalidID = try JSONSerialization.data(withJSONObject: object)
        for (body, headers) in [(requiredNull, [:]), (invalidID, [:]), (Data(valid.dropLast()), [:]),
                                (valid, ["Content-Type": "text/html"]), (valid, ["large": String(repeating: "x", count: 1025)])] {
            let http = LyricsHTTPFixture([.reply(status: 200, headers: headers, body: body, redirect: false)])
            #expect(await LRCLIBLyricsProvider(identity: lyricsFixtureIdentity(), transport: http).lookup(lyricsFixtureDescriptor()) == .failed(.invalidResponse))
        }
    }

    @Test func unknownAlbumIsOmittedAndVersionArtistDurationOrKnownAlbumMismatchIsAmbiguous() async throws {
        let descriptor = lyricsFixtureDescriptor(album: nil), http = LyricsHTTPFixture()
        guard case .available = await LRCLIBLyricsProvider(identity: lyricsFixtureIdentity(), transport: http).lookup(descriptor) else { Issue.record("Unknown album rejected"); return }
        let request = try #require(await http.requests.first)
        #expect(URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems?.contains(where: { $0.name == "album_name" }) == false)
        let known = URLRequest(url: URL(string: "https://lrclib.net/api/get?track_name=Synthetic%20Song%20(Live)&artist_name=Synthetic%20Artist&album_name=Synthetic%20Album&duration=120")!)
        let original = try LyricsHTTPFixture.body(for: known)
        for (field, value) in [("trackName", "Synthetic Song"), ("artistName", "Different Artist"), ("albumName", "Different Album"), ("duration", "123")] {
            var object = try #require(JSONSerialization.jsonObject(with: original) as? [String: Any])
            object[field] = field == "duration" ? Double(value)! as Any : value
            let response = try JSONSerialization.data(withJSONObject: object)
            let fixture = LyricsHTTPFixture([.reply(status: 200, headers: [:], body: response, redirect: false)])
            #expect(await LRCLIBLyricsProvider(identity: lyricsFixtureIdentity(), transport: fixture).lookup(lyricsFixtureDescriptor()) == .ambiguous)
        }
    }

    @Test func noMatchTTLExpiresAndServiceBusyRetryAfterHasNoAutomaticLoop() async throws {
        let base = Date(timeIntervalSince1970: 1000), clock = Mutex(base)
        let http = LyricsHTTPFixture([.reply(status: 404, headers: [:], body: Data(), redirect: false)])
        let provider = LRCLIBLyricsProvider(identity: lyricsFixtureIdentity(), transport: http, now: { clock.withLock { $0 } }, spacing: .zero)
        #expect(await provider.lookup(lyricsFixtureDescriptor()) == .noMatch)
        clock.withLock { $0 = base.addingTimeInterval(301) }
        guard case .available = await provider.lookup(lyricsFixtureDescriptor()) else { Issue.record("Expired no-match retained"); return }
        #expect(await http.requests.count == 2)
        let busy = LyricsHTTPFixture([.reply(status: 503, headers: ["Retry-After": "malformed"], body: Data("busy".utf8), redirect: false)])
        let service = LRCLIBLyricsProvider(identity: lyricsFixtureIdentity(), transport: busy, now: { base }, spacing: .zero)
        #expect(await service.lookup(lyricsFixtureDescriptor()) == .failed(.serverBusy(until: base.addingTimeInterval(60))))
        #expect(await service.lookup(lyricsFixtureDescriptor("b")) == .failed(.deferred(until: base.addingTimeInterval(60))))
        #expect(await busy.requests.count == 1)
    }
}
