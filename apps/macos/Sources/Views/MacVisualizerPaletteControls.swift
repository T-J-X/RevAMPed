import AppKit
import DesignSystem
import RevAMPedDomain
import SwiftUI

/// Names describe the selected shader; the stage in the window is its actual preview.
struct MacVisualizerDesignControls: View {
    let preferences: PrismVisualizerPreferences
    let editColors: () -> Void
    var usesVividBackdrop = false
    var showsDescription = true
    @State private var operationIssue: String?

    var body: some View {
        let context = preferences.contextID
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 12) {
                Picker("Style", selection: Binding(get: { preferences.style }, set: { style in
                    let saved = preferences.setStyle(style, context: context)
                    guard preferences.contextID == context else { return }
                    operationIssue = saved ? nil : preferences.persistenceIssue ?? "This style could not be saved. Try again."
                })) {
                    ForEach(PrismVisualizerStyle.allCases) { style in
                        Text(LocalizedStringKey(style.displayName)).tag(style)
                    }
                }
                .pickerStyle(.menu)
                .disabled(!preferences.canEdit)
                .accessibilityIdentifier("visualizer-style")
                Spacer(minLength: 0)
                Button("Colours…", systemImage: "paintpalette", action: editColors)
                    .buttonStyle(.glass)
                    .accessibilityIdentifier("visualizer-colour-controls")
            }
            if showsDescription {
                Text(LocalizedStringKey(preferences.style.shortDescription))
                    .font(.caption)
                    .foregroundStyle(usesVividBackdrop ? Color.primary : Color.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("visualizer-style-description")
            }
            if let operationIssue {
                Label(operationIssue, systemImage: "exclamationmark.triangle")
                    .font(.caption)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .onChange(of: preferences.contextID) { _, _ in operationIssue = nil }
    }
}

/// Resolves current presentation colours without changing saved preferences or their scope.
@MainActor
struct MacVisualizerPalettePresentation {
    let artwork: ArtworkPalette?
    let overrideColors: PrismVisualizerColors?
    let sourceDescription: LocalizedStringKey

    init(model: MacAppModel) {
        let selectedArtwork = model.selectedPalette
        let preferences = model.visualizerPreferences
        let selectedPlaylistIsCurrent: Bool
        if preferences.colorSource == .playlist, let key = preferences.selectedPlaylistKey {
            selectedPlaylistIsCurrent = Self.playlistChoices(model: model).contains { $0.key == key }
        } else {
            selectedPlaylistIsCurrent = false
        }
        let colors = preferences.colorSource == .playlist && !selectedPlaylistIsCurrent
            ? nil : preferences.overrideColors
        artwork = selectedArtwork
        overrideColors = colors

        if colors != nil {
            if preferences.colorSource == .mood, let mood = preferences.selectedMood {
                sourceDescription = "Saved mood: \(mood.name)."
            } else {
                sourceDescription = "Saved colours for your selected playlist."
            }
        } else if preferences.colorSource == .playlist,
                  preferences.selectedPlaylistKey != nil, !selectedPlaylistIsCurrent {
            sourceDescription = selectedArtwork != nil
                ? "Selected playlist unavailable · using your selected artwork."
                : "Selected playlist unavailable · using RevAMPed colours."
        } else if preferences.colorSource != .artwork {
            sourceDescription = selectedArtwork != nil
                ? "Selected custom colours unavailable · using your selected artwork."
                : "Selected custom colours unavailable · using RevAMPed colours."
        } else {
            sourceDescription = selectedArtwork != nil
                ? "Colours follow your selected artwork."
                : "RevAMPed colours · selected artwork palette unavailable."
        }
    }

