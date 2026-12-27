#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif
import Foundation
import Observation
import RevAMPedDomain

/// A verified Home identity or a validated local registry, never an account
/// string recovered from a track. Merely knowing this value grants no playback.
public enum ListeningHistoryScope: Hashable, Sendable, Codable {
    case device(DeviceLibraryID)
    case plex(PlexListeningPrincipal)

    var fingerprint: String {
        switch self {
        case .device(let id):
            LibraryStore.scopeKey(["listening-v1", "device", id.rawValue.uuidString])
        case .plex(let person):
            LibraryStore.scopeKey(["listening-v1", "plex", person.bootstrapAccountID, person.personID])
        }
    }

    func contains(_ id: MediaID) -> Bool {
        switch self {
        case .device(let library):
            guard let recording = UUID(uuidString: id.key) else { return false }
            return LocalMusicID(libraryID: library, rawValue: recording).mediaID == id
        case .plex(let person):
            return person.personID == id.account && id.server != "device-original" &&
                (try? PlexListeningRecording(principal: person, serverMachineID: id.server,
                    libraryID: id.library, recordingKey: id.key)) != nil
        }
    }
}

enum ListeningHistoryFailure: Error {
    case unavailable, invalidFile, invalidRecording, stale
}

/// Independent of the existing account-only journal. No older events are
/// attributed to a Home person who has not opted into local recommendations.
struct ListeningLedger: Codable, Sendable {
    static let limit = 10_000
    static let retention: TimeInterval = 365 * 86_400
    static let byteLimit = 16 * 1_024 * 1_024
    let version: Int
    let scopeKey: String
    var revision: UUID?
    var enabled: Bool
    var events: [ListeningEvent]

    init(scope: ListeningHistoryScope) {
        version = 1
        scopeKey = scope.fingerprint
        revision = nil
        enabled = false
        events = []
    }

    mutating func prune(at now: Date) {
        let oldest = now.addingTimeInterval(-Self.retention)
        events.removeAll { $0.endedAt < oldest || $0.endedAt > now }
        if events.count > Self.limit { events.removeFirst(events.count - Self.limit) }
    }

    func validate(scope: ListeningHistoryScope) throws {
        guard version == 1, scopeKey == scope.fingerprint, revision != nil,
              events.count <= Self.limit, Set(events.map(\.id)).count == events.count,
              events.allSatisfy({ scope.contains($0.trackID) && $0.listenedSeconds.isFinite &&
                  $0.listenedSeconds > 0 && $0.listenedSeconds <= 242 &&
                  $0.endedAt.timeIntervalSinceReferenceDate.isFinite }) else {
            throw ListeningHistoryFailure.invalidFile
        }
    }

    /// Only an explicit export request reaches this path. Random per-file
    /// identifiers preserve grouping without allowing stable cross-file joins.
    func export() throws -> Data {
        struct Play: Encodable {
            let recording: UUID
            let qualifiedAt: Date
            let observedSeconds: Double
        }
        struct Document: Encodable {
            let version = 1
            let plays: [Play]
        }
        var aliases: [MediaID: UUID] = [:]
        let plays = events.map { event in
            let id = aliases[event.trackID] ?? UUID()
            aliases[event.trackID] = id
            return Play(recording: id, qualifiedAt: event.endedAt, observedSeconds: event.listenedSeconds)
        }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys, .prettyPrinted]
        return try encoder.encode(Document(plays: plays))
    }

    var summary: [MediaID: DiscoveryListening] {
        guard enabled else { return [:] }
        var result: [MediaID: DiscoveryListening] = [:]
        for event in events {
            let previous = result[event.trackID]
            result[event.trackID] = .init(qualifyingPlays: (previous?.qualifyingPlays ?? 0) + 1,
                lastPlayed: max(previous?.lastPlayed ?? event.endedAt, event.endedAt))
        }
        return result
    }
}

enum ListeningChange: Sendable {
    case read, setEnabled(Bool, UUID?), clear(UUID?), record(ListeningEvent, UUID)
}

extension LibraryStore {
    private func hasRecording(_ id: MediaID, in scope: ListeningHistoryScope) -> Bool {
        guard scope.contains(id) else { return false }
        switch scope {
        case .device(let library):
            guard let registry = manifest.deviceMusic, registry.id == library else { return false }
            return registry.records.contains { $0.id.mediaID == id && $0.isPlayable }
        case .plex:
            return catalog(account: id.account, server: id.server, library: id.library).contains { $0.id == id }
                || manifest.artifacts.contains { $0.item.id == id && !$0.retentionIDs.isEmpty }
        }
    }

    /// A positive flag in an old ledger cannot resume recording by itself.
    /// The independent, content-free receipt must match this exact setting
    /// revision. A failed pause after receipt removal still stays paused.
    private static func consent(_ directory: Int32, _ name: String) throws -> UUID? {
        let fd = openat(directory, name, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        guard fd >= 0 else {
            if errno == ENOENT { return nil }
            throw ListeningHistoryFailure.invalidFile
        }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG),
              info.st_nlink == 1, info.st_size == 36 else { throw ListeningHistoryFailure.invalidFile }
        let bytes = try LyricsStore.readBounded(fd, 36)
        guard let value = UUID(uuidString: String(decoding: bytes, as: UTF8.self)),
              bytes == Data(value.uuidString.utf8) else { throw ListeningHistoryFailure.invalidFile }
        return value
    }

