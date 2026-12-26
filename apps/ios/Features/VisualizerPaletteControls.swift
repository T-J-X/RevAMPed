import SwiftUI
import DesignSystem
import RevAMPedDomain

struct VisualizerPlaylistChoice: Identifiable {
    let id: PrismVisualizerPlaylistKey
    let title: String
    let origin: String
    fileprivate var libraryContext: VisualizerLibraryContext? = nil

    init(id: PrismVisualizerPlaylistKey, title: String, origin: String,
         libraryContext: VisualizerLibraryContext? = nil) {
        self.id = id; self.title = title; self.origin = origin; self.libraryContext = libraryContext
    }

    @MainActor var isCurrent: Bool { libraryContext?.contains(id) ?? true }
}

/// Metadata admission uses the existing typed registry and domain validation.
private func visualizerDevicePlaylists(_ playlists: [DevicePlaylist], records: [LocalMusicRecord],
                                      library: DeviceLibraryID) -> [DevicePlaylist] {
    guard records.allSatisfy({ $0.id.libraryID == library && $0.isValid }) else { return [] }
    let registry = Set(records.map(\.id))
    guard registry.count == records.count else { return [] }
    var seen = Set<DevicePlaylistID>()
    return playlists.filter {
        $0.id.libraryID == library && (try? $0.validate()) != nil
            && $0.entries.allSatisfy { registry.contains($0.recordingID) }
            && seen.insert($0.id).inserted
    }
}

/// A live UI projection of the existing authorities, captured when controls open.
@MainActor
struct VisualizerLibraryContext {
    enum Source { case device(DeviceLibraryID), person(String), unavailable }
    let model: AppModel
    let source: Source
    let presentationID: UUID
    let preferencesContext: UUID
    let preferencesScope: String?
    let collectionSession: UUID

    var matchesPresentation: Bool {
        guard model.libraryPresentationID == presentationID,
              model.visualizerPreferences.contextID == preferencesContext,
              model.visualizerPreferences.scopeID == preferencesScope else { return false }
        switch source {
        case .device(let library):
            return model.deviceLibraryID == library && model.deviceCollection.librarySessionID == collectionSession
        case .person(let account):
            return !model.isUsingDeviceLibrary && model.accountID == account
                && model.collection.accountSessionID == collectionSession
        case .unavailable: return !model.isUsingDeviceLibrary && model.accountID == nil
        }
    }

    var isReady: Bool {
        guard matchesPresentation, model.canUseSelectedLibrary else { return false }
        switch source {
        case .device(let library):
            return model.deviceCollection.libraryID == library && model.deviceCollection.canEdit
                && preferencesScope == PrismVisualizerPreferences.deviceScopeID(libraryID: library.rawValue)
        case .person(let account):
            return preferencesScope != nil && model.collection.account == account && model.collection.canEdit
        case .unavailable: return false
        }
    }

    var isLoading: Bool {
        guard matchesPresentation else { return false }
        if model.isLoadingDeviceLibrary { return true }
        switch source {
        case .device: return model.deviceCollection.isLoading
        case .person: return model.collection.isLoading
        case .unavailable: return false
        }
    }

    var isWorking: Bool {
        guard matchesPresentation else { return false }
        switch source {
        case .device: return model.deviceCollection.isWorking
        case .person: return model.collection.isWorking
        case .unavailable: return false
        }
    }

    var issue: String? {
        guard matchesPresentation else { return nil }
        switch source {
        case .device: return model.deviceCollection.error ?? model.musicImportError
        case .person: return model.collection.error
        case .unavailable: return model.musicImportError
        }
    }

    var title: String {
        guard matchesPresentation else { return String(localized: "Selected library") }
        switch source {
        case .device: return String(localized: "On this device")
        case .person: return model.selectedProfileName.map { String(localized: "Plex · \($0)") }
            ?? String(localized: "Plex person")
        case .unavailable: return String(localized: "Selected library")
        }
    }

    var scopeDescription: String {
        switch source {
        case .device: return String(localized: "Designs, moods and playlist colours are saved separately for this device library.")
        case .person: return String(localized: "Designs, moods and playlist colours belong to the selected Plex person.")
        case .unavailable: return String(localized: "Choose a device library or verify your Plex person to edit saved visualiser choices.")
        }
    }

