import Foundation
import RevAMPedDomain

extension LibraryStore {
    /// Canonical saved order, including passages whose original is now missing, removed or changed.
    public func deviceBookmarks(in library: DeviceLibraryID) throws -> [DeviceBookmarkSnapshot] {
        try Task.checkCancellation()
        let state = try deviceBookmarkState(in: library)
        let records = resolvedDeviceBookmarkRecords(state)
        return state.bookmarks.map { resolveDeviceBookmark($0, records: records) }
    }

    /// Resolves the same actual current facts as listing; an absent ID is distinct from foreign scope.
    public func deviceBookmark(_ id: DeviceBookmarkID, in library: DeviceLibraryID) throws -> DeviceBookmarkSnapshot? {
        try Task.checkCancellation()
        let state = try deviceBookmarkState(in: library, bookmarkID: id)
        guard let bookmark = state.bookmarks.first(where: { $0.id == id }) else { return nil }
        return resolveDeviceBookmark(bookmark, records: resolvedDeviceBookmarkRecords(state))
    }

    /// Creates a distinct named passage on the exact registered recording and original SHA.
    @discardableResult
    public func createDeviceBookmark(recording: LocalMusicID, originalSHA256: String,
                                     title: String, position: Double,
                                     in library: DeviceLibraryID) throws -> DeviceListeningBookmark {
        try Task.checkCancellation()
        var state = try deviceBookmarkState(in: library)
        guard recording.libraryID == library else { throw DeviceBookmarkError.invalidLibrary }
        guard let record = state.records.first(where: { $0.id == recording && $0.availability != .removed }) else {
            throw DeviceBookmarkError.missingRecording
        }
        guard LocalMusicRecord.isSHA256(originalSHA256) else { throw DeviceBookmarkError.invalidBookmark }
        guard record.originalSHA256 == originalSHA256 else { throw DeviceBookmarkError.changedOriginal }
        guard state.bookmarks.count < DeviceListeningBookmark.maximumCount else { throw DeviceBookmarkError.limitReached }
        let date = Date.now
        let bookmark = DeviceListeningBookmark(id: .init(libraryID: library, rawValue: UUID()),
            recordingID: recording, originalSHA256: originalSHA256,
            title: try DeviceListeningBookmark.normalizedTitle(title), position: position,
            createdAt: date, updatedAt: date)
        try bookmark.validate()
        state.bookmarks.append(bookmark)
        try commitDeviceBookmarks(state)
        return bookmark
    }

    /// Edits metadata only; identity, original SHA, creation date and list position are immutable.
    @discardableResult
    public func editDeviceBookmark(_ id: DeviceBookmarkID, in library: DeviceLibraryID,
                                   title: String, position: Double) throws -> DeviceListeningBookmark {
        try Task.checkCancellation()
        var state = try deviceBookmarkState(in: library, bookmarkID: id)
        guard let index = state.bookmarks.firstIndex(where: { $0.id == id }) else { throw DeviceBookmarkError.missingBookmark }
        let title = try DeviceListeningBookmark.normalizedTitle(title)
        var bookmark = state.bookmarks[index]
        bookmark.title = title; bookmark.position = position
        try bookmark.validate()
        if bookmark == state.bookmarks[index] { return bookmark }
        bookmark.updatedAt = .now
        state.bookmarks[index] = bookmark
        try commitDeviceBookmarks(state)
        return bookmark
    }

    /// Deletes bookmark metadata only; absent IDs in a valid library are exact no-ops.
    @discardableResult
    public func removeDeviceBookmark(_ id: DeviceBookmarkID, in library: DeviceLibraryID) throws -> Bool {
        try Task.checkCancellation()
        var state = try deviceBookmarkState(in: library, bookmarkID: id)
        guard let index = state.bookmarks.firstIndex(where: { $0.id == id }) else { return false }
        state.bookmarks.remove(at: index)
        try commitDeviceBookmarks(state)
        return true
    }

    private func deviceBookmarkState(in library: DeviceLibraryID,
                                     bookmarkID: DeviceBookmarkID? = nil) throws -> DeviceMusicLibraryState {
        guard validateDeviceLibrary(library), let state = manifest.deviceMusic,
              bookmarkID == nil || bookmarkID?.libraryID == library else {
            throw DeviceBookmarkError.invalidLibrary
        }
        return state
    }

    private func commitDeviceBookmarks(_ state: DeviceMusicLibraryState) throws {
        try Task.checkCancellation()
        var next = manifest; next.deviceMusic = state
        do { try commit(next) } catch { throw DeviceBookmarkError.storageFailure }
    }

    private func resolvedDeviceBookmarkRecords(_ state: DeviceMusicLibraryState) -> [LocalMusicID: LocalMusicRecord] {
        var records = Dictionary(uniqueKeysWithValues: state.records.map { ($0.id, $0) })
        for record in localMusic(in: state.id) { records[record.id] = record }
        return records
    }

    private func resolveDeviceBookmark(_ bookmark: DeviceListeningBookmark,
                                       records: [LocalMusicID: LocalMusicRecord]) -> DeviceBookmarkSnapshot {
        let record = records[bookmark.recordingID]
        let reason: DeviceBookmarkUnavailableReason?
        if let record {
            if record.originalSHA256 != bookmark.originalSHA256 { reason = .changedOriginal }
            else if record.availability == .removed { reason = .removedRecording }
            else if !record.isPlayable { reason = .missingOriginal }
            else if let duration = record.duration, duration.isFinite, duration > 0,
                    bookmark.position >= duration { reason = .outsideDuration }
            else { reason = nil }
        } else { reason = .missingRecording }
        return .init(bookmark: bookmark, record: record, unavailableReason: reason)
    }
}
