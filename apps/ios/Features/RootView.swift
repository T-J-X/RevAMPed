import SwiftUI
import DesignSystem
import RevAMPedDomain

struct RootView: View {
    @Bindable var model: AppModel
    var interfaceDefaults: UserDefaults? = nil
    @State private var destination: MusicDestination = .listen
    @State private var showsPlayer = false
    @State private var showsSettings = false
    @State private var queuePresentation: RootQueuePresentation?
    @State private var switchesProfileAfterSettings = false
    @State private var profilePresentationReady = false
    @State private var rootSheetIsPresented = false
    @Environment(\.openURL) private var openURL

    var body: some View {
        let queueContext = RootQueueContext(model: model)
        TabView(selection: $destination) {
            Tab("Listen", systemImage: "waveform", value: MusicDestination.listen) {
                DestinationNavigation(model: model, title: "Listen", showsSettings: $showsSettings, queueContext: queueContext, openQueue: presentQueue) {
                    ListenView(model: model, showsPlayer: $showsPlayer)
                }
            }
            Tab("Library", systemImage: "square.stack", value: MusicDestination.library) {
                DestinationNavigation(model: model, title: "Library", showsSettings: $showsSettings, queueContext: queueContext, openQueue: presentQueue) {
                    LibraryDestination(model: model)
                }
            }
            Tab("Playlists", systemImage: "music.note.list", value: MusicDestination.playlists) {
                DestinationNavigation(model: model, title: "Playlists", showsSettings: $showsSettings, queueContext: queueContext, openQueue: presentQueue) {
                    PlaylistsView(model: model)
                }
            }
            Tab("Downloads", systemImage: "arrow.down.circle", value: MusicDestination.downloads) {
                DestinationNavigation(model: model, title: "Downloads", showsSettings: $showsSettings, queueContext: queueContext, openQueue: presentQueue) {
                    DownloadsView(model: model)
                }
            }
            Tab("Search", systemImage: "magnifyingglass", value: MusicDestination.search, role: .search) {
                DestinationNavigation(model: model, title: "Search", showsSettings: $showsSettings, queueContext: queueContext, openQueue: presentQueue) {
                    MusicSearchView(model: model)
                }
            }
        }
        .tabViewStyle(.sidebarAdaptable)
        .accessibilityIdentifier("revamped.root")
        .tabViewBottomAccessory(isEnabled: model.currentTrack != nil) {
            MiniPlayer(model: model, showsPlayer: $showsPlayer)
        }
        .disabled(model.requiresProfileSelection && !model.isUsingDeviceLibrary)
        .sheet(isPresented: $showsPlayer, onDismiss: presentProfileAfterSheet) { PlayerView(model: model) }
        .sheet(item: queueSheetBinding, onDismiss: presentProfileAfterSheet) { request in
            RootQueueSheet(model: model, request: request)
                .id(request.id)
        }
        .sheet(isPresented: $showsSettings, onDismiss: switchProfileIfRequested) {
            SettingsView(model: model) {
                switchesProfileAfterSettings = true
                showsSettings = false
            }
        }
        .fullScreenCover(isPresented: Binding(get: {
            model.requiresProfileSelection && !model.isUsingDeviceLibrary && profilePresentationReady
        }, set: { _ in })) {
            HomeProfileView(model: model).interactiveDismissDisabled()
        }
        .tint(Prism.azure)
        .environment(\.prismPalette, model.ambientPalette)
        .preferredColorScheme(model.appearance == "dark" ? .dark : model.appearance == "light" ? .light : nil)
        .defaultAppStorage(interfaceDefaults ?? InterfacePreferences.store(isDesignStudy: model.isDesignStudy))
        .onChange(of: model.authURL) { _, url in
            if let url { openURL(url) }
        }
        .onChange(of: model.requestedDestination, initial: true) { _, requested in
            destination = MusicDestination(rawValue: requested) ?? .listen
        }
        .onChange(of: destination) { _, destination in
            model.requestedDestination = destination.rawValue
        }
        .onChange(of: showsSettings || showsPlayer || queuePresentation != nil) { _, presented in
            if presented { rootSheetIsPresented = true }
        }
        .onChange(of: showsSettings || showsPlayer) { _, presented in
            if presented { queuePresentation = nil }
        }
        .onChange(of: model.libraryPresentationID) { _, _ in
            showsSettings = false
            showsPlayer = false
            queuePresentation = nil
            switchesProfileAfterSettings = false
            rootSheetIsPresented = false
            profilePresentationReady = model.requiresProfileSelection && !model.isUsingDeviceLibrary
        }
        .onChange(of: model.requiresProfileSelection && !model.isUsingDeviceLibrary, initial: true) { _, required in
            if required && (rootSheetIsPresented || showsSettings || showsPlayer || queuePresentation != nil) {
                profilePresentationReady = false
                showsSettings = false
                showsPlayer = false
                queuePresentation = nil
            } else {
                profilePresentationReady = required
            }
        }
        .onChange(of: model.deviceCollection.librarySessionID) { _, _ in
            if let request = queuePresentation, !request.context.isCurrent(model) {
                queuePresentation = nil
            }
        }
        .task(id: model.currentTrack?.id) {
            if let track = model.currentTrack { await model.selectArtwork(for: track) }
        }
    }

