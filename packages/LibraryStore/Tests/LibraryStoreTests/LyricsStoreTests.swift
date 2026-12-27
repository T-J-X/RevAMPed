#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif
import Foundation
import RevAMPedDomain
import Testing
@testable import LibraryStore

@Suite struct LyricsStoreTests {
    private func directory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("RevAMPed-lyrics-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
    private func recording(account: String = "fixture-person", server: String = "server", library: String = "music",
                           key: String = "recording", part: String = "original-part") -> LyricsRecording {
        .init(mediaID: .init(account: account, server: server, library: library, key: key), sourcePartID: part)
    }

    @Test func rawTextProvenanceAndTimedCuesSurviveReopenWithoutTouchingOtherManifests() async throws {
        let root = try directory(); defer { try? FileManager.default.removeItem(at: root) }
        let manifest = root.appendingPathComponent("library-v1.json"), unrelated = Data("unrelated-manifest-fixture".utf8)
        try unrelated.write(to: manifest)
        let store = try LyricsStore(root: root), identity = recording()
        let text = "[00:02][00:05]Actual supplied fixture\n[00:02]Actual supplied translation"
        let imported = try await store.importLyrics(data: Data(text.utf8), recording: identity, format: .lrc)
        let reopened = try LyricsStore(root: root)
        #expect(try await reopened.document(for: identity) == imported)
        #expect(imported.source == .userImport && imported.lines.count == 3)
        #expect(imported.activeCues(at: 2).count == 2)
        #expect(try Data(contentsOf: manifest) == unrelated)
        let url = try await store.fileURL(for: identity)
        let object = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        #expect(Set(object.keys) == Set(["version", "recording", "source", "format", "text"]))
        #expect(object["lines"] == nil && object["url"] == nil && object["filename"] == nil)
        #expect(url.lastPathComponent.count == 79 && url.lastPathComponent.hasPrefix("lyrics-v1-"))
    }

    @Test func everyIdentityComponentAndOriginalEditionRemainIsolated() async throws {
        let root = try directory(); defer { try? FileManager.default.removeItem(at: root) }
        let store = try LyricsStore(root: root), original = recording()
        _ = try await store.importLyrics(data: Data("Original fixture".utf8), recording: original, format: .plain)
        for other in [recording(account: "other"), recording(server: "other"), recording(library: "other"),
                      recording(key: "other"), recording(part: "different-original-hash")] {
            #expect(try await store.document(for: other) == nil)
            _ = try await store.importLyrics(data: Data("Other fixture".utf8), recording: other, format: .plain)
            #expect(try await store.document(for: original)?.rawText == "Original fixture")
        }
        try await store.removeLyrics(for: recording(account: "other"))
        #expect(try await store.document(for: original)?.rawText == "Original fixture")
        try await store.removeLyrics(for: recording(account: "missing"))
    }

    @Test func lengthFramingAvoidsSeparatorCollisionsAndCanonicalUnicodeHasOneIdentity() async throws {
        let root = try directory(); defer { try? FileManager.default.removeItem(at: root) }
        let store = try LyricsStore(root: root)
        let first = recording(account: "a|b", server: "c"), second = recording(account: "a", server: "b|c")
        _ = try await store.importLyrics(data: Data("First fixture".utf8), recording: first, format: .plain)
        _ = try await store.importLyrics(data: Data("Second fixture".utf8), recording: second, format: .plain)
        #expect(try await store.fileURL(for: first) != store.fileURL(for: second))
        #expect(try await store.document(for: first)?.rawText == "First fixture")
        #expect(try await store.document(for: second)?.rawText == "Second fixture")
        let composed = recording(key: "é"), decomposed = recording(key: "e\u{301}")
        #expect(composed == decomposed)
        _ = try await store.importLyrics(data: Data("Unicode fixture".utf8), recording: composed, format: .plain)
        #expect(try await store.document(for: decomposed)?.rawText == "Unicode fixture")
    }

    @Test func corruptBytesArePreservedUntilExplicitValidReplacement() async throws {
        let root = try directory(); defer { try? FileManager.default.removeItem(at: root) }
        let store = try LyricsStore(root: root), identity = recording()
        let url = try await store.fileURL(for: identity), broken = Data("{broken-fixture".utf8)
        try broken.write(to: url)
        await #expect(throws: LyricsStoreError.corruptDocument) { try await store.document(for: identity) }
        await #expect(throws: LyricsStoreError.alreadyExists) {
            try await store.importLyrics(data: Data("Replacement fixture".utf8), recording: identity, format: .plain)
        }
        #expect(try Data(contentsOf: url) == broken)
        let replaced = try await store.importLyrics(data: Data("Replacement fixture".utf8), recording: identity,
                                                   format: .plain, replacingExisting: true)
        #expect(try await LyricsStore(root: root).document(for: identity) == replaced)
    }

