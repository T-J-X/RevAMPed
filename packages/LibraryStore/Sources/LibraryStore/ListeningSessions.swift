#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif
import Foundation
import RevAMPedDomain

public struct ListeningSessionSnapshot: Equatable, Sendable {
    public let revision: UUID
    public let rows: [ListeningRow]
    public let currentID: UUID?
    public let position: Double
    public let repeatMode: ListeningRepeat
    public let originalOrder: [UUID]?
}

/// An ordered, verified selection. The resolver still needs a current
/// principal, presentation epoch and a fresh lease for each occurrence.
public struct ListeningSelection: Sendable {
    public let session: ListeningSession
    public let recordings: [ListeningCandidate]
}

extension LibraryStore {
    public func listeningSession(owner: ListeningCollectionOwner, in access: ListeningAccess) throws -> ListeningSessionSnapshot? {
        try checkListeningAccess(access, owner: owner)
        guard let stored = manifest.listeningShelf?.sessions.first(where: { $0.session.owner == owner }) else { return nil }
        let value = stored.session
        let index = try listeningInventory(access, ids: Set(value.entries.map(\.reference.recordingID)))
        return .init(revision: stored.revision, rows: value.entries.map(index.display), currentID: value.currentID,
                     position: value.position, repeatMode: value.repeatMode, originalOrder: value.originalOrder)
    }

    /// A nil revision means create only. Existing occurrences may become
    /// missing and must remain visible. Never rebind an existing UUID.
    @discardableResult
    public func saveListeningSession(_ value: ListeningSession, replacing revision: UUID?,
                                     in access: ListeningAccess, allowUpgrade: Bool = false) throws -> UUID {
        try checkListeningAccess(access, owner: value.owner)
        var shelf = manifest.listeningShelf ?? .init()
        let index = shelf.sessions.firstIndex { $0.session.owner == value.owner }
        guard index.map({ shelf.sessions[$0].revision }) == revision else { throw ListeningCollectionError.stale }
        let existing = index.map { shelf.sessions[$0].session.entries } ?? []
        let prior = Dictionary(uniqueKeysWithValues: existing.map { ($0.id, $0.reference) })
        var additions = [ListeningOccurrence]()
        for row in value.entries {
            guard access.includes(row.reference.recordingID) else { throw ListeningCollectionError.unavailable }
            if let original = prior[row.id] {
                guard original == row.reference else { throw ListeningCollectionError.stale }
            } else { additions.append(row) }
        }
        try validateAdditions(additions, access: access)
        if let index, shelf.sessions[index].session == value { return shelf.sessions[index].revision }
        let stored = StoredListeningSession(revision: UUID(), session: value)
        if let index { shelf.sessions[index] = stored }
        else { shelf.sessions.append(stored) }
        try commitListening(shelf, allowUpgrade: allowUpgrade)
        return stored.revision
    }

    public func clearListeningSession(owner: ListeningCollectionOwner, revision: UUID, in access: ListeningAccess) throws {
        try checkListeningAccess(access, owner: owner)
        guard var shelf = manifest.listeningShelf, let index = shelf.sessions.firstIndex(where: {
            $0.session.owner == owner && $0.revision == revision
        }) else { throw ListeningCollectionError.stale }
        shelf.sessions.remove(at: index)
        try commitListening(shelf, allowUpgrade: false)
    }

    /// Counts unique originals only. A complete count still needs the
    /// final identity, revision and file stamp checks before dispatch.
    public typealias ListeningProgress = @Sendable (_ completed: Int, _ total: Int) async -> Void

    /// Mint new queue UUIDs. Editing or revisiting a list cannot resurrect
    /// controller receipts from an earlier performance of the same list.
    public func prepareListeningCollection(_ expected: ListeningCollectionSummary, startingAt occurrence: UUID,
                                           in access: ListeningAccess, progress: ListeningProgress? = nil) async throws -> ListeningSelection {
        try checkListeningAccess(access, owner: expected.id.owner)
        guard let list = manifest.listeningShelf?.lists.first(where: { $0.summary == expected }),
              let current = list.contents.entries.firstIndex(where: { $0.id == occurrence }) else {
            throw ListeningCollectionError.stale
        }
        let rows = list.contents.entries.map { ListeningOccurrence(reference: $0.reference) }
        let session = try ListeningSession(owner: list.id.owner, entries: rows, currentID: rows[current].id)
        let selection = try await verifiedListeningSelection(session, in: access, progress: progress)
        guard manifest.listeningShelf?.lists.contains(where: { $0.summary == expected }) == true else {
            throw ListeningCollectionError.stale
        }
        return selection
    }