    var unavailableDescription: String {
        if !matchesPresentation { return String(localized: "Your library or profile changed. Reopen Design & colours to continue.") }
        if isLoading { return String(localized: "The selected library is loading. Try again when it is ready.") }
        if isWorking { return String(localized: "Playlist changes are being saved. Try again when they finish.") }
        switch source {
        case .device: return String(localized: "Device playlist choices are unavailable. Open Library to see recovery options.")
        case .person: return String(localized: "Playlist choices are unavailable. Open Library to check the selected person and library.")
        case .unavailable: return scopeDescription
        }
    }

    var emptyDescription: String {
        guard isReady else { return unavailableDescription }
        if issue != nil { return String(localized: "Playlist choices need attention. Open Library to check the selected library.") }
        switch source {
        case .device:
            if !model.deviceCollection.playlists.isEmpty, currentChoices.isEmpty {
                return String(localized: "Current device playlists are unavailable for colour selection. Open Library to check their referenced music.")
            }
            return String(localized: "No playlists are available in this device library yet.")
        case .person: return String(localized: "No playlists are available for this person yet.")
        case .unavailable: return String(localized: "No playlists are available right now.")
        }
    }

    var resetTitle: String {
        switch source {
        case .device: return String(localized: "Reset this device library’s choices")
        case .person: return String(localized: "Reset this person’s choices")
        case .unavailable: return String(localized: "Reset these choices")
        }
    }

    var resetDescription: String {
        switch source {
        case .device: return String(localized: "This restores starter moods and the default design, and removes custom playlist colours for this device library. Playlists and imported originals stay saved.")
        case .person: return String(localized: "This restores starter moods and the default design, and removes this person’s custom playlist colours.")
        case .unavailable: return String(localized: "This restores starter moods and the default design, and removes custom playlist colours in the current saved scope.")
        }
    }

    func savedChoicesIssue(_ message: String) -> String {
        guard case .device = source else { return message }
        return message.replacingOccurrences(of: "this profile", with: "this device library")
    }

    var currentChoices: [VisualizerPlaylistChoice] {
        guard isReady else { return [] }
        switch source {
        case .device(let library):
            return visualizerDevicePlaylists(model.deviceCollection.playlists,
                                             records: model.localMusicRecords, library: library).map {
                .init(id: .local($0.id.rawValue), title: $0.title,
                      origin: String(localized: "On this device · \($0.entries.count) songs"), libraryContext: self)
            }
        case .person(let account):
            let local = model.collection.playlists.filter { $0.account == account }.map {
                VisualizerPlaylistChoice(id: .local($0.id), title: $0.title,
                                         origin: String(localized: "Local · \($0.entries.count) songs"), libraryContext: self)
            }
            let plex = model.playlists.filter { $0.id.account == account }.map { playlist in
                let server = model.servers.first { $0.id == playlist.id.server }?.name
                return VisualizerPlaylistChoice(id: .plex(serverID: playlist.id.server, ratingKey: playlist.id.key),
                                                title: playlist.title,
                                                origin: server.map { String(localized: "Plex · \($0)") } ?? String(localized: "Plex"),
                                                libraryContext: self)
            }
            return local + plex
        case .unavailable: return []
        }
    }

    func currentChoice(_ key: PrismVisualizerPlaylistKey) -> VisualizerPlaylistChoice? {
        currentChoices.first { $0.id == key }
    }

    func contains(_ key: PrismVisualizerPlaylistKey) -> Bool { currentChoice(key) != nil }
}

@MainActor
func visualizerLibraryContext(model: AppModel) -> VisualizerLibraryContext {
    let source: VisualizerLibraryContext.Source
    let session: UUID
    if let library = model.deviceLibraryID {
        source = .device(library); session = model.deviceCollection.librarySessionID
    } else if let account = model.accountID {
        source = .person(account); session = model.collection.accountSessionID
    } else {
        source = .unavailable; session = model.collection.accountSessionID
    }
    return .init(model: model, source: source, presentationID: model.libraryPresentationID,
                 preferencesContext: model.visualizerPreferences.contextID,
                 preferencesScope: model.visualizerPreferences.scopeID, collectionSession: session)
}

@MainActor
func visualizerPlaylistChoices(model: AppModel) -> [VisualizerPlaylistChoice] {
    visualizerLibraryContext(model: model).currentChoices
}