    @Test func unsupportedVersionWrongRecordingAndForgedTimelineAreNeverTrusted() async throws {
        let root = try directory(); defer { try? FileManager.default.removeItem(at: root) }
        let store = try LyricsStore(root: root), identity = recording()
        _ = try await store.importLyrics(data: Data("[00:02]Supplied fixture".utf8), recording: identity, format: .lrc)
        let url = try await store.fileURL(for: identity)
        var object = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        object["lines"] = [["id": 0, "text": "Forged cue", "startTime": 900]]
        try JSONSerialization.data(withJSONObject: object).write(to: url)
        #expect(try await store.document(for: identity)?.lines.first?.startTime == 2)
        object["version"] = 99
        let unsupported = try JSONSerialization.data(withJSONObject: object); try unsupported.write(to: url)
        await #expect(throws: LyricsStoreError.unsupportedVersion) { try await store.document(for: identity) }
        #expect(try Data(contentsOf: url) == unsupported)
        object["version"] = 1
        object["recording"] = ["mediaID": ["account": "other-person", "server": "server", "library": "music", "key": "recording"], "sourcePartID": "original-part"]
        let mismatched = try JSONSerialization.data(withJSONObject: object); try mismatched.write(to: url)
        await #expect(throws: LyricsStoreError.wrongRecording) { try await store.document(for: identity) }
        #expect(try Data(contentsOf: url) == mismatched)
    }

    @Test func oversizedRegularStoredFileIsRejectedBeforeDecodingAndPreserved() async throws {
        let root = try directory(); defer { try? FileManager.default.removeItem(at: root) }
        let store = try LyricsStore(root: root), identity = recording(), size = LyricsStore.maximumDocumentBytes + 1
        let url = try await store.fileURL(for: identity)
        #expect(FileManager.default.createFile(atPath: url.path, contents: Data()))
        let handle = try FileHandle(forWritingTo: url)
        try handle.truncate(atOffset: UInt64(size)); try handle.close()
        await #expect(throws: LyricsStoreError.documentTooLarge) { try await store.document(for: identity) }
        #expect(try url.resourceValues(forKeys: [.fileSizeKey]).fileSize == size)
    }

