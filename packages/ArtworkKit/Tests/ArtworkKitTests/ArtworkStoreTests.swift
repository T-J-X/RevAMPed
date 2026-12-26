import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import Testing
import RevAMPedDomain
@testable import ArtworkKit

@Suite("Artwork security and offline cache")
struct ArtworkStoreTests {
    private func track(account: String = "fixture-account", server: String = "fixture-server", path: String = "/library/metadata/7/thumb/123") -> Track {
        Track(id: MediaID(account: account, server: server, library: "music", key: "7"), title: "Fixture", artist: "Fixture", album: "Fixture", artworkPath: path)
    }

    private func request(path: String = "/library/metadata/7/thumb/123") -> AuthorizedRequest {
        AuthorizedRequest(url: URL(string: "https://fixture.invalid" + path)!, headers: ["X-Plex-Token": "fixture-only-token"])
    }

    private func temporaryRoot() -> URL { FileManager.default.temporaryDirectory.appending(path: "artwork-tests-" + UUID().uuidString) }

    private func image(width: Int = 64, height: Int = 64) throws -> Data {
        let space = CGColorSpaceCreateDeviceRGB()
        let context = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(CGColor(red: 0.8, green: 0.1, blue: 0.5, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let image = try #require(context.makeImage())
        let data = NSMutableData()
        let destination = try #require(CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        #expect(CGImageDestinationFinalize(destination))
        return data as Data
    }

    @Test func cacheKeysSeparateAccountsServersAndSizesWithoutLeakingIdentity() throws {
        let a = try #require(ArtworkIdentity(track: track(), pixelSize: 600))
        let b = try #require(ArtworkIdentity(track: track(account: "second-account"), pixelSize: 600))
        let c = try #require(ArtworkIdentity(track: track(server: "second-server"), pixelSize: 600))
        let d = try #require(ArtworkIdentity(track: track(), pixelSize: 100))
        #expect(a != b)
        #expect(a != c)
        #expect(a != d)
        #expect(a.accountDirectory.count == 64)
        #expect(a.filename.count == 72)
        #expect(a.resource.allSatisfy { $0.isHexDigit })
        #expect(!a.filename.contains("fixture"))
        #expect(ArtworkIdentity(track: track(path: "/thumb?X-Plex-Token=secret"), pixelSize: 600) == nil)
    }

    @Test(arguments: ["//evil.invalid/art", "https://evil.invalid/art", "/../art", "/%2e%2e/art", "/%2F%2Fevil.invalid/art", "/art#secret", "/art?token=secret", "/a\\b"])
    func unsafeArtworkIdentityRejected(path: String) {
        #expect(ArtworkIdentity(track: track(path: path), pixelSize: 600) == nil)
    }

    @Test func originPolicyRejectsHostPortSchemeUserinfoAndQueries() throws {
        let origin = try #require(ArtworkOrigin(URL(string: "https://fixture.invalid/one")!))
        #expect(origin.allows(URL(string: "https://FIXTURE.invalid:443/two")!))
        for unsafe in ["http://fixture.invalid/two", "https://other.invalid/two", "https://fixture.invalid:8443/two", "https://user:secret@fixture.invalid/two", "https://fixture.invalid/two?token=secret", "https://fixture.invalid/two#fragment"] {
            #expect(!origin.allows(URL(string: unsafe)!))
        }
    }

    @Test func redirectDelegateActuallyRefusesCredentialForwarding() async throws {
        let origin = try #require(ArtworkOrigin(URL(string: "https://fixture.invalid/one")!))
        let delegate = ArtworkRedirectDelegate(origin: origin)
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        let task = session.dataTask(with: URL(string: "https://fixture.invalid/one")!)
        let response = try #require(HTTPURLResponse(url: URL(string: "https://fixture.invalid/one")!, statusCode: 302, httpVersion: nil, headerFields: nil))
        var redirected = URLRequest(url: URL(string: "https://outside.invalid/two")!)
        redirected.setValue("fixture-only-token", forHTTPHeaderField: "X-Plex-Token")
        let result: URLRequest? = await withCheckedContinuation { continuation in
            delegate.urlSession(session, task: task, willPerformHTTPRedirection: response, newRequest: redirected) { continuation.resume(returning: $0) }
        }
        #expect(result == nil)
    }

    @Test func decoderBoundsDimensionsAndRejectsCorruption() throws {
        let large = try image(width: 256, height: 128)
        let thumbnail = try #require(ArtworkDecoder.thumbnail(large, pixelSize: 64))
        #expect(ArtworkDecoder.isValidThumbnail(thumbnail, pixelSize: 64))
        #expect(!ArtworkDecoder.isValidThumbnail(large, pixelSize: 64))
        #expect(ArtworkDecoder.thumbnail(Data("not an image".utf8), pixelSize: 64) == nil)
        #expect(ArtworkDecoder.thumbnail(Data(repeating: 0, count: ArtworkDecoder.maximumInputBytes + 1), pixelSize: 64) == nil)
        let tooWide = try image(width: ArtworkDecoder.maximumSourceDimension + 1, height: 1)
        #expect(ArtworkDecoder.thumbnail(tooWide, pixelSize: 64) == nil)
    }

    @Test func downloadedThumbnailSurvivesOfflineColdStartAndRefreshFailure() async throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let data = try image()
        let source = FixtureLoader(data: data)
        let store = ArtworkStore(root: root, maxMemoryBytes: 1024 * 1024, maxDiskBytes: 1024 * 1024) { request, size in await source.load() }
        #expect(await store.imageData(for: track(), request: request()) == data)
        await source.fail()
        #expect(await store.refreshImageData(for: track(), request: request()) == data)
        let coldStore = ArtworkStore(root: root)
        #expect(await coldStore.imageData(for: track(), request: nil) == data)
        #expect(await coldStore.imageData(for: track(account: "other"), request: nil) == nil)
        await coldStore.clear(account: "fixture-account")
        #expect(await coldStore.imageData(for: track(), request: nil) == nil)
        #expect(await source.calls == 2)
    }

    @Test func memoryAndDiskEvictOldestWithinBudgets() async throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let data = try image()
        let store = ArtworkStore(root: root, maxMemoryBytes: data.count, maxDiskBytes: data.count) { _, _ in data }
        #expect(await store.imageData(for: track(path: "/one"), request: request(path: "/one")) == data)
        #expect(await store.imageData(for: track(path: "/two"), request: request(path: "/two")) == data)
        #expect(await store.imageData(for: track(path: "/one"), request: nil) == nil)
        #expect(await store.imageData(for: track(path: "/two"), request: nil) == data)
        await store.clearMemory()
        #expect(await store.imageData(for: track(path: "/two"), request: nil) == data)
        #expect(try diskBytes(root) <= data.count)
    }