    static func playlistChoices(model: MacAppModel) -> [MacVisualizerPlaylistChoice] {
        let preferences = model.visualizerPreferences
        guard preferences.scopeID != nil else { return [] }
        if model.isUsingDeviceLibrary || model.isLoadingDeviceLibrary {
            return MacVisualizerPlaylistChoice.deviceChoices(model.deviceCollection.playlists,
                records: model.localMusicRecords, libraryID: model.deviceLibraryID,
                collectionLibraryID: model.deviceCollection.libraryID, scopeID: preferences.scopeID)
        }
        var seen = Set<PrismVisualizerPlaylistKey>()
        let local = model.localPlaylists.map {
            MacVisualizerPlaylistChoice(key: .local($0.id), title: $0.title, origin: .local)
        }
        let plex = model.playlists.map {
            MacVisualizerPlaylistChoice(key: .plex(serverID: $0.id.server, ratingKey: $0.id.key),
                                        title: $0.title, origin: .plex)
        }
        return (local + plex).filter { seen.insert($0.key).inserted }
    }
}

/// Uses the app's one preference authority and the selected person's or device's scope.
struct MacVisualizerPaletteControls: View {
    let model: MacAppModel
    let artworkColors: PrismVisualizerColors?
    @Environment(\.dismiss) private var dismiss
    @State private var editingRequest: MacVisualizerPaletteEditRequest?
    @State private var deletionRequest: MacVisualizerMoodDeletion?
    @State private var resetRequest: MacVisualizerPaletteReset?
    @State private var operationIssue: String?

    private var preferences: PrismVisualizerPreferences { model.visualizerPreferences }

    private var isDeviceSource: Bool { model.isUsingDeviceLibrary || model.isLoadingDeviceLibrary }

    private var deviceContext: MacVisualizerDevicePaletteContext? {
        guard let library = model.deviceLibraryID, model.deviceCollection.libraryID == library,
              preferences.scopeID == PrismVisualizerPreferences.deviceScopeID(libraryID: library.rawValue) else { return nil }
        return .init(libraryID: library, sessionID: model.deviceCollection.librarySessionID)
    }

    private var hasCurrentScope: Bool {
        if isDeviceSource { return deviceContext != nil }
        return preferences.scopeID != nil
    }

    private var playlistChoices: [MacVisualizerPlaylistChoice] {
        MacVisualizerPalettePresentation.playlistChoices(model: model)
    }

    /// An explicit editor seed, never presented as newly extracted artwork.
    private var seedColors: PrismVisualizerColors {
        MacVisualizerPalettePresentation(model: model).overrideColors ?? artworkColors ?? preferences.moods.first?.colors
            ?? PrismVisualizerColors(primary: ArtworkColor(red: 0.12, green: 0.40, blue: 0.96),
                                     secondary: ArtworkColor(red: 0.75, green: 0.23, blue: 0.93),
                                     accent: ArtworkColor(red: 0.12, green: 0.82, blue: 0.88))
    }

