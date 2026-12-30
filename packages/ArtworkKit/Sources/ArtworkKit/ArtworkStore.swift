import Foundation
import RevAMPedDomain

/// Bounded artwork authority with isolated Plex-account and device-library namespaces.
/// Persisted files contain only normalized PNGs.
public actor ArtworkStore {
    typealias Loader = @Sendable (AuthorizedRequest, Int) async -> Data?
    typealias LocalDecoder = @Sendable (Data, Int, String) async -> Data?
    typealias LocalValidator = @Sendable (Data, String) async -> Bool
    typealias PaletteExtractor = @Sendable (Data, MediaID) async -> ArtworkPalette?
    private typealias ImageProvider = @Sendable () async -> Data?

    private struct LocalRevision {
        let directory: String
        let revision: String
        let generation: UUID
        var validationOrder: UInt64
        var access: UInt64
    }

    private struct LocalValidation {
        let owner: String
        let directory: String
    }

    private struct MemoryEntry {
        let data: Data
        var access: UInt64
    }

    private struct Flight {
        let id: UUID
        let task: Task<Data?, Never>
        var waiters: Set<UUID>
    }

    private struct PaletteEntry {
        let palette: ArtworkPalette
        let flightID: UUID
        var access: UInt64
    }

    private struct PaletteFlight {
        let id: UUID
        let task: Task<ArtworkPalette?, Never>
        var waiters: Set<UUID>
    }

    private let root: URL
    private let maxMemoryBytes: Int
    private let maxDiskBytes: Int
    private let maxRetainedBytes: Int
    private let loader: Loader
    private let localDecoder: LocalDecoder
    private let localValidator: LocalValidator
    private let paletteExtractor: PaletteExtractor
    private var memory: [ArtworkIdentity: MemoryEntry] = [:]
    private var memoryBytes = 0
    private var access: UInt64 = 0
    private var flights: [ArtworkIdentity: Flight] = [:]
    private var generations: [String: UInt64] = [:]
    private var retentionGenerations: [String: UInt64] = [:]
    private var preparedDisk = false
    private var palettes: [ArtworkIdentity: PaletteEntry] = [:]
    private var paletteFlights: [ArtworkIdentity: PaletteFlight] = [:]
    private let maximumPalettes = 128
    private var localRequests: [String: LocalRevision] = [:]
    private var localRevisions: [String: String] = [:]
    private var localValidationOrder: UInt64 = 0
    private var localValidations: [UUID: LocalValidation] = [:]

    /// Creates an evictable thumbnail cache at an app-owned local directory.
    /// A zero budget disables that storage. Retained download artwork has a separate budget
    /// and is never evicted to make room for the ordinary thumbnail cache.
    public init(root: URL, maxMemoryBytes: Int = 32 * 1024 * 1024, maxDiskBytes: Int = 256 * 1024 * 1024, maxRetainedBytes: Int = 512 * 1024 * 1024) {
        self.root = root.standardizedFileURL
        self.maxMemoryBytes = max(0, maxMemoryBytes)
        self.maxDiskBytes = max(0, maxDiskBytes)
        self.maxRetainedBytes = max(0, maxRetainedBytes)
        let workers = ArtworkWorkers()
        loader = { request, pixelSize in await workers.run(request: request, pixelSize: pixelSize) }
        localDecoder = { data, pixelSize, revision in await workers.run(data: data, pixelSize: pixelSize, expectedRevision: revision) }
        localValidator = { data, revision in await LocalArtworkIdentity.matches(data, expectedRevision: revision) }
        paletteExtractor = { data, source in await ArtworkPaletteExtractor.extract(from: data, source: source) }
    }

    init(root: URL, maxMemoryBytes: Int, maxDiskBytes: Int, maxRetainedBytes: Int = 512 * 1024 * 1024, paletteExtractor: @escaping PaletteExtractor = { data, source in await ArtworkPaletteExtractor.extract(from: data, source: source) }, localDecoder: LocalDecoder? = nil, localValidator: LocalValidator? = nil, loader: @escaping Loader) {
        self.root = root.standardizedFileURL
        self.maxMemoryBytes = max(0, maxMemoryBytes)
        self.maxDiskBytes = max(0, maxDiskBytes)
        self.maxRetainedBytes = max(0, maxRetainedBytes)
        self.loader = loader
        let workers = ArtworkWorkers()
        self.localDecoder = localDecoder ?? { data, pixelSize, revision in await workers.run(data: data, pixelSize: pixelSize, expectedRevision: revision) }
        self.localValidator = localValidator ?? { data, revision in await LocalArtworkIdentity.matches(data, expectedRevision: revision) }
        self.paletteExtractor = paletteExtractor
    }

    /// Returns cached PNG artwork, or fetches a bounded thumbnail if a request is supplied.
    /// Passing nil performs no network request. Pixel sizes are clamped to 32...2048.
    public func imageData(for track: Track, request: AuthorizedRequest?, pixelSize: Int = 600) async -> Data? {
        await load(track: track, request: request, pixelSize: pixelSize, refresh: false)
    }

    /// Rechecks the authorized source, retaining useful cached artwork on transient failure.
    public func refreshImageData(for track: Track, request: AuthorizedRequest?, pixelSize: Int = 600) async -> Data? {
        await load(track: track, request: request, pixelSize: pixelSize, refresh: true)
    }

    /// Returns this device recording's bounded PNG. Nil data reads only cached/retained art.
    /// Supplied original bytes must match the identity's SHA-256 before any cache lookup.
    public func imageData(forLocal identity: LocalArtworkIdentity, data: Data?, pixelSize: Int = 600) async -> Data? {
        guard await prepareLocal(identity, data: data) else { return nil }
        let key = ArtworkIdentity(local: identity, pixelSize: pixelSize)
        let decoder = localDecoder
        let provider: ImageProvider?
        if let data { provider = { await decoder(data, key.pixelSize, identity.artworkRevision) } }
        else { provider = nil }
        return await load(key: key, owner: identity.retentionDirectory, refresh: false, provider: provider)
    }

    /// Returns representative sRGB colors for decorative album atmosphere, never semantic text.
    /// Nil authorization is offline-only. Transparent/corrupt artwork yields nil; monochrome
    /// artwork remains monochrome. The revision hashes the exact bounded source thumbnail bytes.
    public func palette(for track: Track, request: AuthorizedRequest?) async -> ArtworkPalette? {
        guard !Task.isCancelled, let key = ArtworkIdentity(track: track, pixelSize: 600) else { return nil }
        return await palette(for: key, source: track.id) {
            await self.imageData(for: track, request: request, pixelSize: 600)
        }
    }

    /// Extracts real colors through the shared palette authority. The returned provenance
    /// uses the caller's recording projection and the actual sampled thumbnail's SHA-256.
    public func palette(forLocal identity: LocalArtworkIdentity, source: MediaID, data: Data?) async -> ArtworkPalette? {
        guard await prepareLocal(identity, data: data) else { return nil }
        let key = ArtworkIdentity(local: identity, pixelSize: 600)
        return await palette(for: key, source: source) {
            await self.imageData(forLocal: identity, data: data, pixelSize: 600)
        }
    }

    private func palette(for key: ArtworkIdentity, source: MediaID, provider: ImageProvider) async -> ArtworkPalette? {
        let generation = generations[key.accountDirectory, default: 0]
        let localGeneration = localGeneration(for: key)
        access &+= 1
        if var entry = palettes[key] {
            entry.access = access
            palettes[key] = entry
            return palette(entry.palette, for: source)
        }
        guard let data = await provider(),
              isCurrent(key, generation: generation, localGeneration: localGeneration, allowFirstValidation: true) else { return nil }
        let waiter = UUID()
        let flight: PaletteFlight
        if var existing = paletteFlights[key] {
            existing.waiters.insert(waiter)
            paletteFlights[key] = existing
            flight = existing
        } else {
            guard paletteFlights.count < 8 else { return nil }
            let extractor = paletteExtractor
            flight = PaletteFlight(id: UUID(), task: Task { await extractor(data, source) }, waiters: [waiter])
            paletteFlights[key] = flight
        }
        let result = await withTaskCancellationHandler {
            await flight.task.value
        } onCancel: {
            Task { await self.cancelPalette(waiter: waiter, key: key, flightID: flight.id) }
        }
        guard isCurrent(key, generation: generation, localGeneration: localGeneration, allowFirstValidation: true),
              paletteFlights[key]?.id == flight.id || palettes[key]?.flightID == flight.id else { return nil }
        if paletteFlights[key]?.id == flight.id {
            paletteFlights.removeValue(forKey: key)
            if let result {
                if palettes.count >= maximumPalettes,
                   let oldest = palettes.min(by: { $0.value.access < $1.value.access })?.key {
                    palettes.removeValue(forKey: oldest)
                }
                access &+= 1
                palettes[key] = PaletteEntry(palette: result, flightID: flight.id, access: access)
            }
        }
        return result.map { palette($0, for: source) }
    }

    /// Protects this track's artwork for offline downloads. False means unavailable artwork,
    /// a full retention budget, cancellation, account clearing, or a failed disk write.
    /// Tracks sharing an album retain independently so removing one never removes another's art.
    public func retainArtwork(for track: Track, request: AuthorizedRequest?, pixelSize: Int = 1000) async -> Bool {
        guard let key = ArtworkIdentity(track: track, pixelSize: pixelSize) else { return false }
        return await retain(key: key, owner: ArtworkIdentity.retentionDirectory(for: track)) {
            await self.imageData(for: track, request: request, pixelSize: pixelSize)
        }
    }

    /// Protects one device recording's normalized artwork within the shared retention budget.
    /// Nil input can promote cached art; unavailable or unverified originals return false.
    public func retainLocalArtwork(forLocal identity: LocalArtworkIdentity, data: Data?, pixelSize: Int = 1000) async -> Bool {
        let owner = identity.retentionDirectory
        let retentionGeneration = retentionGenerations[owner, default: 0]
        guard await prepareLocal(identity, data: data),
              retentionGenerations[owner, default: 0] == retentionGeneration else { return false }
        let key = ArtworkIdentity(local: identity, pixelSize: pixelSize)
        return await retain(key: key, owner: identity.retentionDirectory) {
            await self.imageData(forLocal: identity, data: data, pixelSize: pixelSize)
        }
    }

    private func retain(key: ArtworkIdentity, owner: String, provider: ImageProvider) async -> Bool {
        let generation = generations[key.accountDirectory, default: 0]
        let localGeneration = localGeneration(for: key)
        let retentionGeneration = retentionGenerations[owner, default: 0]
        guard let data = await provider(),
              isCurrent(key, generation: generation, localGeneration: localGeneration),
              retentionGenerations[owner, default: 0] == retentionGeneration,
              root.isFileURL, data.count <= maxRetainedBytes, maxRetainedBytes > 0 else { return false }
        let directory = retainedDirectory(owner: owner, key: key)
        let existingSize = diskFiles(at: directory).reduce(Int64(0)) { $0 + Int64($1.size) }
        let retainedSize = diskFiles(at: root.appending(path: "retained")).reduce(Int64(0)) { $0 + Int64($1.size) }
        guard retainedSize - existingSize <= Int64(maxRetainedBytes - data.count) else { return false }
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try data.write(to: directory.appending(path: key.filename), options: .atomic)
            for file in diskFiles(at: directory) where file.url.lastPathComponent != key.filename {
                try? FileManager.default.removeItem(at: file.url)
            }
            return true
        } catch { return false }
    }

    /// Releases only this track's protected artwork; ordinary cached art may remain until eviction.
    public func releaseArtwork(for track: Track) {
        let owner = ArtworkIdentity.retentionDirectory(for: track)
        retentionGenerations[owner, default: 0] &+= 1
        let directory = root.appending(path: "retained").appending(path: ArtworkIdentity.accountDirectory(for: track.id.account)).appending(path: owner)
        try? FileManager.default.removeItem(at: directory)
    }

    /// Releases only this recording's protected art, across its revisions and pixel sizes.
    /// Ordinary thumbnails may remain until eviction; the original belongs to LibraryStore.
    public func releaseLocalArtwork(forLocal identity: LocalArtworkIdentity) {
        let owner = identity.retentionDirectory
        retentionGenerations[owner, default: 0] &+= 1
        let directory = root.appending(path: "retained").appending(path: identity.libraryDirectory).appending(path: owner)
        try? FileManager.default.removeItem(at: directory)
    }

    /// Cancels and removes one device library's artwork without touching Plex account data.
    public func clearLocalLibrary(_ libraryID: UUID) {
        clear(directory: LocalArtworkIdentity.libraryDirectory(for: libraryID))
    }

    /// Cancels this account's work and removes its memory and disk data on sign-out.
    /// In-flight completions cannot repopulate the cache or return stale account images.
    public func clear(account: String) {
        clear(directory: ArtworkIdentity.accountDirectory(for: account))
    }

    private func clear(directory: String) {
        generations[directory, default: 0] &+= 1
        for key in flights.keys.filter({ $0.accountDirectory == directory }) {
            flights.removeValue(forKey: key)?.task.cancel()
        }
        for key in paletteFlights.keys.filter({ $0.accountDirectory == directory }) {
            paletteFlights.removeValue(forKey: key)?.task.cancel()
        }
        palettes = palettes.filter { $0.key.accountDirectory != directory }
        for key in memory.keys.filter({ $0.accountDirectory == directory }) {
            memoryBytes -= memory.removeValue(forKey: key)?.data.count ?? 0
        }
        for owner in localRequests.keys.filter({ localRequests[$0]?.directory == directory }) {
            localRequests.removeValue(forKey: owner)
            localRevisions.removeValue(forKey: owner)
        }
        localValidations = localValidations.filter { $0.value.directory != directory }
        try? FileManager.default.removeItem(at: cacheRoot.appending(path: directory, directoryHint: .isDirectory))
        try? FileManager.default.removeItem(at: root.appending(path: "retained").appending(path: directory, directoryHint: .isDirectory))
    }

    /// Releases compressed memory entries, for example after a platform memory warning.
    public func clearMemory() {
        memory.removeAll()
        memoryBytes = 0
        palettes.removeAll()
        for flight in paletteFlights.values { flight.task.cancel() }
        paletteFlights.removeAll()
    }

    private func load(track: Track, request: AuthorizedRequest?, pixelSize: Int, refresh: Bool) async -> Data? {
        guard !Task.isCancelled, let key = ArtworkIdentity(track: track, pixelSize: pixelSize) else { return nil }
        let provider: ImageProvider?
        if let request, ArtworkOrigin(request.url) != nil,
           let path = track.artworkPath, URLComponents(string: path)?.path == request.url.path {
            let loader = self.loader
            provider = { await loader(request, key.pixelSize) }
        } else { provider = nil }
        return await load(key: key, owner: ArtworkIdentity.retentionDirectory(for: track), refresh: refresh, provider: provider)
    }

    private func load(key: ArtworkIdentity, owner: String, refresh: Bool, provider: ImageProvider?) async -> Data? {
        guard !Task.isCancelled else { return nil }
        if !preparedDisk { evictDisk(); preparedDisk = true }
        let generation = generations[key.accountDirectory, default: 0]
        let localGeneration = localGeneration(for: key)
        let cached = cachedData(for: key, owner: owner)
        if !refresh, let cached { return cached }
        guard let provider else { return cached }
        let waiter = UUID()
        let flight: Flight
        if var existing = flights[key] {
            existing.waiters.insert(waiter)
            flights[key] = existing
            flight = existing
        } else {
            let task = Task { await provider() }
            flight = Flight(id: UUID(), task: task, waiters: [waiter])
            flights[key] = flight
        }
        let data = await withTaskCancellationHandler {
            await flight.task.value
        } onCancel: {
            Task { await self.cancel(waiter: waiter, key: key, flightID: flight.id) }
        }
        guard isCurrent(key, generation: generation, localGeneration: localGeneration) else { return nil }
        let validData = data.flatMap { ArtworkDecoder.isValidThumbnail($0, pixelSize: key.pixelSize) ? $0 : nil }
        if flights[key]?.id == flight.id {
            flights.removeValue(forKey: key)
            if let data = validData {
                // Device variants share a verified original digest. prepareLocal retires
                // replaced revisions. A Plex path can change contents at the same URL.
                if key.localRevision == nil { invalidatePalettes(for: key) }
                remember(data, for: key)
                persist(data, for: key)
            }
        }
        return validData ?? cached
    }

    private func cancel(waiter: UUID, key: ArtworkIdentity, flightID: UUID) {
        guard var flight = flights[key], flight.id == flightID else { return }
        flight.waiters.remove(waiter)
        if flight.waiters.isEmpty {
            flights.removeValue(forKey: key)
            flight.task.cancel()
        } else {
            flights[key] = flight
        }
    }

    private func palette(_ palette: ArtworkPalette, for source: MediaID) -> ArtworkPalette {
        ArtworkPalette(primary: palette.primary, secondary: palette.secondary, accent: palette.accent,
                       source: source, artworkRevision: palette.artworkRevision)
    }

    private func invalidatePalettes(for key: ArtworkIdentity) {
        palettes = palettes.filter { $0.key.resource != key.resource || $0.key.accountDirectory != key.accountDirectory }
        for identity in paletteFlights.keys.filter({ $0.resource == key.resource && $0.accountDirectory == key.accountDirectory }) {
            paletteFlights.removeValue(forKey: identity)?.task.cancel()
        }
    }

    private func cancelPalette(waiter: UUID, key: ArtworkIdentity, flightID: UUID) {
        guard var flight = paletteFlights[key], flight.id == flightID else { return }
        flight.waiters.remove(waiter)
        if flight.waiters.isEmpty {
            paletteFlights.removeValue(forKey: key)
            flight.task.cancel()
        } else { paletteFlights[key] = flight }
    }

    private func cachedData(for key: ArtworkIdentity, owner: String) -> Data? {
        access &+= 1
        if var entry = memory[key] {
            entry.access = access
            memory[key] = entry
            return entry.data
        }
        if let larger = memory.filter({ $0.key.accountDirectory == key.accountDirectory && $0.key.resource == key.resource && $0.key.pixelSize > key.pixelSize }).min(by: { $0.key.pixelSize < $1.key.pixelSize }),
           let resized = ArtworkDecoder.thumbnail(larger.value.data, pixelSize: key.pixelSize) {
            remember(resized, for: key)
            return resized
        }
        if let data = readVariant(in: retainedDirectory(owner: owner, key: key), key: key) {
            remember(data, for: key)
            return data
        }
        guard maxDiskBytes > 0 else { return nil }
        guard let data = readVariant(in: fileURL(for: key).deletingLastPathComponent(), key: key) else { return nil }
        remember(data, for: key)
        return data
    }

    private func readVariant(in directory: URL, key: ArtworkIdentity) -> Data? {
        let exact = directory.appending(path: key.filename)
        if let data = readThumbnail(at: exact, pixelSize: key.pixelSize) { return data }
        guard let candidates = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) else { return nil }
        let variants = candidates.compactMap { url -> (url: URL, size: Int)? in
            let name = url.deletingPathExtension().lastPathComponent
            guard url.pathExtension == "png", name.hasPrefix(key.resource + "-"),
                  let size = Int(name.dropFirst(key.resource.count + 1)),
                  size > key.pixelSize, size <= ArtworkDecoder.maximumThumbnailDimension else { return nil }
            return (url, size)
        }.sorted { $0.size < $1.size }
        for variant in variants {
            if let data = readThumbnail(at: variant.url, pixelSize: variant.size),
               let resized = ArtworkDecoder.thumbnail(data, pixelSize: key.pixelSize) { return resized }
        }
        return nil
    }

    private func readThumbnail(at url: URL, pixelSize: Int) -> Data? {
        guard let values = try? url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey, .isSymbolicLinkKey]),
              values.isRegularFile == true, values.isSymbolicLink != true,
              let size = values.fileSize, size <= ArtworkDecoder.maximumThumbnailBytes,
              let data = try? Data(contentsOf: url), ArtworkDecoder.isValidThumbnail(data, pixelSize: pixelSize) else {
            try? FileManager.default.removeItem(at: url)
            return nil
        }
        try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: url.path)
        return data
    }

    private func remember(_ data: Data, for key: ArtworkIdentity) {
        guard data.count <= maxMemoryBytes else { return }
        memoryBytes -= memory.removeValue(forKey: key)?.data.count ?? 0
        while memoryBytes > maxMemoryBytes - data.count,
              let oldest = memory.min(by: { $0.value.access < $1.value.access })?.key {
            memoryBytes -= memory.removeValue(forKey: oldest)?.data.count ?? 0
        }
        access &+= 1
        memory[key] = MemoryEntry(data: data, access: access)
        memoryBytes += data.count
    }

    private func persist(_ data: Data, for key: ArtworkIdentity) {
        guard root.isFileURL, data.count <= maxDiskBytes, maxDiskBytes > 0 else { return }
        let url = fileURL(for: key)
        do {
            let directory = url.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            var cacheRoot = root
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try? cacheRoot.setResourceValues(values)
            try data.write(to: url, options: .atomic)
            evictDisk()
        } catch {
            // Memory artwork remains useful if disk space or permissions prevent persistence.
        }
    }

    private func fileURL(for key: ArtworkIdentity) -> URL {
        cacheRoot.appending(path: key.accountDirectory, directoryHint: .isDirectory).appending(path: key.filename, directoryHint: .notDirectory)
    }

    private var cacheRoot: URL { root.appending(path: "cache", directoryHint: .isDirectory) }

    private func retainedDirectory(owner: String, key: ArtworkIdentity) -> URL {
        root.appending(path: "retained").appending(path: key.accountDirectory).appending(path: owner)
    }

    private func prepareLocal(_ identity: LocalArtworkIdentity, data: Data?) async -> Bool {
        guard !Task.isCancelled else { return false }
        let owner = identity.retentionDirectory
        guard let data else {
            return localRevisions[owner] == nil || localRevisions[owner] == identity.artworkRevision
        }
        guard !data.isEmpty, data.count <= ArtworkDecoder.maximumInputBytes else { return false }
        let directory = identity.libraryDirectory
        let generation = generations[directory, default: 0]
        // Reserving validation order cannot supersede or evict accepted work. Only a valid,
        // noncancelled result may publish a revision or fence existing image/palette flights.
        guard localValidations.count < maximumPalettes else { return false }
        let validationID = UUID()
        localValidations[validationID] = LocalValidation(owner: owner, directory: directory)
        defer { localValidations.removeValue(forKey: validationID) }
        localValidationOrder &+= 1
        let validationOrder = localValidationOrder
        guard await localValidator(data, identity.artworkRevision), !Task.isCancelled,
              generations[directory, default: 0] == generation,
              localValidations[validationID] != nil else { return false }
        let previous = localRequests[owner]
        if let previous, previous.validationOrder > validationOrder,
           previous.revision != identity.artworkRevision { return false }
        access &+= 1
        var request: LocalRevision
        if let previous, previous.revision == identity.artworkRevision { request = previous }
        else { request = LocalRevision(directory: directory, revision: identity.artworkRevision, generation: UUID(), validationOrder: validationOrder, access: access) }
        request.validationOrder = max(request.validationOrder, validationOrder)
        request.access = access
        if previous == nil, localRequests.count >= maximumPalettes {
            // Keep accepted ordering evidence while an earlier validation for that owner
            // is outstanding; otherwise eviction could let its stale result revert a revision.
            let validatingOwners = Set(localValidations.values.map(\.owner))
            guard let oldest = localRequests.filter({ !validatingOwners.contains($0.key) })
                .min(by: { $0.value.access < $1.value.access })?.key else { return false }
            localRequests.removeValue(forKey: oldest)
            localRevisions.removeValue(forKey: oldest)
            for key in flights.keys.filter({ $0.localOwner == oldest }) { flights.removeValue(forKey: key)?.task.cancel() }
            for key in paletteFlights.keys.filter({ $0.localOwner == oldest }) { paletteFlights.removeValue(forKey: key)?.task.cancel() }
        }
        localRequests[owner] = request
        if localRevisions[owner] != identity.artworkRevision {
            localRevisions[owner] = identity.artworkRevision
            for key in flights.keys.filter({ $0.localOwner == owner && $0.localRevision != identity.artworkRevision }) {
                flights.removeValue(forKey: key)?.task.cancel()
            }
            for key in paletteFlights.keys.filter({ $0.localOwner == owner && $0.localRevision != identity.artworkRevision }) {
                paletteFlights.removeValue(forKey: key)?.task.cancel()
            }
            palettes = palettes.filter { $0.key.localOwner != owner || $0.key.localRevision == identity.artworkRevision }
        }
        return true
    }

    private func localGeneration(for key: ArtworkIdentity) -> UUID? {
        key.localOwner.flatMap { localRequests[$0]?.generation }
    }

    private func isCurrent(_ key: ArtworkIdentity, generation: UInt64, localGeneration: UUID?,
                           allowFirstValidation: Bool = false) -> Bool {
        guard !Task.isCancelled, generations[key.accountDirectory, default: 0] == generation else { return false }
        guard let owner = key.localOwner else { return true }
        // A cold palette can start from disk before a larger cover verifies the
        // original for the first time. A replacement still retires the flight ID.
        if allowFirstValidation, localGeneration == nil, let accepted = localRequests[owner] {
            return accepted.revision == key.localRevision
        }
        return self.localGeneration(for: key) == localGeneration &&
            (localRevisions[owner] == nil || localRevisions[owner] == key.localRevision)
    }

    private func evictDisk() {
        let files = diskFiles(at: cacheRoot)
        var total = files.reduce(Int64(0)) { $0 + Int64($1.size) }
        for file in files.sorted(by: { $0.date < $1.date }) where total > Int64(maxDiskBytes) {
            do {
                try FileManager.default.removeItem(at: file.url)
                total -= Int64(file.size)
            } catch { continue }
        }
    }

    private func diskFiles(at directory: URL) -> [(url: URL, size: Int, date: Date)] {
        guard let iterator = FileManager.default.enumerator(at: directory, includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey, .isRegularFileKey, .isSymbolicLinkKey], options: [.skipsHiddenFiles]) else { return [] }
        var files: [(url: URL, size: Int, date: Date)] = []
        for case let url as URL in iterator {
            guard url.pathExtension == "png",
                  let values = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey, .isRegularFileKey, .isSymbolicLinkKey]),
                  values.isRegularFile == true, values.isSymbolicLink != true,
                  let size = values.fileSize else { continue }
            files.append((url, size, values.contentModificationDate ?? .distantPast))
        }
        return files
    }
}
