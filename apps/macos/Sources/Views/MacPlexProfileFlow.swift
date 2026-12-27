import PlexKit
import SwiftUI

/// A sheet owned by the Connected Services tab. Each callback belongs to this presentation.
struct MacPlexProfileFlow: View {
    let model: MacAppModel
    let presentationID: UUID

    var body: some View {
        MacPlexProfilePicker(
            profiles: model.homeProfiles.map {
                MacPlexProfileOption(id: $0.id, name: $0.title, isProtected: $0.isProtected)
            },
            currentProfileID: model.currentProfileID,
            isLoading: model.isLoadingHomeProfiles || model.isSelectingHomeProfile,
            errorMessage: model.homeProfileError,
            reload: {
                guard model.profilePickerPresentationID == presentationID else { return }
                try? await model.reloadHomeProfiles()
            },
            select: { id, pin in
                guard model.profilePickerPresentationID == presentationID else { throw CancellationError() }
                try await model.selectHomeProfile(id: id, pin: pin)
            },
            onClose: close
        )
        .background { MacContentBackground() }
        .onDisappear(perform: close)
    }

    private func close() {
        Task { await model.cancelProfileSelection(expectedPresentationID: presentationID) }
    }
}