    var body: some View {
        let context = preferences.contextID
        let displayedSource = deviceContext
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 5) {
                Text("Visualizer colours")
                    .font(.system(.title2, design: .rounded, weight: .bold))
                Text(isDeviceSource
                     ? "Saved for your On This Mac library. Artwork stays the default."
                     : "Saved for your verified Plex profile. Artwork stays the default.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    if !hasCurrentScope {
                        ContentUnavailableView {
                            Label(isDeviceSource ? "Open your On This Mac library" : "Choose a library in Settings",
                                  systemImage: isDeviceSource ? "desktopcomputer" : "person.crop.circle.badge.exclamationmark")
                        } description: {
                            Text(isDeviceSource
                                 ? "Saved colours will be available when this device library has opened. The visualizer can still use artwork colours."
                                 : "Saved styles, moods and playlist colours are unavailable while your profile is locked or unverified. The visualizer can still use artwork colours.")
                        }
                    } else {
                        if let issue = preferences.persistenceIssue {
                            Label(MacVisualizerDevicePaletteContext.issue(issue, isDevice: isDeviceSource), systemImage: "exclamationmark.triangle")
                                .fixedSize(horizontal: false, vertical: true)
                                .accessibilityIdentifier("visualizer-preferences-issue")
                            Text(isDeviceSource ? "Reset only this device library’s visualizer choices to edit them again."
                                                : "Reset only this profile’s visualizer choices to edit them again.")
                                .font(.callout)
                                .foregroundStyle(.secondary)
                        }
                        Picker("Colour source", selection: Binding(get: { preferences.colorSource }, set: { source in
                            record(preferences.setColorSource(source, context: context), context: context)
                        })) {
                            ForEach(PrismVisualizerColorSource.allCases, id: \.self) { source in
                                Text(LocalizedStringKey(source.displayName)).tag(source)
                            }
                        }
                        .pickerStyle(.segmented)
                        .disabled(!preferences.canEdit)
                        .accessibilityIdentifier("visualizer-colour-source")
                        switch preferences.colorSource {
                        case .artwork:
                            artworkControls(context: context, source: displayedSource)
                        case .mood:
                            moodControls(context: context, source: displayedSource)
                        case .playlist:
                            playlistControls(context: context, source: displayedSource, choices: playlistChoices)
                        }
                        if let operationIssue {
                            Label(operationIssue, systemImage: "exclamationmark.triangle")
                                .font(.callout)
                                .fixedSize(horizontal: false, vertical: true)
                                .accessibilityIdentifier("visualizer-colour-operation-issue")
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            HStack(spacing: 12) {
                if hasCurrentScope {
                    Button("Reset Saved Choices…", role: .destructive) {
                        guard preferences.contextID == context, sourceIsCurrent(displayedSource) else { return }
                        resetRequest = .init(context: context, deviceContext: displayedSource)
                    }
                        .buttonStyle(.glass)
                        .accessibilityIdentifier("visualizer-reset-preferences")
                }
                Spacer(minLength: 0)
                Button("Done") { dismiss() }
                    .buttonStyle(.glassProminent)
                    .keyboardShortcut(.cancelAction)
            }
        }
        .padding(24)
        .frame(minWidth: 440, idealWidth: 560, maxWidth: 680, minHeight: 400, idealHeight: 500)
        .sheet(item: $editingRequest) { request in
            MacVisualizerPaletteEditor(preferences: preferences, request: request,
                isSourceCurrent: { sourceIsCurrent(request.deviceContext) },
                currentPlaylistChoices: { playlistChoices })
        }
        .confirmationDialog("Delete this saved mood?", isPresented: Binding(
            get: { deletionRequest != nil }, set: { if !$0 { deletionRequest = nil } }
        ), titleVisibility: .visible) {
            if let request = deletionRequest {
                Button("Delete Mood", role: .destructive) {
                    guard sourceIsCurrent(request.deviceContext) else { deletionRequest = nil; return }
                    record(preferences.removeMood(request.id, context: request.context), context: request.context)
                    deletionRequest = nil
                }
            }
        } message: {
            Text("If it is selected, the visualizer will use artwork colours until you choose another mood.")
        }
        .confirmationDialog("Reset saved visualizer choices?", isPresented: Binding(
            get: { resetRequest != nil }, set: { if !$0 { resetRequest = nil } }
        ), titleVisibility: .visible) {
            if let request = resetRequest {
                Button("Reset Saved Choices", role: .destructive) {
                    guard sourceIsCurrent(request.deviceContext) else { resetRequest = nil; return }
                    record(preferences.reset(context: request.context), context: request.context)
                    resetRequest = nil
                }
            }
        } message: {
            Text(resetRequest?.deviceContext != nil
                 ? "This device library’s saved styles, custom moods and playlist colours will reset to the starter choices. Your playlists and music are unchanged."
                 : "This profile’s saved styles, custom moods and playlist colours will reset to the starter choices. Your playlists and music are unchanged.")
        }
        .onChange(of: preferences.contextID) { _, _ in
            editingRequest = nil
            deletionRequest = nil
            resetRequest = nil
            operationIssue = nil
            dismiss()
        }
        .onChange(of: model.deviceCollection.librarySessionID) { _, _ in
            guard editingRequest?.deviceContext != nil || deletionRequest?.deviceContext != nil
                    || resetRequest?.deviceContext != nil else { return }
            editingRequest = nil
            deletionRequest = nil
            resetRequest = nil
            operationIssue = nil
            dismiss()
        }
    }

    private func artworkControls(context: UUID, source: MacVisualizerDevicePaletteContext?) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Follow your selected artwork")
                .font(.headline)
            Text("Artwork colours come from the shared extracted palette. When it is unavailable, the visualizer uses RevAMPed colours.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if let artworkColors {
                MacVisualizerSwatches(colors: artworkColors)
            } else {
                Label("Selected artwork palette unavailable", systemImage: "photo")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            Button("New Mood…", systemImage: "plus") { beginNewMood(context: context, source: source) }
                .buttonStyle(.glass)
                .disabled(!preferences.canEdit)
            Text("Save a palette as a mood, then choose Mood to use it.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private func moodControls(context: UUID, source: MacVisualizerDevicePaletteContext?) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            Picker("Saved mood", selection: Binding(get: { preferences.selectedMoodID }, set: { id in
                record(preferences.selectMood(id, context: context), context: context)
            })) {
                Text("Choose a mood").tag(UUID?.none)
                ForEach(preferences.moods) { mood in
                    Text(mood.name).tag(Optional(mood.id))
                }
                if let id = preferences.selectedMoodID, preferences.selectedMood == nil {
                    Text("Saved mood unavailable").tag(Optional(id))
                }
            }
            .pickerStyle(.menu)
            .disabled(!preferences.canEdit)
            .accessibilityIdentifier("visualizer-mood-choice")
            if let mood = preferences.selectedMood {
                MacVisualizerSwatches(colors: mood.colors)
                HStack(spacing: 12) {
                    Button("Edit Mood…", systemImage: "slider.horizontal.3") {
                        guard preferences.contextID == context, sourceIsCurrent(source) else { return }
                        editingRequest = MacVisualizerPaletteEditRequest(context: context,
                            target: .mood(id: mood.id, name: mood.name, isNew: false), colors: mood.colors,
                            deviceContext: source)
                    }
                    .buttonStyle(.glass)
                    Button("Delete…", systemImage: "trash", role: .destructive) {
                        guard preferences.contextID == context, sourceIsCurrent(source) else { return }
                        deletionRequest = MacVisualizerMoodDeletion(id: mood.id, context: context, deviceContext: source)
                    }
                    .buttonStyle(.glass)
                }
                .disabled(!preferences.canEdit)
            } else {
                Text("Choose a saved mood. Until then, the visualizer uses selected artwork colours, or RevAMPed colours when artwork is unavailable.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Button("New Mood…", systemImage: "plus") { beginNewMood(context: context, source: source) }
                .buttonStyle(.glass)
                .disabled(!preferences.canEdit)
        }
    }