    /// One held directory, no-follow reads, exclusive app-local writer, atomic
    /// publish. A first (disabled) read creates no history file or directory.
    func listening(_ scope: ListeningHistoryScope, _ change: ListeningChange = .read,
                   now: Date = .now,
                   writer: @Sendable (Data, Int32, String, Bool) throws -> Void = LyricsStore.writeAtomically
    ) throws -> ListeningLedger {
        try Task.checkCancellation()
        if case .device(let library) = scope, manifest.deviceMusic?.id != library {
            throw ListeningHistoryFailure.unavailable
        }
        let folder = "PrivateListening"
        let name = scope.fingerprint + ".json"
        let parent = open(root.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard parent >= 0 else { throw ListeningHistoryFailure.unavailable }
        defer { close(parent) }
        if case .setEnabled(true, _) = change,
           mkdirat(parent, folder, 0o700) != 0 && errno != EEXIST { throw ListeningHistoryFailure.unavailable }
        let directory = openat(parent, folder, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard directory >= 0 else {
            if errno == ENOENT, case .read = change { return ListeningLedger(scope: scope) }
            throw ListeningHistoryFailure.unavailable
        }
        defer { close(directory) }
        guard flock(directory, LOCK_EX | LOCK_NB) == 0 else { throw ListeningHistoryFailure.unavailable }
        try Self.excludeFromBackup(root.appendingPathComponent(folder, isDirectory: true))

        let fd = openat(directory, name, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        var ledger = ListeningLedger(scope: scope)
        if fd >= 0 {
            defer { close(fd) }
            var info = stat()
            guard fstat(fd, &info) == 0, info.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG),
                  info.st_nlink == 1, info.st_size > 0, info.st_size <= ListeningLedger.byteLimit else {
                throw ListeningHistoryFailure.invalidFile
            }
            let bytes = try LyricsStore.readBounded(fd, ListeningLedger.byteLimit)
            ledger = try JSONDecoder().decode(ListeningLedger.self, from: bytes)
            try ledger.validate(scope: scope)
        } else if errno != ENOENT { throw ListeningHistoryFailure.invalidFile }
        let receipt = scope.fingerprint + ".consent"
        let authorization = try Self.consent(directory, receipt)
        if ledger.enabled && (authorization == nil || authorization != ledger.revision) { ledger.enabled = false }
        let previousCount = ledger.events.count
        let rotatesConsent: Bool
        ledger.prune(at: now)
        switch change {
        case .read:
            if previousCount == ledger.events.count { return ledger }
            rotatesConsent = false
        case .setEnabled(let value, let expected):
            guard ledger.revision == expected else { throw ListeningHistoryFailure.stale }
            ledger.enabled = value
            ledger.revision = UUID()
            rotatesConsent = true
        case .clear(let expected):
            guard ledger.revision == expected else { throw ListeningHistoryFailure.stale }
            ledger.events = []
            ledger.revision = UUID()
            rotatesConsent = true
        case .record(let event, let expected):
            rotatesConsent = false
            guard ledger.enabled, ledger.revision == expected else { throw ListeningHistoryFailure.stale }
            guard hasRecording(event.trackID, in: scope), event.endedAt <= now,
                  event.endedAt >= now.addingTimeInterval(-ListeningLedger.retention),
                  event.listenedSeconds.isFinite, (0...242).contains(event.listenedSeconds),
                  event.listenedSeconds > 0 else { throw ListeningHistoryFailure.invalidRecording }
            if ledger.events.contains(where: { $0.id == event.id }) { return ledger }
            ledger.events.append(event)
            ledger.prune(at: now)
        }
        if rotatesConsent, authorization != nil {
            guard unlinkat(directory, receipt, 0) == 0 else { throw ListeningHistoryFailure.unavailable }
        }
        let data = try JSONEncoder().encode(ledger)
        guard data.count <= ListeningLedger.byteLimit else { throw ListeningHistoryFailure.invalidFile }
        try Task.checkCancellation()
        try writer(data, directory, name, fd >= 0)
        if rotatesConsent, ledger.enabled, let revision = ledger.revision {
            try writer(Data(revision.uuidString.utf8), directory, receipt, false)
        }
        return ledger
    }

    /// Summarize at the storage boundary so a large history cannot monopolize
    /// the main actor when a profile is selected or playback qualifies.
    fileprivate func listeningPresentation(_ scope: ListeningHistoryScope, _ change: ListeningChange)
    throws -> (revision: UUID?, enabled: Bool, plays: Int, history: [MediaID: DiscoveryListening]) {
        let ledger = try listening(scope, change)
        return (ledger.revision, ledger.enabled, ledger.events.count, ledger.summary)
    }

    func listeningExport(_ scope: ListeningHistoryScope, revision: UUID) throws -> Data {
        let ledger = try listening(scope)
        guard ledger.revision == revision else { throw ListeningHistoryFailure.stale }
        return try ledger.export()
    }
}

/// The active app holds one of these. Every command carries its presenting
/// session. Retiring a scope immediately removes its visible evidence.
@MainActor @Observable
public final class PrivateListeningHistory {
    public private(set) var sessionID = UUID()
    public private(set) var changeID = UUID()
    public private(set) var isEnabled = false
    public private(set) var isLoading = false
    public private(set) var isAvailable = false
    public private(set) var error: String?
    public private(set) var playCount = 0
    public private(set) var history: [MediaID: DiscoveryListening] = [:]
    @ObservationIgnored private var scope: ListeningHistoryScope?
    @ObservationIgnored private var store: LibraryStore?
    @ObservationIgnored private var progress = ListeningProgress()
    @ObservationIgnored private var revision: UUID?
    @ObservationIgnored private var command = UUID()
    @ObservationIgnored private var tail: Task<Void, Never>?

    public init() {}

    public func activate(_ scope: ListeningHistoryScope?, store: LibraryStore?) {
        guard self.scope != scope || self.store !== store || error != nil else { return }
        sessionID = UUID()
        changeID = UUID()
        command = UUID()
        progress = ListeningProgress()
        self.scope = scope
        self.store = store
        history = [:]
        playCount = 0
        isEnabled = false
        isLoading = false
        isAvailable = false
        error = nil
        revision = nil
        if scope != nil, store != nil { schedule(.read, control: true) }
    }

    /// Missing consent is different from a known empty play history.
    public func hasPermission(for account: String) -> Bool {
        guard isAvailable, isEnabled, !isLoading, case .plex(let principal) = scope else { return false }
        return principal.personID == account
    }

    public func playedIDs(for account: String) -> Set<MediaID>? {
        guard hasPermission(for: account) else { return nil }
        return Set(history.keys)
    }

    public func reload(in session: UUID) {
        guard session == sessionID, !isLoading else { return }
        schedule(.read, control: true)
    }

    /// Foreground revalidation prunes expired evidence without restarting
    /// the current pass and counting an already qualified song a second time.
    public func refreshOnForeground() {
        guard !isLoading, isAvailable, revision != nil else { return }
        schedule(.read, control: false)
    }

    public func setEnabled(_ value: Bool, in session: UUID) {
        guard session == sessionID, isAvailable, !isLoading, value != isEnabled else { return }
        if !value { isEnabled = false; history = [:] }
        schedule(.setEnabled(value, revision), control: true)
    }

    public func clear(in session: UUID) {
        guard session == sessionID, isAvailable, !isLoading, revision != nil else { return }
        schedule(.clear(revision), control: true)
    }

    public func receive(_ observation: ListeningObservation, at now: ContinuousClock.Instant = .now) {
        guard isAvailable, isEnabled, !isLoading, let revision,
              let listen = progress.receive(observation, at: now),
              scope?.contains(listen.recording) == true else { return }
        let event = ListeningEvent(id: listen.id, trackID: listen.recording, listenedSeconds: listen.observedSeconds)
        schedule(.record(event, revision), control: false)
    }

    public func export(in session: UUID) async throws -> Data {
        let expected = command
        await tail?.value
        guard sessionID == session, expected == command, isAvailable, !isLoading,
              let scope, let store, let revision else { throw ListeningHistoryFailure.stale }
        let data = try await store.listeningExport(scope, revision: revision)
        try Task.checkCancellation()
        guard sessionID == session, expected == command, revision == self.revision else {
            throw ListeningHistoryFailure.stale
        }
        return data
    }

    func settle() async { await tail?.value }

    private func schedule(_ change: ListeningChange, control: Bool) {
        guard let store, let scope else { return }
        if control {
            command = UUID()
            changeID = UUID()
            isLoading = true
            progress = ListeningProgress()
        }
        let lifetime = sessionID, expected = command, previous = tail
        tail = Task { [weak self] in
            // A clear or pause follows any admitted write, even after a switch.
            // Old work can neither repopulate the new screen nor jump the clear.
            await previous?.value
            do {
                let ledger = try await store.listeningPresentation(scope, change)
                guard let self, self.sessionID == lifetime, self.command == expected else { return }
                self.changeID = UUID()
                self.revision = ledger.revision
                self.history = ledger.history
                self.playCount = ledger.plays
                self.isEnabled = ledger.enabled
                self.isAvailable = true
                self.error = nil
                self.isLoading = false
            } catch {
                guard let self, self.sessionID == lifetime, self.command == expected else { return }
                self.changeID = UUID()
                self.progress = ListeningProgress()
                self.history = [:]
                self.playCount = 0
                self.isEnabled = false
                self.isAvailable = false
                self.isLoading = false
                self.error = "Couldn’t read or save listening history. Recording is paused on this device. Reload to check what was saved."
            }
        }
    }
}
