import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import RevAMPedDomain
import Synchronization
import Testing
@testable import PlexKit

@Suite("Fresh Plex media section admission", .serialized)
struct MediaRequestSectionAdmissionTests {
    @Test func unverifiedOfflineEligibilityRejectsBothDownloadRoutesBeforeIOAndAllowsPlayback() async throws {
        let context = try await MediaAdmissionFixture.context(syntheticOriginals: false)
        let saved = try context.credentials.read()
        #expect(!context.client.canRequestOfflineOriginals)
        await #expect(throws: PlexError.downloadEligibilityUnverified) {
            _ = try await context.client.mediaRequest(track: context.track, download: true)
        }
        await #expect(throws: PlexError.downloadEligibilityUnverified) {
            _ = try await context.client.receiverMediaAuthorization(track: context.track, purpose: .downloadOriginal)
        }
        #expect(await context.transport.paths == MediaAdmissionFixture.setupPaths)
        #expect(try context.credentials.read() == saved)
        let request = try await context.client.mediaRequest(track: context.track, download: false)
        #expect(request.url.query == nil)
        #expect(await context.transport.paths == MediaAdmissionFixture.setupPaths +
            [MediaAdmissionFixture.metadataPath, MediaAdmissionFixture.decisionPath])
    }

    @Test(arguments: SectionObservation.accepted, [false, true])
    private func matchingFreshSectionsCreateOnlyTheIntendedRequest(observation: SectionObservation, download: Bool) async throws {
        let context = try await MediaAdmissionFixture.context(observation: observation)
        let saved = try context.credentials.read()
        let response = try await context.client.mediaRequest(track: context.track, download: download)
        #expect(response.url.scheme == "https" && response.url.host == "media.example.test" && response.url.port == 32400)
        #expect(response.url.path == "/library/parts/11/file.flac")
        let query = URLComponents(url: response.url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        #expect(query == (download ? [URLQueryItem(name: "download", value: "1")] : []))
        #expect(response.headers["Accept"] == "*/*")
        #expect(response.headers["X-Plex-Session-Identifier"]?.isEmpty == false)
        #expect(response.headers["X-Plex-Token"] == MediaAdmissionFixture.serverGrant)
        let paths = await context.transport.paths
        #expect(paths == MediaAdmissionFixture.setupPaths + [MediaAdmissionFixture.metadataPath] + (download ? [] : [MediaAdmissionFixture.decisionPath]))
        #expect(try context.credentials.read() == saved)
        #expect(try await context.client.restoredAccountID() == "fixture-account")
    }

    @Test(arguments: SectionObservation.rejected, [false, true])
    private func missingChangedConflictingOrMalformedSectionRefusesAuthorization(observation: SectionObservation, download: Bool) async throws {
        let context = try await MediaAdmissionFixture.context(observation: observation)
        let saved = try context.credentials.read()
        await #expect(throws: PlexError.incompatibleResponse) {
            _ = try await context.client.mediaRequest(track: context.track, download: download)
        }
        #expect(await context.transport.paths == MediaAdmissionFixture.setupPaths + [MediaAdmissionFixture.metadataPath])
        #expect(try context.credentials.read() == saved)
        #expect(try await context.client.restoredAccountID() == "fixture-account")
    }

    @Test(arguments: FreshSelection.allCases, [false, true])
    private func freshSelectionMustAgreeBeforePlaybackOrDownload(selection: FreshSelection, download: Bool) async throws {
        let context = try await MediaAdmissionFixture.context(metadataWire: selection.wire())
        let saved = try context.credentials.read()
        var paths = MediaAdmissionFixture.setupPaths + [MediaAdmissionFixture.metadataPath]
        if selection == .matching {
            let result = try await context.client.mediaRequest(track: context.track, download: download)
            #expect(result.url.path == "/library/parts/11/file.flac")
            #expect(result.url.query == (download ? "download=1" : nil))
            if !download { paths.append(MediaAdmissionFixture.decisionPath) }
        } else {
            await #expect(throws: PlexError.incompatibleResponse) {
                _ = try await context.client.mediaRequest(track: context.track, download: download)
            }
        }
        #expect(await context.transport.paths == paths)
        #expect(try context.credentials.read() == saved)
    }

    @Test(arguments: MediaNumber.allCases, [false, true])
    private func roundedSelectionFactsCannotApproveARequest(field: MediaNumber, inDecision: Bool) async throws {
        let context = try await MediaAdmissionFixture.context(
            decision: inDecision ? field.wire(decision: true) : MediaAdmissionFixture.decision,
            metadataWire: inDecision ? nil : field.wire(decision: false))
        var paths = MediaAdmissionFixture.setupPaths + [MediaAdmissionFixture.metadataPath]
        if inDecision {
            await #expect(throws: MusicError.unsupportedMedia) {
                _ = try await context.client.mediaRequest(track: context.track, download: false)
            }
            paths.append(MediaAdmissionFixture.decisionPath)
        } else {
            await #expect(throws: PlexError.incompatibleResponse) {
                _ = try await context.client.mediaRequest(track: context.track, download: false)
            }
        }
        #expect(await context.transport.paths == paths)
    }

    @Test(arguments: VersionTrial.allCases, [false, true])
    private func knownVersionAndPartPathAreBoundToFreshLookup(trial: VersionTrial, download: Bool) async throws {
        let known = #""id":300,"#
        let path = trial == .pathConflict || trial == .sparsePathConflict
            ? "/library/parts/12/file.flac" : "/library/parts/11/file.flac"
        func row(_ version: String) -> String {
            #"{"ratingKey":123,"librarySectionID":"7","Media":[{\#(version)"Part":[{"id":11,"key":"\#(path)","size":64}]}]}"#
        }
        let catalog = row(trial == .legacy || trial == .newlyNamed ? "" : known)
        let decoded = try #require(PlexWire.decode(Data(catalog.utf8)).object)
        var track = try PlexWire.track(decoded, account: "fixture-account", server: "fixture-server", library: "7")
        if trial == .sparsePathConflict { track.parts = [] }
        let fresh: String = switch trial {
        case .legacy, .lost: ""
        case .changed, .changedAndConfirmed: #""id":301,"#
        case .null: #""id":null,"#
        case .boolean: #""id":true,"#
        case .empty: #""id":"","#
        case .padded: #""id":" 300","#
        case .zero: #""id":0,"#
        case .negative: #""id":-1,"#
        case .notNumeric: #""id":"abc","#
        default: #""id":"300","#
        }
        let metadata = #"{"MediaContainer":{"size":1,"Metadata":[\#(row(fresh))]}}"#
        let decision = trial == .changedAndConfirmed || trial == .newlyNamed
            ? MediaAdmissionFixture.decision.replacingOccurrences(of: #""Part":["#, with: fresh + #""Part":["#)
            : MediaAdmissionFixture.decision
        let context = try await MediaAdmissionFixture.context(decision: decision, metadataWire: metadata)
        let selected = track
        var paths = MediaAdmissionFixture.setupPaths + [MediaAdmissionFixture.metadataPath]
        if trial == .matching || trial == .legacy || trial == .newlyNamed {
            let result = try await context.client.mediaRequest(track: selected, download: download)
            #expect(result.url.path == path)
            if !download { paths.append(MediaAdmissionFixture.decisionPath) }
        } else {
            await #expect(throws: PlexError.incompatibleResponse) {
                _ = try await context.client.mediaRequest(track: selected, download: download)
            }
        }
        #expect(await context.transport.paths == paths)
    }

    @Test(arguments: MediaDefect.allCases, [false, true])
    private func existingRecordingPartAndOriginGatesRemainRequired(defect: MediaDefect, download: Bool) async throws {
        let context = try await MediaAdmissionFixture.context(defect: defect)
        let saved = try context.credentials.read()
        if let expected = defect.error as? MusicError {
            await #expect(throws: expected) { _ = try await context.client.mediaRequest(track: context.track, download: download) }
        } else {
            let expected = try #require(defect.error as? PlexError)
            await #expect(throws: expected) { _ = try await context.client.mediaRequest(track: context.track, download: download) }
        }
        #expect(await context.transport.paths == MediaAdmissionFixture.setupPaths + [MediaAdmissionFixture.metadataPath])
        #expect(try context.credentials.read() == saved)
    }

    @Test(arguments: [false, true])
    private func explicitDirectPlayAllowsTheUnchangedPart(stringCodes: Bool) async throws {
        let code = stringCodes ? #""1000""# : "1000"
        let decision = MediaAdmissionFixture.decision.replacingOccurrences(
            of: #""generalDecisionCode":1000"#,
            with: #""generalDecisionCode":\#(code),"directPlayDecisionCode":\#(code)"#)
        let context = try await MediaAdmissionFixture.context(decision: decision)
        let request = try await context.client.mediaRequest(track: context.track, download: false)
        #expect(request.url.path == "/library/parts/11/file.flac")
        #expect(request.url.query == nil)
        #expect(await context.transport.paths == MediaAdmissionFixture.setupPaths +
            [MediaAdmissionFixture.metadataPath, MediaAdmissionFixture.decisionPath])
    }

    @Test(arguments: ["1e3", "1000.0", "1000.00000000000001", #""01000""#, #""1000 ""#], [false, true])
    private func decisionCodesMustBeIntegersOrExactStrings(spelling: String, direct: Bool) async throws {
        let decision = MediaAdmissionFixture.decision.replacingOccurrences(
            of: #""generalDecisionCode":1000"#,
            with: direct ? #""generalDecisionCode":1000,"directPlayDecisionCode":\#(spelling)"#
                         : #""generalDecisionCode":\#(spelling)"#)
        let context = try await MediaAdmissionFixture.context(decision: decision)
        await #expect(throws: MusicError.unsupportedMedia) {
            _ = try await context.client.mediaRequest(track: context.track, download: false)
        }
        #expect(await context.transport.paths == MediaAdmissionFixture.setupPaths +
            [MediaAdmissionFixture.metadataPath, MediaAdmissionFixture.decisionPath])
    }

    @Test func directPlayAcceptsMatchingOptionalEvidenceAndAnExplicitVersion() async throws {
        let decision = #"""
        {"MediaContainer":{"generalDecisionCode":1000,"directPlayDecisionCode":"1000","size":1,
        "mediaIndex":0,"partIndex":"0","machineIdentifier":"fixture-server","librarySectionID":"7",
        "Metadata":[{"type":"track","key":"/library/metadata/123","ratingKey":"123","decision":"directplay",
        "Media":[{"id":"300","size":64,"decision":"directplay",
        "Part":[{"id":11,"key":"/library/parts/11/file.flac","size":"64","decision":"directplay"}]}]}]}}
        """#
        let context = try await MediaAdmissionFixture.context(decision: decision)
        let request = try await context.client.mediaRequest(track: context.track, download: false)
        #expect(request.url.path == "/library/parts/11/file.flac")
        #expect(await context.transport.paths == MediaAdmissionFixture.setupPaths +
            [MediaAdmissionFixture.metadataPath, MediaAdmissionFixture.decisionPath])
    }

    @Test func aDecisionCannotInventAVersionMissingFromFreshMetadata() async throws {
        let decision = MediaAdmissionFixture.decision.replacingOccurrences(
            of: #""Part":["#, with: #""id":"300","Part":["#)
        let context = try await MediaAdmissionFixture.context(decision: decision, secondMedia: true)
        await #expect(throws: MusicError.unsupportedMedia) {
            _ = try await context.client.mediaRequest(track: context.track, download: false)
        }
        #expect(await context.transport.paths == MediaAdmissionFixture.setupPaths +
            [MediaAdmissionFixture.metadataPath, MediaAdmissionFixture.decisionPath])
    }

    @Test(arguments: DecisionDefect.allCases)
    private func streamStillRequiresAffirmativeMatchingDirectPlay(defect: DecisionDefect) async throws {
        let context = try await MediaAdmissionFixture.context(decision: defect.wire)
        let saved = try context.credentials.read()
        await #expect(throws: MusicError.unsupportedMedia) {
            _ = try await context.client.mediaRequest(track: context.track, download: false)
        }
        #expect(await context.transport.paths == MediaAdmissionFixture.setupPaths + [MediaAdmissionFixture.metadataPath, MediaAdmissionFixture.decisionPath])
        #expect(try context.credentials.read() == saved)
    }

    @Test(arguments: [false, true])
    private func callerAccountMismatchMakesNoMetadataRequest(download: Bool) async throws {
        let context = try await MediaAdmissionFixture.context()
        var track = context.track
        track = Track(id: .init(account: "other-account", server: track.id.server, library: track.id.library, key: track.id.key),
                      title: track.title, artist: track.artist, album: track.album, parts: track.parts)
        let saved = try context.credentials.read()
        await #expect(throws: MusicError.authenticationRequired) { _ = try await context.client.mediaRequest(track: track, download: download) }
        #expect(await context.transport.paths == MediaAdmissionFixture.setupPaths)
        #expect(try context.credentials.read() == saved)
    }

    @Test(arguments: [false, true])
    private func selectedHomePersonCannotAuthorizeBootstrapTrack(download: Bool) async throws {
        let context = try await MediaAdmissionFixture.context(home: true)
        let track = Track(id: .init(account: "1", server: context.track.id.server, library: "7", key: "123"),
                          title: "Fixture", artist: "Fixture", album: "Fixture", parts: context.track.parts)
        let paths = await context.transport.paths
        let saved = try context.credentials.read()
        await #expect(throws: MusicError.authenticationRequired) { _ = try await context.client.mediaRequest(track: track, download: download) }
        #expect(await context.transport.paths == paths)
        #expect(await context.client.activeProfileSession()?.profileID == "2")
        #expect(try await context.client.restoredAuthorizationAccountID() == "1")
        #expect(try context.credentials.read() == saved)
    }

    @Test func cancelledPlaybackCanStillObserveAConfirmedHomeLockWithoutAnotherRequest() async throws {
        let context = try await MediaAdmissionFixture.context(home: true)
        let client = context.client, track = context.track
        let before = await context.transport.paths
        try await client.requireHomeProfileSelection()
        // The transport work was retired, but UI recovery still needs the
        // selected person's lock. Exercise the real client on a cancelled task.
        let observed = Task { () -> Bool in
            withUnsafeCurrentTask { $0?.cancel() }
            guard Task.isCancelled else { return false }
            do {
                _ = try await client.mediaRequest(track: track, download: false)
                return false
            } catch PlexError.homeProfileSelectionRequired {
                return (try? await client.homeSelectionRequired()) == true
            } catch {
                return false
            }
        }
        #expect(await observed.value)
        #expect(await client.activeProfileSession() == nil)
        #expect(await context.transport.paths == before)
    }

    @Test(arguments: HeldMediaObservation.all)
    private func heldMetadataCannotEscapeCancellationOrProfileEpoch(observation: HeldMediaObservation) async throws {
        let retirement = observation.retirement
        let malformed = observation.malformed
        let download = observation.download
        let hold = MediaAdmissionHold()
        let context = try await MediaAdmissionFixture.context(
            observation: malformed ? .init(name: "stale-conflicting", item: .string("8"), container: .string("7")) : .accepted[0],
            metadataHold: hold, home: retirement == .homeABA
        )
        let saved = try context.credentials.read()
        let outcome = MediaAdmissionOutcome()
        let task = Task {
            do { outcome.complete(.success(try await context.client.mediaRequest(track: context.track, download: download))) }
            catch { outcome.complete(.failure(error)) }
        }
        do {
            try await mediaAdmissionWait { hold.hasEntered }
            switch retirement {
            case .taskCancellation: task.cancel()
            case .signOut: try await context.client.signOut()
            case .homeLock: try await context.client.requireHomeProfileSelection()
            case .homeABA:
                _ = try await context.client.selectHomeMember(id: "3")
                _ = try await context.client.selectHomeMember(id: "2")
            }
            hold.open()
            try await mediaAdmissionWait { outcome.hasCompleted }
            await task.value
            let result = try #require(outcome.result)
            guard case .failure(let error) = result else { Issue.record("Retired metadata returned an authorization"); return }
            #expect(error is CancellationError)
            let paths = await context.transport.paths
            #expect(paths.filter { $0 == MediaAdmissionFixture.metadataPath }.count == 1)
            #expect(!paths.contains(MediaAdmissionFixture.decisionPath))
            switch retirement {
            case .taskCancellation: #expect(try context.credentials.read() == saved)
            case .signOut: #expect(try context.credentials.read() == nil)
            case .homeLock:
                #expect(try await context.client.homeSelectionRequired())
                #expect(try await context.client.restoredAuthorizationAccountID() == "fixture-account")
            case .homeABA:
                #expect(await context.client.activeProfileSession()?.profileID == "2")
                #expect(try await context.client.restoredAuthorizationAccountID() == "1")
                let before = try #require(saved)
                let after = try #require(try context.credentials.read())
                #expect(try PlexWire.decode(before) == PlexWire.decode(after))
            }
        } catch {
            task.cancel(); hold.open()
            do { try await mediaAdmissionWait { outcome.hasCompleted }; await task.value }
            catch { Issue.record("Held metadata task did not drain within the fixture deadline") }
            throw error
        }
    }

    @Test(arguments: [false, true])
    private func heldPositiveDecisionCannotReturnAfterRetirement(cancelTask: Bool) async throws {
        let hold = MediaAdmissionHold()
        let context = try await MediaAdmissionFixture.context(decisionHold: hold)
        let outcome = MediaAdmissionOutcome()
        let task = Task {
            do { outcome.complete(.success(try await context.client.mediaRequest(track: context.track, download: false))) }
            catch { outcome.complete(.failure(error)) }
        }
        do {
            try await mediaAdmissionWait { hold.hasEntered }
            if cancelTask { task.cancel() } else { try await context.client.requireHomeProfileSelection() }
            hold.open()
            try await mediaAdmissionWait { outcome.hasCompleted }
            await task.value
            let result = try #require(outcome.result)
            guard case .failure(let error) = result else { Issue.record("Retired decision returned an authorization"); return }
            #expect(error is CancellationError)
            #expect(await context.transport.paths == MediaAdmissionFixture.setupPaths + [MediaAdmissionFixture.metadataPath, MediaAdmissionFixture.decisionPath])
        } catch {
            task.cancel(); hold.open()
            do { try await mediaAdmissionWait { outcome.hasCompleted }; await task.value }
            catch { Issue.record("Held decision task did not drain within the fixture deadline") }
            throw error
        }
    }

    @Test(arguments: [false, true])
    private func firstMediaSelectionIsPreserved(download: Bool) async throws {
        let context = try await MediaAdmissionFixture.context(secondMedia: true)
        let request = try await context.client.mediaRequest(track: context.track, download: download)
        #expect(request.url.path == "/library/parts/11/file.flac")
        #expect(await context.transport.paths == MediaAdmissionFixture.setupPaths + [MediaAdmissionFixture.metadataPath] + (download ? [] : [MediaAdmissionFixture.decisionPath]))
    }

    @Test(arguments: ["7.0", "7e0"], [false, true])
    private func integralNumericSpellingsUseTheActualWireDecoder(spelling: String, download: Bool) async throws {
        let metadata = "{\"MediaContainer\":{\"size\":1,\"librarySectionID\":\(spelling),\"Metadata\":[{\"ratingKey\":\"123\",\"Media\":[{\"Part\":[{\"id\":\"11\",\"key\":\"/library/parts/11/file.flac\"}]}]}]}}"
        let context = try await MediaAdmissionFixture.context(metadataWire: metadata)
        let request = try await context.client.mediaRequest(track: context.track, download: download)
        #expect(request.url.path == "/library/parts/11/file.flac")
        #expect(await context.transport.paths == MediaAdmissionFixture.setupPaths + [MediaAdmissionFixture.metadataPath] + (download ? [] : [MediaAdmissionFixture.decisionPath]))
    }
}

private struct SectionObservation: Sendable, CustomStringConvertible {
    let name: String
    let item: JSONValue?
    let container: JSONValue?
    var description: String { name }
    static let accepted: [Self] = [
        .init(name: "item-integer", item: .integer(7), container: nil),
        .init(name: "item-string", item: .string("7"), container: nil),
        .init(name: "container-integer-hoisted", item: nil, container: .integer(7)),
        .init(name: "container-string-hoisted", item: nil, container: .string("7")),
        .init(name: "both-integer", item: .integer(7), container: .integer(7)),
        .init(name: "both-string", item: .string("7"), container: .string("7")),
        .init(name: "mixed-item-integer", item: .integer(7), container: .string("7")),
        .init(name: "mixed-container-integer", item: .string("7"), container: .integer(7))
    ]
    static let rejected: [Self] = [
        .init(name: "both-absent", item: nil, container: nil),
        .init(name: "item-changed", item: .integer(8), container: nil),
        .init(name: "container-changed", item: nil, container: .string("8")),
        .init(name: "item-matches-container-conflicts", item: .string("7"), container: .integer(8)),
        .init(name: "container-matches-item-conflicts", item: .integer(8), container: .string("7")),
        .init(name: "both-changed", item: .string("8"), container: .integer(8)),
        .init(name: "no-arithmetic-alias", item: .string("007"), container: .integer(7))
    ] + malformed.flatMap { name, value in [
        Self(name: "item-" + name, item: value, container: .string("7")),
        Self(name: "container-" + name, item: .string("7"), container: value)
    ] }
    private static let malformed: [(String, JSONValue)] = [
        ("null", .null), ("boolean", .bool(true)), ("fraction", .decimal(7.5)),
        ("object", .object([:])), ("array", .array([.integer(7)])), ("empty", .string("")),
        ("blank", .string(" ")), ("padded", .string(" 7 ")), ("newline", .string("7\n")),
        ("control", .string("7\u{7f}")), ("oversized", .string(String(repeating: "7", count: 513))),
        ("oversized-whitespace", .string(String(repeating: " ", count: 20_000)))
    ]
}

private enum MediaNumber: String, CaseIterable, Sendable {
    case count, recording, part, media, zeroDecimal, zeroExponent, byteCount
    func wire(decision: Bool) -> String {
        let code = decision ? #""generalDecisionCode":1000,"# : ""
        return """
        {"MediaContainer":{\(code)"size":\(self == .count ? "1.0000000000000000001" : "1"),
        "mediaIndex":\(self == .zeroExponent ? "0e0" : "0"),"partIndex":\(self == .zeroDecimal ? "0.0" : "0"),
        "Metadata":[{"ratingKey":\(self == .recording ? "123.0" : "123"),"librarySectionID":7,
        "Media":[{"id":\(self == .media ? "3e2" : "300"),
        "Part":[{"id":\(self == .part ? "11.0" : "11"),"decision":"directplay","key":"/library/parts/11/file.flac",
        "size":\(self == .byteCount ? "64.0000000000000001" : "64")}]}]}]}}
        """
    }
}

private enum VersionTrial: String, CaseIterable, Sendable {
    case matching, legacy, newlyNamed, lost, changed, changedAndConfirmed, null, boolean, empty, padded
    case zero, negative, notNumeric, pathConflict, sparsePathConflict
}

private enum FreshSelection: String, CaseIterable, Sendable {
    case matching, server, rowServer, count, versionBytes, rowBytes, mediaIndex, partIndex, versionSection, partRecording
    case nullIndex, invalidRowBytes, otherMediaServer, missingSizeWithContradictoryRow, otherPartSection
    case containerTranscode, partTranscode
    func wire() throws -> String {
        var part: WireObject = ["id": .string("11"), "key": .string("/library/parts/11/file.flac"),
                                 "size": .integer(64), "ratingKey": .integer(self == .partRecording ? 124 : 123)]
        if self == .partTranscode { part["decision"] = .string("transcode") }
        if self == .otherPartSection { part["librarySectionID"] = .integer(8) }
        if self == .missingSizeWithContradictoryRow { part.removeValue(forKey: "size") }
        var version: WireObject = ["id": .integer(300), "Part": .array([.object(part)]),
                                   "librarySectionID": .integer(self == .versionSection ? 8 : 7)]
        if self != .missingSizeWithContradictoryRow { version["size"] = .integer(self == .versionBytes ? 65 : 64) }
        if self == .otherMediaServer { version["machineIdentifier"] = .string("fixture-other") }
        // Track and disc numbers are unrelated to mediaIndex and partIndex.
        let row: WireObject = ["ratingKey": .string("123"), "librarySectionID": .string("7"),
                               "index": .integer(12), "parentIndex": .integer(3),
                               "machineIdentifier": .string(self == .rowServer ? "fixture-other" : "fixture-server"),
                               "size": self == .invalidRowBytes ? .bool(true) :
                                 .string(self == .rowBytes || self == .missingSizeWithContradictoryRow ? "65" : "64"),
                               "Media": .array([.object(version), .object(["id": .integer(301)])])]
        let container: WireObject = ["size": .integer(self == .count ? 2 : 1),
                                     "decision": .string(self == .containerTranscode ? "transcode" : "directplay"),
                                     "machineIdentifier": .string(self == .server ? "fixture-other" : "fixture-server"),
                                     "mediaIndex": self == .nullIndex ? .null : .integer(self == .mediaIndex ? 1 : 0),
                                     "partIndex": .string(self == .partIndex ? "1" : "0"),
                                     "Metadata": .array([.object(row)])]
        return try String(decoding: JSONEncoder().encode(JSONValue.object(["MediaContainer": .object(container)])), as: UTF8.self)
    }
}

private enum MediaDefect: String, CaseIterable, Sendable {
    case ratingKey, missingMedia, multipleParts, missingPartID, changedPartID, changedPartPath, foreignOrigin, partQuery, wrongPartRoot
    case fileMissing, fileDenied, changedSize, malformedSize, malformedFirstMedia, malformedExtraPart, otherType, otherKey
    var error: any Error {
        switch self {
        case .ratingKey, .missingMedia, .multipleParts, .missingPartID, .fileMissing, .fileDenied,
             .malformedFirstMedia, .malformedExtraPart, .otherType, .otherKey: MusicError.unsupportedMedia
        case .changedPartID, .changedPartPath, .changedSize, .malformedSize: PlexError.incompatibleResponse
        case .foreignOrigin, .partQuery, .wrongPartRoot: MusicError.unsafeURL
        }
    }
}

private enum DecisionDefect: String, CaseIterable, Sendable {
    case missingCode, refused, transcode, otherPart, missingPart
    case conversionOnly, unknownSuccess, malformedGeneral, directRefused, directNull, directMalformed, directFraction
    case changedStamp, changedSize, malformedSize, duplicatePart, otherRecording, otherSection
    case missingFile, notAccessible, rowDenied, malformedAccess, versionDenied
    case duplicateMedia, conflictingVersion, conflictingRow, malformedVersion, differentMediaIndex, differentPartIndex
    case otherType, otherKey, changedVersionSize, conflictingCount, changedVersion, nullVersion
    case changedPartSection, changedMediaRecording, mismatchedServer
    var wire: String {
        var container: WireObject = ["generalDecisionCode": .integer(self == .refused ? 2000 : 1000)]
        if self == .missingCode { container.removeValue(forKey: "generalDecisionCode") }
        // The part still says directplay. Require a consistent decision.
        if self == .conversionOnly { container["generalDecisionCode"] = .integer(1001) }
        if self == .unknownSuccess { container["generalDecisionCode"] = .integer(1999) }
        if self == .malformedGeneral { container["generalDecisionCode"] = .string("1e3") }
        if self == .directRefused { container["directPlayDecisionCode"] = .integer(3000) }
        if self == .directNull { container["directPlayDecisionCode"] = .null }
        if self == .directMalformed { container["directPlayDecisionCode"] = .bool(true) }
        if self == .directFraction { container["directPlayDecisionCode"] = .decimal(1000.5) }
        if self == .differentMediaIndex { container["mediaIndex"] = .integer(2) }
        if self == .differentPartIndex { container["partIndex"] = .string("1") }
        if self == .conflictingCount { container["size"] = .integer(2) }
        if self == .mismatchedServer { container["machineIdentifier"] = .string("fixture-other") }
        var part: WireObject = ["id": .string(self == .otherPart ? "12" : "11"), "decision": .string(self == .transcode ? "transcode" : "directplay")]
        if self == .changedStamp { part["key"] = .string("/library/parts/11/new/file.flac") }
        if self == .changedSize { part["size"] = .integer(65) }
        if self == .malformedSize { part["size"] = .bool(true) }
        if self == .missingFile { part["exists"] = .integer(0) }
        if self == .changedPartSection { part["librarySectionID"] = .string("8") }
        if self == .notAccessible { part["accessible"] = .bool(false) }
        if self == .malformedAccess { part["accessible"] = .string("unknown") }
        var parts: [JSONValue] = self == .missingPart ? [] : [.object(part)]
        if self == .duplicatePart { parts.append(.object(part)) }
        var version: WireObject = ["Part": .array(parts)]
        if self == .versionDenied { version["exists"] = .string("false") }
        if self == .conflictingVersion { version["decision"] = .string("transcode") }
        if self == .malformedVersion { version["decision"] = .null }
        if self == .changedVersion { version["id"] = .integer(301) }
        if self == .nullVersion { version["id"] = .null }
        if self == .changedVersionSize { version["size"] = .string("65") }
        if self == .changedMediaRecording { version["ratingKey"] = .integer(124) }
        var row: WireObject = ["Media": .array([.object(version)])]
        if self == .duplicateMedia { row["Media"] = .array([.object(version), .object(version)]) }
        if self == .conflictingRow { row["decision"] = .string("copy") }
        if self == .otherType { row["type"] = .string("episode") }
        if self == .otherKey { row["key"] = .string("/library/metadata/124") }
        if self == .rowDenied { row["accessible"] = .string("0") }
        if self == .otherRecording { row["ratingKey"] = .string("124") }
        if self == .otherSection { row["librarySectionID"] = .integer(9) }
        container["Metadata"] = .array([.object(row)])
        return String(decoding: try! JSONEncoder().encode(JSONValue.object(["MediaContainer": .object(container)])), as: UTF8.self)
    }
}

private enum MediaRetirement: String, CaseIterable, Sendable { case taskCancellation, signOut, homeLock, homeABA }

private struct HeldMediaObservation: Sendable, CustomStringConvertible {
    let retirement: MediaRetirement
    let malformed: Bool
    let download: Bool
    var description: String { retirement.rawValue + (malformed ? "-malformed" : "-matching") + (download ? "-download" : "-stream") }
    static let all: [Self] = MediaRetirement.allCases.flatMap { retirement in
        [false, true].flatMap { malformed in
            [false, true].map { download in Self(retirement: retirement, malformed: malformed, download: download) }
        }
    }
}

private enum MediaAdmissionFixture {
    static let date = Date(timeIntervalSince1970: 1_700_000_000)
    static let serverGrant = "fixture-only-server-grant"
    static let metadataPath = "/library/metadata/123"
    static let decisionPath = "/music/:/transcode/universal/decision"
    static let setupPaths = ["/api/v2/resources", "/identity", "/library/sections"]
    static let resources = #"[{"clientIdentifier":"fixture-server","name":"Fixture","provides":"server","accessToken":"fixture-only-server-grant","connections":[{"uri":"https://media.example.test:32400","local":true,"relay":false}]}]"#
    static let identity = #"{"MediaContainer":{"machineIdentifier":"fixture-server","version":"fixture-only"}}"#
    static let sections = #"{"MediaContainer":{"size":1,"Directory":[{"key":"7","type":"artist","title":"Fixture"}]}}"#
    static let decision = #"{"MediaContainer":{"generalDecisionCode":1000,"Metadata":[{"Media":[{"Part":[{"id":"11","decision":"directplay"}]}]}]}}"#

    struct Context: Sendable {
        let client: PlexClient
        let transport: MediaAdmissionTransport
        let credentials: MediaAdmissionCredentials
        let track: Track
    }

    static func context(observation: SectionObservation = .accepted[0], defect: MediaDefect? = nil,
                        decision: String = MediaAdmissionFixture.decision, metadataHold: MediaAdmissionHold? = nil,
                        decisionHold: MediaAdmissionHold? = nil, home: Bool = false, secondMedia: Bool = false,
                        metadataWire: String? = nil, syntheticOriginals: Bool = true) async throws -> Context {
        let account = home ? "1" : "fixture-account"
        let device = DeviceCredentials(clientID: "fixture-client", keyID: "fixture-key", privateKey: Data(repeating: 1, count: 32),
                                       accountID: account, accountToken: "fixture-only-account-grant", tokenExpiresAt: date.addingTimeInterval(86_400))
        let credentials = try MediaAdmissionCredentials(device)
        let foreignPath = "https://other.example.test:32400/library/parts/11/file.flac"
        let path: String = defect == .foreignOrigin ? foreignPath
            : defect == .partQuery ? "/library/parts/11/file.flac?unexpected=1"
            : defect == .wrongPartRoot ? "/library/metadata/11/file.flac" : "/library/parts/11/file.flac"
        var part: WireObject = ["id": .string(defect == .changedPartID ? "12" : "11"),
                                "key": .string(defect == .changedPartPath ? "/library/parts/11/changed.flac" : path)]
        if defect == .missingPartID { part.removeValue(forKey: "id") }
        if defect == .fileMissing { part["exists"] = .string("false") }
        if defect == .fileDenied { part["accessible"] = .integer(0) }
        if defect == .changedSize { part["size"] = .integer(65) }
        if defect == .malformedSize { part["size"] = .string("unknown") }
        let parts: [JSONValue] = defect == .multipleParts ? [.object(part), .object(part)] : [.object(part)]
        var item: WireObject = ["ratingKey": .string(defect == .ratingKey ? "124" : "123"), "Media": .array([.object(["Part": .array(parts)])])]
        if defect == .missingMedia { item.removeValue(forKey: "Media") }
        if defect == .malformedFirstMedia { item["Media"] = .array([.null, .object(["Part": .array(parts)])]) }
        if defect == .malformedExtraPart { item["Media"] = .array([.object(["Part": .array(parts + [.null])])]) }
        if defect == .otherType { item["type"] = .string("episode") }
        if defect == .otherKey { item["key"] = .string("/library/metadata/124") }
        if secondMedia { item["Media"] = .array([.object(["Part": .array(parts)]), .object(["Part": .array([.object(["id": .string("99"), "key": .string(foreignPath)])])])]) }
        if let value = observation.item { item["librarySectionID"] = value }
        if defect == nil && !secondMedia {
            item["Media"] = .array([.object(["id": .integer(300), "Part": .array(parts)])])
        }
        var container: WireObject = ["size": .integer(1), "Metadata": .array([.object(item)])]
        if let value = observation.container { container["librarySectionID"] = value }
        let metadata = try metadataWire ?? String(decoding: JSONEncoder().encode(JSONValue.object(["MediaContainer": .object(container)])), as: UTF8.self)
        let homeSteps: [MediaAdmissionTransport.Step] = home ? [
            .init("/api/home/users", #"<MediaContainer size="2"><User id="2" title="Fixture A" protected="0" admin="0" restricted="0"/><User id="3" title="Fixture B" protected="0" admin="0" restricted="0"/></MediaContainer>"#),
            .init("/api/home/users/2/switch", #"<user id="2" authenticationToken="fixture-only-profile-a-grant"/>"#),
            .init("/api/v2/user", #"{"id":2,"username":"Fixture A"}"#)
        ] : []
        let laterHome: [MediaAdmissionTransport.Step] = home ? [
            .init("/api/home/users/3/switch", #"<user id="3" authenticationToken="fixture-only-profile-b-grant"/>"#),
            .init("/api/v2/user", #"{"id":3,"username":"Fixture B"}"#),
            .init("/api/home/users/2/switch", #"<user id="2" authenticationToken="fixture-only-profile-a-grant"/>"#),
            .init("/api/v2/user", #"{"id":2,"username":"Fixture A"}"#)
        ] : []
        // Keep a valid decision for rejected-section controls: the old client must actually admit it.
        let decisionSteps: [MediaAdmissionTransport.Step] = home && metadataHold != nil ? [] : [.init(decisionPath, decision, hold: decisionHold)]
        let transport = MediaAdmissionTransport(homeSteps + [.init("/api/v2/resources", resources), .init("/identity", identity), .init("/library/sections", sections),
                                                          .init(metadataPath, metadata, hold: metadataHold)] + decisionSteps + laterHome)
        let requestSource: any PlexTransport = syntheticOriginals ? transport : OrdinaryMediaTransport(base: transport)
        let client = PlexClient(transport: requestSource, credentialStore: credentials, now: { date })
        if home { _ = try await client.homeMembers(); _ = try await client.selectHomeMember(id: "2") }
        let libraries = try await client.libraries(server: .init(id: "fixture-server", name: "Fixture", connections: []))
        #expect(libraries.map(\.id) == ["7"])
        let track = Track(id: .init(account: home ? "2" : account, server: "fixture-server", library: "7", key: "123"),
                          title: "Fixture", artist: "Fixture", album: "Fixture", parts: [.init(id: "11", path: path, size: 64)])
        return .init(client: client, transport: transport, credentials: credentials, track: track)
    }
}

private final class MediaAdmissionCredentials: CredentialStore {
    private let value: Mutex<Data?>
    init(_ credentials: DeviceCredentials) throws { value = Mutex(try JSONEncoder().encode(credentials)) }
    func read() throws -> Data? { value.withLock { $0 } }
    func write(_ data: Data) throws { value.withLock { $0 = data } }
    func remove() throws { value.withLock { $0 = nil } }
}

private struct OrdinaryMediaTransport: PlexTransport {
    let base: MediaAdmissionTransport
    func send(_ request: URLRequest, maximumBytes: Int) async throws -> HTTPResult {
        try await base.send(request, maximumBytes: maximumBytes)
    }
}

private actor MediaAdmissionTransport: SyntheticOriginalTransport {
    struct Step: Sendable {
        let path: String
        let wire: String
        let hold: MediaAdmissionHold?
        init(_ path: String, _ wire: String, hold: MediaAdmissionHold? = nil) { self.path = path; self.wire = wire; self.hold = hold }
    }
    private var steps: [Step]
    private(set) var paths: [String] = []
    init(_ steps: [Step]) { self.steps = steps }
    func send(_ request: URLRequest, maximumBytes: Int) async throws -> HTTPResult {
        let path = try #require(request.url?.path)
        paths.append(path)
        guard !steps.isEmpty else { throw MediaAdmissionFixtureError.unexpectedRequest }
        let step = steps.removeFirst()
        #expect(path == step.path)
        guard path == step.path else { throw MediaAdmissionFixtureError.unexpectedRequest }
        if let hold = step.hold { await hold.wait() }
        let bytes = Data(step.wire.utf8)
        #expect(bytes.count <= maximumBytes)
        return .init(data: bytes, status: 200, headers: [:])
    }
}

private final class MediaAdmissionHold: Sendable {
    private struct State { var entered = false; var open = false; var continuation: CheckedContinuation<Void, Never>? }
    private let value = Mutex(State())
    var hasEntered: Bool { value.withLock { $0.entered } }
    func wait() async {
        await withCheckedContinuation { continuation in
            let ready = value.withLock { state in
                state.entered = true
                if state.open { return true }
                state.continuation = continuation
                return false
            }
            if ready { continuation.resume() }
        }
    }
    func open() {
        let continuation = value.withLock { state in
            state.open = true
            let result = state.continuation
            state.continuation = nil
            return result
        }
        continuation?.resume()
    }
}

private final class MediaAdmissionOutcome: Sendable {
    private let value = Mutex<Result<AuthorizedRequest, any Error>?>(nil)
    var result: Result<AuthorizedRequest, any Error>? { value.withLock { $0 } }
    var hasCompleted: Bool { value.withLock { $0 != nil } }
    func complete(_ result: Result<AuthorizedRequest, any Error>) { value.withLock { $0 = result } }
}

private enum MediaAdmissionFixtureError: Error { case timeout, unexpectedRequest }

private func mediaAdmissionWait(_ condition: @Sendable () -> Bool) async throws {
    let clock = ContinuousClock()
    let deadline = clock.now.advanced(by: .seconds(2))
    while !condition() {
        guard clock.now < deadline else { throw MediaAdmissionFixtureError.timeout }
        try await Task.sleep(for: .milliseconds(2))
    }
}
