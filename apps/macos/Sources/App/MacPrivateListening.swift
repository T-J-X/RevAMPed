import Foundation
import LibraryStore
import Observation
import RevAMPedDomain

/// One active registry or verified Home person. The store is the only membership authority.
/// Late reads and writes from a previous person cannot populate a new window.
@MainActor @Observable
final class MacPrivateListening {
    let history = PrivateListeningHistory()
    private(set) var favourites: Set<ListeningRecordingID> = []
    private(set) var favouriteRevision: UInt64?
    private(set) var isUpdating = false
    private(set) var favouriteError: String?
    private(set) var scope: FavouriteTrackScope?
    @ObservationIgnored private var store: LibraryStore?
    @ObservationIgnored private var operation = UUID()
    @ObservationIgnored private var task: Task<Void, Never>?

    func activate(_ scope: FavouriteTrackScope?, store: LibraryStore?) {
        operation = UUID()
        task?.cancel()
        task = nil
        isUpdating = false
        favouriteError = nil
        favourites.removeAll()
        favouriteRevision = nil
        self.store = store
        self.scope = scope
        switch scope {
        case .device(let library): history.activate(.device(library), store: store)
        case .plex(let person): history.activate(.plex(person), store: store)
        case nil: history.activate(nil, store: nil)
        }
        if scope != nil { reload() }
    }

    func reload() {
        guard !isUpdating, let store, let scope else { return }
        update(scope: scope) { try await store.favouriteTracks(in: scope) }
    }

    func setFavourite(_ value: Bool, recording: ListeningRecordingID, revision: UInt64) {
        guard !isUpdating, favouriteRevision == revision, let store, let scope else { return }
        update(scope: scope) {
            try await store.setTrackFavourite(value, recordingID: recording, in: scope)
        }
    }

    private func update(scope: FavouriteTrackScope,
                        work: @escaping @MainActor () async throws -> FavouriteTrackSnapshot) {
        let expected = UUID()
        operation = expected
        isUpdating = true
        favouriteError = nil
        task = Task { [weak self] in
            defer {
                if let self, self.operation == expected {
                    self.isUpdating = false
                    self.task = nil
                }
            }
            do {
                try Task.checkCancellation()
                let snapshot = try await work()
                guard let self, !Task.isCancelled, self.operation == expected,
                      self.scope == scope, snapshot.scope == scope,
                      snapshot.revision >= (self.favouriteRevision ?? 0) else { return }
                self.favourites = snapshot.recordingIDs
                self.favouriteRevision = snapshot.revision
            } catch {
                guard let self, !Task.isCancelled, self.operation == expected else { return }
                self.favouriteError = "Couldn’t update Favourites on this Mac. Reload to check what was saved."
            }
        }
    }
}
