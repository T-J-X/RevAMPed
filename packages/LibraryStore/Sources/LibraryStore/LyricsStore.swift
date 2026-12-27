#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif
import Foundation
import RevAMPedDomain

/// Safe failures never include source filenames, paths or authenticated addresses.
public enum LyricsStoreError: Error, Equatable, Sendable, LocalizedError {
    case invalidRoot, unsafeFile, documentTooLarge, corruptDocument, unsupportedVersion
    case wrongRecording, alreadyExists, readFailure, writeFailure

    public var errorDescription: String? {
        switch self {
        case .invalidRoot: "The local lyrics directory is unavailable."
        case .unsafeFile: "Lyrics require a regular file, not a link or special file."
        case .documentTooLarge: "The stored lyrics document exceeds the supported size."
        case .corruptDocument: "The stored lyrics could not be read. The original file has been preserved."
        case .unsupportedVersion: "These lyrics were saved by an unsupported store version."
        case .wrongRecording: "The stored lyrics belong to a different recording or source part."
        case .alreadyExists: "Lyrics already exist. Choose Replace to change them."
        case .readFailure: "The lyrics file could not be read."
        case .writeFailure: "The lyrics change could not be saved."
        }
    }
}

/// Separate local supplied-lyrics authority; existing catalog/download manifests remain untouched.
public actor LyricsStore {
    private struct StoredLyrics: Codable {
        let version: Int
        let recording: LyricsRecording
        let source: LyricsSource
        let format: LyricsFormat
        let text: String
    }

    private let root: URL
    private let writer: @Sendable (Data, Int32, String, Bool) throws -> Void
    private let reader: @Sendable (Int32, Int) throws -> Data
    // JSON may escape supplied text. Reads remain bounded before decoding/allocation.
    static let maximumDocumentBytes = LyricsParser.maximumInputBytes * 6 + 8_192

    /// Opens a separate Lyrics directory without rewriting or recovering existing documents.
    public init(root: URL) throws {
        try self.init(root: root, writer: Self.writeAtomically, reader: Self.readBounded)
    }

    /// Narrow I/O seams for cancellation/failure fixtures, retaining the real file boundaries.
    init(root: URL, writer: @escaping @Sendable (Data, Int32, String, Bool) throws -> Void,
         reader: @escaping @Sendable (Int32, Int) throws -> Data = LyricsStore.readBounded) throws {
        try Task.checkCancellation()
        guard root.isFileURL, root.query == nil, root.fragment == nil,
              root.host == nil || root.host == "" || root.host == "localhost" else { throw LyricsStoreError.invalidRoot }
        self.root = root.standardizedFileURL
        self.writer = writer
        self.reader = reader
        do { try FileManager.default.createDirectory(at: self.root, withIntermediateDirectories: true) }
        catch { throw LyricsStoreError.invalidRoot }
        let directory = try Self.openDirectory(root: self.root, create: true)
        close(directory)
    }

    /// Missing or changed recording/edition identity is absent, never title-based fallback.
    /// Corrupt/unsupported/unreadable bytes throw and remain untouched for deliberate recovery.
    public func document(for recording: LyricsRecording) throws -> LyricsDocument? {
        try Task.checkCancellation()
        let name = try Self.fileName(for: recording)
        let directory = try Self.openDirectory(root: root)
        defer { close(directory) }
        let descriptor = openat(directory, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard descriptor >= 0 else {
            if errno == ENOENT { return nil }
            throw errno == ELOOP ? LyricsStoreError.unsafeFile : LyricsStoreError.readFailure
        }
        defer { close(descriptor) }
        try Self.validateFile(descriptor, maximumBytes: Self.maximumDocumentBytes)
        let data: Data
        do { data = try reader(descriptor, Self.maximumDocumentBytes) }
        catch is CancellationError { throw CancellationError() }
        catch let error as LyricsStoreError { throw error }
        catch { throw LyricsStoreError.readFailure }
        try Task.checkCancellation()
        guard data.count <= Self.maximumDocumentBytes else { throw LyricsStoreError.documentTooLarge }
        let stored: StoredLyrics
        do { stored = try JSONDecoder().decode(StoredLyrics.self, from: data) }
        catch { throw LyricsStoreError.corruptDocument }
        guard stored.version == 1 else { throw LyricsStoreError.unsupportedVersion }
        guard stored.recording == recording else { throw LyricsStoreError.wrongRecording }
        do { return try LyricsParser.parse(text: stored.text, recording: stored.recording, format: stored.format, source: stored.source) }
        catch is CancellationError { throw CancellationError() }
        catch { throw LyricsStoreError.corruptDocument }
    }

    /// Imports supplied text atomically. Replacing previous/corrupt bytes requires explicit intent.
    @discardableResult
    public func importLyrics(data: Data, recording: LyricsRecording, format: LyricsFormat,
                             source: LyricsSource = .userImport, replacingExisting: Bool = false) throws -> LyricsDocument {
        try Task.checkCancellation()
        let document = try LyricsParser.parse(data: data, recording: recording, format: format, source: source)
        let name = try Self.fileName(for: recording)
        let directory = try Self.openDirectory(root: root)
        defer { close(directory) }
        if try Self.targetExists(directory: directory, name: name), !replacingExisting { throw LyricsStoreError.alreadyExists }
        let stored = StoredLyrics(version: 1, recording: recording, source: source, format: format, text: document.rawText)
        let encoded = try JSONEncoder().encode(stored)
        guard encoded.count <= Self.maximumDocumentBytes else { throw LyricsStoreError.documentTooLarge }
        try Task.checkCancellation()
        do { try writer(encoded, directory, name, replacingExisting) }
        catch is CancellationError { throw CancellationError() }
        catch let error as LyricsStoreError { throw error }
        catch { throw LyricsStoreError.writeFailure }
        return document
    }

    /// Saves genuinely extracted embedded text without automatically replacing an import.
    @discardableResult
    public func saveEmbedded(text: String, recording: LyricsRecording,
                             format: LyricsFormat = .plain) throws -> LyricsDocument {
        try importLyrics(data: Data(text.utf8), recording: recording, format: format, source: .embedded)
    }

    /// Deliberate removal also permits recovery from corrupt text; other identities are untouched.
    public func removeLyrics(for recording: LyricsRecording) throws {
        try Task.checkCancellation()
        let name = try Self.fileName(for: recording)
        let directory = try Self.openDirectory(root: root)
        defer { close(directory) }
        guard try Self.targetExists(directory: directory, name: name) else { return }
        try Task.checkCancellation()
        guard unlinkat(directory, name, 0) == 0 else { throw LyricsStoreError.writeFailure }
    }

    /// Coordinated, bounded native import outside the caller's actor; never changes the source file.
    /// A false security-scope result is not an access verdict: the actual coordinated read decides.
    @concurrent public static func readImportData(from url: URL) async throws -> Data {
        try Task.checkCancellation()
        guard url.isFileURL else { throw LyricsStoreError.unsafeFile }
        #if canImport(Darwin)
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        #endif
        // Reject a supplied link before a coordinator can resolve it to its target.
        var information = stat()
        if lstat(url.path, &information) == 0 {
            guard information.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG) else { throw LyricsStoreError.unsafeFile }
        }
        #if canImport(Darwin)
        var coordinationError: NSError?
        var result: Result<Data, any Error>?
        let coordinator = NSFileCoordinator(filePresenter: nil)
        coordinator.coordinate(readingItemAt: url, options: .withoutChanges, error: &coordinationError) { coordinatedURL in
            result = Result { try readCheckedImport(coordinatedURL) }
        }
        try Task.checkCancellation()
        guard coordinationError == nil, let result else { throw LyricsStoreError.readFailure }
        return try result.get()
        #else
        let data = try readCheckedImport(url)
        try Task.checkCancellation()
        return data
        #endif
    }

    private static func readCheckedImport(_ coordinatedURL: URL) throws -> Data {
        try Task.checkCancellation()
        guard coordinatedURL.isFileURL else { throw LyricsStoreError.unsafeFile }
        let descriptor = open(coordinatedURL.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard descriptor >= 0 else {
            throw errno == ELOOP ? LyricsStoreError.unsafeFile : LyricsStoreError.readFailure
        }
        defer { close(descriptor) }
        do {
            try validateFile(descriptor, maximumBytes: LyricsParser.maximumInputBytes)
            return try readBounded(descriptor, LyricsParser.maximumInputBytes)
        } catch LyricsStoreError.documentTooLarge { throw LyricsError.inputTooLarge }
    }

    // Internal URL access is solely for file-failure fixtures; no location is persisted.
    func fileURL(for recording: LyricsRecording) throws -> URL {
        root.appendingPathComponent("Lyrics", isDirectory: true).appendingPathComponent(try Self.fileName(for: recording))
    }

    private static func fileName(for recording: LyricsRecording) throws -> String {
        guard recording.isValid else { throw LyricsError.invalidRecording }
        var framed = Data("RevAMPed-supplied-lyrics-v1".utf8)
        for field in [recording.mediaID.account, recording.mediaID.server, recording.mediaID.library,
                      recording.mediaID.key, recording.sourcePartID] {
            let bytes = Data(field.precomposedStringWithCanonicalMapping.utf8)
            var count = UInt64(bytes.count).bigEndian
            withUnsafeBytes(of: &count) { framed.append(contentsOf: $0) }
            framed.append(bytes)
        }
        let hash = SHA256.hash(data: framed).map { String(format: "%02x", $0) }.joined()
        return "lyrics-v1-\(hash).json"
    }

    private static func openDirectory(root: URL, create: Bool = false) throws -> Int32 {
        let parent = open(root.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard parent >= 0 else { throw LyricsStoreError.invalidRoot }
        defer { close(parent) }
        if create, mkdirat(parent, "Lyrics", 0o700) != 0, errno != EEXIST { throw LyricsStoreError.invalidRoot }
        let directory = openat(parent, "Lyrics", O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard directory >= 0 else { throw LyricsStoreError.invalidRoot }
        return directory
    }

    private static func targetExists(directory: Int32, name: String) throws -> Bool {
        var information = stat()
        guard fstatat(directory, name, &information, AT_SYMLINK_NOFOLLOW) == 0 else {
            if errno == ENOENT { return false }
            throw LyricsStoreError.readFailure
        }
        guard information.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG) else { throw LyricsStoreError.unsafeFile }
        return true
    }

    private static func validateFile(_ descriptor: Int32, maximumBytes: Int) throws {
        var information = stat()
        guard fstat(descriptor, &information) == 0 else { throw LyricsStoreError.readFailure }
        guard information.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG) else { throw LyricsStoreError.unsafeFile }
        guard information.st_size >= 0, information.st_size <= maximumBytes else { throw LyricsStoreError.documentTooLarge }
    }

    static func readBounded(_ descriptor: Int32, _ maximumBytes: Int) throws -> Data {
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: false)
        var data = Data()
        while true {
            try Task.checkCancellation()
            let chunk: Data
            do { chunk = try handle.read(upToCount: min(65_536, maximumBytes - data.count + 1)) ?? Data() }
            catch { throw LyricsStoreError.readFailure }
            if chunk.isEmpty { return data }
            guard chunk.count <= maximumBytes - data.count else { throw LyricsStoreError.documentTooLarge }
            data.append(chunk)
        }
    }

    /// Atomic replacement in a held, no-follow directory; failed writes leave previous bytes intact.
    static func writeAtomically(_ data: Data, _ directory: Int32, _ name: String, _ replacingExisting: Bool) throws {
        try Task.checkCancellation()
        let temporary = ".lyrics-\(UUID().uuidString).tmp"
        let descriptor = openat(directory, temporary, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { throw LyricsStoreError.writeFailure }
        defer { close(descriptor); unlinkat(directory, temporary, 0) }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: false)
        do { try handle.write(contentsOf: data); try handle.synchronize() }
        catch { throw LyricsStoreError.writeFailure }
        try Task.checkCancellation()
        _ = try targetExists(directory: directory, name: name)
        if replacingExisting {
            guard renameat(directory, temporary, directory, name) == 0 else { throw LyricsStoreError.writeFailure }
        } else {
            // Linking a fully written temporary file publishes once and cannot replace a competing creation.
            guard linkat(directory, temporary, directory, name, 0) == 0 else {
                throw errno == EEXIST ? LyricsStoreError.alreadyExists : LyricsStoreError.writeFailure
            }
        }
        // No cancellation/error is reported after the atomic commit has succeeded.
    }
}