    private var queueSheetBinding: Binding<RootQueuePresentation?> {
        let expectedID = queuePresentation?.id
        return Binding {
            guard !showsSettings, !showsPlayer,
                  let request = queuePresentation, request.context.isCurrent(model) else { return nil }
            return request
        } set: { value in
            guard case nil = value, queuePresentation?.id == expectedID else { return }
            queuePresentation = nil
        }
    }

    private func presentQueue(_ context: RootQueueContext) {
        guard context.isCurrent(model), model.canUseSelectedLibrary,
              !showsSettings, !showsPlayer, !rootSheetIsPresented,
              queuePresentation == nil else { return }
        profilePresentationReady = false
        rootSheetIsPresented = true
        queuePresentation = RootQueuePresentation(context: context)
    }

    private func switchProfileIfRequested() {
        rootSheetIsPresented = false
        guard switchesProfileAfterSettings else { presentProfileAfterSheet(); return }
        switchesProfileAfterSettings = false
        Task { await model.beginHomeProfileSelection() }
    }

    private func presentProfileAfterSheet() {
        guard !showsSettings, !showsPlayer,
              queuePresentation?.context.isCurrent(model) != true else { return }
        rootSheetIsPresented = false
        profilePresentationReady = model.requiresProfileSelection && !model.isUsingDeviceLibrary
    }
}

struct StudyModeBanner: View {
    let model: AppModel

    var body: some View {
        #if DEBUG
        if model.isDesignStudy {
            Text("Design study · synthetic music")
                .font(.system(size: 12, weight: .semibold))
                .padding(.vertical, 6)
                .frame(maxWidth: .infinity)
                .background(.bar)
                .accessibilityIdentifier("design.study.banner")
        }
        #else
        EmptyView()
        #endif
    }
}

private enum MusicDestination: String, Hashable {
    case listen, library, playlists, downloads, search
}

private struct DestinationNavigation<Content: View>: View {
    let model: AppModel
    let title: LocalizedStringKey
    @Binding var showsSettings: Bool
    let queueContext: RootQueueContext?
    let openQueue: (RootQueueContext) -> Void
    @ViewBuilder let content: () -> Content

    var body: some View {
        NavigationStack {
            content()
                .safeAreaInset(edge: .top, spacing: 0) { StudyModeBanner(model: model) }
                .background { PrismBackground() }
                .navigationTitle(title)
                .toolbar {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("Up Next", systemImage: "list.bullet") {
                            guard let queueContext, queueContext.isCurrent(model) else { return }
                            openQueue(queueContext)
                        }
                        .disabled(queueContext == nil)
                        .accessibilityIdentifier("queue.open.global")
                    }
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("Account and settings", systemImage: "person.crop.circle") {
                            showsSettings = true
                        }
                        .accessibilityIdentifier("settings.open")
                    }
                }
        }
        .id(model.libraryPresentationID)
    }
}

private struct RootQueueContext {
    let presentationID: UUID
    let accountID: String?
    let deviceLibraryID: DeviceLibraryID?
    let deviceSessionID: UUID?

    @MainActor
    init?(model: AppModel) {
        guard model.canUseSelectedLibrary,
              model.isUsingDeviceLibrary || !model.requiresProfileSelection else { return nil }
        if let library = model.deviceLibraryID {
            guard model.deviceCollection.libraryID == library else { return nil }
            deviceSessionID = model.deviceCollection.librarySessionID
        } else {
            guard model.accountID != nil else { return nil }
            deviceSessionID = nil
        }
        presentationID = model.libraryPresentationID
        accountID = model.accountID
        deviceLibraryID = model.deviceLibraryID
    }

    @MainActor
    func isCurrent(_ model: AppModel) -> Bool {
        guard model.libraryPresentationID == presentationID,
              model.accountID == accountID, model.deviceLibraryID == deviceLibraryID,
              model.isUsingDeviceLibrary || !model.requiresProfileSelection else { return false }
        if let library = deviceLibraryID {
            return model.deviceCollection.libraryID == library
                && model.deviceCollection.librarySessionID == deviceSessionID
        }
        return accountID != nil
    }
}

private struct RootQueuePresentation: Identifiable {
    let id = UUID()
    let context: RootQueueContext
}

private struct RootQueueSheet: View {
    let model: AppModel
    let request: RootQueuePresentation

    var body: some View {
        if request.context.isCurrent(model) {
            QueueView(model: model)
        } else {
            Color.clear.accessibilityHidden(true)
        }
    }
}

@MainActor
private enum InterfacePreferences {
    static let study = UserDefaults(suiteName: "dev.revamped.design-study") ?? .standard

    static func store(isDesignStudy: Bool) -> UserDefaults {
        isDesignStudy ? study : .standard
    }
}

struct StatusMessage: View {
    let title: String
    var systemImage = "exclamationmark.triangle"

    var body: some View {
        Label(title, systemImage: systemImage)
            .font(.subheadline)
            .foregroundStyle(.primary)
            .fixedSize(horizontal: false, vertical: true)
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.background, in: .rect(cornerRadius: 18))
            .accessibilityElement(children: .combine)
    }
}
