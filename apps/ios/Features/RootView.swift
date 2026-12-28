import SwiftUI
import DesignSystem
import RevAMPedDomain

struct RootView: View {
    @Bindable var model: AppModel
    var interfaceDefaults: UserDefaults? = nil
    @Environment(\.scenePhase) private var scenePhase
    @State private var window: MusicWindow
    @State private var showsPlayer = false
    @State private var settings: SettingsEntry?
    @State private var queuePresentation: RootQueuePresentation?
    @State private var rootSheetIsPresented = false

    init(model: AppModel, interfaceDefaults: UserDefaults? = nil) {
        self.model = model
        self.interfaceDefaults = interfaceDefaults
        _window = State(initialValue: MusicWindow(destination: model.initialDestination))
    }

    private var covered: Bool {
        rootSheetIsPresented || settings != nil || showsPlayer || queuePresentation != nil
    }

    private func updateWindow() {
        model.navigation.update(window, active: scenePhase == .active, covered: covered)
    }

    var body: some View {
        let queueContext = RootQueueContext(model: model)
        TabView(selection: Binding(get: { window.destination }, set: { window.show($0) })) {
            Tab("Listen", systemImage: MusicDestination.listen.symbol, value: MusicDestination.listen) {
                DestinationNavigation(model: model, destination: .listen, settings: $settings, queueContext: queueContext, openQueue: presentQueue) {
                    ListenView(model: model, showsPlayer: $showsPlayer) { settings = .connectedServices }
                }
            }
            Tab("Library", systemImage: MusicDestination.library.symbol, value: MusicDestination.library) {
                DestinationNavigation(model: model, destination: .library, settings: $settings, queueContext: queueContext, openQueue: presentQueue) {
                    LibraryDestination(model: model)
                }
            }
            Tab("Playlists", systemImage: MusicDestination.playlists.symbol, value: MusicDestination.playlists) {
                DestinationNavigation(model: model, destination: .playlists, settings: $settings, queueContext: queueContext, openQueue: presentQueue) {
                    PlaylistsView(model: model) { settings = .connectedServices }
                }
            }
            Tab("Downloads", systemImage: MusicDestination.downloads.symbol, value: MusicDestination.downloads) {
                DestinationNavigation(model: model, destination: .downloads, settings: $settings, queueContext: queueContext, openQueue: presentQueue) {
                    DownloadsView(model: model) { settings = .connectedServices }
                }
            }
            Tab("Search", systemImage: MusicDestination.search.symbol, value: MusicDestination.search, role: .search) {
                DestinationNavigation(model: model, destination: .search, settings: $settings, queueContext: queueContext, openQueue: presentQueue) {
                    MusicSearchView(model: model)
                }
            }
        }
        .tabViewStyle(.sidebarAdaptable)
        .accessibilityIdentifier("revamped.root")
        .tabViewBottomAccessory(isEnabled: queueContext != nil && model.currentTrack != nil) {
            MiniPlayer(model: model, showsPlayer: $showsPlayer)
        }
        .sheet(isPresented: $showsPlayer, onDismiss: sheetDismissed) {
            if model.canUseSelectedLibrary { PlayerView(model: model) }
        }
        .sheet(item: queueSheetBinding, onDismiss: sheetDismissed) { request in
            RootQueueSheet(model: model, request: request)
                .id(request.id)
        }
        // The settings stack owns the service flow. Only music views follow library identity.
        .sheet(item: $settings, onDismiss: sheetDismissed) { entry in
            SettingsView(model: model, entry: entry)
        }
        .tint(Prism.actionTint)
        .environment(\.prismPalette, model.ambientPalette)
        .preferredColorScheme(model.appearance == "dark" ? .dark : model.appearance == "light" ? .light : nil)
        .defaultAppStorage(interfaceDefaults ?? InterfacePreferences.store(isDesignStudy: model.isDesignStudy))
        .environment(window)
        .onAppear { updateWindow() }
        .onChange(of: scenePhase) { _, _ in updateWindow() }
        .onChange(of: covered) { _, _ in updateWindow() }
        .onOpenURL { url in model.navigation.receive(url, in: window) }
        .onDisappear {
            model.navigation.close(window)
            if let ticket = model.signInTicket { model.cancelSignIn(ticket, in: window.id) }
        }
        .onChange(of: settings != nil || showsPlayer || queuePresentation != nil) { _, presented in
            if presented { rootSheetIsPresented = true }
        }
        .onChange(of: settings != nil || showsPlayer) { _, presented in
            if presented { queuePresentation = nil }
        }
        .onChange(of: model.libraryPresentationID) { _, _ in
            showsPlayer = false
            queuePresentation = nil
        }
        .onChange(of: model.canUseSelectedLibrary) { _, canUseLibrary in
            if !canUseLibrary {
                showsPlayer = false
                queuePresentation = nil
            }
        }
        .onChange(of: model.deviceCollection.librarySessionID) { _, _ in
            if let request = queuePresentation, !request.context.isCurrent(model) {
                queuePresentation = nil
            }
        }
        .task(id: model.playback.currentEntry) {
            if let track = model.currentTrack { await model.selectArtwork(for: track) }
        }
    }

