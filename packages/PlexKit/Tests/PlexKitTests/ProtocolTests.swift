#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import RevAMPedDomain
import Synchronization
import Testing
@testable import PlexKit

@Suite("Plex origin boundaries")
struct SecureOriginTests {
    private let base = URL(string: "https://music.example.test:32400")!

    @Test(arguments: [
        "https://other.example.test:32400/library/1",
        "https://music.example.test/library/1",
        "https://music.example.test:32401/library/1",
        "http://music.example.test:32400/library/1",
        "https://name:password@music.example.test:32400/library/1",
        "/library/1#fragment", "//other.example.test/library/1",
        "/library/1?X-Plex-Token=fixture-secret",
        "/library/1?x-PlEx-ToKeN=fixture-secret",
        "/library/1?%58-Plex-Token=fixture-secret",
        "/library/1?deviceJWT=fixture-secret",
        "/library/1?auth_token=fixture-secret",
        "/library/1?authToken=fixture-secret"
    ])
    func `Returned media paths cannot expand credential authority`(path: String) {
        #expect(throws: MusicError.unsafeURL) { try SecureOrigin.resolve(path, on: base) }
    }

    @Test func `Same origin paths retain encoded media names and harmless query values`() throws {
        let url = try SecureOrigin.resolve("/library/parts/42/7/A%20song.flac?download=1", on: base)
        #expect(url.absoluteString == "https://music.example.test:32400/library/parts/42/7/A%20song.flac?download=1")
        #expect(SecureOrigin.matches(URL(string: "https://MUSIC.example.test")!, URL(string: "https://music.example.test:443/library")!))
        #expect(!SecureOrigin.matches(base, URL(string: "https://music.example.test")!))
    }
}

@Suite("Plex device JWT")
struct DeviceJWTTests {
    @Test(arguments: [false, true])
    func `Ed25519 signs the exact header and claims`(refresh: Bool) throws {
        let device = fixtureCredentials()
        let token = try DeviceJWT.sign(credentials: device, now: fixtureDate, nonce: refresh ? "fixture-nonce" : nil)
        let parts = token.split(separator: ".").map(String.init)
        try #require(parts.count == 3)
        let header = try #require(DeviceJWT.decode(parts[0]))
        let payload = try #require(DeviceJWT.decode(parts[1]))
        let signature = try #require(DeviceJWT.decode(parts[2]))
        #expect(String(decoding: header, as: UTF8.self) == #"{"alg":"EdDSA","kid":"fixture-key","typ":"JWT"}"#)
        let expected = refresh
            ? #"{"aud":"plex.tv","exp":1700000300,"iat":1700000000,"iss":"fixture-client","nonce":"fixture-nonce","scope":"username"}"#
            : #"{"aud":"plex.tv","exp":1700000300,"iat":1700000000,"iss":"fixture-client"}"#
        #expect(String(decoding: payload, as: UTF8.self) == expected)
        #expect(signature.count == 64)
        #expect(!token.contains("="))
        let key = try Curve25519.Signing.PrivateKey(rawRepresentation: device.privateKey)
        let message = Data((parts[0] + "." + parts[1]).utf8)
        #expect(key.publicKey.isValidSignature(signature, for: message))
        #expect(!key.publicKey.isValidSignature(signature, for: message + Data("tampered".utf8)))
        #expect(DeviceJWT.expiryHint(token) == fixtureDate.addingTimeInterval(300))
    }

    @Test func `Published JWK contains only the RFC 8032 public key`() throws {
        let jwk = try DeviceJWT.publicJWK(credentials: fixtureCredentials())
        #expect(jwk == ["kty": "OKP", "crv": "Ed25519", "x": "11qYAYKxCrfVS_7TyWQHOg7hcvPapiMlrwIaaPcHURo", "kid": "fixture-key", "alg": "EdDSA"])
    }

    @Test(arguments: ["", "not-a-jwt", "one.two.three.four", "a.eyJleHAiOiJub3QtYS1udW1iZXIifQ.c", "a.eyJleHAiOiJJbmZpbml0eSJ9.c"])
    func `Malformed expiry hints do not become credential validity`(token: String) {
        #expect(DeviceJWT.expiryHint(token) == nil)
    }
}