@MainActor
func visualizerOverrideColors(preferences: PrismVisualizerPreferences,
                              playlistChoices: [VisualizerPlaylistChoice]) -> PrismVisualizerColors? {
    if let context = playlistChoices.first?.libraryContext, !context.matchesPresentation { return nil }
    if preferences.colorSource == .playlist {
        guard let key = preferences.selectedPlaylistKey,
              playlistChoices.contains(where: { $0.id == key && $0.isCurrent }) else { return nil }
    }
    return preferences.overrideColors
}

@MainActor
struct VisualizerDesignSummary: View {
    let preferences: PrismVisualizerPreferences
    let playlistChoices: [VisualizerPlaylistChoice]
    let artworkColors: PrismVisualizerColors?
    let customize: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(preferences.style.displayName)
                .font(.title2.weight(.bold))
                .accessibilityIdentifier("visualizer.selectedDesign")
            Text(preferences.style.shortDescription)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            VisualizerPaletteSummary(preferences: preferences, playlistChoices: playlistChoices,
                                     artworkColors: artworkColors)
            Button(action: customize) {
                Label("Design & colours", systemImage: "slider.horizontal.3")
                    .frame(minHeight: 32)
            }
            .buttonStyle(.glass)
            .accessibilityIdentifier("visualizer.customize")
        }
    }
}

@MainActor
private struct VisualizerPaletteSummary: View {
    let preferences: PrismVisualizerPreferences
    let playlistChoices: [VisualizerPlaylistChoice]
    let artworkColors: PrismVisualizerColors?
    var libraryContext: VisualizerLibraryContext? = nil

    private var currentChoices: [VisualizerPlaylistChoice] {
        (libraryContext ?? playlistChoices.first?.libraryContext)?.currentChoices ?? playlistChoices
    }

    var body: some View {
        let colors = visualizerOverrideColors(preferences: preferences, playlistChoices: currentChoices)
        VStack(alignment: .leading, spacing: 8) {
            if let visibleColors = colors ?? artworkColors {
                VisualizerSwatches(colors: visibleColors)
            }
            Text(sourceDescription)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("visualizer.colorSource")
        }
    }

    private var sourceDescription: String {
        guard preferences.scopeID != nil else {
            return String(localized: "Saved choices are locked until the selected library is ready. Artwork colours remain available.")
        }
        if preferences.persistenceIssue != nil {
            return String(localized: "Saved choices need attention. Using artwork colours, or RevAMPed colours when artwork is unavailable.")
        }
        switch preferences.colorSource {
        case .artwork:
            return artworkColors == nil ? String(localized: "Artwork colours are unavailable. Using RevAMPed blue, magenta and gold.")
                : String(localized: "Colours from the selected artwork.")
        case .mood:
            guard let mood = preferences.selectedMood else {
                return String(localized: "No available mood selected. Using artwork colours, or RevAMPed colours.")
            }
            return String(localized: "Mood · \(mood.name)")
        case .playlist:
            if let library = libraryContext ?? playlistChoices.first?.libraryContext, !library.isReady {
                return library.unavailableDescription + " " + String(localized: "Using artwork colours, or RevAMPed colours.")
            }
            guard let key = preferences.selectedPlaylistKey,
                  let choice = currentChoices.first(where: { $0.id == key && $0.isCurrent }) else {
                return String(localized: "Selected playlist is unset or unavailable. Using artwork colours, or RevAMPed colours.")
            }
            guard preferences.colors(forPlaylist: key) != nil else {
                return String(localized: "\(choice.title) · No saved playlist colours. Using artwork colours, or RevAMPed colours.")
            }
            return String(localized: "Playlist · \(choice.title) · \(choice.origin)")
        }
    }
}

@MainActor
struct VisualizerPaletteControls: View {
    let preferences: PrismVisualizerPreferences
    let context: UUID
    let playlistChoices: [VisualizerPlaylistChoice]
    let artworkColors: PrismVisualizerColors?
    var libraryContext: VisualizerLibraryContext? = nil
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @State private var editor: VisualizerPaletteEdit?
    @State private var moodToDelete: VisualizerMoodDeletion?
    @State private var resetRequest: VisualizerPaletteConfirmation?
    @State private var notice: String?