    private var queueSheetBinding: Binding<RootQueuePresentation?> {
        let expectedID = queuePresentation?.id
        return Binding {
            guard settings == nil, !showsPlayer,
                  let request = queuePresentation, request.context.isCurrent(model) else { return nil }
            return request
        } set: { value in
            guard case nil = value, queuePresentation?.id == expectedID else { return }
            queuePresentation = nil
        }
    }

    private func presentQueue(_ context: RootQueueContext) {
        guard context.isCurrent(model), model.canUseSelectedLibrary,
              settings == nil, !showsPlayer, !rootSheetIsPresented,
              queuePresentation == nil else { return }
        rootSheetIsPresented = true
        queuePresentation = RootQueuePresentation(context: context)
    }

    private func sheetDismissed() {
        guard settings == nil, !showsPlayer, queuePresentation == nil else { return }
        rootSheetIsPresented = false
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
        } else if model.isSignedOutStudy {
            Text("Signed-out study · isolated library")
                .font(.caption.weight(.semibold))
                .padding(.vertical, 6)
                .frame(maxWidth: .infinity)
                .background(.bar)
                .accessibilityIdentifier("signedout.study.banner")
        }
        #else
        EmptyView()
        #endif
    }
}

extension MusicDestination {
    var symbol: String {
        switch self {
        case .listen: "waveform"
        case .library: "square.stack"
        case .playlists: "music.note.list"
        case .downloads: "arrow.down.circle"
        case .search: "magnifyingglass"
        }
    }

    var title: LocalizedStringKey {
        switch self {
        case .listen: "Listen"
        case .library: "Library"
        case .playlists: "Playlists"
        case .downloads: "Downloads"
        case .search: "Search"
        }
    }
}

private struct DestinationNavigation<Content: View>: View {
    let model: AppModel
    let destination: MusicDestination
    @Binding var settings: SettingsEntry?
    let queueContext: RootQueueContext?
    let openQueue: (RootQueueContext) -> Void
    @ViewBuilder let content: () -> Content

    var body: some View {
        NavigationStack {
            Group {
                if model.isLoadingDeviceLibrary {
                    ProgressView("Opening your device library…")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .accessibilityIdentifier("\(destination.rawValue).device.loading")
                } else if model.isDesignStudy && model.accountID == nil {
                    if let error = model.error {
                        StatusMessage(title: error)
                    } else {
                        ProgressView("Preparing design study…")
                    }
                } else if needsLibrary {
                    MusicStartView(model: model, destination: destination) {
                        settings = .connectedServices
                    }
                } else {
                    content()
                }
            }
            .safeAreaInset(edge: .top, spacing: 0) { StudyModeBanner(model: model) }
            .background { PrismBackground() }
            .navigationTitle(destination.title)
            .toolbar {
                if let queueContext {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("Up Next", systemImage: "list.bullet") {
                            guard queueContext.isCurrent(model) else { return }
                            openQueue(queueContext)
                        }
                        .accessibilityIdentifier("queue.open.global")
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Settings", systemImage: "gearshape") {
                        settings = .main
                    }
                    .accessibilityIdentifier("settings.open")
                }
            }
        }
        .id(model.libraryPresentationID)
    }

    /// A retained authorization never grants access to a protected person's music.
    /// Downloads and local playlists can still be useful before choosing a remote library.
    private var needsLibrary: Bool {
        if model.isUsingDeviceLibrary { return destination == .downloads }
        if model.requiresProfileSelection || model.accountID == nil { return true }
        switch destination {
        case .listen, .library: return model.selectedLibrary == nil
        case .search: return model.selectedLibrary == nil && model.offlineTracks.isEmpty
        case .playlists, .downloads: return false
        }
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
