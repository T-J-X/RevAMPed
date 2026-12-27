#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif
import Foundation
import RevAMPedDomain

/// Attributed original lengths within the selected scope. Filesystem allocation,
/// caches and private owners in other libraries are deliberately not inferred.
public struct OriginalStorageSummary: Equatable, Sendable {
    public let songs: Int
    public let files: Int
    public let logicalBytes: Int64
    public let fileBytes: Int64
    public let possibleDuplicateFiles: Int
    public let possibleDuplicateBytes: Int64
}

/// A settings confirmation belongs to exactly the store snapshot it reviewed.
/// No hash, file path or account identifier is exposed through this value.
public struct OriginalStorageReview: Sendable, CustomStringConvertible, CustomReflectable {
    public let summary: OriginalStorageSummary
    public let includesDevice: Bool
    fileprivate let revision: UUID
    fileprivate let context: MusicLibraryContext
    fileprivate let device: DeviceLibraryID?
    public var description: String { "OriginalStorageReview(details redacted)" }
    public var customMirror: Mirror { Mirror(self, children: ["state": description]) }
}

public struct OriginalStorageResult: Equatable, Sendable {
    public let before: OriginalStorageSummary
    public let after: OriginalStorageSummary
    public let verifiedFiles: Int
    public let removedFiles: Int
    /// Includes only verified obsolete files actually unlinked in this run.
    /// Filesystem compression and snapshots can change the free space gained.
    public let removedFileBytes: Int64
}

public enum OriginalStorageError: Error, LocalizedError, Equatable, Sendable {
    case busy, changed, unavailable
    public var errorDescription: String? {
        switch self {
        case .busy: "A music file is in use. Try again when playback and transfers have finished."
        case .changed: "Your library changed during verification. Check for duplicates again."
        case .unavailable: "A copy could not be verified. Check the saved originals and try again."
        }
    }
}

private struct RetainedContent: Hashable, Sendable {
    let digest: String
    let bytes: Int64
    // Preserve the native decoder's file-type hint. No format conversion or
    // matching by title, duration, path, length alone or server validator.
    let suffix: String
}

private struct RetainedFile: Hashable, Sendable {
    let id: UUID
    let name: String
    let content: RetainedContent

    init(_ id: UUID, _ filename: String, _ sha256: String, _ bytes: Int64) {
        self.id = id
        name = filename
        content = .init(digest: sha256, bytes: bytes,
                        suffix: String(filename.split(separator: ".", omittingEmptySubsequences: false).last ?? ""))
    }

    var isValid: Bool {
        let suffix = content.suffix
        return content.bytes > 0 && LocalMusicRecord.isSHA256(content.digest) &&
            !suffix.isEmpty && suffix.utf8.count <= 8 &&
            suffix.utf8.allSatisfy { (48...57).contains($0) || (97...122).contains($0) } &&
            name == id.uuidString + "." + suffix
    }
}

private extension ArtifactRecord {
    var file: RetainedFile { .init(fileID, filename, sha256, item.bytes) }
}

extension ArtifactRecord {
    var hasStoredOriginalProof: Bool {
        guard item.quality == .original, !sourcePartID.isEmpty, !sourcePath.isEmpty,
              let part = item.track.parts.first, item.track.parts.count == 1 else { return false }
        return sourcePartID.utf8.elementsEqual(part.id.utf8) && sourcePath.utf8.elementsEqual(part.path.utf8) &&
            sourceSize == part.size && (sourceSize == nil || sourceSize == item.bytes)
    }
}

private extension DeviceOriginalRecord {
    var file: RetainedFile { .init(fileID, filename, sha256, bytes) }
}

extension StoreManifest {
    var boundOriginalFilenames: Set<String> {
        Set(artifacts.map(\.filename) + (deviceMusic?.originals.map(\.filename) ?? []))
    }

