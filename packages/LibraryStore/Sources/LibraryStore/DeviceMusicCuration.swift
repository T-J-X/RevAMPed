import Foundation
import RevAMPedDomain

private struct DevicePlaylistBackup: Codable {
    struct Entry: Codable {
        let id: UUID
        let recordingID: LocalMusicID
        let originalSHA256: String
    }
    let kind: String
    let version: Int
    let playlistID: DevicePlaylistID
    let title: String
    let entries: [Entry]
    static let maximumBytes = 5_242_880
}

extension LibraryStore {
    /// Lists canonical device playlists only for the explicitly selected registered library.
    public func devicePlaylists(in library: DeviceLibraryID) throws -> [DevicePlaylist] {
        try deviceCurationState(in: library).playlists
    }

    /// Resolves ordered occurrences once from the registry, retaining removed/missing rows.
    public func devicePlaylist(_ id: DevicePlaylistID, in library: DeviceLibraryID) throws -> DevicePlaylistSnapshot? {
        let state = try deviceCurationState(in: library, playlistID: id)
        guard let playlist = state.playlists.first(where: { $0.id == id }) else { return nil }
        let records = resolvedDeviceCurationRecords(state)
        let entries = try playlist.entries.map { entry in
            guard let record = records[entry.recordingID] else { throw DevicePlaylistError.missingRecording }
            return DevicePlaylistResolvedEntry(id: entry.id, record: record)
        }
        return .init(playlist: playlist, entries: entries, canUndo: state.playlistJournal.contains(where: { $0.playlistID == id }))
    }

    /// Local committed undo history, including deleted playlists; no remote delivery claim.
    public func devicePlaylistJournal(in library: DeviceLibraryID) throws -> [DevicePlaylistOperation] {
        try deviceCurationState(in: library).playlistJournal
    }

    /// Creates one fresh occurrence per recording, preserving incoming order and repeats.
    @discardableResult public func createDevicePlaylist(title: String, recordings: [LocalMusicID] = [], in library: DeviceLibraryID) throws -> DevicePlaylist {
        try Task.checkCancellation()
        var state = try deviceCurationState(in: library)
        let title = try DevicePlaylist.normalizedTitle(title)
        guard recordings.count <= DevicePlaylist.maximumEntries else { throw DevicePlaylistError.invalidPlaylist }
        try validateDeviceAdditions(recordings, state: state)
        let date = Date.now
        let playlist = DevicePlaylist(id: .init(libraryID: library, rawValue: UUID()), title: title,
                                      entries: recordings.map { .init(recordingID: $0) }, updatedAt: date)
        try playlist.validate()
        state.playlists.append(playlist)
        state.playlistJournal.append(.init(playlistID: playlist.id, base: nil, baseIndex: nil, intent: .create, createdAt: date, createdPlaylist: playlist))
        try commitDeviceCuration(state)
        return playlist
    }

    /// Commits a complete occurrence edit and recoverable base together. No-ops do not write.
    @discardableResult public func editDevicePlaylist(_ id: DevicePlaylistID, in library: DeviceLibraryID, intent: DevicePlaylistIntent) throws -> DevicePlaylist? {
        try Task.checkCancellation()
        var state = try deviceCurationState(in: library, playlistID: id)
        guard let index = state.playlists.firstIndex(where: { $0.id == id }) else { throw DevicePlaylistError.missingPlaylist }
        let base = state.playlists[index]
        let normalizedIntent: DevicePlaylistIntent
        switch intent {
        case .create: throw DevicePlaylistError.invalidPlaylist
        case .rename(let title): normalizedIntent = .rename(try DevicePlaylist.normalizedTitle(title))
        case .append(let entries):
            guard entries.count <= DevicePlaylist.maximumEntries - base.entries.count else { throw DevicePlaylistError.invalidPlaylist }
            try validateDeviceAdditions(entries.map(\.recordingID), state: state)
            normalizedIntent = intent
        default: normalizedIntent = intent
        }
        let date = Date.now
        let edited = try base.applying(normalizedIntent, at: date)
        if edited == base { return base }
        if let edited { state.playlists[index] = edited } else { state.playlists.remove(at: index) }
        state.playlistJournal.append(.init(playlistID: id, base: base, baseIndex: index, intent: normalizedIntent, createdAt: date))
        try commitDeviceCuration(state)
        return edited
    }

    /// Pops this playlist's latest edit; deletion undo restores its former position where possible.
    @discardableResult public func undoDevicePlaylistEdit(_ id: DevicePlaylistID, in library: DeviceLibraryID) throws -> DevicePlaylist? {
        try Task.checkCancellation()
        var state = try deviceCurationState(in: library, playlistID: id)
        guard let operationIndex = state.playlistJournal.lastIndex(where: { $0.playlistID == id }) else {
            return state.playlists.first(where: { $0.id == id })
        }
        let operation = state.playlistJournal[operationIndex]
        if let base = operation.base {
            if let index = state.playlists.firstIndex(where: { $0.id == id }) { state.playlists[index] = base }
            else { state.playlists.insert(base, at: min(operation.baseIndex ?? state.playlists.count, state.playlists.count)) }
        } else { state.playlists.removeAll { $0.id == id } }
        state.playlistJournal.remove(at: operationIndex)
        try commitDeviceCuration(state)
        return operation.base
    }