    public func prepareListeningSession(owner: ListeningCollectionOwner, revision: UUID,
                                        in access: ListeningAccess, progress: ListeningProgress? = nil) async throws -> ListeningSelection {
        try checkListeningAccess(access, owner: owner)
        guard let stored = manifest.listeningShelf?.sessions.first(where: {
            $0.session.owner == owner && $0.revision == revision
        }) else { throw ListeningCollectionError.stale }
        let selection = try await verifiedListeningSelection(stored.session, in: access, progress: progress)
        guard manifest.listeningShelf?.sessions.contains(where: {
            $0.session.owner == owner && $0.revision == revision
        }) == true else { throw ListeningCollectionError.stale }
        return selection
    }

    /// Check the complete selection before the caller touches its current queue.
    /// Validate each unique managed file once off the Store actor, then recheck
    /// every identity and file stamp. Unrelated queue saves can proceed.
    private func verifiedListeningSelection(_ session: ListeningSession, in access: ListeningAccess,
                                            progress: ListeningProgress?) async throws -> ListeningSelection {
        try Task.checkCancellation()
        let ids = Set(session.entries.map(\.reference.recordingID))
        let index = try listeningInventory(access, ids: ids)
        var ordered = [ListeningCandidate]()
        var files = [String: ManagedOriginal]()
        for row in session.entries {
            guard let binding = index.bindings[row.reference.recordingID],
                  binding.candidate.reference == row.reference else { throw ListeningCollectionError.incomplete }
            let file = binding.file
            if let prior = files[file.filename], prior.bytes != file.bytes || prior.sha256 != file.sha256 {
                throw ListeningCollectionError.incomplete
            }
            files[file.filename] = file
            ordered.append(binding.candidate)
        }
        try Task.checkCancellation()
        await progress?(0, files.count)
        // Bound the number of actor hops even for a large library.
        let stride = max(1, (files.count + 99) / 100)
        let control = ManagedOriginalControl()
        var stamps: [String: stat] = [:]
        for file in files.values {
            try Task.checkCancellation()
            var before = stat()
            guard lstat(file.url.path, &before) == 0, (before.st_mode & S_IFMT) == S_IFREG,
                  before.st_nlink == 1, before.st_size == file.bytes else { throw ListeningCollectionError.incomplete }
            do { try await file.validate(control: control) }
            catch {
                try Task.checkCancellation()
                throw ListeningCollectionError.incomplete
            }
            stamps[file.filename] = before
            if stamps.count == files.count || stamps.count.isMultiple(of: stride) {
                await progress?(stamps.count, files.count)
            }
        }
        try Task.checkCancellation()
        try checkListeningAccess(access, owner: session.owner)
        let current = try listeningInventory(access, ids: ids)
        for id in ids {
            guard let prior = index.bindings[id], let now = current.bindings[id],
                  prior.candidate == now.candidate, prior.file.artifactID == now.file.artifactID,
                  prior.file.url == now.file.url else { throw ListeningCollectionError.stale }
        }
        for file in files.values {
            var now = stat()
            guard let stamp = stamps[file.filename], lstat(file.url.path, &now) == 0, ManagedOriginal.sameFile(stamp, now)
            else { throw ListeningCollectionError.stale }
        }
        try Task.checkCancellation()
        return .init(session: session, recordings: ordered)
    }

    /// Validate the logical owner, actual part and full original in this
    /// actor turn. No title, hash-only mapping, network or provider fallback.
    public func acquireListeningLease(for reference: ListeningRecordingReference, matching track: Track,
                                      in access: ListeningAccess) throws -> (id: UUID, url: URL) {
        try checkListeningAccess(access)
        guard access.includes(reference.recordingID) else { throw ListeningCollectionError.unavailable }
        let inventory = try listeningInventory(access, ids: [reference.recordingID])
        guard let binding = inventory.bindings[reference.recordingID], binding.candidate.reference == reference,
              binding.candidate.track == track else { throw ListeningCollectionError.incomplete }
        let lease: (id: UUID, url: URL)?
        switch reference.recordingID {
        case .device(let local):
            lease = try acquireLocalMusicPlaybackLease(for: local, in: local.libraryID)
        case .plex:
            lease = try acquirePlaybackLease(matching: track)
        }
        guard let lease else { throw ListeningCollectionError.incomplete }
        guard lease.id == binding.file.artifactID, lease.url == binding.file.url else {
            try releasePlaybackLease(lease.id)
            throw ListeningCollectionError.stale
        }
        return lease
    }
}
