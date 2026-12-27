import Foundation
import RevAMPedDomain

struct StoredListeningList: Codable, Sendable {
    struct Contents: Codable, Equatable, Sendable {
        var title: String
        var entries: [ListeningOccurrence]
    }
    let id: ListeningCollectionID
    var revision = UUID()
    var contents: Contents
    var previous: Contents?

    var summary: ListeningCollectionSummary {
        .init(id: id, revision: revision, title: contents.title, count: contents.entries.count, canUndo: previous != nil)
    }
}

struct StoredListeningSession: Codable, Sendable {
    let revision: UUID
    let session: ListeningSession
}

struct ListeningShelf: Codable, Sendable {
    var schema = 1
    var lists: [StoredListeningList] = []
    var sessions: [StoredListeningSession] = []

    func validate(library: DeviceLibraryID?) throws {
        guard schema == 1, lists.count <= 512, sessions.count <= 64,
              Set(lists.map(\.id.rawValue)).count == lists.count,
              Set(sessions.map(\.session.owner)).count == sessions.count else {
            throw ListeningCollectionError.invalid
        }
        var count = 0
        func admit(_ rows: [ListeningOccurrence], owner: ListeningCollectionOwner) throws {
            if case .device(let device) = owner, device != library { throw ListeningCollectionError.invalid }
            count += rows.count
            guard count <= 100_000 else { throw ListeningCollectionError.invalid }
            try ListeningOccurrence.validate(rows, owner: owner)
            for entry in rows {
                if case .device(let id) = entry.reference.recordingID, id.libraryID != library {
                    throw ListeningCollectionError.invalid
                }
            }
        }
        for list in lists {
            for contents in [list.contents, list.previous].compactMap({ $0 }) {
                guard try ListeningCollectionSummary.normalizedTitle(contents.title) == contents.title else {
                    throw ListeningCollectionError.invalid
                }
                try admit(contents.entries, owner: list.id.owner)
            }
        }
        for stored in sessions { try admit(stored.session.entries, owner: stored.session.owner) }
    }
}

extension StoreManifest {
    func validateListeningShelf() throws {
        guard (version == 3) == (listeningShelf != nil) else { throw LibraryStoreError.unsupportedVersion }
        guard let listeningShelf else { return }
        do { try listeningShelf.validate(library: deviceMusic?.id) }
        catch { throw LibraryStoreError.unsupportedVersion }
    }
}

public struct ListeningCandidate: Hashable, Sendable, Identifiable {
    public let reference: ListeningRecordingReference
    public let track: Track
    public let quality: AudioQuality?
    public let hasTaggedTitle: Bool
    public var id: ListeningRecordingID { reference.recordingID }
}

struct ListeningBinding: Sendable {
    let candidate: ListeningCandidate
    let file: ManagedOriginal
}

/// One immutable, process-local index per Store operation. A private URL
/// never appears in a list, session, picker value or listening reference.
struct ListeningInventory {
    let access: ListeningAccess
    var bindings = [ListeningRecordingID: ListeningBinding]()
    var removed = Set<LocalMusicID>()
    var missing = Set<ListeningRecordingID>()

    func display(_ row: ListeningOccurrence) -> ListeningRow {
        let ref = row.reference
        guard access.includes(ref.recordingID) else { return .init(row, availability: .locked) }
        if case .device(let id) = ref.recordingID, removed.contains(id) {
            return .init(row, availability: .removed)
        }
        if ref.representation.kind == .plexEncoded { return .init(row, availability: .unsupported) }
        guard case .originalContent = ref.representation.evidence else {
            return .init(row, availability: .unknownVersion)
        }
        guard let binding = bindings[ref.recordingID] else {
            let reason: ListeningAvailability
            if case .plex = ref.recordingID, !missing.contains(ref.recordingID) { reason = .needsOriginal }
            else { reason = .missing }
            return .init(row, availability: reason)
        }
        guard binding.candidate.reference == ref else { return .init(row, availability: .unknownVersion) }
        return .init(row, availability: .ready, track: binding.candidate.track)
    }
}

extension LibraryStore {
    func checkListeningAccess(_ access: ListeningAccess, owner: ListeningCollectionOwner? = nil) throws {
        try Task.checkCancellation()
        try requireCurrentManifest()
        guard owner.map(access.includes) ?? true,
              access.device == nil || access.device == manifest.deviceMusic?.id else {
            throw ListeningCollectionError.unavailable
        }
    }