    @Test func corruptDiskEntryDoesNotPreventRecovery() async throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let data = try image()
        let key = try #require(ArtworkIdentity(track: track(), pixelSize: 600))
        let directory = root.appending(path: "cache").appending(path: key.accountDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data("corrupt".utf8).write(to: directory.appending(path: key.filename))
        let store = ArtworkStore(root: root, maxMemoryBytes: 0, maxDiskBytes: 1024 * 1024) { _, _ in data }
        #expect(await store.imageData(for: track(), request: request()) == data)
        #expect(await store.imageData(for: track(), request: nil) == data)
    }

    @Test func clearAccountFencesLateNetworkResult() async throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let data = try image()
        let source = SuspendedLoader(data: data)
        let store = ArtworkStore(root: root, maxMemoryBytes: 1024 * 1024, maxDiskBytes: 1024 * 1024) { _, _ in await source.load() }
        let taskTrack = track()
        let authorized = request()
        let pending = Task { await store.imageData(for: taskTrack, request: authorized) }
        await source.waitUntilStarted()
        await store.clear(account: taskTrack.id.account)
        await source.finish()
        #expect(await pending.value == nil)
        #expect(await store.imageData(for: taskTrack, request: nil) == nil)
    }

    @Test func requestsCoalesceAndOneCancellationKeepsOtherConsumer() async throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let data = try image()
        let source = SuspendedLoader(data: data)
        let store = ArtworkStore(root: root, maxMemoryBytes: 1024 * 1024, maxDiskBytes: 0) { _, _ in await source.load() }
        let taskTrack = track()
        let authorized = request()
        let first = Task { await store.imageData(for: taskTrack, request: authorized) }
        await source.waitUntilStarted()
        let second = Task { await store.imageData(for: taskTrack, request: authorized) }
        // Allow the second caller to register on the actor before cancellation.
        try await Task.sleep(for: .milliseconds(30))
        first.cancel()
        await source.finish()
        #expect(await first.value == nil)
        #expect(await second.value == data)
        #expect(await source.calls == 1)
    }

    @Test func protectedArtworkSurvivesEvictionAndProvidesSmallerOfflineSizes() async throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let data = try image(width: 512, height: 512)
        let store = ArtworkStore(root: root, maxMemoryBytes: 0, maxDiskBytes: data.count, maxRetainedBytes: data.count * 2) { _, size in ArtworkDecoder.thumbnail(data, pixelSize: size) }
        #expect(await store.retainArtwork(for: track(), request: request(), pixelSize: 1000))
        #expect(await store.imageData(for: track(path: "/different"), request: request(path: "/different"), pixelSize: 1000) != nil)
        let coldStore = ArtworkStore(root: root, maxMemoryBytes: 0, maxDiskBytes: 0)
        let smaller = try #require(await coldStore.imageData(for: track(), request: nil, pixelSize: 144))
        #expect(ArtworkDecoder.isValidThumbnail(smaller, pixelSize: 144))
        await coldStore.clear(account: "fixture-account")
        #expect(await coldStore.imageData(for: track(), request: nil, pixelSize: 144) == nil)
    }

    @Test func fullRetentionBudgetDoesNotEvictExistingDownloads() async throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let data = try image()
        let store = ArtworkStore(root: root, maxMemoryBytes: 0, maxDiskBytes: 0, maxRetainedBytes: data.count) { _, _ in data }
        #expect(await store.retainArtwork(for: track(), request: request()))
        var other = track()
        other = Track(id: MediaID(account: other.id.account, server: other.id.server, library: "music", key: "different-track"), title: other.title, artist: other.artist, album: other.album, artworkPath: other.artworkPath)
        #expect(await store.retainArtwork(for: other, request: request()) == false)
        #expect(await store.imageData(for: track(), request: nil) != nil)
        await store.releaseArtwork(for: other)
        #expect(await store.imageData(for: track(), request: nil) != nil)
        await store.releaseArtwork(for: track())
        #expect(await store.imageData(for: track(), request: nil) == nil)
    }

    @Test(arguments: ["/declared-oversize", "/stream-oversize"])
    func responseBodyLimitRejectsDeclaredAndStreamingOversize(path: String) async {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [OversizeArtworkProtocol.self]
        #expect(await ArtworkTransport.load(request: request(path: path), pixelSize: 64, configuration: configuration) == nil)
    }

    @Test func requestForDifferentResourceCannotPoisonCache() async throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let data = try image()
        let source = FixtureLoader(data: data)
        let store = ArtworkStore(root: root, maxMemoryBytes: 1024 * 1024, maxDiskBytes: 0) { _, _ in await source.load() }
        #expect(await store.imageData(for: track(), request: request(path: "/unrelated")) == nil)
        #expect(await source.calls == 0)
    }

    @Test func largerMemoryThumbnailSupportsSmallerOfflineRequest() async throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let data = try image(width: 256, height: 256)
        let store = ArtworkStore(root: root, maxMemoryBytes: 1024 * 1024, maxDiskBytes: 0) { _, size in ArtworkDecoder.thumbnail(data, pixelSize: size) }
        #expect(await store.imageData(for: track(), request: request(), pixelSize: 600) != nil)
        let smaller = try #require(await store.imageData(for: track(), request: nil, pixelSize: 64))
        #expect(ArtworkDecoder.isValidThumbnail(smaller, pixelSize: 64))
    }

    @Test func removingDownloadFencesLateRetention() async throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let data = try image()
        let source = SuspendedLoader(data: data)
        let store = ArtworkStore(root: root, maxMemoryBytes: 0, maxDiskBytes: 0) { _, _ in await source.load() }
        let taskTrack = track()
        let authorized = request()
        let pending = Task { await store.retainArtwork(for: taskTrack, request: authorized) }
        await source.waitUntilStarted()
        await store.releaseArtwork(for: taskTrack)
        await source.finish()
        #expect(await pending.value == false)
        #expect(await store.imageData(for: taskTrack, request: nil) == nil)
    }

    private func diskBytes(_ root: URL) throws -> Int {
        let files = try #require(FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.fileSizeKey]))
        var bytes = 0
        for case let url as URL in files where url.pathExtension == "png" { bytes += try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0 }
        return bytes
    }
}

private final class OversizeArtworkProtocol: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let declared = request.url?.path == "/declared-oversize"
        let headers = declared ? ["Content-Length": String(ArtworkDecoder.maximumInputBytes + 1)] : [:]
        let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: headers)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        if !declared { client?.urlProtocol(self, didLoad: Data(repeating: 0, count: ArtworkDecoder.maximumInputBytes + 1)) }
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

private actor FixtureLoader {
    private var data: Data?
    private(set) var calls = 0
    init(data: Data) { self.data = data }
    func load() -> Data? { calls += 1; return data }
    func fail() { data = nil }
}

private actor SuspendedLoader {
    private let data: Data
    private var completion: CheckedContinuation<Data?, Never>?
    private var started: [CheckedContinuation<Void, Never>] = []
    private(set) var calls = 0
    init(data: Data) { self.data = data }
    func load() async -> Data? {
        calls += 1
        return await withCheckedContinuation { continuation in
            completion = continuation
            started.forEach { $0.resume() }
            started.removeAll()
        }
    }
    func waitUntilStarted() async {
        if calls > 0 { return }
        await withCheckedContinuation { started.append($0) }
    }
    func finish() { completion?.resume(returning: data); completion = nil }
}
