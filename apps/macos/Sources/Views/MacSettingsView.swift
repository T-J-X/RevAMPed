import AppKit
import DesignSystem
import LibraryStore
import PlexKit
import SwiftUI
import UniformTypeIdentifiers

struct MacSettingsView: View {
    @Bindable var model: MacAppModel
    @Environment(MacAppIconController.self) private var appIconController
    @AppStorage("appearance") private var appearance = "system"
    @AppStorage("useArtworkColors") private var useArtworkColors = true
    @AppStorage("animateArtworkBackgrounds") private var animateArtworkBackgrounds = true
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.openWindow) private var openWindow
    @State private var showsOutput = false
    var labels = MacSongLabelSettings()

    var body: some View {
        TabView(selection: $model.settingsCategory) {
            Tab("Appearance", systemImage: "paintpalette", value: MacSettingsCategory.appearance) {
                appearanceForm
            }
            Tab("Playback", systemImage: "play.circle", value: MacSettingsCategory.playback) {
                playbackForm
            }
            Tab("Music Storage", systemImage: "internaldrive", value: MacSettingsCategory.musicStorage) {
                if model.settingsCategory == .musicStorage {
                    MacMusicStorageView(model: model)
                }
            }
            Tab("Connected Services", systemImage: "link", value: MacSettingsCategory.connectedServices) {
                MacConnectedServicesSettings(model: model)
            }
        }
        .frame(width: 580, height: 560)
        .accessibilityIdentifier("revamped-settings")
        .onDisappear { model.retireMusicStorageReview() }
        .sheet(isPresented: $showsOutput) { MacAudioOutputPickerView(model: model) }
        .onChange(of: model.libraryPresentationID) { _, _ in showsOutput = false }
    }

    private var appearanceForm: some View {
        Form {
            Section("Appearance") {
                Picker("Appearance", selection: $appearance) {
                    Text("System").tag("system")
                    Text("Light").tag("light")
                    Text("Dark").tag("dark")
                }
                .pickerStyle(.segmented)
                .accessibilityIdentifier("appearance-picker")
                Text("RevAMPed follows your Mac’s contrast, transparency, and motion preferences.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Section {
                Toggle("Use artwork colors", isOn: $useArtworkColors)
                    .accessibilityIdentifier("settings-artwork-colors")
                Toggle("Animate artwork backgrounds", isOn: $animateArtworkBackgrounds)
                    .accessibilityIdentifier("settings-artwork-motion")
            } header: {
                Text("Artwork")
            } footer: {
                if model.isDemo {
                    Text("Return to your library to change artwork preferences.")
                } else if reduceMotion {
                    Text("Reduce Motion keeps backgrounds still. Your animation preference is saved.")
                } else {
                    Text("Player backgrounds move during playback. Visualizer presets have their own colors.")
                }
            }
            .disabled(model.isDemo)
            Section {
                Toggle("Explicit content", isOn: labels.$explicit)
                    .accessibilityIdentifier("music.labels.explicit")
                Toggle("Source quality", isOn: labels.$quality)
                    .accessibilityIdentifier("music.labels.quality")
                Toggle("Audio codec", isOn: labels.$codec)
                    .accessibilityIdentifier("music.labels.codec")
            } header: {
                Text("Song labels")
            } footer: {
                Text("Show known details beside songs. Explicit marks come from the source. Quality describes the recording. You can always open Audio Details in the player.")
            }
            .disabled(model.isDemo)
            Section("Dock icon") {
                MacAppIconSettingsView(controller: appIconController)
            }
            MacSettingsVisualizerSection(model: model)
            Section("About") {
                LabeledContent("RevAMPed", value: "Your personal music library")
                Text("Abstract covers stand in for missing artwork. Audio details show the original format and output separately.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }

    private var playbackForm: some View {
        Form {
            Section("Sound") {
                if model.outputRouting != nil {
                    Button("Choose Audio Output", systemImage: "hifispeaker") { showsOutput = true }
                        .accessibilityIdentifier("settings-choose-output")
                }
                Button("Open Equalizer", systemImage: "slider.vertical.3") { openWindow(id: "equalizer") }
                    .accessibilityIdentifier("settings-open-equalizer")
                if model.transport.currentTrack != nil || model.transport.isSleepTimerActive {
                    Menu("Sleep Timer", systemImage: "moon.zzz") { MacSleepTimerActions(model: model) }
                    MacSleepTimerStatus(model: model)
                }
            }
            if model.privateListening.scope != nil {
                MacHistorySettings(history: model.listeningHistory)
                    .id(model.listeningHistory.sessionID)
            } else {
                Section("Listening history") {
                    Text("Listening history is off by default. Choose a library to manage it here.")
                        .foregroundStyle(.secondary)
                }
            }
            Section("Lyrics") {
                Toggle("Find Lyrics Automatically", isOn: Binding(
                    get: { model.findsLyricsAutomatically },
                    set: { model.findsLyricsAutomatically = $0 }
                ))
                .accessibilityIdentifier("settings-automatic-lyrics")
                Text("While Lyrics is visible, look up this song’s title, artist, album and duration with LRCLIB. Saved and embedded lyrics take priority. Online results stay in memory for this session.")
                    .font(.callout)
                    .foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)
                if !model.isAutomaticLyricsConfigured {
                    Text("Automatic lyrics are unavailable right now. You can still add a TXT or LRC file in the player.")
                        .font(.callout)
                        .foregroundStyle(.primary)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("settings-lyrics-not-configured")
                }
            }
        }
        .formStyle(.grouped)
    }
}

@MainActor
private struct MacSettingsVisualizerSection: View {
    let model: MacAppModel
    @Environment(\.openWindow) private var openWindow
    @State private var showsPaletteControls = false

    var body: some View {
        let palette = MacVisualizerPalettePresentation(model: model)
        Section("Visualizer") {
            MacVisualizerDesignControls(preferences: model.visualizerPreferences,
                editColors: { showsPaletteControls = true })
            Text(palette.sourceDescription)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("settings-visualizer-colour-source")
            Text("Styles and colours are saved separately for each On This Mac library and verified Plex profile. Playlist colours apply to the playlist selected in Colours.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Button("Open Now Playing", systemImage: "play.rectangle") {
                openWindow(id: "now-playing")
            }
            .accessibilityIdentifier("settings-open-now-playing")
            Button("Open Visualizer Window", systemImage: "sparkles") {
                openWindow(id: "visualizer")
            }
            .accessibilityIdentifier("settings-open-visualizer")
            Text("Start or stop the visualizer and choose Full HD or 4K in the player or visualizer window.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityIdentifier("settings-visualizer-section")
        .sheet(isPresented: $showsPaletteControls) {
            MacVisualizerPaletteControls(model: model,
                artworkColors: palette.artwork.map { PrismVisualizerColors(artworkPalette: $0) })
                .id(model.visualizerPreferences.contextID)
        }
        .onChange(of: model.visualizerPreferences.contextID) { _, _ in
            showsPaletteControls = false
        }
        .onChange(of: model.deviceCollection.librarySessionID) { _, _ in
            showsPaletteControls = false
        }
        .onChange(of: model.selectedServerID) { _, _ in
            showsPaletteControls = false
        }
        .onChange(of: model.selectedLibraryID) { _, _ in
            showsPaletteControls = false
        }
        .onChange(of: model.remotePlaylistContext?.id) { oldID, newID in
            guard oldID != nil, oldID != newID else { return }
            showsPaletteControls = false
        }
    }
}

/// Presentation lives here even while the active music library is retired or replaced.
@MainActor
private struct MacConnectedServicesSettings: View {
    let model: MacAppModel
    @Environment(\.openWindow) private var openWindow
    @State private var inspected = false
    @State private var disconnectPresentation: MacAppModel.ServiceRemoval?
    private struct PickerRequest: Identifiable { let id: UUID }

    private var status: LocalizedStringKey {
        switch model.servicePolicy.state {
        case .disconnected: "Disconnected"
        case .connecting: "Connecting…"
        case .locked: "Choose a profile"
        case .connected: "Connected"
        case .reconnect: "Connection interrupted"
        case .serverError: "Library unavailable"
        case .disconnecting: "Disconnecting…"
        case .disconnectFailed: "Couldn’t disconnect"
        }
    }

    var body: some View {
        let presentation = model.libraryPresentationID
        let visit = model.catalogueVisit
        let picker = model.profilePickerPresentationID
        Form {
            Section {
                HStack(spacing: 12) {
                    Image(systemName: "externaldrive.connected.to.line.below")
                        .font(.title)
                        .foregroundStyle(MacPalette.action)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Plex").font(.headline)
                        if inspected { Text(status).foregroundStyle(.secondary) }
                    }
                    Spacer()
                    if !inspected || model.isBusy || model.isDisconnecting {
                        ProgressView().controlSize(.small)
                            .accessibilityLabel("Checking your connection")
                    }
                }
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("plex-connection-state")

                if inspected {
                    if let detail = model.serviceError {
                        Text(detail)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityIdentifier("service-detail")
                    }
                    if let person = model.currentProfileDisplayName, model.signedIn, !model.isHomeProfileLocked {
                        LabeledContent("Profile", value: person)
                    }
                    connectionActions
                }
            } footer: {
                if model.isUsingDeviceLibrary {
                    Text("Your library on this Mac keeps playing until you switch to a verified profile.")
                } else if !model.hasLinkedPlexAccount {
                    Text("Connect in your browser, then choose your Plex Home profile here. Your local music works independently.")
                }
            }

            if inspected, model.signedIn, !model.isHomeProfileLocked {
                Section("Music library") {
                    if !model.servers.isEmpty {
                        Picker("Server", selection: Binding(
                            get: { model.selectedServerID },
                            set: { selected in
                                guard presentation == model.libraryPresentationID, !model.isBusy,
                                      let server = model.servers.first(where: { $0.id == selected }) else { return }
                                model.selectServer(server, expected: visit)
                            }
                        )) {
                            if !model.servers.contains(where: { $0.id == model.selectedServerID }) {
                                Text("Choose a server").tag(model.selectedServerID)
                            }
                            ForEach(model.servers) { Text($0.name).tag(Optional($0.id)) }
                        }
                    }
                    if !model.libraries.isEmpty {
                        Picker("Library", selection: Binding(
                            get: { model.selectedLibraryID },
                            set: { selected in
                                guard presentation == model.libraryPresentationID, !model.isBusy,
                                      let library = model.libraries.first(where: { $0.id == selected }) else { return }
                                model.selectLibrary(library, expected: visit)
                            }
                        )) {
                            if !model.libraries.contains(where: { $0.id == model.selectedLibraryID }) {
                                Text("Choose a library").tag(model.selectedLibraryID)
                            }
                            ForEach(model.libraries) { Text($0.title).tag(Optional($0.id)) }
                        }
                    }
                    Button("Refresh Library", systemImage: "arrow.clockwise") { model.refresh() }
                        .accessibilityIdentifier("connection-retry")
                }
                .disabled(model.isBusy || model.showProfilePicker || model.isDisconnecting)
            }
            if !model.canRequestOfflineOriginals {
                Section {
                    Text("New Plex downloads are unavailable. Access for this app and profile hasn’t been verified. Existing saved copies stay with their verified profile.")
                        .fixedSize(horizontal: false, vertical: true)
                    Button("Add Music Files…", systemImage: "plus") {
                        openWindow(id: "music-import")
                    }
                    .help("Open the importer for On This Mac")
                    .accessibilityIdentifier("connected-services-add-local-music")
                } header: {
                    Text("Offline listening")
                } footer: {
                    Text("Import DRM-free music you own, including purchased Qobuz files. RevAMPed copies your files into On This Mac and leaves the originals untouched.")
                }
            }
            if inspected, let scope = model.connectionCheckScope {
                Section {
                    MacConnectionChecksDisclosure(model: model, scope: scope)
                        .id(scope)
                }
            }
            if inspected, model.hasLinkedPlexAccount, !model.isDisconnecting {
                Section {
                    if model.servicePolicy.state == .locked {
                        Button("Reconnect in Browser…", systemImage: "arrow.clockwise") {
                            guard inspected, presentation == model.libraryPresentationID else { return }
                            model.connect(reconnect: true)
                        }
                        .disabled(model.isBusy || model.showProfilePicker)
                        .accessibilityIdentifier("reconnect-plex")
                    }
                    Button("Disconnect Plex…", role: .destructive) { disconnectPresentation = model.serviceRemoval }
                        .disabled(model.isBusy || model.showProfilePicker)
                        .accessibilityIdentifier("disconnect-plex")
                }
            }
        }
        .formStyle(.grouped)
        .accessibilityIdentifier("settings-connected-services")
        .task {
            await model.inspectSavedService()
            if !Task.isCancelled { inspected = true }
        }
        .sheet(item: Binding(
            get: { model.showProfilePicker ? PickerRequest(id: model.profilePickerPresentationID) : nil },
            set: { value in
                if value == nil { Task { await model.cancelProfileSelection(expectedPresentationID: picker) } }
            }
        )) { request in
            MacPlexProfileFlow(model: model, presentationID: request.id)
        }
        .confirmationDialog("Disconnect Plex on this Mac?", isPresented: Binding(
            get: { disconnectPresentation != nil },
            set: { if !$0 { disconnectPresentation = nil } }
        ), presenting: disconnectPresentation) { expected in
            Button("Disconnect", role: .destructive) {
                Task { await model.disconnectPlex(expected) }
            }
        } message: { _ in
            Text("This removes the saved Plex connection. Plex playback stops and saved downloads stay locked. Music imported on this Mac is unaffected.")
        }
        .onChange(of: model.libraryPresentationID) { _, _ in disconnectPresentation = nil }
        .onDisappear {
            if model.isSigningIn { model.cancelConnection() }
            if model.showProfilePicker {
                Task { await model.cancelProfileSelection(expectedPresentationID: picker) }
            }
            disconnectPresentation = nil
            inspected = false
        }
    }

    @ViewBuilder private var connectionActions: some View {
        let presentation = model.libraryPresentationID
        if model.isBusy {
            Button("Cancel", systemImage: "xmark.circle") { model.cancelConnection() }
                .accessibilityIdentifier("connection-cancel")
        } else {
            switch model.servicePolicy.state {
            case .disconnected, .reconnect:
                Button(model.servicePolicy.state == .reconnect ? "Reconnect Plex" : "Connect Plex",
                       systemImage: "link") {
                    guard model.libraryPresentationID == presentation else { return }
                    model.connect()
                }
                .buttonStyle(.glassProminent)
                .tint(MacPalette.action)
                .accessibilityIdentifier("connect-plex")
            case .connected, .serverError, .locked:
                Button(model.signedIn ? "Switch Profile…" : "Choose Profile…", systemImage: "person.crop.circle") {
                    Task {
                        guard inspected, model.libraryPresentationID == presentation,
                              model.settingsCategory == .connectedServices else { return }
                        await model.presentProfilePicker()
                    }
                }
                .disabled(model.showProfilePicker || model.isLoadingDeviceLibrary || model.isImportingMusic)
                .accessibilityIdentifier("choose-plex-profile")
                if model.isImportingMusic || model.isLoadingDeviceLibrary {
                    Text("Finish loading your music before switching profiles.").foregroundStyle(.secondary)
                }
            case .disconnectFailed:
                let retry = model.serviceRemoval
                Button("Retry Disconnection", role: .destructive) {
                    Task { await model.disconnectPlex(retry) }
                }
            case .connecting, .disconnecting: EmptyView()
            }
        }
    }
}

/// This disclosure only reads the fixed, in-memory PlexKit projection. It has
/// no network, credential, logging, sharing or playback responsibilities.
@MainActor
private struct MacConnectionChecksDisclosure: View {
    let model: MacAppModel
    let scope: MacConnectionCheckScope
    @State private var review = MacConnectionReview<PlexConnectionChecks>()
    @State private var clearing: PlexConnectionChecks?
    @State private var revealed: UUID?

    var body: some View {
        let pending = review.request
        DisclosureGroup(isExpanded: Binding(
            get: { review.scope == scope },
            set: { expanded in
                if expanded, model.connectionCheckScope == scope { review.open(in: scope) }
                else { retire() }
            }
        )) {
            if review.scope == scope, model.connectionCheckScope == scope {
                VStack(alignment: .leading, spacing: 12) {
                    Text("Up to 64 steps stay in memory on this Mac. Refresh shows recent checks without contacting Plex.")
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    HStack(spacing: 10) {
                        Button("Refresh", systemImage: "arrow.clockwise") {
                            guard model.connectionCheckScope == scope else { return }
                            review.refresh(in: scope)
                        }
                        .accessibilityLabel("Refresh connection checks")
                        .accessibilityIdentifier("connection-checks-refresh")
                        Button("Clear…", role: .destructive) {
                            guard model.connectionCheckScope == scope else { return }
                            clearing = review.snapshot
                        }
                        .disabled(review.snapshot?.operations.isEmpty != false)
                        .accessibilityLabel("Clear connection checks")
                        .accessibilityIdentifier("connection-checks-clear")
                        if pending != nil {
                            ProgressView().controlSize(.small).accessibilityLabel("Reading connection checks")
                        }
                    }
                    .buttonStyle(.bordered)
                    .disabled(pending != nil)
                    if review.needsReview {
                        Text("The checks changed. Review the updated list before clearing it.")
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityIdentifier("connection-checks-changed")
                    }
                    if let snapshot = review.snapshot {
                        if snapshot.operations.isEmpty {
                            Text("No connection checks in memory.").foregroundStyle(.secondary)
                        } else {
                            Group {
                                if snapshot.stepCount == 1 { Text("1 step") }
                                else { Text("\(snapshot.stepCount) steps · Most recent operation first") }
                            }
                            .font(.callout).foregroundStyle(.secondary)
                            ForEach(snapshot.operations) { operation in
                                MacConnectionOperation(operation: operation, revealed: $revealed)
                            }
                        }
                    }
                }
                .padding(.vertical, 6)
            }
        } label: {
            Label("Connection checks", systemImage: "list.bullet.rectangle")
        }
        .accessibilityIdentifier("connected-services-checks")
        .task(id: pending?.id) {
            guard let pending, pending.id == review.request?.id else { return }
            let snapshot = await model.serviceChecks(pending)
            guard !Task.isCancelled, pending.id == review.request?.id else { return }
            guard let snapshot else { retire(); return }
            let wasEmpty = review.snapshot == nil
            if review.publish(snapshot, empty: snapshot.operations.isEmpty, for: pending,
                              current: model.connectionCheckScope) {
                if wasEmpty || review.needsReview { revealed = snapshot.operations.first?.id }
                else if !snapshot.operations.contains(where: { $0.id == revealed }) { revealed = nil }
            }
        }
        .confirmationDialog("Clear these connection checks?", isPresented: Binding(
            get: { clearing != nil }, set: { if !$0 { clearing = nil } }
        ), presenting: clearing) { reviewed in
            Button("Clear Checks", role: .destructive) {
                guard model.connectionCheckScope == scope else { return }
                review.clear(reviewed, in: scope)
            }
            Button("Cancel", role: .cancel) { }
        } message: { _ in
            Text("Only these in-memory checks will be removed. Your connection, listening history and downloads stay unchanged.")
        }
        .onDisappear(perform: retire)
    }

    private func retire() {
        clearing = nil
        revealed = nil
        review.retire()
    }
}

private struct MacConnectionOperation: View {
    let operation: PlexConnectionChecks.Operation
    @Binding var revealed: UUID?

    var body: some View {
        DisclosureGroup(isExpanded: Binding(
            get: { revealed == operation.id },
            set: { value in
                if value { revealed = operation.id }
                else if revealed == operation.id { revealed = nil }
            }
        )) {
            VStack(alignment: .leading, spacing: 8) {
                if operation.startsMidway {
                    Text("Earlier steps are outside the 64-step limit.")
                        .foregroundStyle(.secondary)
                }
                ForEach(operation.steps, id: \.ordinal) { step in
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Step \(step.ordinal) · \(step.checkName)").fontWeight(.medium)
                        if let status = step.status {
                            Text("\(step.outcome) · HTTP \(status.formatted(.number.grouping(.never)))")
                                .monospacedDigit()
                        } else {
                            Text(verbatim: step.outcome)
                        }
                    }
                    .accessibilityElement(children: .combine)
                }
                if let guidance = operation.guidance {
                    Text(verbatim: guidance).foregroundStyle(.secondary)
                }
            }
            .font(.callout)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 4)
        } label: {
            if let last = operation.steps.last {
                Text("\(last.checkName) · \(last.outcome)")
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

/// Export begins only after an explicit Save choice. No history leaves the app on cancellation.
@MainActor
private struct MacHistorySettings: View {
    let history: PrivateListeningHistory
    @State private var confirmClear = false
    @State private var savePanel: NSSavePanel?
    @State private var exportError = false

    var body: some View {
        let session = history.sessionID
        Section {
            Toggle("Use listening history", isOn: Binding(
                get: { history.isEnabled },
                set: { history.setEnabled($0, in: session) }
            ))
            .accessibilityIdentifier("listening-history-enabled")
            .disabled(!history.isAvailable)
            if history.isLoading {
                ProgressView("Checking history…").controlSize(.small)
            } else if history.isAvailable, !history.isEnabled, history.playCount > 0 {
                Text("History is paused. New plays aren’t recorded and saved plays won’t influence picks until you turn history back on.")
                    .fixedSize(horizontal: false, vertical: true)
                    .foregroundStyle(.secondary)
            }
            LabeledContent("Plays saved on this Mac", value: history.playCount.formatted())
            HStack {
                Button("Export History…", systemImage: "square.and.arrow.up") { export(session: session) }
                    .accessibilityIdentifier("export-listening-history")
                Spacer()
                Button("Clear History…", role: .destructive) { confirmClear = true }
                    .accessibilityIdentifier("clear-listening-history")
            }
            .disabled(!history.isAvailable || history.playCount == 0 || savePanel != nil)
            if let error = history.error {
                Text(error).foregroundStyle(.secondary)
                Button("Reload History", systemImage: "arrow.clockwise") { history.reload(in: session) }
            }
            if exportError {
                Text("Your history couldn’t be exported. Choose a writable location and try again.")
                    .foregroundStyle(.secondary)
            }
        } header: {
            Text("Listening history")
        } footer: {
            Text("Off by default. Today’s picks can use plays from this library or profile on this Mac. A play counts after half a song or four minutes, whichever comes first. RevAMPed keeps up to 10,000 plays for up to 365 days. This setting is independent of Plex reporting.")
                .fixedSize(horizontal: false, vertical: true)
        }
        .disabled(history.isLoading)
        .confirmationDialog("Clear listening history on this Mac?", isPresented: $confirmClear) {
            Button("Clear History", role: .destructive) { history.clear(in: session) }
        } message: {
            Text("Permanently remove plays for this library or profile. Favourites and playlists will be kept.")
        }
        .onDisappear {
            savePanel?.cancel(nil)
            savePanel = nil
            confirmClear = false
        }
    }

    private func export(session: UUID) {
        guard session == history.sessionID, savePanel == nil, !history.isLoading else { return }
        exportError = false
        let panel = NSSavePanel()
        savePanel = panel
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = "RevAMPed History.json"
        panel.message = "The JSON file contains random recording identifiers, listening dates and seconds listened. Save it in a private location."
        Task { @MainActor in
            defer { if savePanel === panel { savePanel = nil } }
            guard savePanel === panel, session == history.sessionID else { return }
            let result = await panel.begin()
            guard result == .OK, let url = panel.url, savePanel === panel, session == history.sessionID else { return }
            do {
                let data = try await history.export(in: session)
                guard savePanel === panel, session == history.sessionID else { return }
                try data.write(to: url, options: .atomic)
            } catch {
                if session == history.sessionID, savePanel === panel { exportError = true }
            }
        }
    }
}