    func listeningInventory(_ access: ListeningAccess, ids: Set<ListeningRecordingID>? = nil) throws -> ListeningInventory {
        try checkListeningAccess(access)
        var result = ListeningInventory(access: access)
        if let device = manifest.deviceMusic, device.id == access.device {
            let originals = Dictionary(uniqueKeysWithValues: device.originals.lazy.filter(\.retained).map { ($0.artifactID, $0) })
            for record in device.records {
                try Task.checkCancellation()
                let id = ListeningRecordingID.device(record.id)
                if let ids, !ids.contains(id) { continue }
                if record.availability == .removed {
                    result.removed.insert(record.id)
                    continue
                }
                guard record.isValid, let file = originals[record.artifactID],
                      file.recordingID == record.id, file.sha256 == record.originalSHA256, file.bytes == record.bytes,
                      let original = try? VerifiedOriginalContentID(sha256: file.sha256, bytes: file.bytes),
                      let url = try? listedLocalMusicURL(file) else {
                    result.missing.insert(id)
                    continue
                }
                let ref = try ListeningRecordingReference(recordingID: id, representation: .deviceOriginal(evidence: .originalContent(original)))
                let candidate = ListeningCandidate(reference: ref, track: record.track, quality: record.sourceFormat,
                                                   hasTaggedTitle: record.metadata.title != nil)
                result.bindings[id] = .init(candidate: candidate,
                    file: .init(artifactID: file.artifactID, filename: file.filename, url: url,
                                bytes: file.bytes, sha256: file.sha256, modificationDate: nil))
            }
        }
        if let person = access.principal, let scope = access.selected {
            var seen = Set<ListeningRecordingID>()
            for item in manifest.artifacts where !item.retentionIDs.isEmpty {
                try Task.checkCancellation()
                let media = item.item.id
                guard media.account.utf8.elementsEqual(person.personID.utf8),
                      media.server.utf8.elementsEqual(scope.server.utf8), media.library.utf8.elementsEqual(scope.library.utf8),
                      let remote = try? PlexListeningRecording(principal: person, serverMachineID: media.server,
                                                               libraryID: media.library, recordingKey: media.key) else { continue }
                let id = ListeningRecordingID.plex(remote)
                if let ids, !ids.contains(id) { continue }
                guard seen.insert(id).inserted, item.hasStoredOriginalProof, let track = item.item.retainedEdition,
                      let proof = try? VerifiedOriginalContentID(sha256: item.sha256, bytes: item.item.bytes),
                      let ref = try? ListeningRecordingReference(recordingID: id, representation:
                            .plexOriginal(partID: item.sourcePartID, evidence: .originalContent(proof))),
                      let url = try? listedURL(item) else {
                    result.bindings[id] = nil
                    result.missing.insert(id)
                    continue
                }
                let candidate = ListeningCandidate(reference: ref, track: track, quality: item.item.storedAudioQuality,
                                                   hasTaggedTitle: true)
                result.bindings[id] = .init(candidate: candidate,
                    file: .init(artifactID: item.item.artifactID, filename: item.filename, url: url,
                                bytes: item.item.bytes, sha256: item.sha256, modificationDate: nil))
            }
        }
        return result
    }

    public func listeningCandidates(in access: ListeningAccess) throws -> [ListeningCandidate] {
        let index = try listeningInventory(access)
        return index.bindings.values.map(\.candidate).sorted { lhs, rhs in
            let a = lhs.track, b = rhs.track
            if a.artist != b.artist { return a.artist.localizedStandardCompare(b.artist) == .orderedAscending }
            if a.album != b.album { return a.album.localizedStandardCompare(b.album) == .orderedAscending }
            if a.discNumber != b.discNumber { return (a.discNumber ?? .max) < (b.discNumber ?? .max) }
            if a.trackNumber != b.trackNumber { return (a.trackNumber ?? .max) < (b.trackNumber ?? .max) }
            if a.title != b.title { return a.title.localizedStandardCompare(b.title) == .orderedAscending }
            return (a.id.account, a.id.key) < (b.id.account, b.id.key)
        }
    }

    func validateAdditions(_ entries: [ListeningOccurrence], access: ListeningAccess) throws {
        guard entries.count <= ListeningOccurrence.maximumCount else { throw ListeningCollectionError.invalid }
        if entries.isEmpty { return }
        let index = try listeningInventory(access, ids: Set(entries.map(\.reference.recordingID)))
        guard entries.allSatisfy({ index.display($0).availability == .ready }) else {
            throw ListeningCollectionError.incomplete
        }
    }

    func commitListening(_ shelf: ListeningShelf, allowUpgrade: Bool) throws {
        try Task.checkCancellation()
        guard manifest.listeningShelf != nil || allowUpgrade else { throw ListeningCollectionError.upgradeRequired }
        try shelf.validate(library: manifest.deviceMusic?.id)
        var next = manifest
        next.version = 3
        next.listeningShelf = shelf
        try commit(next)
    }