    /// In v2 each logical record carries a binding. A file ID denotes one
    /// canonical safe name, content hash and exact length, even after the
    /// record which originally created that name is removed.
    func validateRetainedAssets() throws {
        let local = deviceMusic?.originals ?? []
        if version == 1 || (version == 3 && retainedAssetsVersion == nil) {
            guard retainedAssetsVersion == nil,
                  !artifacts.contains(where: { $0.sharedAssetID != nil }),
                  !local.contains(where: { $0.sharedAssetID != nil }) else { throw LibraryStoreError.invalidManifest }
            return
        }
        guard (version == 2 || version == 3), retainedAssetsVersion == 1 else { throw LibraryStoreError.unsupportedVersion }
        var ids = Set<UUID>()
        var files = [UUID: RetainedFile]()
        func register(_ id: UUID, _ file: RetainedFile) throws {
            guard ids.insert(id).inserted, file.isValid,
                  files[file.id].map({ $0 == file }) ?? true else { throw LibraryStoreError.invalidManifest }
            files[file.id] = file
        }
        for record in artifacts {
            if record.sharedAssetID != nil && !record.hasStoredOriginalProof { throw LibraryStoreError.invalidManifest }
            try register(record.item.artifactID, record.file)
        }
        for record in local { try register(record.artifactID, record.file) }
    }
}

private struct OriginalStoragePlan {
    let files: Set<RetainedFile>
    let bindings: [UUID: RetainedFile]
    let replacements: [UUID: RetainedFile]
    let summary: OriginalStorageSummary

    init(_ manifest: StoreManifest, context: MusicLibraryContext, includingDevice device: DeviceLibraryID?) throws {
        var chosen = [UUID: RetainedFile]()
        var all = Set<RetainedFile>()
        var logicalBytes: Int64 = 0
        func add(_ id: UUID, _ file: RetainedFile) throws {
            guard file.isValid, chosen[id] == nil,
                  logicalBytes <= Int64.max - file.content.bytes else { throw OriginalStorageError.unavailable }
            logicalBytes += file.content.bytes
            chosen[id] = file
            all.insert(file)
        }
        let local: DeviceLibraryID?
        switch context {
        case .device(let library):
            guard device == nil else { throw LibraryStoreError.invalidScope }
            local = library
        case .plex(let scope):
            guard !scope.account.isEmpty, !scope.server.isEmpty, !scope.library.isEmpty else {
                throw LibraryStoreError.invalidScope
            }
            local = device
            for record in manifest.artifacts {
                let id = record.item.id
                guard id.account.utf8.elementsEqual(scope.account.utf8),
                      id.server.utf8.elementsEqual(scope.server.utf8),
                      id.library.utf8.elementsEqual(scope.library.utf8),
                      !record.retentionIDs.isEmpty, record.hasStoredOriginalProof else { continue }
                try add(record.item.artifactID, record.file)
            }
        }
        if let local {
            guard let state = manifest.deviceMusic, state.id == local else { throw LibraryStoreError.invalidScope }
            for original in state.originals where original.retained { try add(original.artifactID, original.file) }
        }
        var replace = [UUID: RetainedFile]()
        var inspect = Set<RetainedFile>()
        var possible: Int64 = 0
        for group in Dictionary(grouping: all, by: \.content).values where group.count > 1 {
            guard let keeper = group.min(by: { $0.name < $1.name }) else { continue }
            for file in group {
                inspect.insert(file)
                if file != keeper {
                    replace[file.id] = keeper
                    possible += file.content.bytes
                }
            }
        }
        files = inspect
        replacements = replace
        bindings = chosen
        summary = .init(songs: chosen.count, files: all.count, logicalBytes: logicalBytes,
                        fileBytes: all.reduce(0) { $0 + $1.content.bytes },
                        possibleDuplicateFiles: replace.count, possibleDuplicateBytes: possible)
    }

    func applying(to manifest: StoreManifest) throws -> StoreManifest {
        var next = manifest
        next.version = max(2, next.version)
        next.retainedAssetsVersion = 1
        // Also preflight every legacy binding before changing anything. This
        // prevents inconsistent filenames or colliding logical IDs migrating.
        try next.validateRetainedAssets()
        for i in next.artifacts.indices {
            let id = next.artifacts[i].item.artifactID
            guard let old = bindings[id], let new = replacements[old.id] else { continue }
            next.artifacts[i].filename = new.name
            next.artifacts[i].sharedAssetID = new.id
        }
        if var state = next.deviceMusic {
            for i in state.originals.indices {
                let id = state.originals[i].artifactID
                guard let old = bindings[id], let new = replacements[old.id] else { continue }
                state.originals[i].filename = new.name
                state.originals[i].sharedAssetID = new.id
            }
            next.deviceMusic = state
        }
        try next.validateRetainedAssets()
        return next
    }
}