@Suite("Plex wire contracts")
struct PlexWireTests {
    @Test func catalogueMarkersRequireExactServerAndSectionBytes() throws {
        let server = "Caf\u{e9}"
        let alias = "Cafe\u{301}"
        let source = try wireObject(#"{"machineIdentifier":"Caf\u00e9","librarySectionID":"Caf\u00e9"}"#)
        try PlexWire.checkCatalogSource(source, server: server, section: server)
        #expect(throws: PlexError.incompatibleResponse) {
            try PlexWire.checkCatalogSource(source, server: alias, section: server)
        }
        #expect(throws: PlexError.incompatibleResponse) {
            try PlexWire.checkCatalogSource(source, server: server, section: alias)
        }
        try PlexWire.checkCatalogSource(wireObject("{}"), server: server, section: server)
    }

    @Test func catalogueRetainsEachSelectedMediaVersion() throws {
        let raw = try wireObject(#"{"ratingKey":123,"Media":[{"id":300,"Part":[{"id":11,"key":"/library/parts/11/a.wav"}]},{"id":"301","Part":[{"id":12,"key":"/library/parts/12/b.wav"}]},{"Part":[{"id":13,"key":"/library/parts/13/c.wav"}]}]}"#)
        let row = try PlexWire.track(raw, account: "a", server: "s", library: "1")
        #expect(row.parts.map(\.mediaVersionID) == ["300", "301", nil])
    }

    @Test(arguments: [
        "null", "false", "{}", #"{"id":300,"Part":[]}"#, #"{"id":300,"Part":[null]}"#,
        #"{"id":300,"Part":[null,{"id":11,"key":"/library/parts/11/a.wav"}]}"#,
        #"{"id":300,"Part":[{"id":11,"key":"/library/parts/11/a.wav"},{"id":13,"key":"/library/parts/13/b.wav"}]}"#
    ])
    func sparseOrMultipartPrimaryLeavesAVisibleMetadataRow(_ primary: String) throws {
        let raw = try wireObject(#"{"ratingKey":123,"title":"Fixture","Media":[\#(primary),{"id":301,"Part":[{"id":12,"key":"/library/parts/12/c.wav"}]}]}"#)
        let row = try PlexWire.track(raw, account: "a", server: "s", library: "1")
        #expect(row.title == "Fixture")
        #expect(row.id.key == "123")
        #expect(row.parts.isEmpty)
    }

    @Test func catalogueByteCountsNeverRoundThroughDouble() throws {
        let raw = try wireObject(#"{"ratingKey":123,"Media":[{"id":300,"Part":[{"id":11,"key":"/library/parts/11/a.wav","size":9007199254740993}]},null,{"id":301,"Part":[{"id":12,"key":"/library/parts/12/b.wav","size":"9007199254740995"}]}]}"#)
        let row = try PlexWire.track(raw, account: "a", server: "s", library: "1")
        #expect(row.parts.map(\.size) == [9_007_199_254_740_993, 9_007_199_254_740_995])
        #expect(row.parts.map(\.mediaVersionID) == ["300", "301"])
    }

    @Test func malformedAlternateCannotHideOrReplaceTheFirstEdition() throws {
        let raw = try wireObject(#"{"ratingKey":123,"Media":[{"id":300,"Part":[{"id":11,"key":"/library/parts/11/a.wav"}]},{"id":null,"Part":[{"id":12,"key":"/library/parts/12/b.wav"}]},{"id":"302","Part":[{"id":13,"key":"/library/parts/13/c.wav"}]}]}"#)
        let row = try PlexWire.track(raw, account: "a", server: "s", library: "1")
        #expect(row.parts.map(\.id) == ["11", "13"])
        #expect(row.parts.map(\.mediaVersionID) == ["300", "302"])
    }

    @Test(arguments: [
        #"[{"key":"/library/parts/12/b.wav"}]"#,
        #"[{"id":12}]"#,
        #"[null,{"id":12,"key":"/library/parts/12/b.wav"}]"#,
        #"[{"id":12,"key":"/library/parts/12/b.wav"},{"id":14,"key":""}]"#
    ])
    func malformedPartsDiscardOnlyTheirAlternateEdition(_ parts: String) throws {
        let raw = try wireObject(#"""
        {"ratingKey":123,"Media":[
            {"id":300,"Part":[{"id":11,"key":"/library/parts/11/a.wav","size":80}]},
            {"id":301,"Part":\#(parts)},
            {"id":302,"Part":[{"id":13,"key":"/library/parts/13/c.wav","size":96}]}
        ]}
        """#)
        let row = try PlexWire.track(raw, account: "a", server: "s", library: "1")
        #expect(row.parts.map(\.id) == ["11", "13"])
        #expect(row.parts.map(\.mediaVersionID) == ["300", "302"])
        #expect(row.parts.map(\.size) == [80, 96])
    }

    @Test(arguments: [#"{"key":"/library/parts/11/a.wav"}"#, #"{"id":11}"#])
    func malformedPrimaryPartIdentityStillRejectsTheRow(_ part: String) throws {
        let raw = try wireObject(#"{"ratingKey":123,"Media":[{"id":300,"Part":[\#(part)]},{"id":301,"Part":[{"id":12,"key":"/library/parts/12/b.wav"}]}]}"#)
        #expect(throws: MusicError.invalidResponse) {
            try PlexWire.track(raw, account: "a", server: "s", library: "1")
        }
    }

    @Test(arguments: [
        "relative.wav", "//other.example.test/b.wav", "/b.wav?x=1", "/b.wav#fragment",
        "/b.wav%3Fx=1", "/b.wav%3fx=1", "/b.wav%23fragment", #"/a\\b.wav"#,
        "/library/../b.wav", "/library/%2E%2e/b.wav"
    ])
    func unsafePartPathRejectsThePrimaryOrDropsTheWholeAlternate(_ path: String) throws {
        let unsafe = #"{"id":12,"key":"\#(path)"}"#
        let primary = try wireObject(#"{"ratingKey":123,"Media":[{"Part":[\#(unsafe)]},{"Part":[{"id":13,"key":"/c.wav"}]}]}"#)
        #expect(throws: MusicError.unsafeURL) {
            try PlexWire.track(primary, account: "a", server: "s", library: "1")
        }

        let alternate = try wireObject(#"""
        {"ratingKey":123,"Media":[
            {"id":300,"Part":[{"id":11,"key":"/a.wav"}]},
            {"id":301,"Part":[{"id":14,"key":"/d.wav"},\#(unsafe)]},
            {"id":302,"Part":[{"id":13,"key":"/c.wav"}]}
        ]}
        """#)
        let row = try PlexWire.track(alternate, account: "a", server: "s", library: "1")
        #expect(row.parts.map(\.id) == ["11", "13"])
        #expect(row.parts.map(\.mediaVersionID) == ["300", "302"])
    }

    @Test(arguments: ["NaN", "Infinity", "-Infinity", "1e999", "0", "-44100"])
    func anInvalidSampleRateLeavesOtherAudioFactsIntact(_ rate: String) throws {
        let raw = try wireObject(#"""
        {"ratingKey":123,"Media":[{"id":300,"Part":[{"id":11,"key":"/a.wav",
            "Stream":[{"streamType":2,"codec":"pcm","samplingRate":"\#(rate)","bitDepth":24}]}]}]}
        """#)
        let row = try PlexWire.track(raw, account: "a", server: "s", library: "1")
        let part = try #require(row.parts.first)
        #expect(part.quality.sampleRate == nil)
        #expect(part.quality.codec == "pcm" && part.quality.bitDepth == 24)
        let data = try JSONEncoder().encode(row)
        #expect(try JSONDecoder().decode(Track.self, from: data) == row)
    }

    @Test(arguments: ["null", "false", "0", "-1", "1.5", "300.00000000000000001", #"" abc""#, #""300 ""#, #""0300""#])
    func explicitlyMalformedVersionIsNotALegacyOmission(_ spelling: String) throws {
        let raw = try wireObject(#"{"ratingKey":123,"Media":[{"id":\#(spelling),"Part":[{"id":11,"key":"/library/parts/11/a.wav"}]}]}"#)
        #expect(throws: PlexError.incompatibleResponse) {
            try PlexWire.track(raw, account: "a", server: "s", library: "1")
        }
    }

    @Test func contentLabelsOnlyUseTheDeclaredTrackAdvisory() throws {
        let marked = try wireObject(#"{"ratingKey":"1","title":"Instrumental","contentRating":"Explicit","userRating":10}"#)
        let unmarked = try wireObject(#"{"ratingKey":"2","title":"Explicit","rating":10,"isAdult":true}"#)
        let television = try wireObject(#"{"ratingKey":"3","contentRating":"TV-PG"}"#)
        let clean = try wireObject(#"{"ratingKey":"4","contentRating":"clean"}"#)
        func read(_ object: WireObject) throws -> Track {
            try PlexWire.track(object, account: "person", server: "studio", library: "music")
        }
        #expect(try read(marked).advisory == .explicit)
        #expect(try read(marked).rating?.halfStars == 10)
        #expect(try read(clean).advisory == .clean)
        #expect(try read(unmarked).advisory == nil)
        #expect(try read(television).advisory == nil)
    }

    @Test func `Numeric and string identifiers retain exact scope and audio facts`() throws {
        let raw = try wireObject(#"{"ratingKey":123,"librarySectionID":"7","parentRatingKey":456,"grandparentRatingKey":"789","title":"Fixture track","grandparentTitle":"Album artist","originalTitle":"Track artist","duration":123456,"userRating":"9","rating":2,"Media":[{"audioCodec":"flac","container":"flac","Part":[{"id":11,"key":"/library/parts/11/file.flac","size":"987654","Stream":[{"streamType":"2","samplingRate":"96000","bitDepth":24,"channels":2}]}]}]}"#)
        let track = try PlexWire.track(raw, account: "account-a", server: "server-a", library: "fallback")
        #expect(track.id == MediaID(account: "account-a", server: "server-a", library: "7", key: "123"))
        #expect(track.albumID?.key == "456")
        #expect(track.artistID?.key == "789")
        #expect(track.artist == "Track artist")
        #expect(track.duration == 123.456)
        #expect(track.rating?.stars == 4.5)
        let part = try #require(track.parts.first)
        #expect(part.id == "11")
        #expect(part.size == 987_654)
        #expect(part.quality.codec == "flac")
        #expect(part.quality.sampleRate == 96_000)
        #expect(part.quality.bitDepth == 24)
    }

    @Test(arguments: ["null", "0", "-1", "11", "4.5", #""invalid""#])
    func `Unknown or invalid personal ratings never fall back to critic ratings`(rating: String) throws {
        let raw = try wireObject("{\"ratingKey\":\"1\",\"rating\":10,\"userRating\":\(rating)}")
        #expect(try PlexWire.track(raw, account: "a", server: "s", library: "1").rating == nil)
    }

    @Test func `A critic rating alone leaves the personal rating absent`() throws {
        let raw = try wireObject(#"{"ratingKey":"1","rating":10}"#)
        #expect(try PlexWire.track(raw, account: "a", server: "s", library: "1").rating == nil)
    }

    @Test func `A shorter page advances by actual count rather than requested capacity`() throws {
        let page = try PlexWire.pagination(container: wireObject(#"{"offset":250,"size":2,"totalSize":255}"#), headers: [:], requestedStart: 250, count: 2)
        #expect(page.total == 255)
        #expect(page.next == 252)
    }

    @Test func `Header pagination remains authoritative when body markers are absent`() throws {
        let page = try PlexWire.pagination(container: [:], headers: ["x-plex-container-start": "2", "x-plex-container-total-size": "5"], requestedStart: 2, count: 2)
        #expect(page.total == 5)
        #expect(page.next == 4)
    }

    @Test func `A changed offset cannot silently reorder a collection`() throws {
        #expect(throws: PlexError.paginationChanged) {
            try PlexWire.pagination(container: wireObject(#"{"offset":0,"size":2,"totalSize":8}"#), headers: [:], requestedStart: 2, count: 2)
        }
    }

    @Test func `Missing offset after the first page is rejected`() {
        #expect(throws: PlexError.paginationChanged) {
            try PlexWire.pagination(container: [:], headers: [:], requestedStart: 2, count: 2)
        }
    }

    @Test func `Declared size must match decoded rows`() {
        #expect(throws: MusicError.invalidResponse) {
            try PlexWire.pagination(container: wireObject(#"{"offset":0,"size":3,"totalSize":3}"#), headers: [:], requestedStart: 0, count: 2)
        }
    }

    @Test func `An empty page before the declared end is incomplete`() {
        #expect(throws: PlexError.paginationChanged) {
            try PlexWire.pagination(container: wireObject(#"{"offset":2,"size":0,"totalSize":5}"#), headers: [:], requestedStart: 2, count: 0)
        }
    }

    @Test func `A total smaller than already received rows signals collection change`() {
        #expect(throws: PlexError.paginationChanged) {
            try PlexWire.pagination(container: wireObject(#"{"offset":2,"size":2,"totalSize":3}"#), headers: [:], requestedStart: 2, count: 2)
        }
    }

    @Test func fullFirstPageWithNoMarkersCannotSilentlyTruncateTheLibrary() throws {
        let page = try PlexWire.pagination(container: ["size": .integer(200)], headers: [:],
                                           requestedStart: 0, count: 200, requestedCount: 200)
        #expect(page.next == 200 && page.total == nil)
        let last = try PlexWire.pagination(container: ["offset": .integer(200), "totalSize": .integer(201)],
                                          headers: [:], requestedStart: 200, count: 1, requestedCount: 200)
        #expect(last.next == nil && last.total == 201)
        #expect(throws: PlexError.paginationChanged) {
            _ = try PlexWire.pagination(container: [:], headers: [:], requestedStart: 200, count: 200, requestedCount: 200)
        }
    }

    @Test func malformedOrConflictingPaginationIsNotAnEmptyLibrary() {
        #expect(throws: PlexError.paginationChanged) {
            _ = try PlexWire.pagination(container: ["offset": .integer(0)], headers: ["x-plex-container-start": "1"],
                                        requestedStart: 0, count: 4, requestedCount: 100)
        }
        #expect(throws: PlexError.paginationChanged) {
            _ = try PlexWire.pagination(container: ["totalSize": .null], headers: [:], requestedStart: 0, count: 1)
        }
        #expect(throws: PlexError.paginationChanged) {
            _ = try PlexWire.pagination(container: [:], headers: [:], requestedStart: Int.max, count: 1)
        }
    }

    @Test func `A complete empty collection does not request another page`() throws {
        let page = try PlexWire.pagination(container: wireObject(#"{"offset":0,"size":0,"totalSize":0}"#), headers: [:], requestedStart: 0, count: 0)
        #expect(page.total == 0)
        #expect(page.next == nil)
    }
}

@Suite("Plex fixture authentication and collections")
struct PlexClientTests {
    @Test(arguments: ["fixture-member-a", "fixture-member-b"])
    func `Full Home members discover nonowned servers using their own scoped resource grant`(member: String) async throws {
        var credentials = fixtureCredentials()
        credentials.accountID = member
        let store = try MemoryCredentials(credentials)
        let sharedResources = #"[{"clientIdentifier":"fixture-server","name":"Shared music","provides":"server","owned":false,"home":true,"ownerId":"fixture-home-owner","accessToken":"fixture-member-server-grant","connections":[{"uri":"https://music.example.test:32400","local":false,"relay":false}]}]"#
        let transport = ScriptedTransport([
            .init("/api/v2/resources", sharedResources), .init("/identity", identityJSON),
            .init("/library/sections", #"{"MediaContainer":{"size":1,"Directory":[{"key":"7","type":"artist","title":"Shared music"}]}}"#),
            .init("/library/sections/7/all", #"{"MediaContainer":{"size":1,"Metadata":[{"ratingKey":"123","librarySectionID":"7","title":"Member music"}]}}"#)
        ])
        let client = fixtureClient(transport, store: store)
        let servers = try await client.servers()
        let server = try #require(servers.first)
        #expect(servers.count == 1 && server.id == "fixture-server")
        let library = try #require(try await client.libraries(server: server).first)
        let page = try await client.tracks(server: server, library: library)
        #expect(page.items.first?.id.account == member)
        #expect(page.items.first?.id.server == "fixture-server")
        #expect(try await client.restoredAccountID() == member)
        let requests = await transport.requests
        #expect(requests.count == 4)
        #expect(requests[0].value(forHTTPHeaderField: "X-Plex-Token") == "fixture-account-token")
        #expect(requests[1].value(forHTTPHeaderField: "X-Plex-Token") == nil)
        #expect(requests[2...3].allSatisfy { $0.value(forHTTPHeaderField: "X-Plex-Token") == "fixture-member-server-grant" })
        let items = URLComponents(url: try #require(requests[0].url), resolvingAgainstBaseURL: false)?.queryItems ?? []
        #expect(Set(items.map(\.name)) == ["includeHttps", "includeRelay", "includeIPv6"])
    }

    @Test func `Home membership without a resource grant cannot borrow the account token`() async throws {
        let store = try MemoryCredentials(fixtureCredentials())
        let resourceWithoutGrant = #"[{"clientIdentifier":"fixture-server","name":"Home server","provides":"server","owned":false,"home":true,"connections":[{"uri":"https://music.example.test:32400","local":true,"relay":false}]}]"#
        let transport = ScriptedTransport([.init("/api/v2/resources", resourceWithoutGrant)])
        let client = fixtureClient(transport, store: store)
        #expect(try await client.servers().isEmpty)
        #expect(try store.device()?.serverTokens.isEmpty == true)
        #expect(try store.device()?.accountToken == "fixture-account-token")
        #expect(await transport.requests.count == 1)
    }

    @Test func `Library permission rejection preserves the linked Home account without another PIN`() async throws {
        let store = try MemoryCredentials(fixtureCredentials())
        let transport = ScriptedTransport([
            .init("/api/v2/resources", resourcesJSON), .init("/identity", identityJSON),
            .init("/library/sections", "{}", status: 403)
        ])
        let client = fixtureClient(transport, store: store)
        let server = PlexServer(id: "fixture-server", name: "Fixture server", connections: [])
        await #expect(throws: MusicError.forbidden) { try await client.libraries(server: server) }
        #expect(try await client.restoredAccountID() == "fixture-account")
        #expect(try store.device()?.accountToken == "fixture-account-token")
        #expect(await transport.requests.count == 3)
    }

    @Test func `Cancellation before actor entry preserves the existing PIN and credentials`() async throws {
        let store = try MemoryCredentials(fixtureCredentials())
        let originalCredentials = try store.read()
        let transport = ScriptedTransport([
            .init("/api/v2/pins", #"{"id":12,"code":"fixture-code","expiresIn":60}"#),
            .init("/api/v2/pins/12", #"{"authToken":null}"#)
        ])
        let client = fixtureClient(transport, store: store)
        let existingPIN = try await client.beginSignIn()
        let cancelled = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await client.beginSignIn()
        }
        await #expect(throws: CancellationError.self) { try await cancelled.value }
        #expect(try await client.pollSignIn(existingPIN) == nil)
        #expect(try store.read() == originalCredentials)
        #expect(await transport.requests.count == 2)
    }

    @Test(arguments: [401, 498], ["outage", "cancelRefresh", "cancelRead", "malformed", "terminal"])
    func rejectedPMSGrantCannotOutliveRediscoveryFailure(status: Int, mode: String) async throws {
        let gate = ResponseGate()
        let store = try MemoryCredentials(fixtureCredentials())
        let renewed = resourcesJSON.replacingOccurrences(of: "fixture-server-token", with: "fixture-current-server")
        var script: [ScriptedTransport.Step] = [
            .init("/api/v2/resources", resourcesJSON),
            .init("/identity", identityJSON),
            .init("/library/sections", "{}", status: status, gate: mode == "cancelRead" ? gate : nil)
        ]
        switch mode {
        case "cancelRead": break
        case "cancelRefresh": script.append(.init("/api/v2/resources", resourcesJSON, gate: gate))
        case "outage": script.append(.init("/api/v2/resources", "{}", status: 503))
        case "malformed": script.append(.init("/api/v2/resources", "{}"))
        default:
            script.append(.init("/api/v2/resources", resourcesJSON))
            script.append(.init("/library/sections", "{}", status: status))
        }
        script.append(.init("/api/v2/resources", renewed))
        script.append(.init("/library/sections", #"{"MediaContainer":{"size":1,"Directory":[{"key":"7","type":"artist","title":"Music"}]}}"#))
        let transport = ScriptedTransport(script)
        let client = fixtureClient(transport, store: store)
        let server = PlexServer(id: "fixture-server", name: "Fixture server", connections: [])
        let first = Task { try await client.libraries(server: server) }
        if mode == "cancelRefresh" || mode == "cancelRead" {
            await transport.waitForRequests(mode == "cancelRead" ? 3 : 4)
            first.cancel()
            await gate.open()
        }
        do {
            _ = try await first.value
            Issue.record("A rejected grant published a library")
        } catch {
            if mode.hasPrefix("cancel") { #expect(error is CancellationError) }
            if mode == "terminal" { #expect(error as? PlexError == .serverAccessRejected) }
            if mode == "malformed" { #expect(error as? MusicError == .invalidResponse) }
            if mode == "outage" { #expect(error as? MusicError == .serverUnavailable) }
        }
        let recovered = try await client.libraries(server: server)
        #expect(recovered.map(\.id) == ["7"])
        let requests = await transport.requests
        #expect(requests.map { $0.url?.path } == script.map { Optional($0.path) })
        #expect(requests.last?.value(forHTTPHeaderField: "X-Plex-Token") == "fixture-current-server")
        #expect(try store.device()?.accountToken == "fixture-account-token")
    }

    @Test(arguments: [401, 498])
    func `Server rejection preserves the account and never starts PIN or forced JWT refresh`(status: Int) async throws {
        let original = fixtureCredentials()
        let store = try MemoryCredentials(original)
        let transport = ScriptedTransport([
            .init("/api/v2/resources", resourcesJSON), .init("/identity", identityJSON),
            .init("/library/sections", "{}", status: status),
            .init("/api/v2/resources", resourcesJSON),
            .init("/library/sections", "{}", status: status)
        ])
        let client = fixtureClient(transport, store: store)
        let server = PlexServer(id: "fixture-server", name: "Fixture server", connections: [])
        await #expect(throws: PlexError.serverAccessRejected) { try await client.libraries(server: server) }
        #expect(try await client.restoredAccountID() == original.accountID)
        #expect(try store.device()?.accountToken == original.accountToken)
        #expect(try store.device()?.privateKey == original.privateKey)
        #expect(try store.device()?.clientID == original.clientID)
        let requests = await transport.requests
        #expect(requests.count == 5)
        #expect(requests[1].value(forHTTPHeaderField: "X-Plex-Token") == nil)
        for index in [2, 4] {
            #expect(requests[index].url?.host == "music.example.test")
            #expect(requests[index].url?.port == 32400)
            #expect(requests[index].value(forHTTPHeaderField: "X-Plex-Token") == "fixture-server-token")
        }
        #expect(requests[3].value(forHTTPHeaderField: "X-Plex-Token") == "fixture-account-token")
    }

    @Test func `Server-specific token rediscovery recovers canonical section access`() async throws {
        let store = try MemoryCredentials(fixtureCredentials())
        let renewedResources = resourcesJSON.replacingOccurrences(of: "fixture-server-token", with: "fixture-renewed-server-token")
        let transport = ScriptedTransport([
            .init("/api/v2/resources", resourcesJSON), .init("/identity", identityJSON),
            .init("/library/sections", "{}", status: 401),
            .init("/api/v2/resources", renewedResources),
            .init("/library/sections", #"{"MediaContainer":{"size":1,"Directory":[{"key":"7","type":"artist","title":"Music"}]}}"#)
        ])
        let client = fixtureClient(transport, store: store)
        let server = PlexServer(id: "fixture-server", name: "Fixture server", connections: [])
        #expect(try await client.libraries(server: server).map(\.id) == ["7"])
        let requests = await transport.requests
        #expect(requests[4].url == requests[2].url)
        #expect(requests[4].value(forHTTPHeaderField: "X-Plex-Token") == "fixture-renewed-server-token")
        #expect(try store.device()?.accountToken == "fixture-account-token")
    }

    @Test func `Account service rejection during server recovery remains an account error`() async throws {
        let store = try MemoryCredentials(fixtureCredentials())
        let transport = ScriptedTransport([
            .init("/api/v2/resources", resourcesJSON), .init("/identity", identityJSON),
            .init("/library/sections", "{}", status: 401),
            .init("/api/v2/resources", "{}", status: 401),
            .init("/api/v2/auth/nonce", #"{"nonce":"fixture-nonce"}"#),
            .init("/api/v2/auth/token", "{}", status: 401)
        ])
        let client = fixtureClient(transport, store: store)
        let server = PlexServer(id: "fixture-server", name: "Fixture server", connections: [])
        await #expect(throws: MusicError.authenticationRequired) { try await client.libraries(server: server) }
        #expect(try await client.restoredAccountID() == "fixture-account")
        #expect(try store.device()?.accountToken == "fixture-account-token")
    }

    @Test func `Hosted PIN authentication verifies identity before saving the account`() async throws {
        let store = try MemoryCredentials(fixtureCredentials(authenticated: false))
        let transport = ScriptedTransport([
            .init("/api/v2/pins", #"{"id":12,"code":"fixture code+","expiresIn":60}"#),
            .init("/api/v2/pins/12", #"{"authToken":null}"#),
            .init("/api/v2/pins/12", #"{"authToken":"fixture-new-account-token"}"#),
            .init("/api/v2/user", #"{"id":77}"#)
        ])
        let client = fixtureClient(transport, store: store)
        let pin = try await client.beginSignIn()
        #expect(pin.expiresAt == fixtureDate.addingTimeInterval(60))
        #expect(pin.browserURL.query == nil)
        let fragment = try #require(URLComponents(url: pin.browserURL, resolvingAgainstBaseURL: false)?.percentEncodedFragment)
        var fragmentComponents = URLComponents()
        fragmentComponents.percentEncodedQuery = String(fragment.dropFirst())
        let fragmentValues = Dictionary(uniqueKeysWithValues: (fragmentComponents.queryItems ?? []).map { ($0.name, $0.value) })
        #expect(fragmentValues["clientID"] == "fixture-client")
        #expect(fragmentValues["code"] == "fixture code+")
        #expect(try await client.pollSignIn(pin) == nil)
        #expect(try store.device()?.accountID == nil)
        #expect(try await client.pollSignIn(pin) == "77")
        #expect(try store.device()?.accountToken == "fixture-new-account-token")
        let requests = await transport.requests
        #expect(requests.count == 4)
        #expect(requests.allSatisfy { $0.url?.scheme == "https" && $0.url?.host == "clients.plex.tv" })
        #expect(requests[0].httpMethod == "POST")
        #expect(requests[0].value(forHTTPHeaderField: "Content-Type") == "application/json")
        let body = try wireObject(String(decoding: #require(requests[0].httpBody), as: UTF8.self))
        #expect(body["strong"] == .bool(true))
        #expect(body["jwk"]?.object?.text("crv") == "Ed25519")
        #expect(requests[1].value(forHTTPHeaderField: "X-Plex-Token") == nil)
        let pollURL = try #require(requests[1].url)
        #expect(URLComponents(url: pollURL, resolvingAgainstBaseURL: false)?.queryItems?.first?.name == "deviceJWT")
        #expect(requests[3].value(forHTTPHeaderField: "X-Plex-Token") == "fixture-new-account-token")
    }

    @Test func `An expired PIN cannot issue another request`() async throws {
        let clock = FixtureClock(fixtureDate)
        let store = try MemoryCredentials(fixtureCredentials(authenticated: false))
        let transport = ScriptedTransport([.init("/api/v2/pins", #"{"id":12,"code":"fixture-code","expiresIn":1}"#)])
        let client = PlexClient(transport: transport, credentialStore: store, now: { clock.now })
        let pin = try await client.beginSignIn()
        clock.advance(by: 1)
        await #expect(throws: PlexError.pinExpired) { try await client.pollSignIn(pin) }
        #expect(await transport.requests.count == 1)
    }

    @Test func `Failed account verification never persists the returned PIN token`() async throws {
        let store = try MemoryCredentials(fixtureCredentials(authenticated: false))
        let transport = ScriptedTransport([
            .init("/api/v2/pins", #"{"id":12,"code":"fixture-code","expiresIn":60}"#),
            .init("/api/v2/pins/12", #"{"authToken":"fixture-unverified-token"}"#),
            .init("/api/v2/user", "{}", status: 401)
        ])
        let client = fixtureClient(transport, store: store)
        let pin = try await client.beginSignIn()
        await #expect(throws: MusicError.authenticationRequired) { try await client.pollSignIn(pin) }
        #expect(try store.device()?.accountID == nil)
        #expect(try store.device()?.accountToken == nil)
    }

    @Test func `Sign out invalidates a delayed resource response and clears saved identity`() async throws {
        let gate = ResponseGate()
        let store = try MemoryCredentials(fixtureCredentials())
        let transport = ScriptedTransport([.init("/api/v2/resources", resourcesJSON, gate: gate)])
        let client = fixtureClient(transport, store: store)
        let operation = Task { try await client.servers() }
        await transport.waitForRequests(1)
        try await client.signOut()
        await gate.open()
        await #expect(throws: CancellationError.self) { try await operation.value }
        #expect(try store.read() == nil)
        #expect(try await client.restoredAccountID() == nil)
    }

    @Test func `Cancelling a pending PIN prevents a delayed token from creating a session`() async throws {
        let gate = ResponseGate()
        let store = try MemoryCredentials(fixtureCredentials(authenticated: false))
        let transport = ScriptedTransport([
            .init("/api/v2/pins", #"{"id":12,"code":"fixture-code","expiresIn":60}"#),
            .init("/api/v2/pins/12", #"{"authToken":"fixture-cancelled-token"}"#, gate: gate)
        ])
        let client = fixtureClient(transport, store: store)
        let pin = try await client.beginSignIn()
        let operation = Task { try await client.pollSignIn(pin) }
        await transport.waitForRequests(2)
        await client.cancelSignIn()
        await gate.open()
        await #expect(throws: CancellationError.self) { try await operation.value }
        #expect(try store.device()?.accountToken == nil)
        #expect(await transport.requests.count == 2)
    }

    @Test func `Expired account tokens use nonce refresh and the auth underscore token response`() async throws {
        var device = fixtureCredentials()
        device.tokenExpiresAt = fixtureDate.addingTimeInterval(-1)
        device.serverTokens = ["old-server": "fixture-old-server-token"]
        let store = try MemoryCredentials(device)
        let transport = ScriptedTransport([
            .init("/api/v2/auth/nonce", #"{"nonce":"fixture-refresh-nonce"}"#),
            .init("/api/v2/auth/token", #"{"auth_token":"fixture-refreshed-token"}"#),
            .init("/api/v2/resources", "[]")
        ])
        let client = fixtureClient(transport, store: store)
        #expect(try await client.servers().isEmpty)
        let requests = await transport.requests
        #expect(requests.allSatisfy { $0.url?.scheme == "https" && $0.url?.host == "clients.plex.tv" })
        let refreshBody = try wireObject(String(decoding: #require(requests[1].httpBody), as: UTF8.self))
        let jwt = try #require(refreshBody.text("jwt"))
        let payload = try wireObject(String(decoding: #require(DeviceJWT.decode(String(jwt.split(separator: ".")[1]))), as: UTF8.self))
        #expect(payload.text("nonce") == "fixture-refresh-nonce")
        #expect(payload.text("scope") == "username")
        #expect(requests[1].httpMethod == "POST")
        #expect(requests[2].value(forHTTPHeaderField: "X-Plex-Token") == "fixture-refreshed-token")
        #expect(try store.device()?.serverTokens.isEmpty == true)
    }

    @Test func `Transient refresh failures retain the existing account`() async throws {
        var device = fixtureCredentials()
        device.tokenExpiresAt = fixtureDate.addingTimeInterval(-1)
        let store = try MemoryCredentials(device)
        let transport = ScriptedTransport([.init("/api/v2/auth/nonce", "{}", status: 503)])
        let client = fixtureClient(transport, store: store)
        await #expect(throws: MusicError.serverUnavailable) { try await client.servers() }
        #expect(try await client.restoredAccountID() == "fixture-account")
        #expect(try store.device()?.accountToken == "fixture-account-token")
    }

    @Test func `Concurrent expired token users share one nonce and token exchange`() async throws {
        let clock = FixtureClock(fixtureDate)
        let gate = ResponseGate()
        var device = fixtureCredentials()
        device.tokenExpiresAt = fixtureDate.addingTimeInterval(-1)
        let store = try MemoryCredentials(device)
        let transport = ScriptedTransport([
            .init("/api/v2/auth/nonce", #"{"nonce":"fixture-refresh-nonce"}"#, gate: gate),
            .init("/api/v2/auth/token", #"{"auth_token":"fixture-refreshed-token"}"#),
            .init("/api/v2/resources", "[]"), .init("/api/v2/resources", "[]")
        ])
        let client = PlexClient(transport: transport, credentialStore: store, now: { clock.now })
        let first = Task { try await client.servers() }
        await transport.waitForRequests(1)
        let second = Task { try await client.servers() }
        // Both expiry comparisons must occur while the first nonce response is suspended.
        await clock.waitForReads(2)
        await gate.open()
        #expect(try await first.value.isEmpty)
        #expect(try await second.value.isEmpty)
        let requests = await transport.requests
        #expect(requests.count == 4)
        #expect(requests.count(where: { $0.url?.path == "/api/v2/auth/nonce" }) == 1)
        #expect(requests.count(where: { $0.url?.path == "/api/v2/auth/token" }) == 1)
        #expect(requests.suffix(2).allSatisfy { $0.value(forHTTPHeaderField: "X-Plex-Token") == "fixture-refreshed-token" })
    }

    @Test(arguments: [
        #"{"MediaContainer":{}}"#,
        #"{"MediaContainer":{"size":1}}"#,
        #"{"MediaContainer":{"Metadata":[null]}}"#
    ])
    func `Missing or malformed track rows never become an empty library`(json: String) async throws {
        let store = try MemoryCredentials(fixtureCredentials())
        let transport = ScriptedTransport([
            .init("/api/v2/resources", resourcesJSON), .init("/identity", identityJSON),
            .init("/library/sections/7/all", json)
        ])
        let client = fixtureClient(transport, store: store)
        let server = PlexServer(id: "fixture-server", name: "Fixture server", connections: [])
        await #expect(throws: MusicError.invalidResponse) {
            try await client.tracks(server: server, library: MusicLibrary(id: "7", title: "Fixture music"))
        }
    }

    @Test(arguments: [
        #"{"MediaContainer":{}}"#,
        #"{"MediaContainer":{"size":1}}"#,
        #"{"MediaContainer":{"Directory":[null]}}"#
    ])
    func `Missing or malformed sections never become an empty server`(json: String) async throws {
        let store = try MemoryCredentials(fixtureCredentials())
        let transport = ScriptedTransport([
            .init("/api/v2/resources", resourcesJSON), .init("/identity", identityJSON),
            .init("/library/sections", json)
        ])
        let client = fixtureClient(transport, store: store)
        let server = PlexServer(id: "fixture-server", name: "Fixture server", connections: [])
        await #expect(throws: MusicError.invalidResponse) { try await client.libraries(server: server) }
    }

    @Test func `Explicit empty track page permits omitted Metadata`() async throws {
        let store = try MemoryCredentials(fixtureCredentials())
        let transport = ScriptedTransport([
            .init("/api/v2/resources", resourcesJSON), .init("/identity", identityJSON),
            .init("/library/sections/7/all", #"{"MediaContainer":{"offset":0,"size":0,"totalSize":0}}"#)
        ])
        let client = fixtureClient(transport, store: store)
        let server = PlexServer(id: "fixture-server", name: "Fixture server", connections: [])
        let page = try await client.tracks(server: server, library: MusicLibrary(id: "7", title: "Fixture music"))
        #expect(page.items.isEmpty)
        #expect(page.total == 0)
        #expect(page.nextOffset == nil)
    }

    @Test func aMixedCataloguePagePreservesOrderAndCanBeEncodedForStorage() async throws {
        let body = #"""
        {"MediaContainer":{"size":2,"totalSize":2,"Metadata":[
            {"ratingKey":"1","Media":[
                {"id":300,"Part":[{"id":11,"key":"/library/parts/11/a%20b.wav","Stream":[{"streamType":2,"samplingRate":48000}]}]},
                {"id":301,"Part":[{"id":12,"key":"/b.wav?x=1"}]},
                {"id":302,"Part":[{"id":13,"key":"/c.wav","Stream":[{"streamType":2,"samplingRate":"NaN"}]},{"id":14,"key":"/d.wav"}]}
            ]},
            {"ratingKey":"2","title":"Multipart","Media":[
                {"id":303,"Part":[{"id":15,"key":"/e.wav"},{"id":16,"key":"relative.wav"}]},
                {"id":304,"Part":[{"id":17,"key":"/f.wav"}]}
            ]}
        ]}}
        """#
        let store = try MemoryCredentials(fixtureCredentials())
        let transport = ScriptedTransport([
            .init("/api/v2/resources", resourcesJSON), .init("/identity", identityJSON),
            .init("/library/sections/7/all", body)
        ])
        let client = fixtureClient(transport, store: store)
        let server = PlexServer(id: "fixture-server", name: "Fixture", connections: [])
        let page = try await client.tracks(server: server, library: MusicLibrary(id: "7", title: "Fixture"))
        #expect(page.items.map(\.id.key) == ["1", "2"])
        #expect(page.total == 2 && page.nextOffset == nil)
        let first = try #require(page.items.first)
        #expect(first.parts.map(\.path) == ["/library/parts/11/a%20b.wav", "/c.wav", "/d.wav"])
        #expect(first.parts.map(\.mediaVersionID) == ["300", "302", "302"])
        #expect(first.parts.map(\.quality.sampleRate) == [48_000, nil, nil])
        #expect(page.items.last?.title == "Multipart" && page.items.last?.parts.isEmpty == true)
        let data = try JSONEncoder().encode(page.items)
        #expect(try JSONDecoder().decode([Track].self, from: data) == page.items)
    }

    @Test func aShortTrackPageWithNoMarkersNeedsAContinuation() async throws {
        let store = try MemoryCredentials(fixtureCredentials())
        let path = "/library/sections/7/all"
        let transport = ScriptedTransport([
            .init("/api/v2/resources", resourcesJSON), .init("/identity", identityJSON),
            .init(path, #"{"MediaContainer":{"size":1,"Metadata":[{"ratingKey":"1","title":"First"}]}}"#),
            .init(path, #"{"MediaContainer":{"librarySectionID":7,"offset":1,"size":1,"Metadata":[{"ratingKey":"2","title":"Second"}]}}"#),
            .init(path, #"{"MediaContainer":{"size":0}}"#)
        ])
        let client = fixtureClient(transport, store: store)
        let server = PlexServer(id: "fixture-server", name: "Fixture", connections: [])
        let library = MusicLibrary(id: "7", title: "Fixture")
        let first = try await client.tracks(server: server, library: library, count: 200)
        let next = try #require(first.nextOffset)
        let second = try await client.tracks(server: server, library: library, start: next, count: 200)
        let end = try #require(second.nextOffset)
        let last = try await client.tracks(server: server, library: library, start: end, count: 200)
        #expect(first.items.map(\.title) + second.items.map(\.title) == ["First", "Second"])
        #expect(last.items.isEmpty && last.nextOffset == nil)
        let starts = await transport.requests.compactMap { $0.value(forHTTPHeaderField: "X-Plex-Container-Start") }
        #expect(starts == ["0", "1", "2"])
    }

    @Test(arguments: [
        #"{"size":0,"totalSize":0,"librarySectionID":"8"}"#,
        #"{"size":0,"machineIdentifier":"other-server"}"#,
        #"{"size":1,"Metadata":[{"ratingKey":"1","machineIdentifier":"other-server"}]}"#,
        #"{"size":1,"Metadata":[{"ratingKey":"1","Media":[{"machineIdentifier":"foreign","Part":[{"id":"p","key":"/p"}]}]}]}"#,
        #"{"size":1,"Metadata":[{"ratingKey":"1","Media":[{"librarySectionID":8,"Part":[{"id":"p","key":"/p"}]}]}]}"#,
        #"{"size":1,"Metadata":[{"ratingKey":"1","Media":[{"Part":[{"id":"p","key":"/p","machineIdentifier":null}]}]}]}"#,
        #"{"size":1,"Metadata":[{"ratingKey":"1","Media":[{"Part":[{"id":"p","key":"/p","librarySectionID":"8"}]}]}]}"#,
        #"{"size":0,"librarySectionID":null}"#,
        #"{"size":1,"librarySectionID":8,"Metadata":[{"ratingKey":"1","librarySectionID":"7"}]}"#,
        #"{"size":1,"librarySectionID":7,"Metadata":[{"ratingKey":"1","librarySectionID":null}]}"#
    ])
    func aWrongOrMalformedSectionCannotReplaceSavedRows(_ body: String) async throws {
        let store = try MemoryCredentials(fixtureCredentials())
        let transport = ScriptedTransport([
            .init("/api/v2/resources", resourcesJSON), .init("/identity", identityJSON),
            .init("/library/sections/7/all", "{\"MediaContainer\":\(body)}")
        ])
        let client = fixtureClient(transport, store: store)
        let server = PlexServer(id: "fixture-server", name: "Fixture", connections: [])
        let library = MusicLibrary(id: "7", title: "Fixture")
        await #expect(throws: PlexError.incompatibleResponse) {
            try await client.tracks(server: server, library: library)
        }
    }

    @Test(arguments: [
        #"{"size":0,"machineIdentifier":"foreign"}"#,
        #"{"size":1,"Directory":[{"key":"7","type":"artist","machineIdentifier":null}]}"#,
        #"{"size":1,"Directory":[{"key":"7","type":"artist","machineIdentifier":"foreign"}]}"#,
        #"{"size":1,"Directory":[{"key":"7","type":"artist","librarySectionID":"8"}]}"#
    ])
    func aDirectoryCannotDeclareAnotherSource(_ body: String) async throws {
        let store = try MemoryCredentials(fixtureCredentials())
        let transport = ScriptedTransport([
            .init("/api/v2/resources", resourcesJSON), .init("/identity", identityJSON),
            .init("/library/sections", "{\"MediaContainer\":\(body)}")
        ])
        let client = fixtureClient(transport, store: store)
        let server = PlexServer(id: "fixture-server", name: "Fixture", connections: [])
        await #expect(throws: PlexError.incompatibleResponse) { try await client.libraries(server: server) }
    }

    @Test func aMatchingCatalogSourceKeepsThePrimaryPartAndSkipsForeignAlternatives() async throws {
        let store = try MemoryCredentials(fixtureCredentials())
        let transport = ScriptedTransport([
            .init("/api/v2/resources", resourcesJSON), .init("/identity", identityJSON),
            .init("/library/sections", #"{"MediaContainer":{"size":1,"machineIdentifier":"fixture-server","Directory":[{"key":"7","type":"artist","machineIdentifier":"fixture-server","librarySectionID":7}]}}"#),
            .init("/library/sections/7/all", #"""
            {"MediaContainer":{"size":1,"totalSize":1,"machineIdentifier":"fixture-server","Metadata":[
              {"ratingKey":"1","librarySectionID":"7","Media":[
                {"id":"1","machineIdentifier":"fixture-server","Part":[{"id":"p","librarySectionID":7,"key":"/p"}]},
                {"id":"2","machineIdentifier":"foreign","Part":[{"id":"s","key":"/s"}]},
                {"id":"3","Part":[{"id":"t","librarySectionID":8,"key":"/t"}]}
              ]}
            ]}}
            """#)
        ])
        let client = fixtureClient(transport, store: store)
        let server = PlexServer(id: "fixture-server", name: "Fixture", connections: [])
        let libraries = try await client.libraries(server: server)
        let library = try #require(libraries.first)
        let page = try await client.tracks(server: server, library: library)
        #expect(page.items.first?.parts.map(\.id) == ["p"])
        #expect(page.nextOffset == nil)
    }

    @Test func aNonemptyTrackContinuationMustProveItsOffset() async throws {
        let store = try MemoryCredentials(fixtureCredentials())
        let transport = ScriptedTransport([
            .init("/api/v2/resources", resourcesJSON), .init("/identity", identityJSON),
            .init("/library/sections/7/all", #"{"MediaContainer":{"size":1,"Metadata":[{"ratingKey":"2"}]}}"#)
        ])
        let client = fixtureClient(transport, store: store)
        let server = PlexServer(id: "fixture-server", name: "Fixture", connections: [])
        let library = MusicLibrary(id: "7", title: "Fixture")
        await #expect(throws: PlexError.paginationChanged) {
            try await client.tracks(server: server, library: library, start: 1)
        }
    }

    @Test func aRepeatedTrackRowInvalidatesThePage() async throws {
        let store = try MemoryCredentials(fixtureCredentials())
        let transport = ScriptedTransport([
            .init("/api/v2/resources", resourcesJSON), .init("/identity", identityJSON),
            .init("/library/sections/7/all", #"{"MediaContainer":{"size":2,"totalSize":2,"Metadata":[{"ratingKey":1},{"ratingKey":1}]}}"#)
        ])
        let client = fixtureClient(transport, store: store)
        let server = PlexServer(id: "fixture-server", name: "Fixture", connections: [])
        await #expect(throws: PlexError.paginationChanged) {
            try await client.tracks(server: server, library: MusicLibrary(id: "7", title: "Fixture"))
        }
    }

    @Test func trackPagesCannotSpanServerReauthorization() async throws {
        let store = try MemoryCredentials(fixtureCredentials())
        let path = "/library/sections/7/all"
        let transport = ScriptedTransport([
            .init("/api/v2/resources", resourcesJSON), .init("/identity", identityJSON),
            .init(path, #"{"MediaContainer":{"offset":0,"size":1,"totalSize":2,"Metadata":[{"ratingKey":"1"}]}}"#),
            .init(path, "{}", status: 401), .init("/api/v2/resources", resourcesJSON),
            .init(path, #"{"MediaContainer":{"offset":1,"size":1,"totalSize":2,"Metadata":[{"ratingKey":"2"}]}}"#),
            .init(path, #"{"MediaContainer":{"offset":0,"size":1,"totalSize":1,"Metadata":[{"ratingKey":"3"}]}}"#)
        ])
        let client = fixtureClient(transport, store: store)
        let server = PlexServer(id: "fixture-server", name: "Fixture", connections: [])
        let library = MusicLibrary(id: "7", title: "Fixture")
        let first = try await client.tracks(server: server, library: library)
        let account = try #require(first.items.first?.id.account)
        var scan = TrackCatalogRefresh(account: account, server: server.id, library: library.id)
        try scan.append(first, at: 0)
        let second = try await client.tracks(server: server, library: library, start: 1)
        #expect(throws: PlexError.paginationChanged) { try scan.append(second, at: 1) }
        #expect(scan.tracks == first.items && scan.nextOffset == 1)
        var retry = TrackCatalogRefresh(account: account, server: server.id, library: library.id)
        #expect(throws: PlexError.paginationChanged) { try retry.append(first, at: 0) }
        try retry.append(try await client.tracks(server: server, library: library), at: 0)
        #expect(retry.tracks.map(\.id.key) == ["3"] && retry.nextOffset == nil)
    }

    @Test func directoryPagesCannotSpanServerReauthorization() async throws {
        let store = try MemoryCredentials(fixtureCredentials())
        let path = "/library/sections"
        let transport = ScriptedTransport([
            .init("/api/v2/resources", resourcesJSON), .init("/identity", identityJSON),
            .init(path, #"{"MediaContainer":{"offset":0,"size":1,"totalSize":2,"Directory":[{"key":"1","type":"artist"}]}}"#),
            .init(path, "{}", status: 401), .init("/api/v2/resources", resourcesJSON),
            .init(path, #"{"MediaContainer":{"offset":1,"size":1,"totalSize":2,"Directory":[{"key":"2","type":"artist"}]}}"#),
            .init(path, #"{"MediaContainer":{"offset":0,"size":1,"totalSize":1,"Directory":[{"key":"3","type":"artist","title":"Updated"}]}}"#)
        ])
        let client = fixtureClient(transport, store: store)
        let server = PlexServer(id: "fixture-server", name: "Fixture", connections: [])
        await #expect(throws: PlexError.paginationChanged) { try await client.libraries(server: server) }
        #expect(try await client.libraries(server: server).map(\.id) == ["3"])
    }

    @Test func `Music sections from every short page survive filtering`() async throws {
        let store = try MemoryCredentials(fixtureCredentials())
        let transport = ScriptedTransport([
            .init("/api/v2/resources", resourcesJSON), .init("/identity", identityJSON),
            .init("/library/sections", #"{"MediaContainer":{"offset":0,"size":2,"totalSize":3,"Directory":[{"key":1,"type":"movie","title":"Films"},{"key":7,"type":"artist","title":"Albums"}]}}"#),
            .init("/library/sections", #"{"MediaContainer":{"offset":2,"size":1,"totalSize":3,"Directory":[{"key":"8","type":"artist","title":"Concerts"}]}}"#)
        ])
        let client = fixtureClient(transport, store: store)
        let server = PlexServer(id: "fixture-server", name: "Fixture server", connections: [])
        let libraries = try await client.libraries(server: server)
        #expect(libraries.map(\.id) == ["7", "8"])
        #expect(libraries.map(\.title) == ["Albums", "Concerts"])
        let requests = await transport.requests
        try #require(requests.count == 4)
        #expect(requests[2].value(forHTTPHeaderField: "X-Plex-Container-Start") == "0")
        #expect(requests[3].value(forHTTPHeaderField: "X-Plex-Container-Start") == "2")
    }

    @Test func `Duplicate tracks remain independent playlist occurrences across short pages`() async throws {
        let store = try MemoryCredentials(fixtureCredentials())
        let transport = ScriptedTransport([
            .init("/api/v2/resources", resourcesJSON),
            .init("/identity", identityJSON),
            .init("/playlists/90/items", #"{"MediaContainer":{"offset":0,"size":1,"totalSize":2,"Metadata":[{"ratingKey":123,"playlistItemID":501,"librarySectionID":7}]}}"#),
            .init("/playlists/90/items", #"{"MediaContainer":{"offset":1,"size":1,"totalSize":2,"Metadata":[{"ratingKey":"123","playlistItemID":"502","librarySectionID":"7"}]}}"#)
        ])
        let client = fixtureClient(transport, store: store)
        let playlist = MusicPlaylist(id: MediaID(account: "fixture-account", server: "fixture-server", library: "7", key: "90"), title: "Fixture playlist")
        let entries = try await client.playlistEntries(playlist: playlist)
        #expect(entries.map(\.id) == ["501", "502"])
        #expect(entries[0].track.id == entries[1].track.id)
        let requests = await transport.requests
        #expect(requests[1].value(forHTTPHeaderField: "X-Plex-Token") == nil)
        #expect(requests[2].value(forHTTPHeaderField: "X-Plex-Token") == "fixture-server-token")
        #expect(requests[2].value(forHTTPHeaderField: "X-Plex-Container-Start") == "0")
        #expect(requests[3].value(forHTTPHeaderField: "X-Plex-Container-Start") == "1")
        #expect(requests.allSatisfy { $0.value(forHTTPHeaderField: "Accept") == "application/json" })
    }

    @Test func `Repeated occurrence IDs indicate an inconsistent playlist snapshot`() async throws {
        let store = try MemoryCredentials(fixtureCredentials())
        let transport = ScriptedTransport([
            .init("/api/v2/resources", resourcesJSON), .init("/identity", identityJSON),
            .init("/playlists/90/items", #"{"MediaContainer":{"offset":0,"size":2,"totalSize":2,"Metadata":[{"ratingKey":123,"playlistItemID":501},{"ratingKey":124,"playlistItemID":501}]}}"#)
        ])
        let client = fixtureClient(transport, store: store)
        let playlist = MusicPlaylist(id: MediaID(account: "fixture-account", server: "fixture-server", library: "7", key: "90"), title: "Fixture playlist")
        await #expect(throws: PlexError.paginationChanged) { try await client.playlistEntries(playlist: playlist) }
    }
}

@Suite("Plex Home authority boundaries")
struct PlexHomeTests {
    @Test func `Cold Home lock gates every library and media entrypoint before transport`() async throws {
        var credentials = homeCredentials()
        credentials.requiresHomeSelection = true
        let store = try MemoryCredentials(credentials)
        let transport = ScriptedTransport([])
        let client = fixtureClient(transport, store: store)
        let server = PlexServer(id: "fixture-server", name: "Fixture", connections: [])
        let library = MusicLibrary(id: "7", title: "Music")
        let id = MediaID(account: "1", server: server.id, library: "7", key: "123")
        let track = Track(id: id, title: "Track", artist: "Artist", album: "Album")
        #expect(try await client.restoredAuthorizationAccountID() == "1")
        #expect(try await client.homeSelectionRequired())
        await #expect(throws: PlexError.homeProfileSelectionRequired) { try await client.restoredAccountID() }
        await #expect(throws: PlexError.homeProfileSelectionRequired) { try await client.servers() }
        await #expect(throws: PlexError.homeProfileSelectionRequired) { try await client.libraries(server: server) }
        await #expect(throws: PlexError.homeProfileSelectionRequired) { try await client.tracks(server: server, library: library) }
        await #expect(throws: PlexError.homeProfileSelectionRequired) { try await client.playlists(server: server, library: library) }
        await #expect(throws: PlexError.homeProfileSelectionRequired) { try await client.playlistEntries(playlist: .init(id: id, title: "Mix")) }
        await #expect(throws: PlexError.homeProfileSelectionRequired) { try await client.mediaRequest(track: track, download: false) }
        await #expect(throws: PlexError.homeProfileSelectionRequired) { try await client.artworkRequest(track: track) }
        #expect(await transport.requests.isEmpty)
    }

    @Test(arguments: [200, 201])
    func `Protected owner selection uses a body PIN and verifies identity without persisting selected secrets`(switchStatus: Int) async throws {
        var credentials = homeCredentials()
        credentials.serverTokens = ["fixture-server": "fixture-bootstrap-server-grant"]
        let store = try MemoryCredentials(credentials)
        let profileResources = resourcesJSON.replacingOccurrences(of: "fixture-server-token", with: "fixture-profile-server-grant")
        let transport = ScriptedTransport([
            .init("/api/home/users", homeDirectoryXML, host: "plex.tv"),
            .init("/api/home/users/1/switch", #"<user id="1" authenticationToken="fixture-profile-token"><subscription active="1"/></user>"#, status: switchStatus, host: "plex.tv"),
            .init("/api/v2/user", #"{"id":1,"username":"Verified owner"}"#, host: "plex.tv"),
            .init("/api/v2/resources", profileResources, host: "clients.plex.tv")
        ])
        let client = fixtureClient(transport, store: store)
        let members = try await client.homeMembers()
        #expect(members.map(\.id) == ["1", "2"])
        #expect(members[0].isProtected && members[0].isAdministrator == true)
        let session = try await client.selectHomeMember(id: "1", pin: "1234")
        #expect(session.authorizationAccountID == "1" && session.profileID == "1")
        #expect(session.isProtected && session.displayName == "Verified owner")
        #expect(try await client.restoredAccountID() == "1")
        #expect(!(try await client.homeSelectionRequired()))
        _ = try await client.servers()
        let requests = await transport.requests
        #expect(requests[0].url?.host == "plex.tv")
        #expect(requests[1].httpMethod == "POST")
        #expect(requests[1].url?.query == nil)
        #expect(requests[1].value(forHTTPHeaderField: "Content-Type") == "application/x-www-form-urlencoded")
        #expect(requests[1].httpBody == Data("pin=1234".utf8))
        #expect(requests[1].value(forHTTPHeaderField: "X-Plex-Token") == "fixture-account-token")
        #expect(requests[2].url?.absoluteString == "https://plex.tv/api/v2/user")
        #expect(requests[2].httpMethod == "GET" && requests[2].httpBody == nil)
        #expect(requests[2].value(forHTTPHeaderField: "Accept") == "application/json")
        #expect(requests[2].value(forHTTPHeaderField: "X-Plex-Client-Identifier") == "fixture-client")
        #expect(requests[2].value(forHTTPHeaderField: "X-Plex-Token") == "fixture-profile-token")
        #expect(requests[3].url?.host == "clients.plex.tv")
        #expect(requests[3].httpMethod == "GET" && requests[3].httpBody == nil)
        #expect(requests[3].value(forHTTPHeaderField: "X-Plex-Token") == "fixture-profile-token")
        let query = URLComponents(url: try #require(requests[3].url), resolvingAgainstBaseURL: false)?.queryItems ?? []
        #expect(Set(query) == Set([URLQueryItem(name: "includeHttps", value: "1"), URLQueryItem(name: "includeRelay", value: "1"), URLQueryItem(name: "includeIPv6", value: "1")]))
        let persisted = try #require(try store.device())
        #expect(persisted.accountID == "1" && persisted.accountToken == credentials.accountToken)
        #expect(persisted.serverTokens == credentials.serverTokens)
        #expect(persisted.requiresHomeSelection == true)
        let bytes = String(decoding: try #require(try store.read()), as: UTF8.self)
        #expect(!bytes.contains("fixture-profile-token") && !bytes.contains("1234"))
        let cold = fixtureClient(ScriptedTransport([]), store: store)
        await #expect(throws: PlexError.homeProfileSelectionRequired) { try await cold.restoredAccountID() }
        #expect(await cold.activeProfileSession() == nil)
    }

    @Test(arguments: [401, 403, 422])
    func `Rejected unlock stays locked without retry or bootstrap fallback`(status: Int) async throws {
        let store = try MemoryCredentials(homeCredentials())
        let transport = ScriptedTransport([
            .init("/api/home/users", homeDirectoryXML),
            .init("/api/home/users/1/switch", "{}", status: status)
        ])
        let client = fixtureClient(transport, store: store)
        _ = try await client.homeMembers()
        await #expect(throws: PlexError.homeUnlockRejected) { try await client.selectHomeMember(id: "1", pin: "1234") }
        #expect(try await client.homeSelectionRequired())
        await #expect(throws: PlexError.homeProfileSelectionRequired) { try await client.servers() }
        #expect(try await client.restoredAuthorizationAccountID() == "1")
        #expect(try store.device()?.accountToken == "fixture-account-token")
        #expect(await transport.requests.count == 2)
        #expect(!PlexError.homeUnlockRejected.localizedDescription.localizedCaseInsensitiveContains("PIN"))
    }

    @Test(arguments: [200, 201], [401, 403, 498, 429, 302, 503])
    func `A successful switch followed by verification failure is distinct from PIN rejection`(switchStatus: Int, verificationStatus: Int) async throws {
        var credentials = homeCredentials()
        credentials.serverTokens = ["fixture-server": "fixture-bootstrap-server-grant"]
        let store = try MemoryCredentials(credentials)
        let transport = ScriptedTransport([
            .init("/api/home/users", homeDirectoryXML, host: "plex.tv"),
            .init("/api/home/users/1/switch", #"<user id="1" authenticationToken="fixture-unverified-token"/>"#, status: switchStatus, host: "plex.tv"),
            .init("/api/v2/user", "{}", status: verificationStatus, host: "plex.tv")
        ])
        let client = fixtureClient(transport, store: store)
        _ = try await client.homeMembers()
        await #expect(throws: PlexError.homeProfileVerificationFailed) { try await client.selectHomeMember(id: "1", pin: "1234") }
        #expect(await client.activeProfileSession() == nil)
        #expect(try await client.homeSelectionRequired())
        await #expect(throws: PlexError.homeProfileSelectionRequired) { try await client.servers() }
        let persisted = try #require(try store.device())
        #expect(persisted.accountID == credentials.accountID && persisted.accountToken == credentials.accountToken)
        #expect(persisted.serverTokens == credentials.serverTokens && persisted.requiresHomeSelection == true)
        #expect(!(String(decoding: try #require(try store.read()), as: UTF8.self)).contains("fixture-unverified-token"))
        #expect(await transport.requests.count == 3)
        #expect(!PlexError.homeProfileVerificationFailed.localizedDescription.localizedCaseInsensitiveContains("PIN"))
    }

    @Test(arguments: [#"{}"#, #"{"username":"Missing identity"}"#, #"{"id":null}"#, "{malformed", "[]", #"{"id":1,"username":""}"#])
    func `Missing or malformed verification cannot publish selected authority`(wire: String) async throws {
        let store = try MemoryCredentials(homeCredentials())
        let transport = ScriptedTransport([
            .init("/api/home/users", homeDirectoryXML),
            .init("/api/home/users/1/switch", #"<user id="1" authenticationToken="fixture-unverified-token"/>"#, status: 201),
            .init("/api/v2/user", wire, host: "plex.tv")
        ])
        let client = fixtureClient(transport, store: store)
        _ = try await client.homeMembers()
        await #expect(throws: PlexError.homeProfileVerificationFailed) { try await client.selectHomeMember(id: "1", pin: "1234") }
        #expect(await client.activeProfileSession() == nil)
        #expect(try await client.homeSelectionRequired())
        #expect(try store.device()?.accountToken == "fixture-account-token")
        #expect(await transport.requests.count == 3)
    }

    @Test(arguments: [
        #"<user id="2" authenticationToken="fixture-unverified-token"/>"#,
        #"<user id="1"/>"#,
        #"<user id="1" authenticationToken=""/>"#,
        #"{"id":1,"authenticationToken":null}"#,
        "{malformed"
    ])
    func `Unusable successful switch responses remain locked before identity requests`(wire: String) async throws {
        let store = try MemoryCredentials(homeCredentials())
        let transport = ScriptedTransport([
            .init("/api/home/users", homeDirectoryXML),
            .init("/api/home/users/1/switch", wire, status: 201)
        ])
        let client = fixtureClient(transport, store: store)
        _ = try await client.homeMembers()
        await #expect(throws: PlexError.homeProfileVerificationFailed) { try await client.selectHomeMember(id: "1", pin: "1234") }
        #expect(await client.activeProfileSession() == nil)
        #expect(try await client.homeSelectionRequired())
        #expect(try store.device()?.accountToken == "fixture-account-token")
        #expect(await transport.requests.count == 2)
    }

    @Test func `Verification transport details never escape or remove bootstrap authorization`() async throws {
        let store = try MemoryCredentials(homeCredentials())
        let transport = ScriptedTransport([
            .init("/api/home/users", homeDirectoryXML),
            .init("/api/home/users/1/switch", #"<user id="1" authenticationToken="fixture-unverified-token"/>"#),
            .init("/api/v2/user", "", host: "plex.tv", failure: FixtureTransportFailure())
        ])
        let client = fixtureClient(transport, store: store)
        _ = try await client.homeMembers()
        await #expect(throws: PlexError.homeProfileVerificationFailed) { try await client.selectHomeMember(id: "1", pin: "1234") }
        #expect(!PlexError.homeProfileVerificationFailed.localizedDescription.contains(FixtureTransportFailure().detail))
        #expect(try await client.homeSelectionRequired())
        #expect(try await client.restoredAuthorizationAccountID() == "1")
        #expect(try store.device()?.accountToken == "fixture-account-token")
        #expect(await transport.requests.count == 3)
    }

    @Test func `Selected profile catalog uses only its verified server grant and account scope`() async throws {
        var credentials = homeCredentials()
        credentials.serverTokens = ["fixture-server": "fixture-bootstrap-server-grant", "bootstrap-only-server": "fixture-bootstrap-only-grant"]
        let store = try MemoryCredentials(credentials)
        let resources = resourcesJSON.replacingOccurrences(of: "fixture-server-token", with: "fixture-profile-server-grant")
        let transport = ScriptedTransport([
            .init("/api/home/users", homeDirectoryXML, host: "plex.tv"),
            .init("/api/home/users/2/switch", #"<user id="2" authenticationToken="fixture-profile-token"/>"#, status: 201, host: "plex.tv"),
            .init("/api/v2/user", #"{"id":2,"username":"Second member"}"#, host: "plex.tv"),
            .init("/api/v2/resources", resources, host: "clients.plex.tv"),
            .init("/identity", identityJSON, host: "music.example.test"),
            .init("/library/sections", #"{"MediaContainer":{"size":1,"Directory":[{"key":"7","type":"artist","title":"Selected music"}]}}"#),
            .init("/library/sections/7/all", #"{"MediaContainer":{"size":1,"Metadata":[{"ratingKey":"123","librarySectionID":"7","title":"Selected track"}]}}"#)
        ])
        let client = fixtureClient(transport, store: store)
        _ = try await client.homeMembers()
        let session = try await client.selectHomeMember(id: "2")
        let server = try #require(try await client.servers().first)
        let library = try #require(try await client.libraries(server: server).first)
        let page = try await client.tracks(server: server, library: library)
        #expect(session.authorizationAccountID == "1" && session.profileID == "2")
        #expect(page.items.first?.id == MediaID(account: "2", server: "fixture-server", library: "7", key: "123"))
        let requests = await transport.requests
        #expect(requests.count == 7)
        #expect(requests[1].httpBody == nil && requests[1].url?.query == nil)
        #expect(requests[0...1].allSatisfy { $0.value(forHTTPHeaderField: "X-Plex-Token") == "fixture-account-token" })
        #expect(requests[2...3].allSatisfy { $0.value(forHTTPHeaderField: "X-Plex-Token") == "fixture-profile-token" })
        #expect(requests[4].value(forHTTPHeaderField: "X-Plex-Token") == nil)
        #expect(requests[4].url?.absoluteString == "https://music.example.test:32400/identity")
        #expect(requests[5...6].allSatisfy { $0.url?.host == "music.example.test" && $0.url?.port == 32400 && $0.value(forHTTPHeaderField: "X-Plex-Token") == "fixture-profile-server-grant" })
        let persisted = try #require(try store.device())
        #expect(persisted.accountID == credentials.accountID && persisted.accountToken == credentials.accountToken)
        #expect(persisted.serverTokens == credentials.serverTokens)
        let saved = String(decoding: try #require(try store.read()), as: UTF8.self)
        #expect(!saved.contains("fixture-profile-token") && !saved.contains("fixture-profile-server-grant"))
    }

    @Test(arguments: [404, 405, 415, 501])
    func `Unsupported Home transport is explicit and never retries the PIN in a query`(status: Int) async throws {
        let store = try MemoryCredentials(homeCredentials())
        let transport = ScriptedTransport([
            .init("/api/home/users", homeDirectoryXML),
            .init("/api/home/users/1/switch", "{}", status: status)
        ])
        let client = fixtureClient(transport, store: store)
        _ = try await client.homeMembers()
        await #expect(throws: PlexError.homeUnlockUnsupported) { try await client.selectHomeMember(id: "1", pin: "1234") }
        #expect(await transport.requests.count == 2)
        #expect(await transport.requests.allSatisfy { $0.url?.query == nil })
    }

    @Test(arguments: [nil, "", "123", "12345", "１２３４", "12a4"] as [String?])
    func `Protected owner cannot bypass exact ASCII PIN input`(pin: String?) async throws {
        let store = try MemoryCredentials(homeCredentials())
        let transport = ScriptedTransport([.init("/api/home/users", homeDirectoryXML)])
        let client = fixtureClient(transport, store: store)
        try await client.requireHomeProfileSelection()
        _ = try await client.homeMembers()
        await #expect(throws: PlexError.homePINRequired) { try await client.selectHomeMember(id: "1", pin: pin) }
        #expect(try await client.homeSelectionRequired())
        #expect(await transport.requests.count == 1)
    }

    @Test func `Selected token for another identity cannot unlock the requested member`() async throws {
        let store = try MemoryCredentials(homeCredentials())
        let transport = ScriptedTransport([
            .init("/api/home/users", homeDirectoryXML),
            .init("/api/home/users/2/switch", #"<user id="2" authenticationToken="fixture-profile-token"/>"#),
            .init("/api/v2/user", #"{"id":1}"#)
        ])
        let client = fixtureClient(transport, store: store)
        _ = try await client.homeMembers()
        await #expect(throws: PlexError.homeProfileIdentityMismatch) { try await client.selectHomeMember(id: "2") }
        #expect(await client.activeProfileSession() == nil)
        #expect(try await client.homeSelectionRequired())
    }

    @Test func `Cancellation discards a delayed profile token and leaves the bootstrap saved`() async throws {
        let gate = ResponseGate()
        let store = try MemoryCredentials(homeCredentials())
        let transport = ScriptedTransport([
            .init("/api/home/users", homeDirectoryXML),
            .init("/api/home/users/1/switch", #"<user id="1" authenticationToken="fixture-late-token"/>"#, gate: gate)
        ])
        let client = fixtureClient(transport, store: store)
        _ = try await client.homeMembers()
        let selection = Task { try await client.selectHomeMember(id: "1", pin: "1234") }
        await transport.waitForRequests(2)
        await client.cancelHomeSelection()
        await gate.open()
        await #expect(throws: CancellationError.self) { try await selection.value }
        #expect(await client.activeProfileSession() == nil)
        #expect(try await client.homeSelectionRequired())
        #expect(try store.device()?.accountToken == "fixture-account-token")
        #expect(await transport.requests.count == 2)
    }

    @Test(arguments: VerificationCompletion.allCases, [false, true])
    fileprivate func `Cancellation discards every delayed verification completion`(completion: VerificationCompletion, cancelTask: Bool) async throws {
        let gate = ResponseGate()
        let store = try MemoryCredentials(homeCredentials())
        let transport = ScriptedTransport([
            .init("/api/home/users", homeDirectoryXML),
            .init("/api/home/users/1/switch", #"<user id="1" authenticationToken="fixture-late-token"/>"#, status: 201),
            .init("/api/v2/user", completion.wire, status: completion.status, gate: gate,
                  host: "plex.tv", failure: completion.failure)
        ])
        let client = fixtureClient(transport, store: store)
        _ = try await client.homeMembers()
        let selection = Task { try await client.selectHomeMember(id: "1", pin: "1234") }
        await transport.waitForRequests(3)
        if cancelTask { selection.cancel() }
        else { await client.cancelHomeSelection() }
        await gate.open()
        await #expect(throws: CancellationError.self) { try await selection.value }
        #expect(await client.activeProfileSession() == nil)
        #expect(try await client.homeSelectionRequired())
        #expect(try store.device()?.accountToken == "fixture-account-token")
        #expect(await transport.requests.count == 3)
    }

    @Test(arguments: [false, true])
    func `Cancellation wins over a delayed switch transport failure`(cancelTask: Bool) async throws {
        let gate = ResponseGate()
        var credentials = homeCredentials()
        credentials.serverTokens = ["fixture-server": "fixture-bootstrap-server-grant"]
        let store = try MemoryCredentials(credentials)
        let transport = ScriptedTransport([
            .init("/api/home/users", homeDirectoryXML, host: "plex.tv"),
            .init("/api/home/users/1/switch", "{}", gate: gate,
                  host: "plex.tv", failure: FixtureTransportFailure())
        ])
        let client = fixtureClient(transport, store: store)
        _ = try await client.homeMembers()
        let selection = Task { try await client.selectHomeMember(id: "1", pin: "1234") }
        await transport.waitForRequests(2)
        if cancelTask { selection.cancel() }
        else { await client.cancelHomeSelection() }
        await gate.open()
        await #expect(throws: CancellationError.self) { try await selection.value }
        #expect(await client.activeProfileSession() == nil)
        #expect(try await client.homeSelectionRequired())
        await #expect(throws: PlexError.homeProfileSelectionRequired) { try await client.servers() }
        #expect(try await client.restoredAuthorizationAccountID() == "1")
        let persisted = try #require(try store.device())
        #expect(persisted.accountToken == credentials.accountToken)
        #expect(persisted.serverTokens == credentials.serverTokens)
        #expect(persisted.requiresHomeSelection == true)
        #expect(await transport.requests.count == 2)
        #expect(await transport.requests.allSatisfy { $0.url?.query == nil })
        let cold = fixtureClient(ScriptedTransport([]), store: store)
        await #expect(throws: PlexError.homeProfileSelectionRequired) { try await cold.restoredAccountID() }
    }

    @Test func `A newer profile and server grant survive an obsolete switch transport failure`() async throws {
        let gate = ResponseGate()
        var credentials = homeCredentials()
        credentials.serverTokens = ["fixture-server": "fixture-bootstrap-server-grant"]
        let store = try MemoryCredentials(credentials)
        let profileResources = resourcesJSON.replacingOccurrences(of: "fixture-server-token", with: "fixture-new-server-grant")
        let transport = ScriptedTransport([
            .init("/api/home/users", homeDirectoryXML, host: "plex.tv"),
            .init("/api/home/users/1/switch", "{}", gate: gate,
                  host: "plex.tv", failure: FixtureTransportFailure()),
            .init("/api/home/users/2/switch", #"<user id="2" authenticationToken="fixture-new-token"/>"#, status: 201, host: "plex.tv"),
            .init("/api/v2/user", #"{"id":2,"username":"Second member"}"#, host: "plex.tv"),
            .init("/api/v2/resources", profileResources, host: "clients.plex.tv"),
            .init("/identity", identityJSON, host: "music.example.test"),
            .init("/library/sections", #"{"MediaContainer":{"size":1,"Directory":[{"key":"7","title":"Music","type":"artist"}]}}"#, host: "music.example.test")
        ])
        let client = fixtureClient(transport, store: store)
        _ = try await client.homeMembers()
        let old = Task { try await client.selectHomeMember(id: "1", pin: "1234") }
        await transport.waitForRequests(2)
        let current = try await client.selectHomeMember(id: "2")
        let server = try #require(try await client.servers().first)
        await gate.open()
        await #expect(throws: CancellationError.self) { try await old.value }
        #expect(await client.activeProfileSession() == current)
        #expect(try await client.restoredAccountID() == "2")
        #expect(!(try await client.homeSelectionRequired()))
        #expect(try await client.libraries(server: server).map(\.id) == ["7"])
        let requests = await transport.requests
        #expect(requests.count == 7)
        #expect(requests[4].value(forHTTPHeaderField: "X-Plex-Token") == "fixture-new-token")
        #expect(requests[5].value(forHTTPHeaderField: "X-Plex-Token") == nil)
        #expect(requests[6].value(forHTTPHeaderField: "X-Plex-Token") == "fixture-new-server-grant")
        let persisted = try #require(try store.device())
        #expect(persisted.accountID == credentials.accountID && persisted.accountToken == credentials.accountToken)
        #expect(persisted.serverTokens == credentials.serverTokens && persisted.requiresHomeSelection == true)
        let bytes = String(decoding: try #require(try store.read()), as: UTF8.self)
        #expect(!bytes.contains("fixture-new-token") && !bytes.contains("fixture-new-server-grant") && !bytes.contains("1234"))
    }

    @Test func `A current switch transport failure retains its error and locked bootstrap authority`() async throws {
        var credentials = homeCredentials()
        credentials.serverTokens = ["fixture-server": "fixture-bootstrap-server-grant"]
        let store = try MemoryCredentials(credentials)
        let transport = ScriptedTransport([
            .init("/api/home/users", homeDirectoryXML, host: "plex.tv"),
            .init("/api/home/users/1/switch", "{}", host: "plex.tv", failure: FixtureTransportFailure())
        ])
        let client = fixtureClient(transport, store: store)
        _ = try await client.homeMembers()
        await #expect(throws: FixtureTransportFailure.self) { try await client.selectHomeMember(id: "1", pin: "1234") }
        #expect(await client.activeProfileSession() == nil)
        #expect(try await client.homeSelectionRequired())
        await #expect(throws: PlexError.homeProfileSelectionRequired) { try await client.servers() }
        let persisted = try #require(try store.device())
        #expect(persisted.accountToken == credentials.accountToken && persisted.serverTokens == credentials.serverTokens)
        #expect(persisted.requiresHomeSelection == true)
        #expect(await transport.requests.count == 2)
    }

    @Test(arguments: VerificationCompletion.allCases)
    fileprivate func `A newer profile remains unlocked when obsolete verification completes`(completion: VerificationCompletion) async throws {
        let gate = ResponseGate()
        let store = try MemoryCredentials(homeCredentials())
        let transport = ScriptedTransport([
            .init("/api/home/users", homeDirectoryXML),
            .init("/api/home/users/1/switch", #"<user id="1" authenticationToken="fixture-old-token"/>"#, status: 201),
            .init("/api/v2/user", completion.wire, status: completion.status, gate: gate,
                  host: "plex.tv", failure: completion.failure),
            .init("/api/home/users/2/switch", #"<user id="2" authenticationToken="fixture-new-token"/>"#, status: 201),
            .init("/api/v2/user", #"{"id":2,"username":"Second member"}"#, host: "plex.tv"),
            .init("/api/v2/resources", "[]", host: "clients.plex.tv")
        ])
        let client = fixtureClient(transport, store: store)
        _ = try await client.homeMembers()
        let old = Task { try await client.selectHomeMember(id: "1", pin: "1234") }
        await transport.waitForRequests(3)
        let current = try await client.selectHomeMember(id: "2")
        await gate.open()
        await #expect(throws: CancellationError.self) { try await old.value }
        #expect(await client.activeProfileSession() == current)
        #expect(try await client.restoredAccountID() == "2")
        #expect(!(try await client.homeSelectionRequired()))
        #expect(try await client.servers().isEmpty)
        #expect(await transport.requests.last?.value(forHTTPHeaderField: "X-Plex-Token") == "fixture-new-token")
        #expect(await transport.requests.count == 6)
        #expect(try store.device()?.accountToken == "fixture-account-token")
    }

    @Test func `A newer profile selection wins over an older late token`() async throws {
        let gate = ResponseGate()
        let store = try MemoryCredentials(homeCredentials())
        let transport = ScriptedTransport([
            .init("/api/home/users", homeDirectoryXML),
            .init("/api/home/users/1/switch", #"<user id="1" authenticationToken="fixture-old-token"/>"#, gate: gate),
            .init("/api/home/users/2/switch", #"<user id="2" authenticationToken="fixture-new-token"/>"#),
            .init("/api/v2/user", #"{"id":2,"username":"Second member"}"#)
        ])
        let client = fixtureClient(transport, store: store)
        _ = try await client.homeMembers()
        let first = Task { try await client.selectHomeMember(id: "1", pin: "1234") }
        await transport.waitForRequests(2)
        let second = try await client.selectHomeMember(id: "2")
        await gate.open()
        await #expect(throws: CancellationError.self) { try await first.value }
        #expect(second.profileID == "2")
        #expect(await client.activeProfileSession()?.profileID == "2")
        #expect(try await client.restoredAccountID() == "2")
    }

    @Test func `Expired effective credentials lock instead of refreshing into bootstrap authority`() async throws {
        let store = try MemoryCredentials(homeCredentials())
        let transport = ScriptedTransport([
            .init("/api/home/users", homeDirectoryXML),
            .init("/api/home/users/2/switch", #"<user id="2" authenticationToken="fixture-profile-token"/>"#),
            .init("/api/v2/user", #"{"id":2}"#),
            .init("/api/v2/resources", "{}", status: 401)
        ])
        let client = fixtureClient(transport, store: store)
        _ = try await client.homeMembers()
        _ = try await client.selectHomeMember(id: "2")
        await #expect(throws: PlexError.homeProfileSelectionRequired) { try await client.servers() }
        #expect(await client.activeProfileSession() == nil)
        #expect(try store.device()?.accountID == "1")
        #expect(try store.device()?.accountToken == "fixture-account-token")
        #expect(await transport.requests.count == 4)
    }

    @Test func `Locking while catalog data is in flight prevents the old profile response from publishing`() async throws {
        let gate = ResponseGate()
        let store = try MemoryCredentials(homeCredentials())
        let transport = ScriptedTransport([
            .init("/api/home/users", homeDirectoryXML),
            .init("/api/home/users/2/switch", #"<user id="2" authenticationToken="fixture-profile-token"/>"#),
            .init("/api/v2/user", #"{"id":2}"#),
            .init("/api/v2/resources", resourcesJSON), .init("/identity", identityJSON),
            .init("/library/sections", #"{"MediaContainer":{"size":0}}"#, gate: gate)
        ])
        let client = fixtureClient(transport, store: store)
        _ = try await client.homeMembers()
        _ = try await client.selectHomeMember(id: "2")
        let catalog = Task { try await client.libraries(server: .init(id: "fixture-server", name: "Fixture", connections: [])) }
        await transport.waitForRequests(6)
        try await client.requireHomeProfileSelection()
        await gate.open()
        await #expect(throws: CancellationError.self) { try await catalog.value }
        #expect(try await client.homeSelectionRequired())
    }

    @Test func `A delayed old profile resources rejection cannot lock the newer profile`() async throws {
        let gate = ResponseGate()
        let store = try MemoryCredentials(homeCredentials())
        let transport = ScriptedTransport([
            .init("/api/home/users", homeDirectoryXML),
            .init("/api/home/users/2/switch", #"<user id="2" authenticationToken="fixture-old-token"/>"#),
            .init("/api/v2/user", #"{"id":2}"#),
            .init("/api/v2/resources", "{}", status: 401, gate: gate),
            .init("/api/home/users/1/switch", #"<user id="1" authenticationToken="fixture-new-token"/>"#),
            .init("/api/v2/user", #"{"id":1}"#)
        ])
        let client = fixtureClient(transport, store: store)
        _ = try await client.homeMembers()
        _ = try await client.selectHomeMember(id: "2")
        let oldResources = Task { try await client.servers() }
        await transport.waitForRequests(4)
        _ = try await client.selectHomeMember(id: "1", pin: "1234")
        await gate.open()
        await #expect(throws: CancellationError.self) { try await oldResources.value }
        #expect(await client.activeProfileSession()?.profileID == "1")
        #expect(!(try await client.homeSelectionRequired()))
        #expect(await transport.requests.count == 6)
    }

    @Test func `A delayed old profile resources success cannot publish grants into the newer profile`() async throws {
        let gate = ResponseGate()
        let store = try MemoryCredentials(homeCredentials())
        let staleResources = resourcesJSON.replacingOccurrences(of: "fixture-server-token", with: "fixture-stale-server-grant")
        let currentResources = resourcesJSON.replacingOccurrences(of: "fixture-server-token", with: "fixture-new-server-grant")
        let transport = ScriptedTransport([
            .init("/api/home/users", homeDirectoryXML),
            .init("/api/home/users/2/switch", #"<user id="2" authenticationToken="fixture-old-token"/>"#),
            .init("/api/v2/user", #"{"id":2}"#, host: "plex.tv"),
            .init("/api/v2/resources", staleResources, gate: gate, host: "clients.plex.tv"),
            .init("/api/home/users/1/switch", #"<user id="1" authenticationToken="fixture-new-token"/>"#),
            .init("/api/v2/user", #"{"id":1}"#, host: "plex.tv"),
            .init("/api/v2/resources", currentResources, host: "clients.plex.tv"),
            .init("/identity", identityJSON),
            .init("/library/sections", #"{"MediaContainer":{"size":0}}"#)
        ])
        let client = fixtureClient(transport, store: store)
        _ = try await client.homeMembers()
        _ = try await client.selectHomeMember(id: "2")
        let oldResources = Task { try await client.servers() }
        await transport.waitForRequests(4)
        _ = try await client.selectHomeMember(id: "1", pin: "1234")
        await gate.open()
        await #expect(throws: CancellationError.self) { try await oldResources.value }
        let server = try #require(try await client.servers().first)
        #expect(try await client.libraries(server: server).isEmpty)
        #expect(await client.activeProfileSession()?.profileID == "1")
        #expect(await transport.requests.count == 9)
        #expect(await transport.requests.last?.value(forHTTPHeaderField: "X-Plex-Token") == "fixture-new-server-grant")
        #expect(try store.device()?.serverTokens.isEmpty == true)
    }

    @Test func `A failed secure lock write leaves this process locked without removing bootstrap credentials`() async throws {
        let store = try MemoryCredentials(homeCredentials(), failWrites: true)
        let transport = ScriptedTransport([])
        let client = fixtureClient(transport, store: store)
        await #expect(throws: PlexError.credentialStorage) { try await client.requireHomeProfileSelection() }
        #expect(try await client.homeSelectionRequired())
        await #expect(throws: PlexError.homeProfileSelectionRequired) { try await client.servers() }
        #expect(try await client.restoredAuthorizationAccountID() == "1")
        #expect(try store.device()?.accountToken == "fixture-account-token")
        #expect(await transport.requests.isEmpty)
    }

    @Test(arguments: [
        #"<MediaContainer size="1"><User id="1" title="Missing protection"/></MediaContainer>"#,
        #"<MediaContainer size="1"/>"#,
        #"<!DOCTYPE x [<!ENTITY leak SYSTEM "file:///etc/passwd">]><MediaContainer size="0"/>"#,
        #"{"users":[{"id":1,"title":"Unknown protection","protected":"unknown"}]}"#
    ])
    func `Malformed or entity-bearing Home data cannot become an unprotected directory`(wire: String) {
        #expect(throws: MusicError.invalidResponse) { try HomeWire.members(Data(wire.utf8)) }
    }
}

private let homeDirectoryXML = #"<MediaContainer size="2"><User id="1" title="Protected owner" protected="1" admin="1" restricted="0"/><User id="2" title="Second member" protected="0" admin="0" restricted="0"/></MediaContainer>"#
private func homeCredentials() -> DeviceCredentials {
    var credentials = fixtureCredentials()
    credentials.accountID = "1"
    return credentials
}

private let fixtureDate = Date(timeIntervalSince1970: 1_700_000_000)
private let resourcesJSON = #"[{"clientIdentifier":"fixture-server","name":"Fixture server","provides":"server","accessToken":"fixture-server-token","connections":[{"uri":"https://music.example.test:32400","local":true,"relay":false}]}]"#
private let identityJSON = #"{"MediaContainer":{"machineIdentifier":"fixture-server","version":"1.43.4"}}"#

private func fixtureCredentials(authenticated: Bool = true) -> DeviceCredentials {
    // Public RFC 8032 test-vector seed, never a user's signing material.
    let bytes: [UInt8] = [0x9d, 0x61, 0xb1, 0x9d, 0xef, 0xfd, 0x5a, 0x60, 0xba, 0x84, 0x4a, 0xf4, 0x92, 0xec, 0x2c, 0xc4,
                         0x44, 0x49, 0xc5, 0x69, 0x7b, 0x32, 0x69, 0x19, 0x70, 0x3b, 0xac, 0x03, 0x1c, 0xae, 0x7f, 0x60]
    return DeviceCredentials(clientID: "fixture-client", keyID: "fixture-key", privateKey: Data(bytes),
        accountID: authenticated ? "fixture-account" : nil,
        accountToken: authenticated ? "fixture-account-token" : nil,
        tokenExpiresAt: authenticated ? fixtureDate.addingTimeInterval(86_400) : nil)
}

private func fixtureClient(_ transport: ScriptedTransport, store: MemoryCredentials) -> PlexClient {
    PlexClient(transport: transport, credentialStore: store, now: { fixtureDate })
}

private func wireObject(_ json: String) throws -> WireObject {
    try #require(PlexWire.decode(Data(json.utf8)).object)
}

private final class MemoryCredentials: CredentialStore {
    private let data: Mutex<Data?>
    private let failWrites: Bool
    init(_ device: DeviceCredentials, failWrites: Bool = false) throws {
        data = Mutex(try JSONEncoder().encode(device)); self.failWrites = failWrites
    }
    func read() throws -> Data? { data.withLock { $0 } }
    func write(_ newData: Data) throws {
        guard !failWrites else { throw PlexError.credentialStorage }
        data.withLock { $0 = newData }
    }
    func remove() throws { data.withLock { $0 = nil } }
    func device() throws -> DeviceCredentials? {
        try read().map { try JSONDecoder().decode(DeviceCredentials.self, from: $0) }
    }
}

private final class FixtureClock: Sendable {
    private struct State {
        var date: Date
        var reads = 0
        var waiters: [(Int, CheckedContinuation<Void, Never>)] = []
    }
    private let value: Mutex<State>
    init(_ date: Date) { value = Mutex(State(date: date)) }
    var now: Date {
        let (date, ready) = value.withLock { state in
            state.reads += 1
            let ready = state.waiters.filter { state.reads >= $0.0 }
            state.waiters.removeAll { state.reads >= $0.0 }
            return (state.date, ready)
        }
        for (_, continuation) in ready { continuation.resume() }
        return date
    }
    func advance(by interval: TimeInterval) { value.withLock { $0.date += interval } }
    func waitForReads(_ count: Int) async {
        await withCheckedContinuation { continuation in
            value.withLock { state in
                if state.reads >= count { continuation.resume() }
                else { state.waiters.append((count, continuation)) }
            }
        }
    }
}

private actor ResponseGate {
    private var isOpen = false
    private var waiters: [CheckedContinuation<Void, Never>] = []
    func wait() async {
        guard !isOpen else { return }
        await withCheckedContinuation { waiters.append($0) }
    }
    func open() {
        isOpen = true
        let pending = waiters
        waiters = []
        for waiter in pending { waiter.resume() }
    }
}

private actor ScriptedTransport: PlexTransport {
    struct Step: Sendable {
        let path: String
        let response: HTTPResult
        let gate: ResponseGate?
        let host: String?
        let failure: FixtureTransportFailure?
        init(_ path: String, _ json: String, status: Int = 200, gate: ResponseGate? = nil,
             host: String? = nil, failure: FixtureTransportFailure? = nil) {
            self.path = path
            response = HTTPResult(data: Data(json.utf8), status: status, headers: [:])
            self.gate = gate
            self.host = host
            self.failure = failure
        }
    }
    private var steps: [Step]
    private var waiters: [(Int, CheckedContinuation<Void, Never>)] = []
    private(set) var requests: [URLRequest] = []
    init(_ steps: [Step]) { self.steps = steps }

    func send(_ request: URLRequest, maximumBytes: Int) async throws -> HTTPResult {
        requests.append(request)
        let ready = waiters.filter { requests.count >= $0.0 }
        waiters.removeAll { requests.count >= $0.0 }
        for (_, continuation) in ready { continuation.resume() }
        let step = try #require(!steps.isEmpty ? steps.removeFirst() : nil, "Unexpected fixture request")
        try #require(request.url?.path == step.path, "Fixture request sequence changed")
        if let host = step.host {
            try #require(request.url?.scheme == "https" && request.url?.host == host,
                         "Fixture request origin changed")
        }
        try #require(step.response.data.count <= maximumBytes)
        if let gate = step.gate { await gate.wait() }
        if let failure = step.failure { throw failure }
        return step.response
    }

    func waitForRequests(_ count: Int) async {
        guard requests.count < count else { return }
        await withCheckedContinuation { waiters.append((count, $0)) }
    }
}

private struct FixtureTransportFailure: Error, Sendable {
    let detail = "Fixture transport diagnostic must stay internal"
}

private enum VerificationCompletion: Sendable, CaseIterable {
    case success, unauthorized, forbidden, expired, malformed, wrongIdentity, missingIdentity, transportFailure

    var status: Int {
        switch self {
        case .unauthorized: 401
        case .forbidden: 403
        case .expired: 498
        default: 200
        }
    }

    var wire: String {
        switch self {
        case .malformed: "{malformed"
        case .wrongIdentity: #"{"id":2}"#
        case .missingIdentity: "{}"
        default: #"{"id":1,"username":"Late member"}"#
        }
    }

    var failure: FixtureTransportFailure? { self == .transportFailure ? FixtureTransportFailure() : nil }
}

private final class InterruptingCredentialFixture: CredentialStore {
    enum Outcome: Sendable, CaseIterable { case cancelled, committedThenFailed, rejected }
    private struct State { var data: Data?; var attempts: Int = 0 }
    private let state: Mutex<State>
    private let outcome: Outcome

    init(previous: DeviceCredentials, outcome: Outcome) throws {
        self.outcome = outcome
        state = Mutex(State(data: try JSONEncoder().encode(previous)))
    }

    func read() throws -> Data? { state.withLock { $0.data } }
    func remove() throws { state.withLock { $0.data = nil } }
    func write(_ data: Data) throws {
        try state.withLock { state in
            state.attempts += 1
            if state.attempts == 1, outcome == .rejected { throw PlexError.credentialStorage }
            state.data = data
            guard state.attempts == 1 else { return }
            if outcome == .committedThenFailed { throw PlexError.credentialStorage }
            // Trigger actual cancellation while the actor is still inside the
            // synchronous store call, without blocking the cooperative pool.
            withUnsafeCurrentTask { $0?.cancel() }
        }
    }
    var attempts: Int { state.withLock { $0.attempts } }
}

extension PlexClientTests {
    @Test(arguments: InterruptingCredentialFixture.Outcome.allCases, [false, true])
    private func cancelledOrAmbiguousSignInPreservesTheExactPreviousAccount(
        fault: InterruptingCredentialFixture.Outcome, previouslyConnected: Bool
    ) async throws {
        let previous = fixtureCredentials(authenticated: previouslyConnected)
        let store = try InterruptingCredentialFixture(previous: previous, outcome: fault)
        let transport = ScriptedTransport([
            .init("/api/v2/pins", #"{"id":73,"code":"synthetic-only","expiresIn":60}"#),
            .init("/api/v2/pins/73", #"{"authToken":"new-synthetic-value"}"#),
            .init("/api/v2/user", #"{"id":"88"}"#)
        ])
        let client = PlexClient(transport: transport, credentialStore: store, now: { fixtureDate })
        let pin = try await client.beginSignIn()
        let task = Task { try await client.pollSignIn(pin) }
        switch fault {
        case .cancelled: await #expect(throws: CancellationError.self) { _ = try await task.value }
        case .committedThenFailed, .rejected:
            await #expect(throws: PlexError.credentialStorage) { _ = try await task.value }
        }
        #expect(store.attempts == (fault == .rejected ? 1 : 2))
        let reopened = PlexClient(transport: transport, credentialStore: store, now: { fixtureDate })
        #expect(try await reopened.restoredAccountID() == previous.accountID)
        #expect(try await client.restoredAccountID() == previous.accountID)
        let restored = try JSONDecoder().decode(DeviceCredentials.self, from: #require(try store.read()))
        #expect(restored.accountToken == previous.accountToken && restored.keyID == previous.keyID)
        await #expect(throws: PlexError.pinExpired) { _ = try await client.pollSignIn(pin) }
        #expect(await transport.requests.count == 3)
    }
}