    var body: some View {
        NavigationStack {
            Form {
                if !hasCurrentLibrary {
                    Section {
                        Label("Saved visualiser choices are unavailable", systemImage: "exclamationmark.circle")
                        Text(activeLibrary?.unavailableDescription
                             ?? String(localized: "Open the selected library or verify your Plex person to edit saved visualiser choices."))
                            .foregroundStyle(.secondary)
                        if activeLibrary?.isLoading == true { ProgressView("Loading the selected library") }
                        if let issue = activeLibrary?.issue { Text(issue).foregroundStyle(.secondary) }
                    }
                } else {
                    Section(activeLibrary?.title ?? String(localized: "Selected library")) {
                        Text(activeLibrary?.scopeDescription
                             ?? String(localized: "These choices are saved separately for the selected library."))
                            .foregroundStyle(.secondary)
                    }
                    VisualizerStyleControls(preferences: preferences, context: context,
                                            canCommit: canCommit, report: report)
                    Section("Colours") {
                        Picker("Colour source", selection: Binding(get: { preferences.colorSource }, set: {
                            guard canCommit() else { report(false); return }
                            report(preferences.setColorSource($0, context: context))
                        })) {
                            ForEach(PrismVisualizerColorSource.allCases, id: \.rawValue) { source in
                                Text(source.displayName).tag(source)
                            }
                        }
                        .disabled(!canCommit())
                        .accessibilityIdentifier("visualizer.sourcePicker")
                        VisualizerPaletteSummary(preferences: preferences, playlistChoices: playlistChoices,
                                                 artworkColors: artworkColors, libraryContext: activeLibrary)
                    }
                    if preferences.colorSource == .mood {
                        VisualizerMoodControls(preferences: preferences, context: context,
                                               canCommit: canCommit, report: report, edit: editMood,
                                               create: { openEditor(target: .mood(UUID()), name: "", colors: initialColors) },
                                               delete: { moodToDelete = .init(mood: $0, admission: .init(context: context, library: activeLibrary)) })
                    }
                    if preferences.colorSource == .playlist {
                        VisualizerPlaylistControls(preferences: preferences, context: context,
                                                   choices: playlistChoices, libraryContext: activeLibrary,
                                                   canCommit: canCommit, report: report) { choice in
                            openEditor(target: .playlist(choice.id), name: choice.title,
                                       colors: preferences.colors(forPlaylist: choice.id) ?? initialColors)
                        }
                    }
                    if let issue = activeLibrary?.issue {
                        Section("Playlist choices need attention") { Text(issue).foregroundStyle(.secondary) }
                    }
                    if let issue = preferences.persistenceIssue {
                        Section("Saved choices need attention") {
                            Text(activeLibrary?.savedChoicesIssue(issue) ?? issue).foregroundStyle(.secondary)
                            Text(activeLibrary?.resetDescription
                                 ?? String(localized: "Reset replaces only the selected library’s saved visualiser choices."))
                                .foregroundStyle(.secondary)
                        }
                    }
                    Section {
                        Button("Reset saved visualiser choices", role: .destructive) {
                            guard hasCurrentLibrary else { report(false); return }
                            resetRequest = .init(context: context, library: activeLibrary)
                        }
                            .accessibilityIdentifier("visualizer.reset")
                    }
                }
                if let notice {
                    Section { Text(notice).accessibilityIdentifier("visualizer.preferenceNotice") }
                }
            }
            .navigationTitle("Design & colours")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
        .sheet(item: $editor) { draft in
            VisualizerPaletteEditor(preferences: preferences, draft: draft)
        }
        .confirmationDialog("Delete this mood?", isPresented: Binding(get: { moodToDelete != nil }, set: {
            if !$0 { moodToDelete = nil }
        }), presenting: moodToDelete) { request in
            Button("Delete \(request.mood.name)", role: .destructive) {
                guard scenePhase == .active, request.admission.isCurrent(preferences), preferences.canEdit else {
                    report(false); moodToDelete = nil; return
                }
                report(preferences.removeMood(request.mood.id, context: request.admission.context))
                moodToDelete = nil
            }
        } message: { _ in Text("A selected mood will fall back to artwork colours until you choose another.") }
        .confirmationDialog("Reset saved visualiser choices?", isPresented: Binding(get: { resetRequest != nil }, set: {
            if !$0 { resetRequest = nil }
        }), presenting: resetRequest) { request in
            Button(request.library?.resetTitle ?? String(localized: "Reset these choices"), role: .destructive) {
                guard scenePhase == .active, request.isCurrent(preferences) else { report(false); return }
                report(preferences.reset(context: request.context))
            }
        } message: { request in
            Text(request.library?.resetDescription
                 ?? String(localized: "This restores starter moods and the default design, and removes custom playlist colours in the current saved scope."))
        }
        .onChange(of: preferences.contextID) { _, _ in
            editor = nil
            moodToDelete = nil
            resetRequest = nil
            notice = nil
            dismiss()
        }
    }

    private var activeLibrary: VisualizerLibraryContext? {
        libraryContext ?? playlistChoices.first?.libraryContext
    }

    private var hasCurrentLibrary: Bool {
        scenePhase == .active && context == preferences.contextID && preferences.scopeID != nil
            && (activeLibrary?.isReady ?? true)
    }

    private func canCommit() -> Bool { hasCurrentLibrary && preferences.canEdit }

    private var initialColors: PrismVisualizerColors {
        visualizerOverrideColors(preferences: preferences, playlistChoices: playlistChoices)
            ?? artworkColors ?? preferences.moods.first?.colors
            ?? PrismVisualizerColors(primary: .init(red: 0.14, green: 0.42, blue: 0.99),
                                     secondary: .init(red: 0.85, green: 0.21, blue: 0.67),
                                     accent: .init(red: 1, green: 0.71, blue: 0.18))
    }

    private func report(_ success: Bool) {
        guard context == preferences.contextID else { return }
        notice = success ? nil : preferences.persistenceIssue.map { activeLibrary?.savedChoicesIssue($0) ?? $0 }
            ?? String(localized: "These choices could not be saved. Your library or profile may have changed; reopen the controls and try again.")
    }

    private func editMood(_ mood: PrismVisualizerMood) {
        openEditor(target: .mood(mood.id), name: mood.name, colors: mood.colors)
    }

    private func openEditor(target: VisualizerPaletteEdit.Target, name: String, colors: PrismVisualizerColors) {
        guard canCommit() else { report(false); return }
        let openingLibrary = activeLibrary
        let choices = playlistChoices
        let currentChoice: () -> VisualizerPlaylistChoice? = {
            guard case .playlist(let key) = target else { return nil }
            if let openingLibrary { return openingLibrary.currentChoice(key) }
            return choices.first { $0.id == key && $0.isCurrent }
        }
        if case .playlist = target, currentChoice() == nil { report(false); return }
        editor = VisualizerPaletteEdit(context: context, target: target, name: name, colors: colors, library: openingLibrary,
                                      matchesLibrary: { openingLibrary?.matchesPresentation ?? true }, isCurrent: {
            guard openingLibrary?.isReady ?? true else { return false }
            if case .playlist = target { return currentChoice() != nil }
            return true
        }, currentPlaylist: currentChoice)
    }
}

@MainActor
private struct VisualizerStyleControls: View {
    let preferences: PrismVisualizerPreferences
    let context: UUID
    let canCommit: () -> Bool
    let report: (Bool) -> Void