    private func playlistControls(context: UUID, source: MacVisualizerDevicePaletteContext?, choices: [MacVisualizerPlaylistChoice]) -> some View {
        let selected = choices.first { $0.key == preferences.selectedPlaylistKey }
        let savedColors = preferences.selectedPlaylistKey.flatMap { preferences.colors(forPlaylist: $0) }
        return VStack(alignment: .leading, spacing: 16) {
            if isDeviceSource {
                devicePlaylistStatus(choices: choices)
            }
            Picker("Playlist", selection: Binding(get: { preferences.selectedPlaylistKey }, set: { key in
                record(preferences.selectPlaylist(key, context: context), context: context)
            })) {
                Text("Choose a playlist").tag(PrismVisualizerPlaylistKey?.none)
                ForEach(choices) { choice in
                    Text(choice.label).tag(Optional(choice.key))
                }
                if let key = preferences.selectedPlaylistKey, selected == nil {
                    Text("Saved playlist unavailable").tag(Optional(key))
                }
            }
            .pickerStyle(.menu)
            .disabled(!preferences.canEdit)
            .accessibilityIdentifier("visualizer-playlist-choice")
            if let savedColors {
                MacVisualizerSwatches(colors: savedColors)
                if selected == nil {
                    Text("This playlist is unavailable in the current library. Its saved colours are retained. The visualizer uses selected artwork or RevAMPed colours until this playlist is available again.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } else {
                Text(preferences.selectedPlaylistKey == nil
                     ? "Choose a playlist to use its saved colours. Until then, colours follow your selected artwork or the RevAMPed fallback."
                     : "No saved colours are available for this playlist. Colours follow your selected artwork or the RevAMPed fallback.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 12) {
                if let selected {
                    Button(savedColors == nil ? "Set Playlist Colours…" : "Edit Playlist Colours…", systemImage: "slider.horizontal.3") {
                        guard preferences.contextID == context, sourceIsCurrent(source),
                              playlistChoices.contains(where: { $0.key == selected.key }) else { return }
                        editingRequest = MacVisualizerPaletteEditRequest(context: context,
                            target: .playlist(key: selected.key, title: selected.title), colors: savedColors ?? seedColors,
                            deviceContext: source)
                    }
                    .buttonStyle(.glass)
                    .accessibilityIdentifier("visualizer-edit-playlist-colours")
                }
                if savedColors != nil, let key = preferences.selectedPlaylistKey {
                    Button("Remove Saved Colours", systemImage: "trash", role: .destructive) {
                        record(preferences.removePlaylistColors(for: key, context: context), context: context)
                    }
                    .buttonStyle(.glass)
                }
            }
            .disabled(!preferences.canEdit)
            Text("These colours apply while this playlist is selected here and available in the current library. They do not change your music or artwork, and do not follow queue changes automatically.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func beginNewMood(context: UUID, source: MacVisualizerDevicePaletteContext?) {
        guard preferences.contextID == context, preferences.canEdit, sourceIsCurrent(source) else { return }
        editingRequest = MacVisualizerPaletteEditRequest(context: context,
            target: .mood(id: UUID(), name: "", isNew: true), colors: seedColors,
            deviceContext: source)
    }

    @ViewBuilder private func devicePlaylistStatus(choices: [MacVisualizerPlaylistChoice]) -> some View {
        if model.deviceCollection.isLoading {
            ProgressView("Loading playlists on this Mac…")
                .accessibilityIdentifier("visualizer-device-playlists-loading")
        } else if model.deviceCollection.isWorking {
            ProgressView("Saving playlist changes…")
        }
        if let issue = model.deviceCollection.error {
            Label(issue, systemImage: "exclamationmark.triangle")
                .fixedSize(horizontal: false, vertical: true)
            reloadDevicePlaylistsButton
        } else if choices.isEmpty, !model.deviceCollection.isLoading, !model.deviceCollection.isWorking {
            if model.deviceCollection.playlists.isEmpty {
                Text("No playlists on this Mac")
                    .font(.headline)
                Text("Create a playlist in your On This Mac library, then return to choose its colours.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Label("Current playlists are unavailable for colour selection.", systemImage: "exclamationmark.triangle")
                    .fixedSize(horizontal: false, vertical: true)
                reloadDevicePlaylistsButton
            }
        }
    }

    private var reloadDevicePlaylistsButton: some View {
        let context = preferences.contextID, source = deviceContext
        return Button("Reload Playlists", systemImage: "arrow.clockwise") {
            guard preferences.contextID == context, sourceIsCurrent(source), source != nil else { return }
            // The existing facade rereads the complete genuine registry and refreshes its adapter.
            model.refresh()
        }
        .buttonStyle(.glass)
        .disabled(model.deviceCollection.isLoading || model.deviceCollection.isWorking)
        .accessibilityIdentifier("visualizer-device-playlists-retry")
    }

    private func sourceIsCurrent(_ source: MacVisualizerDevicePaletteContext?) -> Bool {
        guard let source else { return !isDeviceSource }
        return source.matches(libraryID: model.deviceLibraryID,
            collectionLibraryID: model.deviceCollection.libraryID,
            sessionID: model.deviceCollection.librarySessionID, scopeID: preferences.scopeID)
    }

    private func record(_ saved: Bool, context: UUID) {
        guard preferences.contextID == context else { return }
        operationIssue = saved ? nil : preferences.persistenceIssue.map {
            MacVisualizerDevicePaletteContext.issue($0, isDevice: isDeviceSource)
        } ?? "These visualizer choices could not be saved. Try again."
    }
}

struct MacVisualizerPlaylistChoice: Identifiable {
    enum Origin { case local, plex, device }
    let key: PrismVisualizerPlaylistKey
    let title: String
    let origin: Origin
    var id: PrismVisualizerPlaylistKey { key }
    var label: LocalizedStringKey {
        switch origin {
        case .local, .device: "\(title) · On This Mac"
        case .plex: "\(title) · Plex"
        }
    }

    /// The UUID key is meaningful only inside the genuine, separately hashed device scope.
    static func deviceChoices(_ playlists: [DevicePlaylist], records: [LocalMusicRecord],
                              libraryID: DeviceLibraryID?, collectionLibraryID: DeviceLibraryID?,
                              scopeID: String?) -> [Self] {
        guard let libraryID, collectionLibraryID == libraryID,
              scopeID == PrismVisualizerPreferences.deviceScopeID(libraryID: libraryID.rawValue),
              records.allSatisfy({ $0.id.libraryID == libraryID && $0.isValid }) else { return [] }
        let registry = Set(records.map(\.id))
        guard registry.count == records.count else { return [] }
        var seen = Set<PrismVisualizerPlaylistKey>()
        return playlists.compactMap { playlist in
            guard playlist.id.libraryID == libraryID, (try? playlist.validate()) != nil,
                  playlist.entries.allSatisfy({ registry.contains($0.recordingID) }) else { return nil }
            let key = PrismVisualizerPlaylistKey.local(playlist.id.rawValue)
            guard seen.insert(key).inserted else { return nil }
            return .init(key: key, title: playlist.title, origin: .device)
        }
    }
}

struct MacVisualizerDevicePaletteContext: Equatable {
    let libraryID: DeviceLibraryID
    let sessionID: UUID

    func matches(libraryID: DeviceLibraryID?, collectionLibraryID: DeviceLibraryID?, sessionID: UUID, scopeID: String?) -> Bool {
        self.libraryID == libraryID && self.libraryID == collectionLibraryID && self.sessionID == sessionID
            && scopeID == PrismVisualizerPreferences.deviceScopeID(libraryID: self.libraryID.rawValue)
    }

    static func issue(_ issue: String, isDevice: Bool) -> String {
        isDevice ? issue.replacingOccurrences(of: "this profile", with: "this device library") : issue
    }
}

/// Current playlist admission, shared by editor presentation and its actual commit.
struct MacVisualizerPlaylistEditTarget {
    let key: PrismVisualizerPlaylistKey
    let title: String

    func current(in choices: [MacVisualizerPlaylistChoice]) -> MacVisualizerPlaylistChoice? {
        choices.first { $0.key == key }
    }

    @MainActor func save(_ colors: PrismVisualizerColors, preferences: PrismVisualizerPreferences,
                         context: UUID, choices: [MacVisualizerPlaylistChoice], sourceIsCurrent: Bool) -> Bool {
        guard sourceIsCurrent, current(in: choices) != nil else { return false }
        return preferences.setPlaylistColors(colors, for: key, context: context)
    }
}

private struct MacVisualizerMoodDeletion {
    let id: UUID
    let context: UUID
    let deviceContext: MacVisualizerDevicePaletteContext?
}

private struct MacVisualizerPaletteReset {
    let context: UUID
    let deviceContext: MacVisualizerDevicePaletteContext?
}

private struct MacVisualizerPaletteEditRequest: Identifiable {
    enum Target {
        case mood(id: UUID, name: String, isNew: Bool)
        case playlist(key: PrismVisualizerPlaylistKey, title: String)
    }
    let id = UUID()
    let context: UUID
    let target: Target
    let colors: PrismVisualizerColors
    let deviceContext: MacVisualizerDevicePaletteContext?
}

private struct MacVisualizerPaletteEditor: View {
    let preferences: PrismVisualizerPreferences
    let request: MacVisualizerPaletteEditRequest
    let isSourceCurrent: () -> Bool
    let currentPlaylistChoices: () -> [MacVisualizerPlaylistChoice]
    @Environment(\.dismiss) private var dismiss
    @State private var name: String
    @State private var primary: Color
    @State private var secondary: Color
    @State private var accent: Color
    @State private var operationIssue: String?

    init(preferences: PrismVisualizerPreferences, request: MacVisualizerPaletteEditRequest,
         isSourceCurrent: @escaping () -> Bool,
         currentPlaylistChoices: @escaping () -> [MacVisualizerPlaylistChoice]) {
        self.preferences = preferences
        self.request = request
        self.isSourceCurrent = isSourceCurrent
        self.currentPlaylistChoices = currentPlaylistChoices
        if case .mood(_, let name, _) = request.target { self.name = name } else { self.name = "" }
        primary = Self.color(request.colors.primary)
        secondary = Self.color(request.colors.secondary)
        accent = Self.color(request.colors.accent)
    }

    private var isMood: Bool {
        if case .mood = request.target { true } else { false }
    }

    private var playlistTarget: MacVisualizerPlaylistEditTarget? {
        guard case .playlist(let key, let title) = request.target else { return nil }
        return .init(key: key, title: title)
    }

    private var currentPlaylistTitle: String? {
        playlistTarget?.current(in: currentPlaylistChoices())?.title
    }

    private var targetUnavailableMessage: String {
        "This playlist is no longer available for colour editing. Your draft remains here, and its previously saved colours are preserved."
    }

    private var title: LocalizedStringKey {
        switch request.target {
        case .mood(_, _, let isNew): isNew ? "New mood" : "Edit mood"
        case .playlist: "Playlist colours"
        }
    }

    private var validName: Bool {
        let value = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return !value.isEmpty && value.count <= 80 && value.utf8.count <= 320
            && value.unicodeScalars.allSatisfy { !CharacterSet.controlCharacters.contains($0) }
    }

    var body: some View {
        Group {
            if preferences.contextID == request.context, isSourceCurrent() {
                editorContent
            } else {
                ContentUnavailableView(request.deviceContext != nil ? "Library changed" : "Profile changed",
                    systemImage: request.deviceContext != nil ? "desktopcomputer" : "person.crop.circle",
                    description: Text(request.deviceContext != nil ? "Open colour controls again for the current library."
                                                                   : "Open colour controls again for the current profile."))
            }
        }
        .padding(24)
        .frame(minWidth: 400, idealWidth: 460, maxWidth: 560)
        .onChange(of: preferences.contextID) { _, _ in
            operationIssue = nil
            dismiss()
        }
        .onDisappear { NSColorPanel.shared.close() }
    }

    private var editorContent: some View {
        VStack(alignment: .leading, spacing: 20) {
            Text(title)
                .font(.system(.title2, design: .rounded, weight: .bold))
            if isMood {
                TextField("Mood name", text: $name)
                    .textFieldStyle(.roundedBorder)
                    .accessibilityIdentifier("visualizer-mood-name")
                Text("Choose a name of up to 80 characters.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else if let target = playlistTarget {
                Text(currentPlaylistTitle ?? target.title)
                    .font(.headline)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("visualizer-palette-current-playlist-title")
                if currentPlaylistTitle == nil {
                    Label(targetUnavailableMessage, systemImage: "exclamationmark.triangle")
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("visualizer-palette-target-unavailable")
                    Text("Restore this playlist, or close the editor and choose a current playlist. Your colour draft stays in this editor while it is open.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                } else if currentPlaylistTitle != target.title {
                    Text("The playlist name has changed. Your colour draft is unchanged.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            VStack(spacing: 16) {
                ColorPicker("Primary", selection: $primary, supportsOpacity: false)
                    .accessibilityIdentifier("visualizer-colour-primary")
                ColorPicker("Secondary", selection: $secondary, supportsOpacity: false)
                    .accessibilityIdentifier("visualizer-colour-secondary")
                ColorPicker("Accent", selection: $accent, supportsOpacity: false)
                    .accessibilityIdentifier("visualizer-colour-accent")
            }
            Text("Custom colours are saved separately from artwork. Saving keeps your current colour source and selection.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if let operationIssue {
                Label(operationIssue, systemImage: "exclamationmark.triangle")
                    .font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("visualizer-palette-save-issue")
            }
            HStack(spacing: 12) {
                Spacer(minLength: 0)
                Button("Cancel") { dismiss() }
                    .buttonStyle(.glass)
                    .keyboardShortcut(.cancelAction)
                Button("Save", action: save)
                    .buttonStyle(.glassProminent)
                    .keyboardShortcut(.defaultAction)
                    .disabled(!preferences.canEdit || preferences.contextID != request.context || !isSourceCurrent()
                              || (isMood ? !validName : currentPlaylistTitle == nil))
                    .accessibilityIdentifier("visualizer-palette-save")
            }
        }
    }

    private func save() {
        guard preferences.contextID == request.context, isSourceCurrent() else { dismiss(); return }
        if let target = playlistTarget, target.current(in: currentPlaylistChoices()) == nil {
            operationIssue = targetUnavailableMessage
            return
        }
        guard let primary = Self.swatch(primary), let secondary = Self.swatch(secondary),
              let accent = Self.swatch(accent) else {
            operationIssue = "These colours could not be converted to RGB. Choose another colour and try again."
            return
        }
        let colors = PrismVisualizerColors(primary: primary, secondary: secondary, accent: accent)
        guard preferences.contextID == request.context, isSourceCurrent() else { dismiss(); return }
        let saved: Bool
        switch request.target {
        case .mood(let id, _, _):
            saved = preferences.saveMood(PrismVisualizerMood(id: id, name: name, colors: colors), context: request.context)
        case .playlist(let key, let title):
            saved = MacVisualizerPlaylistEditTarget(key: key, title: title).save(colors,
                preferences: preferences, context: request.context, choices: currentPlaylistChoices(),
                sourceIsCurrent: isSourceCurrent())
        }
        guard preferences.contextID == request.context else { dismiss(); return }
        if saved {
            dismiss()
        } else if !isMood, currentPlaylistTitle == nil {
            operationIssue = targetUnavailableMessage
        } else {
            operationIssue = preferences.persistenceIssue.map {
                MacVisualizerDevicePaletteContext.issue($0, isDevice: request.deviceContext != nil)
            } ?? "This palette could not be saved. Your draft is still here; try again or remove an unused saved palette."
        }
    }

    private static func color(_ swatch: ArtworkColor) -> Color {
        Color(.sRGB, red: swatch.red, green: swatch.green, blue: swatch.blue)
    }

    private static func swatch(_ color: Color) -> ArtworkColor? {
        guard let value = NSColor(color).usingColorSpace(.sRGB), value.redComponent.isFinite,
              value.greenComponent.isFinite, value.blueComponent.isFinite else { return nil }
        return ArtworkColor(red: Double(value.redComponent), green: Double(value.greenComponent), blue: Double(value.blueComponent))
    }
}

private struct MacVisualizerSwatches: View {
    let colors: PrismVisualizerColors

    var body: some View {
        HStack(spacing: 20) {
            swatch("Primary", color: colors.primary)
            swatch("Secondary", color: colors.secondary)
            swatch("Accent", color: colors.accent)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Palette: primary, secondary and accent colours")
    }

    private func swatch(_ title: LocalizedStringKey, color: ArtworkColor) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            RoundedRectangle(cornerRadius: 10)
                .fill(Color(.sRGB, red: color.red, green: color.green, blue: color.blue))
                .frame(width: 64, height: 40)
                .overlay { RoundedRectangle(cornerRadius: 10).strokeBorder(.primary.opacity(0.18), lineWidth: 1) }
                .accessibilityHidden(true)
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }
}
