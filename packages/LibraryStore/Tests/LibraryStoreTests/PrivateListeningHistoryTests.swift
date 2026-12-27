import Foundation
import RevAMPedDomain
import Testing
@testable import LibraryStore

@MainActor @Suite("Private listening", .serialized)
struct PrivateListeningHistoryTests {
    private let id = MediaID(account: "fixturePerson", server: "fixtureServer",
                             library: "fixtureLibrary", key: "fixtureRecording")

    private func scope(_ owner: String = "fixtureOwner") throws -> ListeningHistoryScope {
        .plex(try .init(bootstrapAccountID: owner, personID: id.account))
    }

    private func setup(_ root: URL) async throws -> (LibraryStore, PrivateListeningHistory) {
        let store = try LibraryStore(root: root)
        let track = Track(id: id, title: "No metadata in exports", artist: "Synthetic", album: "Study")
        try await store.saveCatalog([track], account: id.account, server: id.server, library: id.library)
        let model = PrivateListeningHistory()
        model.activate(try scope(), store: store)
        await model.settle()
        return (store, model)
    }

    private func play(_ id: MediaID, _ model: PrivateListeningHistory, occurrence: UUID = UUID()) {
        let base = ContinuousClock.now
        for step in 0...6 {
            model.receive(.progress(occurrence: occurrence, recording: id, position: Double(step), duration: 6),
                          at: base.advanced(by: .seconds(step)))
        }
    }

    @Test func consentIsOffOnFirstRunAndNoFileExists() async throws {
        let root = try LocalMusicFixtures.directory()
        defer { try? FileManager.default.removeItem(at: root) }
        let (store, model) = try await setup(root)
        let scope = try scope()
        #expect(model.isAvailable && !model.isEnabled)
        play(id, model)
        await model.settle()
        #expect(model.history.isEmpty && model.playCount == 0)
        #expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent("PrivateListening").path))
        let reread = try await store.listening(scope)
        #expect(reread.events.isEmpty && reread.revision == nil)
    }

    @Test func onePerPassPersistsAndPausingSuppressesPersonalization() async throws {
        let root = try LocalMusicFixtures.directory()
        defer { try? FileManager.default.removeItem(at: root) }
        let (_, model) = try await setup(root)
        let session = model.sessionID, occurrence = UUID()
        model.setEnabled(true, in: session)
        await model.settle()
        play(id, model, occurrence: occurrence)
        play(id, model, occurrence: occurrence)
        model.receive(.finished)
        play(id, model, occurrence: occurrence)
        await model.settle()
        #expect(model.history[id]?.qualifyingPlays == 2 && model.playCount == 2)
        model.setEnabled(false, in: session)
        #expect(!model.isEnabled && model.history.isEmpty)
        await model.settle()
        play(id, model)
        let (_, reopened) = try await setup(root)
        #expect(!reopened.isEnabled && reopened.playCount == 2 && reopened.history.isEmpty)
        reopened.setEnabled(true, in: reopened.sessionID)
        await reopened.settle()
        #expect(reopened.history[id]?.qualifyingPlays == 2)
    }