    var body: some View {
        Section("Flow design") {
            Picker("Design", selection: Binding(get: { preferences.style }, set: {
                guard canCommit() else { report(false); return }
                report(preferences.setStyle($0, context: context))
            })) {
                ForEach(PrismVisualizerStyle.allCases) { style in Text(style.displayName).tag(style) }
            }
            .disabled(!canCommit())
            .accessibilityIdentifier("visualizer.stylePicker")
            Text(preferences.style.shortDescription).foregroundStyle(.secondary)
        }
    }
}

@MainActor
private struct VisualizerMoodControls: View {
    let preferences: PrismVisualizerPreferences
    let context: UUID
    let canCommit: () -> Bool
    let report: (Bool) -> Void
    let edit: (PrismVisualizerMood) -> Void
    let create: () -> Void
    let delete: (PrismVisualizerMood) -> Void

    var body: some View {
        Section("Saved moods") {
            Picker("Mood", selection: Binding(get: { preferences.selectedMoodID }, set: {
                guard canCommit() else { report(false); return }
                report(preferences.selectMood($0, context: context))
            })) {
                Text("Choose a mood").tag(Optional<UUID>.none)
                if let selected = preferences.selectedMoodID, preferences.selectedMood == nil {
                    Text("Unavailable saved mood").tag(Optional(selected))
                }
                ForEach(preferences.moods) { mood in Text(mood.name).tag(Optional(mood.id)) }
            }
            .accessibilityIdentifier("visualizer.moodPicker")
            if let mood = preferences.selectedMood {
                Button("Edit or rename \(mood.name)") { if canCommit() { edit(mood) } }
                Button("Delete \(mood.name)", role: .destructive) { if canCommit() { delete(mood) } }
            }
            Button("Create a mood", systemImage: "plus") { if canCommit() { create() } }
                .accessibilityIdentifier("visualizer.createMood")
        }
        .disabled(!canCommit())
    }
}

@MainActor
private struct VisualizerPlaylistControls: View {
    let preferences: PrismVisualizerPreferences
    let context: UUID
    let choices: [VisualizerPlaylistChoice]
    let libraryContext: VisualizerLibraryContext?
    let canCommit: () -> Bool
    let report: (Bool) -> Void
    let edit: (VisualizerPlaylistChoice) -> Void