    /// Exact-scope JSON backup contains ordered IDs and original SHA, never media paths or bytes.
    public func exportDevicePlaylist(_ id: DevicePlaylistID, in library: DeviceLibraryID) throws -> Data {
        let state = try deviceCurationState(in: library, playlistID: id)
        guard let playlist = state.playlists.first(where: { $0.id == id }) else { throw DevicePlaylistError.missingPlaylist }
        let records = Dictionary(uniqueKeysWithValues: state.records.map { ($0.id, $0) })
        let entries = try playlist.entries.map { entry in
            guard let record = records[entry.recordingID] else { throw DevicePlaylistError.missingRecording }
            return DevicePlaylistBackup.Entry(id: entry.id, recordingID: record.id, originalSHA256: record.originalSHA256)
        }
        let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data: Data
        do { data = try encoder.encode(DevicePlaylistBackup(kind: "device-playlist", version: 1, playlistID: id, title: playlist.title, entries: entries)) }
        catch { throw DevicePlaylistError.invalidBackup }
        guard data.count <= DevicePlaylistBackup.maximumBytes else { throw DevicePlaylistError.invalidBackup }
        return data
    }

    /// Keeps unresolved rows interleaved in authored order; equal hashes alone never choose a target.
    public func previewDevicePlaylistImport(_ data: Data, in library: DeviceLibraryID) throws -> DevicePlaylistImportPreview {
        let state = try deviceCurationState(in: library)
        let backup = try decodeDevicePlaylistBackup(data)
        guard backup.playlistID.libraryID == library else { throw DevicePlaylistError.invalidLibrary }
        let records = resolvedDeviceCurationRecords(state)
        let rows = backup.entries.map { entry -> DevicePlaylistImportRow in
            let reason: DevicePlaylistImportUnresolvedReason?
            if entry.recordingID.libraryID != library { reason = .foreignLibrary }
            else if let record = records[entry.recordingID] {
                if record.availability == .removed { reason = .removedRecording }
                else if record.originalSHA256 != entry.originalSHA256 { reason = .changedOriginal }
                else if record.availability == .missing { reason = .missingOriginal }
                else { reason = nil }
            } else { reason = .missingRecording }
            return .init(id: entry.id, sourceRecordingID: entry.recordingID, originalSHA256: entry.originalSHA256,
                         matchedRecordingID: reason == nil ? entry.recordingID : nil, unresolvedReason: reason)
        }
        return .init(title: backup.title, rows: rows)
    }

    /// Revalidates original backup bytes now, then atomically creates a new playlist with fresh occurrences.
    @discardableResult public func importDevicePlaylist(_ data: Data, title: String? = nil, in library: DeviceLibraryID) throws -> DevicePlaylist {
        try Task.checkCancellation()
        let preview = try previewDevicePlaylistImport(data, in: library)
        guard preview.unresolvedCount == 0 else { throw DevicePlaylistError.unresolvedImport(preview.unresolvedCount) }
        let recordings = try preview.rows.map { row in
            guard let id = row.matchedRecordingID else { throw DevicePlaylistError.invalidBackup }
            return id
        }
        return try createDevicePlaylist(title: title ?? preview.title, recordings: recordings, in: library)
    }

    private func deviceCurationState(in library: DeviceLibraryID, playlistID: DevicePlaylistID? = nil) throws -> DeviceMusicLibraryState {
        guard let state = manifest.deviceMusic, state.id == library,
              playlistID == nil || playlistID?.libraryID == library else { throw DevicePlaylistError.invalidLibrary }
        return state
    }
    private func validateDeviceAdditions(_ recordings: [LocalMusicID], state: DeviceMusicLibraryState) throws {
        let registered = Set(state.records.filter { $0.availability != .removed }.map(\.id))
        guard recordings.allSatisfy({ $0.libraryID == state.id }) else { throw DevicePlaylistError.invalidLibrary }
        guard recordings.allSatisfy(registered.contains) else { throw DevicePlaylistError.missingRecording }
    }
    private func commitDeviceCuration(_ state: DeviceMusicLibraryState) throws {
        try Task.checkCancellation()
        var next = manifest; next.deviceMusic = state
        do { try commit(next) } catch { throw DevicePlaylistError.storageFailure }
    }
    private func resolvedDeviceCurationRecords(_ state: DeviceMusicLibraryState) -> [LocalMusicID: LocalMusicRecord] {
        // One registry listing resolves actual current availability; removed records retain tombstone metadata.
        var records = Dictionary(uniqueKeysWithValues: state.records.map { ($0.id, $0) })
        for record in localMusic(in: state.id) { records[record.id] = record }
        return records
    }
    private func decodeDevicePlaylistBackup(_ data: Data) throws -> DevicePlaylistBackup {
        struct Header: Decodable { let kind: String; let version: Int }
        guard !data.isEmpty, data.count <= DevicePlaylistBackup.maximumBytes else { throw DevicePlaylistError.invalidBackup }
        let header: Header
        do { header = try JSONDecoder().decode(Header.self, from: data) } catch { throw DevicePlaylistError.invalidBackup }
        guard header.kind == "device-playlist" else { throw DevicePlaylistError.invalidBackup }
        guard header.version == 1 else { throw DevicePlaylistError.unsupportedBackupVersion }
        let backup: DevicePlaylistBackup
        do { backup = try JSONDecoder().decode(DevicePlaylistBackup.self, from: data) } catch { throw DevicePlaylistError.invalidBackup }
        guard (try? DevicePlaylist.normalizedTitle(backup.title)) == backup.title,
              backup.entries.count <= DevicePlaylist.maximumEntries,
              Set(backup.entries.map(\.id)).count == backup.entries.count,
              backup.entries.allSatisfy({ $0.recordingID.libraryID == backup.playlistID.libraryID && LocalMusicRecord.isSHA256($0.originalSHA256) }) else { throw DevicePlaylistError.invalidBackup }
        return backup
    }
}
