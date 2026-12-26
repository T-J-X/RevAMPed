import Foundation
import Testing
@testable import RevAMPedDomain

struct DeviceBookmarkModelTests {
    private func bookmark(position: Double = 0.25) -> DeviceListeningBookmark {
        let library = DeviceLibraryID(rawValue: UUID())
        return .init(id: .init(libraryID: library, rawValue: UUID()),
                     recordingID: .init(libraryID: library, rawValue: UUID()),
                     originalSHA256: String(repeating: "a", count: 64), title: "A passage", position: position,
                     createdAt: Date(timeIntervalSinceReferenceDate: 2), updatedAt: Date(timeIntervalSinceReferenceDate: 1))
    }

    private func record(for bookmark: DeviceListeningBookmark, duration: Double? = 1) -> LocalMusicRecord {
        .init(id: bookmark.recordingID, artifactID: UUID(), originalSHA256: bookmark.originalSHA256,
              bytes: 32, displayFilename: "fixture.audio", metadata: .init(title: "Actual fixture"),
              sourceFormat: .init(codec: "fixture"),
              decoder: .init(decodedFrames: 32, sampleRate: 44_100, channels: 1), duration: duration)
    }

    @Test func typedEditionAndPassageIdentitiesRoundTripWithoutTimeBasedDeduplication() throws {
        let first = bookmark()
        try first.validate()
        #expect(try JSONDecoder().decode(DeviceListeningBookmark.self, from: JSONEncoder().encode(first)) == first)
        let another = DeviceBookmarkID(libraryID: .init(rawValue: UUID()), rawValue: first.id.rawValue)
        #expect(another != first.id)
        let repeated = DeviceListeningBookmark(id: .init(libraryID: first.id.libraryID, rawValue: UUID()),
            recordingID: first.recordingID, originalSHA256: first.originalSHA256, title: first.title,
            position: first.position, createdAt: first.createdAt, updatedAt: first.updatedAt)
        #expect(repeated.id != first.id && repeated.recordingID == first.recordingID && repeated.position == first.position)
        #expect(first.updatedAt < first.createdAt) // An adjusted wall clock does not invalidate metadata.
        for reason in [DeviceBookmarkUnavailableReason.missingRecording, .removedRecording, .changedOriginal, .missingOriginal, .outsideDuration] {
            #expect(try JSONDecoder().decode(DeviceBookmarkUnavailableReason.self, from: JSONEncoder().encode(reason)) == reason)
        }
    }

    @Test(arguments: ["", "   ", "Bad\nname", "Bad\u{0}name", String(repeating: "a", count: 201), String(repeating: "👨‍👩‍👧‍👦", count: 40)])
    func titlePolicyRejectsEmptyControlsAndUnboundedText(_ title: String) {
        #expect(throws: DeviceBookmarkError.invalidTitle) { try DeviceListeningBookmark.normalizedTitle(title) }
    }

    @Test func normalizedTitleBoundaryPreservesHumanNames() throws {
        #expect(try DeviceListeningBookmark.normalizedTitle("  café 🎶 passage  ") == "café 🎶 passage")
        #expect(try DeviceListeningBookmark.normalizedTitle(String(repeating: "a", count: 200)).count == 200)
        var value = bookmark(); value.title = " A passage "
        #expect(throws: DeviceBookmarkError.invalidTitle) { try value.validate() }
    }

    @Test func scalarAndEditionValidationRejectsMalformedSavedPassages() {
        for position in [Double(-1), .nan, .infinity, -.infinity] {
            #expect(throws: DeviceBookmarkError.invalidBookmark) { try bookmark(position: position).validate() }
        }
        let original = bookmark()
        for hash in ["", String(repeating: "A", count: 64), String(repeating: "g", count: 64), String(repeating: "a", count: 63)] {
            let value = DeviceListeningBookmark(id: original.id, recordingID: original.recordingID,
                originalSHA256: hash, title: original.title, position: original.position,
                createdAt: original.createdAt, updatedAt: original.updatedAt)
            #expect(throws: DeviceBookmarkError.invalidBookmark) { try value.validate() }
        }
        let foreign = DeviceListeningBookmark(id: original.id,
            recordingID: .init(libraryID: .init(rawValue: UUID()), rawValue: UUID()),
            originalSHA256: original.originalSHA256, title: original.title, position: original.position,
            createdAt: original.createdAt, updatedAt: original.updatedAt)
        #expect(throws: DeviceBookmarkError.invalidBookmark) { try foreign.validate() }
        var invalidDate = original; invalidDate.updatedAt = Date(timeIntervalSinceReferenceDate: .infinity)
        #expect(throws: DeviceBookmarkError.invalidBookmark) { try invalidDate.validate() }
        let invalidCreation = DeviceListeningBookmark(id: original.id, recordingID: original.recordingID,
            originalSHA256: original.originalSHA256, title: original.title, position: original.position,
            createdAt: Date(timeIntervalSinceReferenceDate: .nan), updatedAt: original.updatedAt)
        #expect(throws: DeviceBookmarkError.invalidBookmark) { try invalidCreation.validate() }
    }

    @Test func snapshotNeverAuthorizesAnotherRecordingEditionOrUnavailableOriginal() throws {
        let value = bookmark()
        let actual = record(for: value)
        #expect(actual.isValid)
        #expect(DeviceBookmarkSnapshot(bookmark: value, record: actual, unavailableReason: nil).canAttemptResume)
        #expect(!DeviceBookmarkSnapshot(bookmark: value, record: nil, unavailableReason: nil).canAttemptResume)
        var missing = actual; missing.availability = .missing
        #expect(!DeviceBookmarkSnapshot(bookmark: value, record: missing, unavailableReason: nil).canAttemptResume)
        var removed = actual; removed.availability = .removed
        #expect(!DeviceBookmarkSnapshot(bookmark: value, record: removed, unavailableReason: nil).canAttemptResume)
        let other = record(for: bookmark())
        #expect(!DeviceBookmarkSnapshot(bookmark: value, record: other, unavailableReason: nil).canAttemptResume)
        let edition = LocalMusicRecord(id: actual.id, artifactID: actual.artifactID,
            originalSHA256: String(repeating: "b", count: 64), bytes: actual.bytes,
            displayFilename: actual.displayFilename, metadata: actual.metadata,
            sourceFormat: actual.sourceFormat, decoder: actual.decoder, duration: actual.duration)
        #expect(!DeviceBookmarkSnapshot(bookmark: value, record: edition, unavailableReason: nil).canAttemptResume)
        #expect(!DeviceBookmarkSnapshot(bookmark: value, record: actual, unavailableReason: .changedOriginal).canAttemptResume)
    }

    @Test func durationIsAnAttemptGateWithoutInventedOrClampedSavedTimestamps() throws {
        var value = bookmark(position: 1)
        let actual = record(for: value)
        try value.validate()
        #expect(!DeviceBookmarkSnapshot(bookmark: value, record: actual, unavailableReason: nil).canAttemptResume)
        #expect(value.position == 1)
        #expect(DeviceBookmarkSnapshot(bookmark: value, record: record(for: value, duration: nil), unavailableReason: nil).canAttemptResume)
        value.position = .nan
        #expect(!DeviceBookmarkSnapshot(bookmark: value, record: actual, unavailableReason: nil).canAttemptResume)
    }
}