    private var currentChoices: [VisualizerPlaylistChoice] {
        libraryContext?.currentChoices ?? choices.filter(\.isCurrent)
    }

    var body: some View {
        Section("Playlist colours") {
            Picker("Playlist", selection: Binding(get: { preferences.selectedPlaylistKey }, set: { selected in
                guard canCommit(), selected == nil || currentChoices.contains(where: { $0.id == selected }) else {
                    report(false); return
                }
                report(preferences.selectPlaylist(selected, context: context))
            })) {
                Text("Choose a playlist").tag(Optional<PrismVisualizerPlaylistKey>.none)
                if let key = preferences.selectedPlaylistKey, !currentChoices.contains(where: { $0.id == key }) {
                    Text("Unavailable saved playlist").tag(Optional(key))
                }
                ForEach(currentChoices) { choice in
                    Text("\(choice.title) · \(choice.origin)").tag(Optional(choice.id))
                }
            }
            .accessibilityIdentifier("visualizer.playlistPicker")
            if let key = preferences.selectedPlaylistKey, let choice = currentChoices.first(where: { $0.id == key }) {
                Button("Edit colours for \(choice.title)") {
                    guard canCommit(), choice.isCurrent else { report(false); return }
                    edit(choice)
                }
                    .accessibilityIdentifier("visualizer.editPlaylistColors")
                if preferences.colors(forPlaylist: key) != nil {
                    Button("Remove saved playlist colours", role: .destructive) {
                        guard canCommit(), choice.isCurrent else { report(false); return }
                        report(preferences.removePlaylistColors(for: key, context: context))
                    }
                }
            }
            if currentChoices.isEmpty {
                Text(libraryContext?.emptyDescription ?? String(localized: "No playlists are available in the selected library right now."))
                    .foregroundStyle(.secondary)
            }
            Text("Playlist colours use your explicit choice here. Playing a playlist does not change this selection.")
                .font(.footnote).foregroundStyle(.secondary)
        }
        .disabled(!canCommit())
    }
}

@MainActor
private struct VisualizerPaletteEdit: Identifiable {
    enum Target { case mood(UUID), playlist(PrismVisualizerPlaylistKey) }
    let id = UUID()
    let context: UUID
    let target: Target
    let name: String
    let colors: PrismVisualizerColors
    let library: VisualizerLibraryContext?
    let matchesLibrary: () -> Bool
    let isCurrent: () -> Bool
    let currentPlaylist: () -> VisualizerPlaylistChoice?
}

@MainActor
private struct VisualizerPaletteConfirmation {
    let context: UUID
    let library: VisualizerLibraryContext?
    func isCurrent(_ preferences: PrismVisualizerPreferences) -> Bool {
        context == preferences.contextID && preferences.scopeID != nil && (library?.isReady ?? true)
    }
}

private struct VisualizerMoodDeletion {
    let mood: PrismVisualizerMood
    let admission: VisualizerPaletteConfirmation
}

@MainActor
private struct VisualizerPaletteEditor: View {
    let preferences: PrismVisualizerPreferences
    let draft: VisualizerPaletteEdit
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.self) private var environment
    @State private var name: String
    @State private var primary: Color
    @State private var secondary: Color
    @State private var accent: Color
    @State private var failure: String?

