import Foundation
import Observation

/// Signals changes to the existing model's dynamic Shortcut options.
/// The app owns this observer and supplies its registered metadata refresh action.
@MainActor
final class MacShortcutCatalogObserver {
    private weak var model: MacAppModel?
    private let refresh: @MainActor () -> Void
    private var isRunning = false
    private var generation = UUID()

    init(model: MacAppModel, refresh: @escaping @MainActor () -> Void) {
        self.model = model
        self.refresh = refresh
    }

    /// Arms once and refreshes the currently registered catalog immediately.
    func start() {
        guard !isRunning, model != nil else { return }
        isRunning = true
        generation = UUID()
        refreshCatalog(for: generation)
    }

    /// Retires queued changes and any one-shot watch from this admission.
    func stop() {
        isRunning = false
        generation = UUID()
    }

    private func refreshCatalog(for expectedGeneration: UUID) {
        guard isRunning, generation == expectedGeneration else { return }
        guard let model else { stop(); return }

        // Tracking is one-shot. Arm before refresh so synchronous catalog changes
        // made by the supplied action are observed by the next admission.
        withObservationTracking {
            _ = model.libraryPresentationID
            _ = model.deviceLibraryID
            _ = model.canUseSelectedLibrary
            _ = model.isLoadingDeviceLibrary
            _ = model.localMusicRecords
            _ = model.deviceCollection.libraryID
            _ = model.deviceCollection.librarySessionID
            _ = model.deviceCollection.playlists
            _ = model.deviceCollection.isLoading
            _ = model.deviceCollection.canEdit
        } onChange: { [weak self] in
            // Observation calls before the setter completes. Deferring to this
            // actor reads the settled values and coalesces that synchronous turn.
            Task { @MainActor [weak self] in
                guard !Task.isCancelled else { return }
                self?.refreshCatalog(for: expectedGeneration)
            }
        }
        refresh()
    }
}