extension LibraryStore {
    func uniqueRetainedBytes(for tracks: [OfflineTrack]) -> Int64 {
        let available = Set(tracks.map(\.artifactID))
        var seen = Set<UUID>()
        var bytes: Int64 = 0
        for record in manifest.artifacts where available.contains(record.item.artifactID) && seen.insert(record.fileID).inserted {
            let size = record.item.bytes
            if size > 0 { bytes += min(size, Int64.max - bytes) }
        }
        return bytes
    }

    public func originalStorageSummary(for context: MusicLibraryContext,
                                       includingDevice: DeviceLibraryID? = nil) throws -> OriginalStorageSummary {
        try requireCurrentManifest()
        return try OriginalStoragePlan(manifest, context: context, includingDevice: includingDevice).summary
    }

    public func reviewOriginalStorage(for context: MusicLibraryContext,
                                      includingDevice: DeviceLibraryID? = nil) throws -> OriginalStorageReview {
        let summary = try originalStorageSummary(for: context, includingDevice: includingDevice)
        return .init(summary: summary, includesDevice: includingDevice != nil,
                     revision: manifestRevision, context: context, device: includingDevice)
    }

    /// Explicit maintenance only. The app supplies its current selected source.
    /// File sharing creates no new permission, identity, retention or server request.
    public func optimizeOriginalStorage(_ review: OriginalStorageReview) async throws -> OriginalStorageResult {
        guard manifestRevision == review.revision else { throw OriginalStorageError.changed }
        return try await optimizeOriginalStorage(for: review.context, includingDevice: review.device)
    }

    func optimizeOriginalStorage(for context: MusicLibraryContext,
                                 includingDevice: DeviceLibraryID? = nil) async throws -> OriginalStorageResult {
        try await optimizeOriginalStorage(for: context, includingDevice: includingDevice, afterInspection: {})
    }

    func optimizeOriginalStorage(for context: MusicLibraryContext, includingDevice: DeviceLibraryID?,
                                 afterInspection: @Sendable () async throws -> Void) async throws -> OriginalStorageResult {
        try requireCurrentManifest()
        try Task.checkCancellation()
        guard !isOptimizingOriginals else { throw OriginalStorageError.busy }
        let plan = try OriginalStoragePlan(manifest, context: context, includingDevice: includingDevice)
        guard !plan.files.isEmpty else {
            return .init(before: plan.summary, after: plan.summary, verifiedFiles: 0, removedFiles: 0, removedFileBytes: 0)
        }
        let revision = manifestRevision
        func checkCurrent() throws {
            try Task.checkCancellation()
            try requireCurrentManifest()
            guard revision == manifestRevision else { throw OriginalStorageError.changed }
            guard leases.isEmpty, activeDownloads.isEmpty, activeLocalMusicImport == nil,
                  activeProtectedOfflineSeal == nil else { throw OriginalStorageError.busy }
        }
        try checkCurrent()
        isOptimizingOriginals = true
        defer { isOptimizingOriginals = false }
        let next = try plan.applying(to: manifest)
        let after = try OriginalStoragePlan(next, context: context, includingDevice: includingDevice).summary
        let control = ManagedOriginalControl()
        var stamps: [UUID: stat] = [:]
        for file in plan.files.sorted(by: { $0.name < $1.name }) {
            try checkCurrent()
            let url = try safeMediaURL(file.name)
            var initial = stat()
            guard lstat(url.path, &initial) == 0, (initial.st_mode & S_IFMT) == S_IFREG,
                  initial.st_nlink == 1, initial.st_size == file.content.bytes else { throw OriginalStorageError.unavailable }
            let copy = ManagedOriginal(artifactID: file.id, filename: file.name, url: url,
                bytes: file.content.bytes, sha256: file.content.digest, modificationDate: nil)
            do { try await copy.validate(control: control) }
            catch {
                try Task.checkCancellation()
                throw OriginalStorageError.unavailable
            }
            stamps[file.id] = initial
        }
        try await afterInspection()
        try checkCurrent()
        for file in plan.files {
            let url = try safeMediaURL(file.name)
            var current = stat()
            guard let previous = stamps[file.id], lstat(url.path, &current) == 0,
                  ManagedOriginal.sameFile(previous, current) else { throw OriginalStorageError.changed }
        }
        // No suspension between the final file/ownership checks and the one
        // writer. A failed or uncertain write must leave every old copy intact.
        try checkCurrent()
        try commit(next)
        for id in plan.bindings.keys { verifiedModificationDates.removeValue(forKey: id) }
        let bound = next.boundOriginalFilenames
        var removedFiles = 0
        var removedBytes: Int64 = 0
        for file in plan.files where !bound.contains(file.name) {
            var current = stat()
            guard let url = try? safeMediaURL(file.name), let previous = stamps[file.id],
                  lstat(url.path, &current) == 0, ManagedOriginal.sameFile(previous, current),
                  unlink(url.path) == 0 else { continue }
            removedFiles += 1
            removedBytes += file.content.bytes
        }
        return .init(before: plan.summary, after: after, verifiedFiles: stamps.count,
                     removedFiles: removedFiles, removedFileBytes: removedBytes)
    }
}

