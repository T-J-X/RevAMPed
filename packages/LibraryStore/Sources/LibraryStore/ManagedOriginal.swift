import CryptoKit
import Darwin
import Foundation
import os
import RevAMPedDomain

/// The same bounded copy primitive protects imported and downloaded originals.
final class ManagedOriginalControl: Sendable {
    private let cancelled = OSAllocatedUnfairLock(initialState: false)
    func cancel() { cancelled.withLock { $0 = true } }
    func check() throws {
        if cancelled.withLock({ $0 }) || Task.isCancelled { throw LocalMusicImportError.cancelled }
    }
}

struct ManagedOriginalEnvironment: Sendable {
    var availableBytes: @Sendable (URL) throws -> Int64 = { url in
        let values = try url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        guard let bytes = values.volumeAvailableCapacityForImportantUsage else { throw LocalMusicImportError.insufficientSpace }
        return bytes
    }
    // Runs after each chunk on the copy worker; useful for deterministic cancellation/provider faults.
    var didCopy: @Sendable (Int64) throws -> Void = { _ in }
}

struct ManagedOriginal: Sendable {
    let artifactID: UUID
    let filename: String
    let url: URL
    let bytes: Int64
    let sha256: String
    let modificationDate: Date?

    @concurrent static func copy(source: URL, directory: URL, suffix: String? = nil,
                                 maximumBytes: Int64, minimumFreeBytes: Int64,
                                 control: ManagedOriginalControl,
                                 environment: ManagedOriginalEnvironment,
                                 progress: (@Sendable (Int64) -> Void)? = nil) async throws -> ManagedOriginal {
        guard source.isFileURL else { throw LocalMusicImportError.accessUnavailable }
        // URL resource values may be cached. An actual no-follow descriptor protects the
        // destination even if its pathname is changed during provider coordination.
        let directoryDescriptor = open(directory.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard directoryDescriptor >= 0 else { throw LocalMusicImportError.storageFailure }
        defer { close(directoryDescriptor) }
        var directoryIdentity = stat()
        guard fstat(directoryDescriptor, &directoryIdentity) == 0, (directoryIdentity.st_mode & S_IFMT) == S_IFDIR else { throw LocalMusicImportError.storageFailure }
        var sourceIdentity = stat()
        if lstat(source.path, &sourceIdentity) == 0, (sourceIdentity.st_mode & S_IFMT) == S_IFLNK { throw LocalMusicImportError.accessUnavailable }
        try control.check()
        let scoped = source.startAccessingSecurityScopedResource()
        defer { if scoped { source.stopAccessingSecurityScopedResource() } }
        let artifactID = UUID()
        let hint = (suffix ?? source.pathExtension).lowercased()
        let safeHint = !hint.isEmpty && hint.utf8.count <= 8 && hint.utf8.allSatisfy({ (48...57).contains($0) || (97...122).contains($0) }) ? hint : "audio"
        let filename = artifactID.uuidString + "." + safeHint
        let destination = directory.appendingPathComponent(filename)
        var coordinatedError: NSError?
        var result: Result<ManagedOriginal, any Error>?
        let coordinator = NSFileCoordinator()
        coordinator.coordinate(readingItemAt: source, options: .withoutChanges, error: &coordinatedError) { coordinated in
            result = Result {
                try control.check()
                var initial = stat()
                guard lstat(coordinated.path, &initial) == 0, (initial.st_mode & S_IFMT) == S_IFREG else { throw LocalMusicImportError.accessUnavailable }
                let input = open(coordinated.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
                guard input >= 0 else { throw LocalMusicImportError.accessUnavailable }
                defer { close(input) }
                var opened = stat()
                guard fstat(input, &opened) == 0, sameFile(initial, opened), opened.st_size > 0 else { throw LocalMusicImportError.changedInput }
                guard opened.st_size <= maximumBytes else { throw LocalMusicImportError.tooLarge }
                let free = try environment.availableBytes(directory)
                guard free >= minimumFreeBytes, free - minimumFreeBytes >= opened.st_size else { throw LocalMusicImportError.insufficientSpace }
                let output = openat(directoryDescriptor, filename, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, S_IRUSR | S_IWUSR)
                guard output >= 0 else { throw errno == ENOSPC ? LocalMusicImportError.insufficientSpace : .storageFailure }
                defer { close(output) }
                var hash = SHA256()
                var copied: Int64 = 0
                var buffer = Data(count: 1_048_576)
                while true {
                    try control.check()
                    let count = buffer.withUnsafeMutableBytes { raw in Darwin.read(input, raw.baseAddress, raw.count) }
                    guard count >= 0 else { throw LocalMusicImportError.accessUnavailable }
                    if count == 0 { break }
                    guard Int64(count) <= maximumBytes - copied else { throw LocalMusicImportError.tooLarge }
                    let available = try environment.availableBytes(directory)
                    guard available >= minimumFreeBytes, available - minimumFreeBytes >= Int64(count) else { throw LocalMusicImportError.insufficientSpace }
                    try buffer.withUnsafeBytes { raw in
                        var written = 0
                        while written < count {
                            let amount = Darwin.write(output, raw.baseAddress!.advanced(by: written), count - written)
                            guard amount > 0 else { throw errno == ENOSPC ? LocalMusicImportError.insufficientSpace : .storageFailure }
                            written += amount
                        }
                    }
                    hash.update(data: buffer.prefix(count))
                    copied += Int64(count)
                    progress?(copied)
                    try environment.didCopy(copied)
                }
                try control.check()
                var finished = stat(); var pathFinished = stat()
                guard fstat(input, &finished) == 0, lstat(coordinated.path, &pathFinished) == 0,
                      sameFile(opened, finished), sameFile(opened, pathFinished), copied == opened.st_size else { throw LocalMusicImportError.changedInput }
                guard fsync(output) == 0 else { throw errno == ENOSPC ? LocalMusicImportError.insufficientSpace : .storageFailure }
                var currentDirectory = stat()
                guard lstat(directory.path, &currentDirectory) == 0, (currentDirectory.st_mode & S_IFMT) == S_IFDIR,
                      currentDirectory.st_dev == directoryIdentity.st_dev, currentDirectory.st_ino == directoryIdentity.st_ino else { throw LocalMusicImportError.storageFailure }
                let date = try destination.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
                return ManagedOriginal(artifactID: artifactID, filename: filename, url: destination, bytes: copied,
                                       sha256: hash.finalize().map { String(format: "%02x", $0) }.joined(), modificationDate: date)
            }
        }
        do {
            guard coordinatedError == nil, let result else { throw LocalMusicImportError.accessUnavailable }
            return try result.get()
        } catch {
            unlinkat(directoryDescriptor, filename, 0)
            if let safe = error as? LocalMusicImportError { throw safe }
            if error is CancellationError { throw LocalMusicImportError.cancelled }
            throw LocalMusicImportError.accessUnavailable
        }
    }

    private static func sameFile(_ first: stat, _ second: stat) -> Bool {
        first.st_dev == second.st_dev && first.st_ino == second.st_ino && first.st_size == second.st_size &&
        first.st_mtimespec.tv_sec == second.st_mtimespec.tv_sec && first.st_mtimespec.tv_nsec == second.st_mtimespec.tv_nsec &&
        first.st_ctimespec.tv_sec == second.st_ctimespec.tv_sec && first.st_ctimespec.tv_nsec == second.st_ctimespec.tv_nsec &&
        (second.st_mode & S_IFMT) == S_IFREG
    }

    @concurrent func validate(control: ManagedOriginalControl) async throws {
        try control.check()
        var initial = stat()
        guard lstat(url.path, &initial) == 0, (initial.st_mode & S_IFMT) == S_IFREG, initial.st_size == bytes else { throw LocalMusicImportError.corruptOriginal }
        let descriptor = open(url.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        guard descriptor >= 0 else { throw LocalMusicImportError.corruptOriginal }
        defer { close(descriptor) }
        var hash = SHA256(); var buffer = Data(count: 1_048_576); var readBytes: Int64 = 0
        while true {
            try control.check()
            let count = buffer.withUnsafeMutableBytes { raw in Darwin.read(descriptor, raw.baseAddress, raw.count) }
            guard count >= 0 else { throw LocalMusicImportError.corruptOriginal }
            if count == 0 { break }
            guard Int64(count) <= bytes - readBytes else { throw LocalMusicImportError.corruptOriginal }
            readBytes += Int64(count)
            hash.update(data: buffer.prefix(count))
        }
        var final = stat(); var finalPath = stat()
        guard fstat(descriptor, &final) == 0, lstat(url.path, &finalPath) == 0,
              Self.sameFile(initial, final), Self.sameFile(initial, finalPath), readBytes == bytes,
              hash.finalize().map({ String(format: "%02x", $0) }).joined() == sha256 else { throw LocalMusicImportError.corruptOriginal }
        try control.check()
    }
}
