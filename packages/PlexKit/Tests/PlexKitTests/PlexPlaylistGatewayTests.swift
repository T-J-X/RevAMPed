import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import RevAMPedDomain
import Synchronization
import Testing
@testable import PlexKit

@Suite("Genuine Plex playlist protocol adapter")
struct PlexPlaylistGatewayTests {
    @Test func `Complete scans preserve repeated recordings and actual section identity`() async throws {
        let rows = [PlaylistFixture.row("11", key: "101", section: "7"),
                    PlaylistFixture.row("12", key: "101", section: "7"),
                    PlaylistFixture.row("13", key: "202", section: "8")]
        let context = try await PlaylistFixture.context(PlaylistFixture.readSteps(rows))
        let snapshot = try #require(try await context.snapshot())
        #expect(snapshot.evidence == .stableComplete)
        #expect(snapshot.entries.map(\.id) == ["11", "12", "13"])
        #expect(snapshot.entries.map { $0.track.id.library } == ["7", "7", "8"])
        #expect(snapshot.entries[0].track.id == snapshot.entries[1].track.id)
        let requests = await context.transport.requests
        #expect(requests.count == 7)
        #expect(requests[0].value(forHTTPHeaderField: "X-Plex-Token") == "fixture-account-grant")
        #expect(requests[1].value(forHTTPHeaderField: "X-Plex-Token") == nil)
        #expect(requests.dropFirst(2).allSatisfy {
            $0.url?.scheme == "https" && $0.url?.host == "playlist.example.test"
                && $0.value(forHTTPHeaderField: "X-Plex-Token") == "fixture-server-grant"
                && $0.value(forHTTPHeaderField: "Accept") == "application/json"
        })
    }

    @Test func `Short pages advance by actual count in both complete scans`() async throws {
        let first = [PlaylistFixture.row("11"), PlaylistFixture.row("12")]
        let last = [PlaylistFixture.row("13", key: "202", section: "8")]
        let metadata = PlaylistFixture.metadata(count: 3)
        let steps: [PlaylistTransport.Step] = [
            .init("/playlists/9", metadata), .init("/playlists/9/items", PlaylistFixture.page(first, total: 3)),
            .init("/playlists/9/items", PlaylistFixture.page(last, start: 2, total: 3)),
            .init("/playlists/9", metadata), .init("/playlists/9/items", PlaylistFixture.page(first, total: 3)),
            .init("/playlists/9/items", PlaylistFixture.page(last, start: 2, total: 3)), .init("/playlists/9", metadata)
        ]
        let context = try await PlaylistFixture.context(steps)
        #expect(try await context.snapshot()?.entries.map(\.id) == ["11", "12", "13"])
        let offsets = await context.transport.requests.filter { $0.url?.path.hasSuffix("/items") == true }
            .map { $0.value(forHTTPHeaderField: "X-Plex-Container-Start") }
        #expect(offsets == ["0", "2", "0", "2"])
    }

    @Test func `Equal count reorder is unstable and cannot admit a subsequent write`() async throws {
        let rows = [PlaylistFixture.row("11"), PlaylistFixture.row("12", key: "202")]
        let context = try await PlaylistFixture.context(PlaylistFixture.readSteps(rows, second: Array(rows.reversed())))
        let read = try await context.gateway.read(PlaylistFixture.scope, lease: context.lease)
        guard case .snapshot(let snapshot) = read else { Issue.record("Expected observed snapshot"); return }
        #expect(snapshot.evidence == .unstable)
        let result = try await context.gateway.send(PlaylistFixture.request(.rename("Other"), fingerprint: String(repeating: "a", count: 64)), lease: context.lease)
        guard case .notSent = result else { Issue.record("Unstable reads must not admit a write"); return }
        #expect(await context.transport.requests.count == 7)
    }

    @Test func `Unclassified playlist404 is not proven deletion or an empty playlist`() async throws {
        let context = try await PlaylistFixture.context([.init("/playlists/9", "{}", status: 404)])
        let read = try await context.gateway.read(PlaylistFixture.scope, lease: context.lease)
        guard case .notVisible = read else { Issue.record("404 must retain missing-versus-inaccessible ambiguity"); return }
        #expect(await context.transport.requests.count == 3)
    }

    @Test(arguments: ["smart", "readOnly", "special"])
    func `Explicit smart read only and special playlists never become writable`(kind: String) async throws {
        let metadata = PlaylistFixture.metadata(count: 0, smart: kind == "smart", readOnly: kind == "readOnly",
                                                special: kind == "special" ? "favorites" : nil)
        let context = try await PlaylistFixture.context([.init("/playlists/9", metadata)])
        let read = try await context.gateway.read(PlaylistFixture.scope, lease: context.lease)
        guard case .unavailable(.readOnly) = read else { Issue.record("Declared capability must refuse editing"); return }
        #expect(await context.transport.requests.count == 3)
    }

    @Test(arguments: ["missingSection", "duplicateOccurrence", "wrongTotal", "emptyEarly", "invalidSmart"])
    func `Malformed or partial responses do not become complete empty snapshots`(kind: String) async throws {
        var metadata = PlaylistFixture.metadata(count: 2)
        var rows = [PlaylistFixture.row("11"), PlaylistFixture.row("12")]
        if kind == "missingSection" { rows[0].removeValue(forKey: "librarySectionID") }
        if kind == "duplicateOccurrence" { rows[1]["playlistItemID"] = "11" }
        if kind == "invalidSmart" { metadata = metadata.replacingOccurrences(of: "\"smart\":false", with: "\"smart\":\"invalid\"") }
        let steps: [PlaylistTransport.Step] = [.init("/playlists/9", metadata)]
            + (kind == "invalidSmart" ? [] : [.init("/playlists/9/items", PlaylistFixture.page(kind == "emptyEarly" ? [] : rows,
                                                              total: kind == "wrongTotal" ? 3 : 2))])
        let context = try await PlaylistFixture.context(steps)
        let read = try await context.gateway.read(PlaylistFixture.scope, lease: context.lease)
        guard case .unavailable(.invalidResponse) = read else { Issue.record("Malformed response must be unavailable"); return }
    }

    @Test func `Create empty uses real POST and response identity without an initial recording`() async throws {
        let context = try await PlaylistFixture.context([.init("/playlists", PlaylistFixture.metadata(count: 0))])
        let request = PlaylistMutationRequest(scope: .init(account: "fixture-person", server: "fixture-server", target: .draft(UUID())),
                                              operationID: UUID(), attemptID: UUID(), command: .create(title: "Fixture"))
        let result = try await context.gateway.send(request, lease: context.lease)
        guard case .responded(let receipt) = result else { Issue.record("Expected actual successful create receipt"); return }
        #expect(receipt.createdPlaylistKey == "9" && receipt.occurrenceMappings.isEmpty && receipt.acknowledgement == nil)
        let requestSent = try #require(await context.transport.requests.last)
        #expect(requestSent.httpMethod == "POST")
        #expect(PlaylistFixture.query(requestSent) == ["type": "audio", "smart": "0", "title": "Fixture"])
    }

    @Test(arguments: ["append", "remove", "front", "after", "rename", "delete"])
    func `Actual command routes preserve occurrence addressing and typed acknowledgements`(kind: String) async throws {
        let rows = [PlaylistFixture.row("11"), PlaylistFixture.row("12")]
        let command: PlaylistMutationRequest.Command
        let path: String
        let method: String
        let response: String
        let status: Int
        switch kind {
        case "append": command = .append(localID: UUID(), track: PlaylistFixture.track); path = "/playlists/9/items"; method = "PUT"; response = PlaylistFixture.metadata(count: 3); status = 200
        case "remove": command = .remove(serverID: "12"); path = "/playlists/9/items/12"; method = "DELETE"; response = PlaylistFixture.metadata(count: 1); status = 200
        case "front": command = .move(serverID: "12", after: nil); path = "/playlists/9/items/12/move"; method = "PUT"; response = PlaylistFixture.metadata(count: 2); status = 200
        case "after": command = .move(serverID: "11", after: "12"); path = "/playlists/9/items/11/move"; method = "PUT"; response = PlaylistFixture.metadata(count: 2); status = 200
        case "rename": command = .rename("Renamed & vivid"); path = "/playlists/9"; method = "PUT"; response = ""; status = 204
        default: command = .delete; path = "/playlists/9"; method = "DELETE"; response = ""; status = 204
        }
        let context = try await PlaylistFixture.context(PlaylistFixture.readSteps(rows) + [.init(path, response, status: status)])
        let baseline = try #require(try await context.snapshot())
        let fingerprint = try baseline.fingerprint()
        let request = PlaylistFixture.request(command, fingerprint: fingerprint)
        let result = try await context.gateway.send(request, lease: context.lease)
        guard case .responded(let receipt) = result else { Issue.record("Expected successful typed response evidence"); return }
        try receipt.validateAcknowledgement(for: request)
        #expect(receipt.createdPlaylistKey == nil && receipt.occurrenceMappings.isEmpty)
        if kind == "append" {
            #expect(receipt.acknowledgement == .append(playlistKey: "9", leafCount: 3, baselineFingerprint: fingerprint))
        } else if kind == "delete" { #expect(receipt.acknowledgement == .delete(playlistKey: "9")) }
        else { #expect(receipt.acknowledgement == nil) }
        let sent = try #require(await context.transport.requests.last)
        #expect(sent.httpMethod == method && sent.url?.path == path)
        let query = PlaylistFixture.query(sent)
        switch kind {
        case "append": #expect(query == ["uri": "server://fixture-server/com.plexapp.plugins.library/library/metadata/101"])
        case "after": #expect(query == ["after": "12"])
        case "rename": #expect(query == ["title.value": "Renamed & vivid", "title.locked": "1"])
        default: #expect(query.isEmpty)
        }
        #expect(await context.transport.requests.count == 8)
    }

    @Test(arguments: [401, 498, 403, 429, 500, 404, 302])
    func `A dispatched error is possibly applied and never automatically replayed`(status: Int) async throws {
        let context = try await PlaylistFixture.context(PlaylistFixture.readSteps(PlaylistFixture.rows)
            + [.init("/playlists/9/items", "{}", status: status)])
        let snapshot = try #require(try await context.snapshot())
        let result = try await context.gateway.send(PlaylistFixture.request(.append(localID: UUID(), track: PlaylistFixture.track),
                                                      fingerprint: try snapshot.fingerprint()), lease: context.lease)
        guard case .possiblyApplied = result else { Issue.record("Dispatch cannot be relabelled not sent"); return }
        #expect(await context.transport.requests.count == 8)
        #expect(try await context.client.restoredAccountID() == "fixture-person")
        #expect(!(try await context.client.homeSelectionRequired()))
    }

    @Test(arguments: ["throw", "malformed", "wrongCount", "wrongKey"])
    func `Lost or invalid successful append responses provide no fabricated mapping`(kind: String) async throws {
        let response = kind == "malformed" ? "{}" : PlaylistFixture.metadata(count: kind == "wrongCount" ? 4 : 3,
                                                                             key: kind == "wrongKey" ? "10" : "9")
        let context = try await PlaylistFixture.context(PlaylistFixture.readSteps(PlaylistFixture.rows)
            + [.init("/playlists/9/items", response, failure: kind == "throw")])
        let snapshot = try #require(try await context.snapshot())
        let result = try await context.gateway.send(PlaylistFixture.request(.append(localID: UUID(), track: PlaylistFixture.track),
                                                      fingerprint: try snapshot.fingerprint()), lease: context.lease)
        guard case .possiblyApplied = result else { Issue.record("Unproved response cannot supply append evidence"); return }
        #expect(await context.transport.requests.count == 8)
    }

    @Test(arguments: ["wrongBaseline", "missingOccurrence", "foreignTrack", "unsafeID", "oversizedRecording"])
    func `Invalid baseline foreign source and absent occurrence refuse before dispatch`(kind: String) async throws {
        let context = try await PlaylistFixture.context(PlaylistFixture.readSteps(PlaylistFixture.rows))
        let snapshot = try #require(try await context.snapshot())
        let command: PlaylistMutationRequest.Command
        switch kind {
        case "missingOccurrence": command = .remove(serverID: "99")
        case "unsafeID": command = .remove(serverID: "12/../9")
        case "foreignTrack": command = .append(localID: UUID(), track: Track(id: .init(account: "other", server: "fixture-server", library: "7", key: "101"), title: "Other", artist: "Other", album: "Other"))
        case "oversizedRecording": command = .append(localID: UUID(), track: Track(id: .init(account: "fixture-person", server: "fixture-server", library: "7", key: String(repeating: "1", count: 513)), title: "Other", artist: "Other", album: "Other"))
        default: command = .rename("Other")
        }
        let result = try await context.gateway.send(PlaylistFixture.request(command, fingerprint: kind == "wrongBaseline"
            ? String(repeating: "a", count: 64) : try snapshot.fingerprint()), lease: context.lease)
        guard case .notSent = result else { Issue.record("Invalid intent must not invoke mutation transport"); return }
        #expect(await context.transport.requests.count == 7)
    }

    @Test func `Caller forged matching scope strings do not authorize a Client lease`() async throws {
        let context = try await PlaylistFixture.context([])
        let forged = PlaylistMutationLease(account: context.lease.account, server: context.lease.server)
        context.gateway.activate(forged)
        let request = PlaylistMutationRequest(scope: .init(account: forged.account, server: forged.server, target: .draft(UUID())),
                                              operationID: UUID(), attemptID: UUID(), command: .create(title: "Fixture"))
        let result = try await context.gateway.send(request, lease: forged)
        guard case .notSent(.authorization) = result else { Issue.record("Only Client-issued leases authorize"); return }
        #expect(await context.transport.requests.count == 2)
    }

    @Test func `A failed later read retires an older cached dispatch baseline`() async throws {
        let context = try await PlaylistFixture.context(PlaylistFixture.readSteps(PlaylistFixture.rows)
            + [.init("/playlists/9", "{}", status: 404)])
        let before = try #require(try await context.snapshot())
        guard case .notVisible = try await context.gateway.read(PlaylistFixture.scope, lease: context.lease) else {
            Issue.record("Expected later visibility failure"); return
        }
        let result = try await context.gateway.send(PlaylistFixture.request(.rename("Other"), fingerprint: try before.fingerprint()),
                                                      lease: context.lease)
        guard case .notSent = result else { Issue.record("Old read cannot authorize after visibility failure"); return }
        #expect(await context.transport.requests.count == 8)
    }

    @Test(arguments: ["notVisible", "invalidResponse"])
    func `An older overlapping read cannot republish after the latest read fails`(failure: String) async throws {
        let held = PlaylistGate()
        var steps = PlaylistFixture.readSteps(PlaylistFixture.rows)
        steps[4] = .init("/playlists/9", PlaylistFixture.metadata(count: 2), gate: held)
        steps.append(.init("/playlists/9", "{}", status: failure == "notVisible" ? 404 : 200))
        let context = try await PlaylistFixture.context(steps)
        let older = Task { try await context.gateway.read(PlaylistFixture.scope, lease: context.lease) }
        await context.transport.waitForRequests(7)
        let latest = try await context.gateway.read(PlaylistFixture.scope, lease: context.lease)
        if failure == "notVisible" {
            guard case .notVisible = latest else { Issue.record("Expected latest visibility failure"); await held.open(); return }
        } else {
            guard case .unavailable(.invalidResponse) = latest else { Issue.record("Expected latest malformed response"); await held.open(); return }
        }
        await held.open()
        await #expect(throws: PlaylistMutationError.sessionChanged) { try await older.value }
        let result = try await context.gateway.send(PlaylistFixture.request(.rename("Other"),
            fingerprint: try PlaylistFixture.expectedBaseline.fingerprint()), lease: context.lease)
        guard case .notSent = result else { Issue.record("Superseded read must not restore dispatch admission"); return }
        #expect(await context.transport.requests.count == 8)
    }

    @Test func `An unrelated playlist read cannot revoke the current scope`() async throws {
        let held = PlaylistGate()
        var steps = PlaylistFixture.readSteps(PlaylistFixture.rows)
        steps[4] = .init("/playlists/9", PlaylistFixture.metadata(count: 2), gate: held)
        steps += [.init("/playlists/10", "{}", status: 404), .init("/playlists/9", "", status: 204)]
        let context = try await PlaylistFixture.context(steps)
        let reading = Task { try await context.gateway.read(PlaylistFixture.scope, lease: context.lease) }
        await context.transport.waitForRequests(7)
        let unrelated = PlaylistMutationScope(account: context.lease.account, server: context.lease.server, target: .playlist("10"))
        guard case .notVisible = try await context.gateway.read(unrelated, lease: context.lease) else {
            Issue.record("Expected unrelated visibility failure"); await held.open(); return
        }
        await held.open()
        guard case .snapshot(let snapshot) = try await reading.value else {
            Issue.record("Unrelated scope must preserve the admitted read"); return
        }
        #expect(snapshot == PlaylistFixture.expectedBaseline)
        let result = try await context.gateway.send(PlaylistFixture.request(.rename("Other"),
            fingerprint: try snapshot.fingerprint()), lease: context.lease)
        guard case .responded = result else { Issue.record("Unrelated scope must preserve valid dispatch admission"); return }
        #expect(await context.transport.requests.count == 9)
    }

    @Test func `A consumed baseline is rechecked after suspended Client authorization`() async throws {
        let held = PlaylistGate()
        let clock = PlaylistClock(PlaylistFixture.date)
        let context = try await PlaylistFixture.context(PlaylistFixture.readSteps(PlaylistFixture.rows)
            + [.init("/api/v2/auth/nonce", #"{"nonce":"fixture-nonce"}"#, gate: held),
               .init("/api/v2/auth/token", #"{"auth_token":"fixture-renewed-account-grant"}"#)], clock: clock,
            fallback: ["/api/v2/resources": .init("/api/v2/resources", PlaylistFixture.resources, method: "GET"),
                       "/playlists/9": .init("/playlists/9", "{}", status: 404, method: "GET")])
        let before = try #require(try await context.snapshot())
        clock.advance(by: 86_400)
        let send = Task { try await context.gateway.send(PlaylistFixture.request(.rename("Other"),
            fingerprint: try before.fingerprint()), lease: context.lease) }
        await context.transport.waitForRequests(8)
        let clockReads = clock.readCount
        let newer = Task { try await context.gateway.read(PlaylistFixture.scope, lease: context.lease) }
        // This observes the newer request's genuine Client expiry check, after read ownership began.
        await clock.waitForReads(clockReads + 1)
        await held.open()
        let result = try await send.value
        guard case .notSent = result else { Issue.record("Latest read must retire a captured pre-dispatch baseline"); return }
        guard case .notVisible = try await newer.value else { Issue.record("Expected later visibility failure"); return }
        let requests = await context.transport.requests
        let playlistWrites = requests.filter { $0.url?.path.hasPrefix("/playlists") == true && $0.httpMethod != "GET" }
        #expect(playlistWrites.isEmpty)
        #expect(requests.filter { $0.url?.path == "/api/v2/auth/token" }.count == 1)
    }

    @Test func `A newer failed read preserves actual acknowledged evidence after dispatch`() async throws {
        let held = PlaylistGate()
        let context = try await PlaylistFixture.context(PlaylistFixture.readSteps(PlaylistFixture.rows)
            + [.init("/playlists/9/items", PlaylistFixture.metadata(count: 3), gate: held),
               .init("/playlists/9", "{}", status: 404)])
        let before = try #require(try await context.snapshot())
        let fingerprint = try before.fingerprint()
        let send = Task { try await context.gateway.send(PlaylistFixture.request(.append(localID: UUID(), track: PlaylistFixture.track),
            fingerprint: fingerprint), lease: context.lease) }
        await context.transport.waitForRequests(8)
        guard case .notVisible = try await context.gateway.read(PlaylistFixture.scope, lease: context.lease) else {
            Issue.record("Expected newer visibility failure"); await held.open(); return
        }
        await held.open()
        guard case .responded(let receipt) = try await send.value else {
            Issue.record("A dispatched successful response retains its safe acknowledgement"); return
        }
        #expect(receipt.acknowledgement == .append(playlistKey: "9", leafCount: 3, baselineFingerprint: fingerprint))
        #expect(receipt.occurrenceMappings.isEmpty)
        #expect(await context.transport.requests.count == 9)
    }

    @Test(arguments: PlaylistFixture.bodyMarkerCases)
    fileprivate func `Present malformed body markers never become absent pagination`(testCase: PlaylistFixture.BodyMarkerCase) async throws {
        let invalid = PlaylistFixture.markedPage(PlaylistFixture.rows, fields: [testCase.field: testCase.value])
        let context = try await PlaylistFixture.context(PlaylistFixture.failedPageSteps(invalid, second: testCase.second))
        guard case .unavailable(.invalidResponse) = try await context.gateway.read(PlaylistFixture.scope, lease: context.lease) else {
            Issue.record("Malformed declared body marker must refuse a complete snapshot"); return
        }
        let result = try await context.gateway.send(PlaylistFixture.request(.rename("Other"),
            fingerprint: try PlaylistFixture.expectedBaseline.fingerprint()), lease: context.lease)
        guard case .notSent = result else { Issue.record("Malformed markers must not authorize a write"); return }
        #expect(await context.transport.requests.count == (testCase.second ? 6 : 4))
    }

    @Test(arguments: PlaylistFixture.headerMarkerCases)
    fileprivate func `Present malformed response headers never become absent pagination`(testCase: PlaylistFixture.HeaderMarkerCase) async throws {
        let body = PlaylistFixture.markedPage(PlaylistFixture.rows)
        let context = try await PlaylistFixture.context(PlaylistFixture.failedPageSteps(body,
            headers: [testCase.field: testCase.value], second: testCase.second))
        guard case .unavailable(.invalidResponse) = try await context.gateway.read(PlaylistFixture.scope, lease: context.lease) else {
            Issue.record("Malformed declared header marker must refuse a complete snapshot"); return
        }
        let result = try await context.gateway.send(PlaylistFixture.request(.rename("Other"),
            fingerprint: try PlaylistFixture.expectedBaseline.fingerprint()), lease: context.lease)
        guard case .notSent = result else { Issue.record("Malformed response headers must not authorize a write"); return }
        #expect(await context.transport.requests.count == (testCase.second ? 6 : 4))
    }

    @Test(arguments: [false, true])
    func `Contradictory body and header declarations fail in either complete scan`(second: Bool) async throws {
        let declarations: [[String: String]] = [
            ["x-plex-container-start": "1"], ["x-plex-container-total-size": "3"],
            ["x-plex-container-start": "0", "X-Plex-Container-Start": "1"]
        ]
        for headers in declarations {
            let context = try await PlaylistFixture.context(PlaylistFixture.failedPageSteps(PlaylistFixture.page(PlaylistFixture.rows),
                headers: headers, second: second))
            guard case .unavailable(.invalidResponse) = try await context.gateway.read(PlaylistFixture.scope, lease: context.lease) else {
                Issue.record("Contradictory marker declarations must not select one arbitrarily"); return
            }
            #expect(await context.transport.requests.count == (second ? 6 : 4))
        }
    }

    @Test(arguments: ["absent", "numericStrings", "headerOnly"])
    func `Valid unpaginated bodies integer strings and header paging remain usable`(kind: String) async throws {
        let body: String
        let headers: [String: String]
        switch kind {
        case "numericStrings":
            body = PlaylistFixture.markedPage(PlaylistFixture.rows, fields: ["offset": .string("0"), "totalSize": .string("2"), "size": .string("2")])
            headers = [:]
        case "headerOnly":
            body = PlaylistFixture.markedPage(PlaylistFixture.rows)
            headers = ["X-Plex-Container-Start": "0", "X-Plex-Container-Total-Size": "2"]
        default: body = PlaylistFixture.markedPage(PlaylistFixture.rows); headers = [:]
        }
        let metadata = PlaylistFixture.metadata(count: 2)
        let context = try await PlaylistFixture.context([.init("/playlists/9", metadata), .init("/playlists/9/items", body, headers: headers),
            .init("/playlists/9", metadata), .init("/playlists/9/items", body, headers: headers), .init("/playlists/9", metadata)])
        let snapshot = try #require(try await context.snapshot())
        #expect(snapshot == PlaylistFixture.expectedBaseline)
        #expect(await context.transport.requests.count == 7)
    }

    @Test func `A new Client lease retires the old same-person lease`() async throws {
        let context = try await PlaylistFixture.context([])
        _ = try await context.client.makePlaylistMutationLease(serverID: "fixture-server")
        let request = PlaylistMutationRequest(scope: .init(account: context.lease.account, server: context.lease.server, target: .draft(UUID())),
                                              operationID: UUID(), attemptID: UUID(), command: .create(title: "Fixture"))
        let result = try await context.gateway.send(request, lease: context.lease)
        guard case .notSent(.authorization) = result else { Issue.record("Retired Client lease must not dispatch"); return }
        #expect(await context.transport.requests.count == 2)
    }

    @Test(arguments: ["retire", "ABA", "cancel"])
    func `Retirement cancellation and same-lease ABA after dispatch retain uncertainty`(kind: String) async throws {
        let gate = PlaylistGate()
        let context = try await PlaylistFixture.context(PlaylistFixture.readSteps(PlaylistFixture.rows)
            + [.init("/playlists/9/items", PlaylistFixture.metadata(count: 3), gate: gate)])
        let snapshot = try #require(try await context.snapshot())
        let request = PlaylistFixture.request(.append(localID: UUID(), track: PlaylistFixture.track), fingerprint: try snapshot.fingerprint())
        let task = Task { try await context.gateway.send(request, lease: context.lease) }
        await context.transport.waitForRequests(8)
        if kind == "cancel" { task.cancel() }
        else { context.gateway.activate(nil) }
        if kind == "ABA" { context.gateway.activate(context.lease) }
        await gate.open()
        let result = try await task.value
        guard case .possiblyApplied = result else { Issue.record("An obsolete in-flight write cannot acknowledge"); return }
        #expect(await context.transport.requests.count == 8)
    }

    @Test func `Cancellation before dispatch is not sent and has no playlist HTTP`() async throws {
        let context = try await PlaylistFixture.context([])
        let request = PlaylistMutationRequest(scope: .init(account: context.lease.account, server: context.lease.server, target: .draft(UUID())),
                                              operationID: UUID(), attemptID: UUID(), command: .create(title: "Fixture"))
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await context.gateway.send(request, lease: context.lease)
        }
        guard case .notSent(.authorization) = try await task.value else { Issue.record("Cancelled admission must be refused"); return }
        #expect(await context.transport.requests.count == 2)
    }

    @Test func `Read grant refresh is bounded and preserves the linked person`() async throws {
        let context = try await PlaylistFixture.context([.init("/playlists/9", "{}", status: 401),
            .init("/api/v2/resources", PlaylistFixture.resources)] + PlaylistFixture.readSteps(PlaylistFixture.rows))
        #expect(try await context.snapshot()?.entries.count == 2)
        #expect(await context.transport.requests.count == 9)
        #expect(try await context.client.restoredAccountID() == "fixture-person")
        #expect(!(try await context.client.homeSelectionRequired()))
    }

    @Test func `Canonical Home locking retires an existing playlist lease without deleting bootstrap`() async throws {
        let context = try await PlaylistFixture.context([])
        try await context.client.requireHomeProfileSelection()
        let request = PlaylistMutationRequest(scope: .init(account: context.lease.account, server: context.lease.server, target: .draft(UUID())),
                                              operationID: UUID(), attemptID: UUID(), command: .create(title: "Fixture"))
        guard case .notSent(.authorization) = try await context.gateway.send(request, lease: context.lease) else {
            Issue.record("A canonical Home lock must retire mutation authority"); return
        }
        #expect(try await context.client.homeSelectionRequired())
        #expect(try await context.client.restoredAuthorizationAccountID() == "fixture-person")
        #expect(await context.transport.requests.count == 2)
    }
}

private enum PlaylistFixture {
    static let date = Date(timeIntervalSince1970: 1_700_000_000)
    static let scope = PlaylistMutationScope(account: "fixture-person", server: "fixture-server", target: .playlist("9"))
    static let track = Track(id: MediaID(account: "fixture-person", server: "fixture-server", library: "7", key: "101"),
                             title: "Fixture track", artist: "Fixture artist", album: "Fixture album")
    static var rows: [[String: String]] { [row("11"), row("12")] }
    static var expectedBaseline: PlaylistServerSnapshot {
        .init(scope: scope, title: "Fixture", entries: [.init(id: "11", track: track), .init(id: "12", track: track)], evidence: .stableComplete)
    }
    static let resources = #"[{"clientIdentifier":"fixture-server","name":"Fixture server","provides":"server","accessToken":"fixture-server-grant","connections":[{"uri":"https://playlist.example.test:32400","local":true,"relay":false}]}]"#
    static let identity = #"{"MediaContainer":{"machineIdentifier":"fixture-server","version":"fixture-only"}}"#

    struct Context: Sendable {
        let client: PlexClient
        let gateway: PlexPlaylistGateway
        let transport: PlaylistTransport
        let lease: PlaylistMutationLease
        func snapshot() async throws -> PlaylistServerSnapshot? {
            guard case .snapshot(let snapshot) = try await gateway.read(PlaylistFixture.scope, lease: lease) else { return nil }
            return snapshot
        }
    }
    static func context(_ steps: [PlaylistTransport.Step], clock: PlaylistClock? = nil,
                        fallback: [String: PlaylistTransport.Step] = [:]) async throws -> Context {
        let credentials = DeviceCredentials(clientID: "fixture-client", keyID: "fixture-key", privateKey: Data(repeating: 1, count: 32),
                                             accountID: "fixture-person", accountToken: "fixture-account-grant",
                                             tokenExpiresAt: date.addingTimeInterval(86_400))
        let transport = PlaylistTransport([.init("/api/v2/resources", resources), .init("/identity", identity)] + steps, fallback: fallback)
        let client = PlexClient(transport: transport, credentialStore: try PlaylistCredentials(credentials), now: { clock?.now ?? date })
        let lease = try await client.makePlaylistMutationLease(serverID: "fixture-server")
        let gateway = PlexPlaylistGateway(client: client); gateway.activate(lease)
        return Context(client: client, gateway: gateway, transport: transport, lease: lease)
    }
    static func request(_ command: PlaylistMutationRequest.Command, fingerprint: String? = nil) -> PlaylistMutationRequest {
        .init(scope: scope, operationID: UUID(), attemptID: UUID(), command: command, preDispatchFingerprint: fingerprint)
    }
    static func row(_ occurrence: String, key: String = "101", section: String = "7") -> [String: String] {
        ["type": "track", "playlistItemID": occurrence, "ratingKey": key, "librarySectionID": section,
         "title": "Fixture track", "grandparentTitle": "Fixture artist", "parentTitle": "Fixture album"]
    }
    static func metadata(count: Int, key: String = "9", smart: Bool = false, readOnly: Bool = false, special: String? = nil) -> String {
        var row: [String: JSONValue] = ["type": .string("playlist"), "ratingKey": .string(key), "title": .string("Fixture"),
                                       "playlistType": .string("audio"), "smart": .bool(smart), "readOnly": .bool(readOnly),
                                       "leafCount": .integer(Int64(count)), "updatedAt": .integer(1_700_000_000)]
        if let special { row["specialPlaylistType"] = .string(special) }
        return encoded(.object(["MediaContainer": .object(["size": .integer(1), "Metadata": .array([.object(row)])])]))
    }
    static func page(_ rows: [[String: String]], start: Int = 0, total: Int? = nil) -> String {
        encoded(.object(["MediaContainer": .object(["size": .integer(Int64(rows.count)), "offset": .integer(Int64(start)),
            "totalSize": .integer(Int64(total ?? rows.count)), "Metadata": .array(rows.map { .object($0.mapValues(JSONValue.string)) })])]))
    }
    static func markedPage(_ rows: [[String: String]], fields: [String: JSONValue] = [:]) -> String {
        var body = fields
        body["Metadata"] = .array(rows.map { .object($0.mapValues(JSONValue.string)) })
        return encoded(.object(["MediaContainer": .object(body)]))
    }
    static func failedPageSteps(_ page: String, headers: [String: String] = [:], second: Bool) -> [PlaylistTransport.Step] {
        var steps = readSteps(rows)
        steps[second ? 3 : 1] = .init("/playlists/9/items", page, headers: headers)
        return steps
    }
    struct BodyMarkerCase: Sendable, CustomStringConvertible {
        let field: String
        let name: String
        let value: JSONValue
        let second: Bool
        var description: String { "\(field)/\(name)/\(second ? "second" : "first")" }
    }
    static var bodyMarkerCases: [BodyMarkerCase] {
        let values: [(String, JSONValue)] = [("invalid", .string("invalid")), ("empty", .string("")),
            ("fractionalString", .string("1.5")), ("fractional", .decimal(0.5)), ("bool", .bool(false)),
            ("null", .null), ("object", .object(["n": .integer(2)])), ("array", .array([.integer(2)])),
            ("negative", .integer(-1)), ("negativeString", .string("-1")),
            ("overflow", .string("9223372036854775808")), ("maxInt", .integer(Int64.max))]
        return ["offset", "totalSize", "size"].flatMap { field in values.flatMap { name, value in
            [false, true].map { BodyMarkerCase(field: field, name: name, value: value, second: $0) }
        } }
    }
    struct HeaderMarkerCase: Sendable, CustomStringConvertible {
        let field: String
        let value: String
        let second: Bool
        var description: String { "\(field)/\(value.isEmpty ? "empty" : value)/\(second ? "second" : "first")" }
    }
    static var headerMarkerCases: [HeaderMarkerCase] {
        ["x-plex-container-start", "x-plex-container-total-size", "x-plex-container-size"].flatMap { field in
            ["invalid", "", "1.5", "null", "true", "-1", "9223372036854775808", " 0", "0x2"].flatMap { value in
                [false, true].map { HeaderMarkerCase(field: field, value: value, second: $0) }
            }
        }
    }
    static func readSteps(_ rows: [[String: String]], second: [[String: String]]? = nil) -> [PlaylistTransport.Step] {
        let metadata = metadata(count: rows.count)
        return [.init("/playlists/9", metadata), .init("/playlists/9/items", page(rows)),
                .init("/playlists/9", metadata), .init("/playlists/9/items", page(second ?? rows)), .init("/playlists/9", metadata)]
    }
    static func query(_ request: URLRequest) -> [String: String] {
        let items = request.url.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false)?.queryItems } ?? []
        return Dictionary(uniqueKeysWithValues: items.map { ($0.name, $0.value ?? "") })
    }
    private static func encoded(_ value: JSONValue) -> String {
        // All values are deterministic, bounded fixture scalars; encode errors are not expected.
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        do { return String(decoding: try encoder.encode(value), as: UTF8.self) }
        catch { Issue.record("Fixture JSON encoding failed"); return "" }
    }
}

private final class PlaylistCredentials: CredentialStore {
    private let data: Mutex<Data?>
    init(_ value: DeviceCredentials) throws { data = Mutex(try JSONEncoder().encode(value)) }
    func read() throws -> Data? { data.withLock { $0 } }
    func write(_ value: Data) throws { data.withLock { $0 = value } }
    func remove() throws { data.withLock { $0 = nil } }
}

private actor PlaylistGate {
    private var opened = false
    private var waiters: [CheckedContinuation<Void, Never>] = []
    func wait() async { if !opened { await withCheckedContinuation { waiters.append($0) } } }
    func open() { opened = true; let ready = waiters; waiters.removeAll(); ready.forEach { $0.resume() } }
}

private actor PlaylistTransport: PlexTransport {
    struct Failure: Error {}
    struct Step: Sendable {
        let path: String
        let result: HTTPResult
        let gate: PlaylistGate?
        let failure: Bool
        let method: String?
        init(_ path: String, _ body: String, status: Int = 200, headers: [String: String] = [:],
             gate: PlaylistGate? = nil, failure: Bool = false, method: String? = nil) {
            self.path = path; self.gate = gate; self.failure = failure; self.method = method
            result = HTTPResult(data: Data(body.utf8), status: status, headers: headers)
        }
    }
    private var steps: [Step]
    private let fallback: [String: Step]
    private(set) var requests: [URLRequest] = []
    private var waiters: [(Int, CheckedContinuation<Void, Never>)] = []
    init(_ steps: [Step], fallback: [String: Step] = [:]) { self.steps = steps; self.fallback = fallback }
    func send(_ request: URLRequest, maximumBytes: Int) async throws -> HTTPResult {
        requests.append(request)
        let ready = waiters.filter { requests.count >= $0.0 }; waiters.removeAll { requests.count >= $0.0 }
        ready.forEach { $0.1.resume() }
        let step = try #require(!steps.isEmpty ? steps.removeFirst() : request.url.flatMap { fallback[$0.path] }, "Unexpected scripted request")
        try #require(request.url?.path == step.path, "Scripted endpoint sequence changed")
        if let method = step.method { try #require(request.httpMethod == method, "Unexpected scripted method") }
        try #require(step.result.data.count <= maximumBytes)
        if let gate = step.gate { await gate.wait() }
        if step.failure { throw Failure() }
        return step.result
    }
    func waitForRequests(_ count: Int) async {
        if requests.count < count { await withCheckedContinuation { waiters.append((count, $0)) } }
    }
}

private final class PlaylistClock: Sendable {
    private struct State {
        var date: Date
        var reads = 0
        var waiters: [(Int, CheckedContinuation<Void, Never>)] = []
    }
    private let state: Mutex<State>
    init(_ date: Date) { state = Mutex(State(date: date)) }
    var now: Date {
        let (date, ready) = state.withLock { current in
            current.reads += 1
            let ready = current.waiters.filter { current.reads >= $0.0 }
            current.waiters.removeAll { current.reads >= $0.0 }
            return (current.date, ready)
        }
        ready.forEach { $0.1.resume() }
        return date
    }
    var readCount: Int { state.withLock { $0.reads } }
    func advance(by duration: TimeInterval) { state.withLock { $0.date += duration } }
    func waitForReads(_ count: Int) async {
        await withCheckedContinuation { continuation in
            state.withLock { current in
                if current.reads >= count { continuation.resume() }
                else { current.waiters.append((count, continuation)) }
            }
        }
    }
}
