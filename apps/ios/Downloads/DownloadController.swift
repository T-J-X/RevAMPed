import Foundation
import LibraryStore
import Network
import Observation
import RevAMPedDomain

/// Owns foreground transfer tasks separately from the offline music library. Account changes cancel
/// old tasks; an expensive/constrained/cellular path cannot continue a Wi-Fi-only transfer.
@MainActor
@Observable
final class DownloadController {
    struct TransferProgress {
        let received: Int64
        let expected: Int64?
        var fraction: Double? {
            guard let expected, expected > 0 else { return nil }
            return min(1, Double(received) / Double(expected))
        }
    }

    private(set) var jobs: [DownloadJob] = []
    private(set) var progress: [MediaID: TransferProgress] = [:]
    private(set) var activeTracks: [MediaID: Track] = [:]
    private(set) var isEligibleWiFi = false
    private(set) var message: String?
    var wifiOnly = true {
        didSet { if wifiOnly && !isEligibleWiFi { cancelAll() } }
    }
    @ObservationIgnored private let store: LibraryStore
    @ObservationIgnored private let monitor = NWPathMonitor()
    @ObservationIgnored private var tasks: [MediaID: Task<Void, Never>] = [:]
    @ObservationIgnored private var generations: [MediaID: UUID] = [:]
    @ObservationIgnored private var account: String?

    init(store: LibraryStore) {
        self.store = store
        monitor.pathUpdateHandler = { [weak self] path in
            let allowed = path.status == .satisfied && path.usesInterfaceType(.wifi) && !path.isExpensive && !path.isConstrained
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.isEligibleWiFi = allowed
                if !allowed && self.wifiOnly && !self.tasks.isEmpty {
                    self.message = "Wi-Fi-only downloads stopped because the network changed. Retry on an unmetered Wi-Fi connection."
                    self.cancelAll()
                }
            }
        }
        monitor.start(queue: DispatchQueue(label: "RevAMPed.DownloadPath"))
    }

    /// Changing accounts clears displayed private state immediately and cancels the previous account.
    func activate(account: String?) async {
        guard self.account != account else { await refresh(); return }
        cancelAll(); jobs = []; progress = [:]; message = nil
        self.account = account
        await refresh()
    }

    /// Starts a bounded foreground Original transfer. The caller obtains the request from PlexKit.
    func start(track: Track, part: MediaPart, request: AuthorizedRequest, retentionID: String) {
        guard track.id.account == account else { message = LibraryStoreError.invalidScope.localizedDescription; return }
        guard tasks[track.id] == nil else { return }
        guard !wifiOnly || isEligibleWiFi else {
            message = "Downloads are set to Wi-Fi only. Connect to an unmetered Wi-Fi network, then retry."
            return
        }
        let generation = UUID(); generations[track.id] = generation
        activeTracks[track.id] = track
        let wifiOnly = wifiOnly
        message = nil
        tasks[track.id] = Task { [weak self] in
            guard let self else { return }
            do {
                _ = try await store.downloadOriginal(track: track, part: part, request: request, retentionID: retentionID, wifiOnly: wifiOnly) { [weak self] received, expected in
                    Task { @MainActor [weak self] in
                        guard let self, self.generations[track.id] == generation else { return }
                        self.progress[track.id] = .init(received: received, expected: expected)
                    }
                }
            } catch {
                if self.generations[track.id] == generation { self.message = error.localizedDescription }
            }
            if self.generations[track.id] == generation {
                self.tasks[track.id] = nil; self.generations[track.id] = nil; self.progress[track.id] = nil
                self.activeTracks[track.id] = nil
            }
            await self.refresh()
        }
    }

    /// Cancels one transfer; retry always starts from the beginning until validated resume is added.
    func cancel(_ id: MediaID) { tasks[id]?.cancel() }

    /// Used on account change or loss of an eligible path; completed retained files stay untouched.
    func cancelAll() {
        for task in tasks.values { task.cancel() }
        tasks.removeAll(); generations.removeAll(); progress.removeAll(); activeTracks.removeAll()
    }

    /// Reloads durable activity. Jobs interrupted by a terminated process are explicit failures.
    func refresh() async {
        guard let account else { jobs = []; return }
        let loaded = await store.downloadJobs(account: account)
        guard self.account == account else { return }
        jobs = loaded
    }

    deinit { monitor.cancel() }
}