/// Once sharing has been explicitly enabled, an incoming, fully staged copy
/// can reuse a previously verified original in the *same* library. A joint
/// device/Plex check always needs a new explicit review. No network step is
/// skipped and no logical duplicate or same-ID replacement loses its identity.
extension LibraryStore {
    struct ExistingOriginal {
        let fileID: UUID
        let filename: String
        fileprivate let revision: UUID
        fileprivate let initial: stat
    }

    func inspectExistingOriginal(for copy: ManagedOriginal, in context: MusicLibraryContext,
                                 control: ManagedOriginalControl) async -> ExistingOriginal? {
        guard manifest.retainedAssetsVersion == 1, !manifestRequiresReopen else { return nil }
        let content = RetainedFile(copy.artifactID, copy.filename, copy.sha256, copy.bytes).content
        let file: RetainedFile?
        switch context {
        case .device(let id):
            guard let state = manifest.deviceMusic, state.id == id else { return nil }
            file = state.originals.first {
                $0.retained && $0.bytes == copy.bytes && $0.sha256 == copy.sha256 && $0.file.content == content
            }?.file
        case .plex(let scope):
            file = manifest.artifacts.first {
                !$0.retentionIDs.isEmpty && $0.item.bytes == copy.bytes && $0.sha256 == copy.sha256 &&
                    $0.item.id.account.utf8.elementsEqual(scope.account.utf8) &&
                    $0.item.id.server.utf8.elementsEqual(scope.server.utf8) &&
                    $0.item.id.library.utf8.elementsEqual(scope.library.utf8) &&
                    $0.hasStoredOriginalProof && $0.file.content == content
            }?.file
        }
        guard let file, let url = try? safeMediaURL(file.name) else { return nil }
        var initial = stat()
        guard lstat(url.path, &initial) == 0, (initial.st_mode & S_IFMT) == S_IFREG,
              initial.st_nlink == 1, initial.st_size == content.bytes else { return nil }
        let candidate = ExistingOriginal(fileID: file.id, filename: file.name, revision: manifestRevision, initial: initial)
        let saved = ManagedOriginal(artifactID: file.id, filename: file.name, url: url, bytes: content.bytes,
                                    sha256: content.digest, modificationDate: nil)
        do { try await saved.validate(control: control) }
        catch { return nil }
        return candidate
    }

    /// Called after the incoming bytes have passed their own final validation.
    /// A concurrent change falls back to keeping the independent verified copy.
    func currentExistingOriginal(_ candidate: ExistingOriginal?) -> ExistingOriginal? {
        var now = stat()
        guard let candidate, candidate.revision == manifestRevision, !manifestRequiresReopen,
              let url = try? safeMediaURL(candidate.filename), lstat(url.path, &now) == 0,
              ManagedOriginal.sameFile(candidate.initial, now) else { return nil }
        return candidate
    }
}