    init(preferences: PrismVisualizerPreferences, draft: VisualizerPaletteEdit) {
        self.preferences = preferences
        self.draft = draft
        self.name = draft.name
        self.primary = visualizerColor(draft.colors.primary)
        self.secondary = visualizerColor(draft.colors.secondary)
        self.accent = visualizerColor(draft.colors.accent)
    }

    var body: some View {
        NavigationStack {
            Form {
                if draft.context == preferences.contextID, preferences.scopeID != nil, draft.matchesLibrary() {
                    Section {
                        if case .mood = draft.target {
                            TextField("Mood name", text: $name).textInputAutocapitalization(.words)
                                .accessibilityIdentifier("visualizer.moodName")
                        } else {
                            let currentTitle = draft.currentPlaylist()?.title
                            Text(currentTitle ?? draft.name).font(.headline)
                                .accessibilityIdentifier("visualizer.currentPlaylistTitle")
                            if currentTitle == nil {
                                Text("This playlist is unavailable for colour editing. Your draft and its saved colours are preserved.")
                                    .foregroundStyle(.secondary)
                                    .accessibilityIdentifier("visualizer.paletteTargetUnavailable")
                            } else if currentTitle != draft.name {
                                Text("The playlist name has changed. Your colour draft is unchanged.")
                                    .foregroundStyle(.secondary)
                            }
                        }
                        ColorPicker("Primary colour", selection: $primary, supportsOpacity: false)
                            .accessibilityIdentifier("visualizer.primaryColor")
                        ColorPicker("Secondary colour", selection: $secondary, supportsOpacity: false)
                            .accessibilityIdentifier("visualizer.secondaryColor")
                        ColorPicker("Accent colour", selection: $accent, supportsOpacity: false)
                            .accessibilityIdentifier("visualizer.accentColor")
                    }
                    Text("These custom colours affect only the visualiser. Saving does not change your colour source or playlist selection.")
                        .font(.footnote).foregroundStyle(.secondary)
                    if let failure { Text(failure).foregroundStyle(.secondary) }
                } else {
                    Text("Your library, profile or playlist is unavailable. Reopen the colour editor when it is ready.")
                }
            }
            .navigationTitle("Edit colours")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save", action: save)
                        .disabled(!canSave)
                        .accessibilityIdentifier("visualizer.saveColors")
                }
            }
        }
        .onChange(of: preferences.contextID) { _, _ in dismiss() }
    }

    private var canSave: Bool {
        guard scenePhase == .active, draft.context == preferences.contextID,
              preferences.canEdit, draft.isCurrent() else { return false }
        if case .mood = draft.target { return !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        return true
    }

    private func save() {
        guard canSave else {
            failure = String(localized: "Colours could not be saved. The library or playlist may have changed; reopen the editor when it is ready.")
            return
        }
        let colors = PrismVisualizerColors(primary: swatch(primary), secondary: swatch(secondary), accent: swatch(accent))
        let saved: Bool
        switch draft.target {
        case .mood(let id):
            saved = preferences.saveMood(.init(id: id, name: name, colors: colors), context: draft.context)
        case .playlist(let key):
            saved = preferences.setPlaylistColors(colors, for: key, context: draft.context)
        }
        if saved { dismiss() }
        else { failure = preferences.persistenceIssue.map { draft.library?.savedChoicesIssue($0) ?? $0 }
            ?? String(localized: "Colours could not be saved. Use a name of 80 characters or fewer, or reopen the editor and try again.") }
    }

    private func swatch(_ color: Color) -> ArtworkColor {
        let resolved = color.resolve(in: environment)
        return ArtworkColor(red: Double(resolved.red), green: Double(resolved.green), blue: Double(resolved.blue))
    }
}

private struct VisualizerSwatches: View {
    let colors: PrismVisualizerColors

    var body: some View {
        HStack(spacing: 8) {
            Circle().fill(visualizerColor(colors.primary))
            Circle().fill(visualizerColor(colors.secondary))
            Circle().fill(visualizerColor(colors.accent))
        }
        .frame(width: 104, height: 28)
        .accessibilityHidden(true)
    }
}

private func visualizerColor(_ swatch: ArtworkColor) -> Color {
    Color(.sRGB, red: swatch.red, green: swatch.green, blue: swatch.blue)
}