    public func listeningListsNeedUpgrade(in access: ListeningAccess) throws -> Bool {
        try checkListeningAccess(access)
        return manifest.listeningShelf == nil
    }

    public func listeningCollections(owner: ListeningCollectionOwner, in access: ListeningAccess) throws -> [ListeningCollectionSummary] {
        try checkListeningAccess(access, owner: owner)
        return manifest.listeningShelf?.lists.filter { $0.id.owner == owner }.map(\.summary) ?? []
    }

    public func listeningCollection(_ id: ListeningCollectionID, in access: ListeningAccess) throws -> ListeningCollectionSnapshot {
        try checkListeningAccess(access, owner: id.owner)
        guard let list = manifest.listeningShelf?.lists.first(where: { $0.id == id }) else {
            throw ListeningCollectionError.unavailable
        }
        let index = try listeningInventory(access, ids: Set(list.contents.entries.map(\.reference.recordingID)))
        return .init(summary: list.summary, rows: list.contents.entries.map(index.display))
    }
}

extension LibraryStore {
    /// Owners and occurrences are minted here. An old delete sheet therefore
    /// cannot address a newly created list even if its title and songs match.
    @discardableResult
    public func createListeningCollection(title: String, owner: ListeningCollectionOwner,
                                          references: [ListeningRecordingReference], in access: ListeningAccess,
                                          allowUpgrade: Bool = false) throws -> ListeningCollectionSummary {
        try checkListeningAccess(access, owner: owner)
        let title = try ListeningCollectionSummary.normalizedTitle(title)
        guard references.count <= ListeningOccurrence.maximumCount else { throw ListeningCollectionError.invalid }
        let entries = references.map { ListeningOccurrence(reference: $0) }
        try ListeningOccurrence.validate(entries, owner: owner)
        try validateAdditions(entries, access: access)
        let list = StoredListeningList(id: .init(owner: owner), contents: .init(title: title, entries: entries))
        var shelf = manifest.listeningShelf ?? .init()
        shelf.lists.append(list)
        try commitListening(shelf, allowUpgrade: allowUpgrade)
        return list.summary
    }

    @discardableResult
    public func editListeningCollection(_ expected: ListeningCollectionSummary, change: ListeningEdit,
                                        in access: ListeningAccess) throws -> ListeningCollectionSummary {
        try checkListeningAccess(access, owner: expected.id.owner)
        guard var shelf = manifest.listeningShelf, let index = shelf.lists.firstIndex(where: { $0.id == expected.id }),
              shelf.lists[index].summary == expected else { throw ListeningCollectionError.stale }
        var value = shelf.lists[index].contents
        let before = value
        var remember = true
        switch change {
        case .rename(let name): value.title = try ListeningCollectionSummary.normalizedTitle(name)
        case .append(let references):
            guard references.count <= ListeningOccurrence.maximumCount - value.entries.count else {
                throw ListeningCollectionError.invalid
            }
            let additions = references.map { ListeningOccurrence(reference: $0) }
            try validateAdditions(additions, access: access)
            value.entries.append(contentsOf: additions)
        case .remove(let id):
            guard let offset = value.entries.firstIndex(where: { $0.id == id }) else { throw ListeningCollectionError.stale }
            value.entries.remove(at: offset)
        case .move(let id, let anchor):
            guard anchor != id, let offset = value.entries.firstIndex(where: { $0.id == id }) else {
                throw ListeningCollectionError.stale
            }
            let entry = value.entries.remove(at: offset)
            if let anchor {
                guard let destination = value.entries.firstIndex(where: { $0.id == anchor }) else {
                    throw ListeningCollectionError.stale
                }
                value.entries.insert(entry, at: destination)
            } else { value.entries.append(entry) }
        case .undo:
            guard let previous = shelf.lists[index].previous else { throw ListeningCollectionError.stale }
            value = previous
            remember = false
        }
        guard value != before else { return expected }
        try ListeningOccurrence.validate(value.entries, owner: expected.id.owner)
        shelf.lists[index].previous = remember ? before : nil
        shelf.lists[index].contents = value
        shelf.lists[index].revision = UUID()
        try commitListening(shelf, allowUpgrade: false)
        return shelf.lists[index].summary
    }

    public func deleteListeningCollection(_ expected: ListeningCollectionSummary, in access: ListeningAccess) throws {
        try checkListeningAccess(access, owner: expected.id.owner)
        guard var shelf = manifest.listeningShelf, let index = shelf.lists.firstIndex(where: { $0.summary == expected }) else {
            throw ListeningCollectionError.stale
        }
        shelf.lists.remove(at: index)
        try commitListening(shelf, allowUpgrade: false)
    }
}
