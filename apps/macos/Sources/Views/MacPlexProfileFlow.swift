import SwiftUI

/// A singleton native profile window can be reached from any app scene.
struct MacPlexProfilePresenter: ViewModifier {
    let model: MacAppModel
    @Environment(\.openWindow) private var openWindow
    @Environment(\.dismissWindow) private var dismissWindow

    func body(content: Content) -> some View {
        content
            .task { await model.start() }
            .onChange(of: model.showProfilePicker, initial: true) { _, presented in
                if presented { openWindow(id: "plex-profile") }
                else { dismissWindow(id: "plex-profile") }
            }
    }
}

struct MacPlexProfileFlow: View {
    let model: MacAppModel
    @Environment(\.dismissWindow) private var dismissWindow
    @State private var presentationID: UUID?

    var body: some View {
        let displayedPresentationID = model.profilePickerPresentationID
        MacPlexProfilePicker(
            profiles: model.homeProfiles.map {
                MacPlexProfileOption(id: $0.id, name: $0.title, isProtected: $0.isProtected)
            },
            currentProfileID: model.currentProfileID,
            isLoading: model.isLoadingHomeProfiles || model.isSelectingHomeProfile,
            errorMessage: model.homeProfileError,
            reload: { try? await model.reloadHomeProfiles() },
            select: { id, pin in try await model.selectHomeProfile(id: id, pin: pin) },
            onClose: {
                guard model.profilePickerPresentationID == displayedPresentationID else { return }
                dismissWindow(id: "plex-profile")
            }
        )
        .id(displayedPresentationID)
        .background { MacContentBackground() }
        .onAppear { presentationID = model.profilePickerPresentationID }
        .onChange(of: displayedPresentationID) { _, value in presentationID = value }
        .onDisappear {
            guard let presentationID else { return }
            Task { await model.cancelProfileSelection(expectedPresentationID: presentationID) }
        }
    }
}