    @Test func verifiedHomeScopeSurvivesSwitchWithoutOldCallbacksOrExport() async throws {
        let root = try LocalMusicFixtures.directory()
        defer { try? FileManager.default.removeItem(at: root) }
        let (store, model) = try await setup(root)
        let old = model.sessionID
        model.setEnabled(true, in: old)
        await model.settle()
        play(id, model)
        model.activate(try scope("otherOwner"), store: store)
        #expect(model.sessionID != old && model.playCount == 0 && model.history.isEmpty)
        await model.settle()
        model.setEnabled(true, in: old)
        model.clear(in: old)
        await model.settle()
        #expect(!model.isEnabled && model.playCount == 0)
        do { _ = try await model.export(in: old); Issue.record("Retired scope exported") }
        catch { #expect(error is ListeningHistoryFailure) }
        model.activate(try scope(), store: store)
        await model.settle()
        #expect(model.playCount == 1)
        model.activate(nil, store: nil)
        #expect(!model.isAvailable && !model.isEnabled && model.history.isEmpty)
    }

    @Test func clearSerializesWithAnAdmittedWriteAndInvalidatesItsRevision() async throws {
        let root = try LocalMusicFixtures.directory()
        defer { try? FileManager.default.removeItem(at: root) }
        let (store, model) = try await setup(root)
        let session = model.sessionID, scope = try scope()
        model.setEnabled(true, in: session)
        await model.settle()
        let prior = try await store.listening(scope)
        let old = try #require(prior.revision)
        play(id, model)
        model.clear(in: session)
        await model.settle()
        #expect(model.isEnabled && model.history.isEmpty && model.playCount == 0)
        let event = ListeningEvent(id: UUID(), trackID: id, listenedSeconds: 6)
        do { _ = try await store.listening(scope, .record(event, old)); Issue.record("Old revision admitted") }
        catch { #expect(error is ListeningHistoryFailure) }
        let verified = try await store.listening(scope)
        #expect(verified.events.isEmpty && verified.revision != old)
    }

    @Test func exportIsAnExplicitPseudonymousCopyWithoutMediaOrProfileData() async throws {
        let root = try LocalMusicFixtures.directory()
        defer { try? FileManager.default.removeItem(at: root) }
        let (_, model) = try await setup(root)
        model.setEnabled(true, in: model.sessionID)
        await model.settle()
        play(id, model)
        play(id, model)
        let a = try await model.export(in: model.sessionID)
        let b = try await model.export(in: model.sessionID)
        #expect(a != b)
        let text = String(decoding: a, as: UTF8.self)
        for value in [id.account, id.server, id.library, id.key, "fixtureOwner", "Synthetic", "metadata", "file:", "https:"] {
            #expect(!text.contains(value))
        }
        let object = try #require(JSONSerialization.jsonObject(with: a) as? [String: Any])
        let rows = try #require(object["plays"] as? [[String: Any]])
        #expect(rows.count == 2 && Set(rows.compactMap { $0["recording"] as? String }).count == 1)
        #expect(rows.first?["observedSeconds"] as? Int == 3)
    }

    @Test func deduplicationExpiryAndMalformedOrUnknownRecordings() async throws {
        let root = try LocalMusicFixtures.directory()
        defer { try? FileManager.default.removeItem(at: root) }
        let (store, _) = try await setup(root)
        let scope = try scope(), now = Date.now
        let enabled = try await store.listening(scope, .setEnabled(true, nil), now: now)
        let revision = try #require(enabled.revision)
        let event = ListeningEvent(id: UUID(), trackID: id, listenedSeconds: 2, endedAt: now)
        _ = try await store.listening(scope, .record(event, revision), now: now)
        let result = try await store.listening(scope, .record(event, revision), now: now)
        #expect(result.events == [event])
        let invalid = [
            MediaID(account: "other", server: id.server, library: id.library, key: id.key),
            MediaID(account: id.account, server: "device-original", library: id.library, key: id.key),
            MediaID(account: id.account, server: id.server, library: id.library, key: "notInTheCatalog"),
            MediaID(account: id.account, server: id.server, library: id.library, key: "invalid/path")
        ]
        for entry in invalid {
            let bad = ListeningEvent(id: UUID(), trackID: entry, listenedSeconds: 2, endedAt: now)
            do { _ = try await store.listening(scope, .record(bad, revision), now: now); Issue.record("Invalid admission") }
            catch { #expect(error is ListeningHistoryFailure) }
        }
        let expired = try await store.listening(scope, now: now.addingTimeInterval(ListeningLedger.retention + 1))
        #expect(expired.events.isEmpty)
        let persisted = try await store.listening(scope, now: now)
        #expect(persisted.events.isEmpty)
    }

    @Test func boundedRetentionExcludesFutureEventsAndKeepsTheNewestTenThousand() throws {
        let now = Date.now
        var ledger = ListeningLedger(scope: try scope())
        let initial = ListeningEvent(id: UUID(), trackID: id, listenedSeconds: 1, endedAt: now.addingTimeInterval(-20_000))
        ledger.events.append(initial)
        for index in 0..<10_000 {
            ledger.events.append(.init(id: UUID(), trackID: id, listenedSeconds: 1,
                                       endedAt: now.addingTimeInterval(Double(index - 10_000))))
        }
        ledger.events.append(.init(id: UUID(), trackID: id, listenedSeconds: 1, endedAt: now.addingTimeInterval(1)))
        ledger.prune(at: now)
        #expect(ledger.events.count == 10_000 && ledger.events.first?.id != initial.id)
        #expect(ledger.events.allSatisfy { $0.endedAt < now })
    }

    @Test func deviceEventsRequireRegisteredLocalMusicAndNeverEnterPlex() async throws {
        let root = try LocalMusicFixtures.directory()
        defer { try? FileManager.default.removeItem(at: root) }
        let (store, model) = try await setup(root)
        let library = try await store.deviceLibrary()
        let url = try LocalMusicFixtures.wave(root)
        _ = try await store.importLocalMusic([url], into: library, batchID: UUID(), policy: LocalMusicFixtures.policy)
        let records = await store.localMusic(in: library)
        let local = try #require(records.first?.id.mediaID)
        model.activate(.device(library), store: store)
        await model.settle()
        model.setEnabled(true, in: model.sessionID)
        await model.settle()
        play(id, model)
        play(local, model)
        await model.settle()
        #expect(model.playCount == 1 && model.history[local]?.qualifyingPlays == 1)
        model.activate(try scope(), store: store)
        await model.settle()
        #expect(model.history.isEmpty && !model.isEnabled)
    }

    @Test func corruptAndLinkedHistoryRemainPreservedAndUnavailable() async throws {
        let root = try LocalMusicFixtures.directory()
        defer { try? FileManager.default.removeItem(at: root) }
        let (store, model) = try await setup(root)
        model.setEnabled(true, in: model.sessionID)
        await model.settle()
        let filename = try scope().fingerprint + ".json"
        let url = root.appendingPathComponent("PrivateListening").appendingPathComponent(filename)
        let sentinel = Data("unreadable fixture".utf8)
        try sentinel.write(to: url)
        model.reload(in: model.sessionID)
        await model.settle()
        #expect(model.error != nil && !model.isAvailable && !model.isEnabled)
        #expect(try Data(contentsOf: url) == sentinel)
        let backup = root.appendingPathComponent("sentinel")
        try FileManager.default.moveItem(at: url, to: backup)
        try FileManager.default.createSymbolicLink(at: url, withDestinationURL: backup)
        let scope = try scope()
        do { _ = try await store.listening(scope, .setEnabled(true, nil)); Issue.record("Followed a link") }
        catch { #expect(error is ListeningHistoryFailure) }
        #expect(try Data(contentsOf: backup) == sentinel)
    }
}

extension PrivateListeningHistoryTests {
    @Test func aFailedPauseWriteNeverRestoresCollectionOnRestart() async throws {
        let root = try LocalMusicFixtures.directory()
        defer { try? FileManager.default.removeItem(at: root) }
        let (store, model) = try await setup(root)
        let scope = try scope()
        let active = try await store.listening(scope, .setEnabled(true, nil))
        let original = try #require(active.revision)
        let event = ListeningEvent(id: UUID(), trackID: id, listenedSeconds: 12)
        _ = try await store.listening(scope, .record(event, original))
        do {
            _ = try await store.listening(scope, .setEnabled(false, original), writer: { _, _, _, _ in
                throw ListeningHistoryFailure.unavailable
            })
            Issue.record("A failed control write cannot report success")
        } catch { #expect(error is ListeningHistoryFailure) }
        model.reload(in: model.sessionID)
        await model.settle()
        #expect(!model.hasPermission(for: id.account))
        #expect(model.playedIDs(for: id.account) == nil)
        let replacement = try LibraryStore(root: root)
        let reopened = try await replacement.listening(scope)
        #expect(!reopened.enabled && reopened.events.map(\.id) == [event.id] && reopened.summary.isEmpty)
        do {
            _ = try await replacement.listening(scope, .record(.init(id: UUID(), trackID: id, listenedSeconds: 2), original))
            Issue.record("Previous consent was reused after a failed pause")
        } catch { #expect(error is ListeningHistoryFailure) }
        let resumed = try await replacement.listening(scope, .setEnabled(true, reopened.revision))
        #expect(resumed.enabled && resumed.revision != original)
    }

    @Test func partialOptInOrClearCannotReviveThePreviousConsentReceipt() async throws {
        let root = try LocalMusicFixtures.directory()
        defer { try? FileManager.default.removeItem(at: root) }
        let (store, _) = try await setup(root)
        let scope = try scope()
        let active = try await store.listening(scope, .setEnabled(true, nil))
        let old = try #require(active.revision)
        do {
            _ = try await store.listening(scope, .clear(old), writer: { data, folder, name, replace in
                if name.hasSuffix(".consent") { throw ListeningHistoryFailure.unavailable }
                try LyricsStore.writeAtomically(data, folder, name, replace)
            })
            Issue.record("Loss of the new receipt was concealed")
        } catch { #expect(error is ListeningHistoryFailure) }
        let paused = try await store.listening(scope)
        #expect(!paused.enabled && paused.revision != old)
        let url = root.appendingPathComponent("PrivateListening").appendingPathComponent(scope.fingerprint + ".consent")
        try Data(old.uuidString.utf8).write(to: url)
        let replayed = try await store.listening(scope)
        #expect(!replayed.enabled)
        let renewed = try await store.listening(scope, .setEnabled(true, replayed.revision))
        #expect(renewed.enabled && renewed.revision != old)
        do {
            _ = try await store.listening(scope, .setEnabled(false, old))
            Issue.record("Retired settings view changed a new session")
        } catch { #expect(error is ListeningHistoryFailure) }
        let current = try await store.listening(scope)
        #expect(current.enabled && current.revision == renewed.revision)
    }
}