    @Test func symbolicLinksCannotBeReadReplacedRemovedOrUsedAsTheStoreDirectory() async throws {
        let root = try directory(); defer { try? FileManager.default.removeItem(at: root) }
        let store = try LyricsStore(root: root), identity = recording()
        let target = root.appendingPathComponent("protected-fixture.txt"), bytes = Data("Protected fixture".utf8)
        try bytes.write(to: target)
        let link = try await store.fileURL(for: identity)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
        await #expect(throws: LyricsStoreError.unsafeFile) { try await store.document(for: identity) }
        await #expect(throws: LyricsStoreError.unsafeFile) {
            try await store.importLyrics(data: Data("Replacement".utf8), recording: identity, format: .plain, replacingExisting: true)
        }
        await #expect(throws: LyricsStoreError.unsafeFile) { try await store.removeLyrics(for: identity) }
        #expect(try Data(contentsOf: target) == bytes)
        try FileManager.default.removeItem(at: root.appendingPathComponent("Lyrics"))
        try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("Lyrics"), withDestinationURL: root)
        #expect(throws: LyricsStoreError.invalidRoot) { try LyricsStore(root: root) }
    }

    @Test func atomicWriteFailureAndMalformedReplacementLeaveLastGoodBytesIntact() async throws {
        let root = try directory(); defer { try? FileManager.default.removeItem(at: root) }
        let store = try LyricsStore(root: root), identity = recording()
        _ = try await store.importLyrics(data: Data("Good fixture".utf8), recording: identity, format: .plain)
        let url = try await store.fileURL(for: identity), before = try Data(contentsOf: url)
        let failing = try LyricsStore(root: root, writer: { _, _, _, _ in throw LyricsStoreError.writeFailure })
        await #expect(throws: LyricsStoreError.writeFailure) {
            try await failing.importLyrics(data: Data("Changed fixture".utf8), recording: identity, format: .plain, replacingExisting: true)
        }
        await #expect(throws: LyricsError.self) {
            try await store.importLyrics(data: Data("[00:60]Bad timing".utf8), recording: identity, format: .lrc, replacingExisting: true)
        }
        #expect(try Data(contentsOf: url) == before)
        #expect(try await LyricsStore(root: root).document(for: identity)?.rawText == "Good fixture")
        #expect(try FileManager.default.contentsOfDirectory(atPath: root.appendingPathComponent("Lyrics").path).count == 1)
    }

    @Test func readFailurePreservesBytesAndReportsNoUnderlyingPath() async throws {
        let root = try directory(); defer { try? FileManager.default.removeItem(at: root) }
        let store = try LyricsStore(root: root), identity = recording()
        _ = try await store.importLyrics(data: Data("Good fixture".utf8), recording: identity, format: .plain)
        let url = try await store.fileURL(for: identity), before = try Data(contentsOf: url)
        let failing = try LyricsStore(root: root, writer: LyricsStore.writeAtomically, reader: { _, _ in
            throw NSError(domain: "fixture", code: 1, userInfo: [NSLocalizedDescriptionKey: "do-not-publish-fixture-path"])
        })
        await #expect(throws: LyricsStoreError.readFailure) { try await failing.document(for: identity) }
        #expect(try Data(contentsOf: url) == before)
        #expect(!LyricsStoreError.readFailure.localizedDescription.contains("fixture-path"))
    }

    @Test func competingCreationAfterTheAbsenceCheckCannotBeOverwrittenWithoutReplace() async throws {
        let root = try directory(); defer { try? FileManager.default.removeItem(at: root) }
        let store = try LyricsStore(root: root, writer: { data, directory, name, replacingExisting in
            var object = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
            object["text"] = "Concurrent supplied fixture"
            let concurrent = try JSONSerialization.data(withJSONObject: object)
            try LyricsStore.writeAtomically(concurrent, directory, name, false)
            try LyricsStore.writeAtomically(data, directory, name, replacingExisting)
        })
        let identity = recording()
        await #expect(throws: LyricsStoreError.alreadyExists) {
            try await store.importLyrics(data: Data("Incoming supplied fixture".utf8), recording: identity, format: .plain)
        }
        #expect(try await LyricsStore(root: root).document(for: identity)?.rawText == "Concurrent supplied fixture")
        #expect(try FileManager.default.contentsOfDirectory(atPath: root.appendingPathComponent("Lyrics").path).count == 1)
    }

    @Test func embeddedMaterialHasGenuineProvenanceAndCannotOverwriteAUserImport() async throws {
        let root = try directory(); defer { try? FileManager.default.removeItem(at: root) }
        let store = try LyricsStore(root: root), identity = recording()
        let embedded = try await store.saveEmbedded(text: "Embedded fixture", recording: identity)
        #expect(embedded.source == .embedded)
        _ = try await store.importLyrics(data: Data("Imported fixture".utf8), recording: identity, format: .plain, replacingExisting: true)
        await #expect(throws: LyricsStoreError.alreadyExists) { try await store.saveEmbedded(text: "Other embedded fixture", recording: identity) }
        #expect(try await store.document(for: identity)?.source == .userImport)
        #expect(try await store.document(for: identity)?.rawText == "Imported fixture")
    }

    @Test func cancellationBeforeReadWriteOrRemovalPreservesTheDocument() async throws {
        let root = try directory(); defer { try? FileManager.default.removeItem(at: root) }
        let store = try LyricsStore(root: root), identity = recording()
        _ = try await store.importLyrics(data: Data("Good fixture".utf8), recording: identity, format: .plain)
        let url = try await store.fileURL(for: identity), before = try Data(contentsOf: url)
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await store.importLyrics(data: Data("Changed fixture".utf8), recording: identity, format: .plain, replacingExisting: true)
        }
        await #expect(throws: CancellationError.self) { try await task.value }
        let removal = Task { withUnsafeCurrentTask { $0?.cancel() }; try await store.removeLyrics(for: identity) }
        await #expect(throws: CancellationError.self) { try await removal.value }
        let read = Task { withUnsafeCurrentTask { $0?.cancel() }; return try await store.document(for: identity) }
        await #expect(throws: CancellationError.self) { try await read.value }
        #expect(try Data(contentsOf: url) == before)
    }

    @Test func coordinatedNativeImportReadsUnscopedFileWithoutChangingItsBytes() async throws {
        let root = try directory(); defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("supplied-fixture.lrc"), bytes = Data("[00:02]Supplied fixture".utf8)
        try bytes.write(to: url)
        #expect(try await LyricsStore.readImportData(from: url) == bytes)
        #expect(try Data(contentsOf: url) == bytes)
        let link = root.appendingPathComponent("linked-fixture.lrc")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: url)
        await #expect(throws: LyricsStoreError.unsafeFile) { try await LyricsStore.readImportData(from: link) }
        await #expect(throws: LyricsStoreError.unsafeFile) { try await LyricsStore.readImportData(from: root) }
        await #expect(throws: LyricsStoreError.readFailure) {
            try await LyricsStore.readImportData(from: root.appendingPathComponent("absent-fixture.lrc"))
        }
    }

    @Test func importAndIncrementalReadBoundsRejectOversizeWithoutReadingTheWholeFile() async throws {
        let root = try directory(); defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("oversize-fixture.txt")
        try Data(repeating: 65, count: LyricsParser.maximumInputBytes + 1).write(to: url)
        await #expect(throws: LyricsError.inputTooLarge) { try await LyricsStore.readImportData(from: url) }
        let descriptor = open(url.path, O_RDONLY | O_NOFOLLOW)
        #expect(descriptor >= 0)
        defer { close(descriptor) }
        #expect(throws: LyricsStoreError.documentTooLarge) { try LyricsStore.readBounded(descriptor, 4) }
        #expect(lseek(descriptor, 0, SEEK_CUR) == 5)
        let cancellation = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await LyricsStore.readImportData(from: url)
        }
        await #expect(throws: CancellationError.self) { try await cancellation.value }
    }
}
