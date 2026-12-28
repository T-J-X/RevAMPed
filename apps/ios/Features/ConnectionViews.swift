import SwiftUI
import LibraryStore
import PlexKit
import UniformTypeIdentifiers
import DesignSystem
import RevAMPedDomain

enum SettingsEntry: Hashable, Identifiable {
    case main, connectedServices
    var id: Self { self }
}

struct SettingsView: View {
    private enum Page: Hashable { case connectedServices, storage(UUID) }

    let model: AppModel
    @Environment(AppIconController.self) private var appIconController
    @Environment(\.dismiss) private var dismiss
    @State private var path: [Page]
    private var labels = SongLabelSettings()
    @AppStorage("useArtworkColors") private var useArtworkColors = true
    @AppStorage("animateArtworkBackgrounds") private var animateArtworkBackgrounds = true
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    init(model: AppModel, entry: SettingsEntry) {
        self.model = model
        path = entry == .connectedServices ? [.connectedServices] : []
    }

    var body: some View {
        @Bindable var model = model
        NavigationStack(path: $path) {
            Form {
                Section {
                    NavigationLink(value: Page.connectedServices) {
                        Label("Connected Services", systemImage: "link")
                            .frame(minHeight: 44)
                    }
                    .accessibilityIdentifier("settings.services")
                }
                Section {
                    Picker("Appearance", selection: $model.appearance) {
                        Text("System").tag("system")
                        Text("Light").tag("light")
                        Text("Dark").tag("dark")
                    }
                    .pickerStyle(.segmented)
                    Toggle("Use artwork colours", isOn: $useArtworkColors)
                        .accessibilityIdentifier("settings.appearance.colors")
                        .accessibilityHint("Tints backgrounds with the current cover. The cover itself stays unchanged.")
                    Toggle("Animate backgrounds", isOn: $animateArtworkBackgrounds)
                        .accessibilityIdentifier("settings.appearance.motion")
                        .accessibilityHint("Adds gentle motion during playback. Visualizer controls are separate.")
                } header: {
                    Text("Appearance")
                } footer: {
                    if animateArtworkBackgrounds && (reduceMotion || reduceTransparency || contrast == .increased) {
                        Text("Your accessibility settings keep backgrounds still.")
                    } else {
                        Text("Backgrounds stay still while paused or in Low Power Mode. Your visualizer settings are separate.")
                    }
                }
                Section {
                    Toggle("Explicit content", isOn: labels.$showExplicit)
                        .accessibilityIdentifier("settings.labels.explicit")
                    Toggle("Audio quality", isOn: labels.$showQuality)
                        .accessibilityIdentifier("settings.labels.quality")
                    Toggle("Codec", isOn: labels.$showCodec)
                        .accessibilityIdentifier("settings.labels.codec")
                } header: {
                    Text("Song Labels")
                } footer: {
                    Text("Show known tags beside songs. An unmarked track may still be explicit. Audio facts describe the source file. Output depends on playback settings and your device.")
                }
                Section {
                    Toggle("Find Lyrics Automatically", isOn: $model.findLyricsAutomatically)
                        .accessibilityIdentifier("settings.lyrics.automatic")
                } header: {
                    Text("Lyrics")
                } footer: {
                    Text("When Lyrics is visible, RevAMPed can send the recording’s title, artist, album and duration to LRCLIB. Lyrics added from your files come first. Online lyrics stay only for this session. A metadata match may not identify the exact edition.")
                }
                if !model.isUsingDeviceLibrary && model.canUseSelectedLibrary {
                    Section("Downloads") {
                        if model.musicNeedsReopen {
                            Text(AppModel.MusicPageAction.reopenMessage)
                                .fixedSize(horizontal: false, vertical: true)
                                .accessibilityIdentifier("settings.downloads.reopen")
                        } else {
                            LabeledContent("Downloaded tracks", value: model.offlineTracks.count.formatted())
                            LabeledContent("Music storage", value: model.downloadedBytes.formatted(.byteCount(style: .file)))
                            if !model.canRequestOfflineOriginals && !model.isDesignStudy {
                                Text("New Plex downloads require verified permission. Choose On this device in Connected Services to listen offline with files you own.")
                                    .font(.footnote).foregroundStyle(Prism.secondaryText)
                            }
                            Text("Remove local copies from Downloads. Your library originals stay unchanged.")
                                .font(.footnote).foregroundStyle(Prism.secondaryText)
                        }
                    }
                }
                if model.canReviewMusicStorage {
                    Section {
                        NavigationLink(value: Page.storage(model.libraryPresentationID)) {
                            Label("Music Storage", systemImage: "internaldrive")
                                .frame(minHeight: 44)
                        }
                        .accessibilityIdentifier("settings.storage")
                    }
                }
                if model.canUseSelectedLibrary && !model.isDesignStudy {
                    ListeningHistorySection(history: model.listeningHistory,
                                            session: model.listeningHistory.sessionID)
                        .id(model.listeningHistory.sessionID)
                }
                Section("App icon") {
                    AppIconSettingsView(controller: appIconController)
                }
            }
            .scrollContentBackground(.hidden)
            .background { PrismBackground() }
            .navigationTitle("Settings")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }.accessibilityIdentifier("settings.done")
                }
            }
            .navigationDestination(for: Page.self) { page in
                switch page {
                case .connectedServices:
                    ConnectedServicesView(model: model) { dismiss() }
                case .storage(let session):
                    MusicStorageView(model: model, session: session).id(session)
                }
            }
        }
    }
}

/// The review is a snapshot. A stale confirmation cannot change a new library.
private struct MusicStorageView: View {
    let model: AppModel
    let session: UUID
    @State private var includeImports = false
    @State private var review: AppModel.MusicStorageReview?
    @State private var message: String?
    @State private var request = UUID()
    @State private var confirmation = false
    @State private var work: Task<Void, Never>?
    @State private var cancelling = false

    private var current: Bool {
        model.libraryPresentationID == session && model.canReviewMusicStorage
    }

    var body: some View {
        Group {
            if current {
                Form {
                    if let review, review.includesImports == includeImports {
                        summary(review)
                    } else if message == nil {
                        ProgressView("Checking saved music…")
                    }
                    if let message {
                        Section {
                            Text(message).privacySensitive()
                            Button("Check Again") { refresh() }
                                .accessibilityIdentifier("storage.refresh")
                        }
                    }
                }
                .scrollContentBackground(.hidden)
                .background { PrismBackground() }
            } else {
                ContentUnavailableView("Library Changed", systemImage: "music.note.list",
                    description: Text("Return to Settings to review the selected library."))
            }
        }
        .navigationTitle("Music Storage")
        .task(id: request) {
            guard current else { return }
            let stamp = request
            do {
                let value = try await model.reviewMusicStorage(session: session, includeImports: includeImports)
                guard !Task.isCancelled, current, request == stamp else { return }
                review = value
            } catch {
                guard !Task.isCancelled, current, request == stamp else { return }
                message = "Saved music couldn’t be checked. Try again when your library is ready."
            }
        }
        .onDisappear { work?.cancel() }
    }

    @ViewBuilder private func summary(_ review: AppModel.MusicStorageReview) -> some View {
        let counts = review.summary
        Section {
            LabeledContent("Songs", value: counts.songs.formatted())
            LabeledContent("Saved files", value: counts.files.formatted())
            LabeledContent("Original audio", value: counts.fileBytes.formatted(.byteCount(style: .file)))
            if review.canIncludeImports {
                Toggle("Include music on this device", isOn: Binding(
                    get: { includeImports },
                    set: { includeImports = $0; refresh() }
                ))
                .disabled(work != nil)
                .accessibilityIdentifier("storage.includeDevice")
            }
        } header: {
            Text(model.isUsingDeviceLibrary ? "On This Device" : "Selected Library")
        } footer: {
            Text("Counts cover registered originals. A file can belong to several songs. The size excludes artwork and temporary files.")
        }
        .privacySensitive()
        Section {
            if work != nil {
                ProgressView(cancelling ? "Stopping…" : "Verifying complete files…")
                Button("Cancel", role: .cancel) { cancelling = true; work?.cancel() }
                    .disabled(cancelling)
                    .accessibilityIdentifier("storage.cancel")
            } else if counts.possibleDuplicateFiles > 0 {
                LabeledContent("Possible duplicates", value: counts.possibleDuplicateFiles.formatted())
                LabeledContent("Up to", value: counts.possibleDuplicateBytes.formatted(.byteCount(style: .file)))
                Button("Verify and Share Storage…", systemImage: "square.stack.3d.up") { confirmation = true }
                    .accessibilityIdentifier("storage.verify")
                    .disabled(message != nil)
                    .confirmationDialog("Use one copy for identical files?", isPresented: $confirmation,
                                        titleVisibility: .visible) {
                        Button("Verify and Share Storage") { verify(review) }
                        Button("Cancel", role: .cancel) {}
                    } message: {
                        Text("Songs and playlists stay separate. Verified duplicates will use one file, including future matches within each library. This upgrades storage on this device. Older versions of RevAMPed won’t open the upgraded library.")
                    }
            } else {
                Label("No duplicate files found", systemImage: "checkmark.circle")
            }
        } header: {
            Text("Identical Files")
        } footer: {
            Text("RevAMPed checks each file on this device. Your source files and server stay untouched. Only matching audio files in the same format can share storage. Available space may vary.")
        }
        .privacySensitive()
    }

    private func refresh() {
        guard work == nil else { return }
        message = nil
        review = nil
        confirmation = false
        request = UUID()
    }

    private func verify(_ selection: AppModel.MusicStorageReview) {
        guard current, work == nil, selection.includesImports == includeImports else { return }
        let stamp = request
        work = Task { @MainActor in
            defer { work = nil; cancelling = false }
            do {
                let result = try await model.optimizeMusicStorage(selection)
                guard current, !Task.isCancelled, request == stamp else { return }
                let size = result.removedFileBytes.formatted(.byteCount(style: .file))
                message = result.removedFiles > 0 ? "Removed \(size) of duplicate audio files. All songs are still in your library." :
                    "Storage checked. No files were removed."
                review = nil
                request = UUID()
            } catch {
                guard current, request == stamp else { return }
                review = nil
                if Task.isCancelled || error is CancellationError {
                    message = "Check stopped. Review storage again for the latest counts."
                } else if let failure = error as? OriginalStorageError {
                    message = failure.localizedDescription
                } else {
                    message = "Storage couldn’t be updated. Reopen your library before trying again."
                }
            }
        }
    }
}

/// View lifetime is tied to the selected, verified listener. A presented sheet
/// cannot later clear, pause or export a different Home person's history.
private struct ListeningHistorySection: View {
    let history: PrivateListeningHistory
    let session: UUID
    @State private var confirmsClear = false
    @State private var exporting = false
    @State private var exportFailure = false
    @State private var document: CollectionBackupDocument?
    @State private var preparation: Task<Void, Never>?

    var body: some View {
        Section {
            if let message = history.error {
                Text(message).foregroundStyle(Prism.secondaryText)
                Button("Reload History") { history.reload(in: session) }
                    .disabled(history.isLoading)
            } else if history.isAvailable {
                Toggle("Use Listening History", isOn: Binding(
                    get: { history.isEnabled },
                    set: { history.setEnabled($0, in: session) }))
                    .accessibilityIdentifier("settings.history.enabled")
                if history.playCount > 0 {
                    LabeledContent("Recorded plays", value: history.playCount.formatted())
                        .privacySensitive()
                    if !history.isEnabled {
                        Text("History is paused. Earlier plays stay on this device and won’t influence your picks.")
                            .font(.footnote).foregroundStyle(Prism.secondaryText)
                    }
                    Button("Export Play History…", systemImage: "square.and.arrow.up") { prepareExport() }
                        .accessibilityIdentifier("settings.history.export")
                        .disabled(preparation != nil)
                    Button("Clear History…", role: .destructive) { confirmsClear = true }
                        .accessibilityIdentifier("settings.history.clear")
                        .disabled(preparation != nil)
                }
            }
            if history.isLoading { ProgressView("Updating history") }
        } header: {
            Text("Listening History")
        } footer: {
            Text("Personalize your picks on this device. A play counts after half a song or four minutes, whichever comes first. RevAMPed keeps up to 10,000 plays for 365 days for this listener. Exports include times, seconds observed and anonymous recording IDs. Playback requests to your server are separate.")
        }
        .disabled(history.isLoading || history.sessionID != session)
        .confirmationDialog("Clear this listener’s play history?", isPresented: $confirmsClear,
                            titleVisibility: .visible) {
            Button("Clear History", role: .destructive) { history.clear(in: session) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This permanently deletes recorded plays on this device. Your music, favourites and playlists stay in place.")
        }
        .fileExporter(isPresented: $exporting, document: document, contentType: .json,
                      defaultFilename: "RevAMPed-Plays") { result in
            document = nil
            if case .failure(let error) = result, (error as? CocoaError)?.code != .userCancelled {
                exportFailure = true
            }
        }
        .onChange(of: exporting) { _, shown in if !shown { document = nil } }
        .alert("Couldn’t export play history", isPresented: $exportFailure) {
            Button("OK", role: .cancel) {}
        }
        .onDisappear {
            preparation?.cancel()
            preparation = nil
            document = nil
        }
    }

    private func prepareExport() {
        guard preparation == nil, history.sessionID == session else { return }
        preparation = Task { @MainActor in
            defer { preparation = nil }
            do {
                let data = try await history.export(in: session)
                guard !Task.isCancelled, history.sessionID == session else { return }
                document = CollectionBackupDocument(data: data)
                exporting = true
            } catch {
                guard !Task.isCancelled, history.sessionID == session else { return }
                exportFailure = true
            }
        }
    }
}

/// Keep navigation independent of AppModel's music lifetime. A successful sign-in,
/// profile change or server selection can replace that lifetime during this flow.
private struct ConnectedServicesView: View {
    let model: AppModel
    let done: () -> Void

    var body: some View {
        Form {
            if model.isDesignStudy {
                Section {
                    Label("Synthetic design study", systemImage: "music.note")
                    Text("This collection uses generated audio and artwork. Account connections are off in this study.")
                        .foregroundStyle(Prism.secondaryText)
                }
            } else {
                PlexConnectionSection(model: model)
                if model.requiresProfileSelection {
                    HomeProfileView(model: model, contextID: model.libraryPresentationID)
                        .id(model.libraryPresentationID)
                } else if model.accountID != nil && !model.isUsingDeviceLibrary {
                    SourceSelectionSection(model: model)
                }
                if model.authorizationAccountID != nil || model.accountID != nil {
                    DisconnectSection(model: model)
                        .id(model.libraryPresentationID)
                }
                DeviceSourceSection(model: model)
                ConnectionChecksSection(model: model, contextID: model.libraryPresentationID)
                    .id(model.libraryPresentationID)
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
        .background { PrismBackground() }
        .navigationTitle("Connected Services")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("Done", action: done)
                    .accessibilityIdentifier("services.done")
            }
        }
    }
}

/// Inspect an existing service operation without making a new one. A change of
/// listener replaces the section and cancels any pending local read.
private struct ConnectionChecksSection: View {
    private struct Request: Identifiable {
        let id = UUID()
        let clearing: PlexConnectionChecks?
    }
    let model: AppModel
    let contextID: UUID
    @State private var expanded = false
    @State private var snapshot: PlexConnectionChecks?
    @State private var pending: Request?
    @State private var newResults = false

    var body: some View {
        Section {
            DisclosureGroup(isExpanded: $expanded) {
                if let snapshot {
                    if snapshot.operations.isEmpty {
                        Text("No recent connection checks.")
                            .foregroundStyle(Prism.secondaryText)
                            .accessibilityIdentifier("services.checks.empty")
                    } else {
                        if newResults {
                            Text("New checks arrived. Review them before clearing.")
                                .font(.callout)
                        }
                        ForEach(snapshot.operations) { operation in
                            VStack(alignment: .leading, spacing: 8) {
                                if operation.startsMidway {
                                    Text("Earlier steps are no longer available.")
                                        .font(.footnote).foregroundStyle(Prism.secondaryText)
                                }
                                ForEach(operation.steps, id: \.ordinal) { step in
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(step.checkName).font(.body.weight(.medium))
                                        Text(step.status.map { "\(step.outcome) · HTTP \($0)" } ?? step.outcome)
                                            .font(.callout).foregroundStyle(Prism.secondaryText)
                                    }
                                    .accessibilityElement(children: .combine)
                                }
                                if let guidance = operation.guidance {
                                    Text(guidance).font(.callout).fixedSize(horizontal: false, vertical: true)
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.vertical, 4)
                        }
                        Button("Clear checks", role: .destructive) { pending = Request(clearing: snapshot) }
                            .accessibilityIdentifier("services.checks.clear")
                            .disabled(pending != nil)
                    }
                }
                if pending != nil { ProgressView("Reading recent checks") }
                Button("Refresh list", systemImage: "arrow.clockwise") { pending = Request(clearing: nil) }
                    .accessibilityHint("Reads recent results on this device without contacting Plex.")
                    .accessibilityIdentifier("services.checks.refresh")
                    .disabled(pending != nil)
            } label: {
                Label("Connection checks", systemImage: "list.bullet.clipboard")
                    .frame(minHeight: 44)
            }
            .accessibilityIdentifier("services.checks")
        } footer: {
            if expanded {
                Text("Up to 64 recent steps, newest operation first. Kept in memory only. No account names, addresses, listening history or tokens. Refreshing this list does not contact Plex.")
            }
        }
        .onChange(of: expanded) { _, show in
            pending = show ? Request(clearing: nil) : nil
            if !show { snapshot = nil; newResults = false }
        }
        .task(id: pending?.id) {
            guard let request = pending, expanded else { return }
            let current = await model.serviceChecks(contextID: contextID, clearing: request.clearing)
            guard !Task.isCancelled, pending?.id == request.id, expanded else { return }
            newResults = request.clearing != nil && current?.operations.isEmpty == false
            snapshot = current
            pending = nil
        }
    }
}

private struct PlexConnectionSection: View {
    private struct BrowserVisit: Equatable, Sendable {
        let ticket: PlexSignInTicket
        let context: UUID
        let mount: UUID
    }

    let model: AppModel
    @Environment(MusicWindow.self) private var musicWindow
    @Environment(\.scenePhase) private var scenePhase
    @State private var mountID: UUID?
    @State private var browserRequest: UUID?
    @State private var refusedVisit: BrowserVisit?
    @Environment(\.openURL) private var openURL

    private var isImporting: Bool { model.isImportingMusic || model.isCancellingMusicImport }

    // Only a newly prepared ticket can trigger automatic opening. Regaining focus never does.
    private var browserTicket: PlexSignInTicket? {
        guard let ticket = model.signInTicket, ticket.window == musicWindow.id,
              model.pinCode != nil, model.authURL != nil, !model.isDesignStudy else { return nil }
        return ticket
    }

    private var browserVisit: BrowserVisit? {
        guard let ticket = browserTicket, let mountID, scenePhase == .active else { return nil }
        return BrowserVisit(ticket: ticket, context: model.libraryPresentationID, mount: mountID)
    }

    private func openBrowser(_ visit: BrowserVisit) {
        guard visit == browserVisit, let url = model.authURL else { return }
        let request = UUID()
        browserRequest = request
        refusedVisit = nil
        openURL(url) { accepted in
            Task { @MainActor in
                guard browserRequest == request else { return }
                browserRequest = nil
                // OS acceptance says nothing about verification. Keep the current poll and code.
                guard !accepted, visit == browserVisit else { return }
                refusedVisit = visit
            }
        }
    }

    private func retireBrowserVisit() {
        browserRequest = nil
        refusedVisit = nil
        if mountID != nil { mountID = UUID() }
    }

    var body: some View {
        let context = model.libraryPresentationID
        let mount = mountID
        let ticket = model.signInTicket
        let visit = browserVisit
        let refused = visit != nil && refusedVisit == visit
        Section {
            if model.isDisconnecting {
                ProgressView("Disconnecting Plex…")
                    .accessibilityIdentifier("plex.disconnecting")
            } else if model.removalNeedsRetry {
                Label("Disconnection incomplete", systemImage: "exclamationmark.triangle")
                    .accessibilityIdentifier("plex.removalPending")
                Button("Retry Disconnect", systemImage: "arrow.clockwise", role: .destructive) {
                    guard context == model.libraryPresentationID, model.removalNeedsRetry else { return }
                    model.signOut()
                }
                .frame(minHeight: 44)
                .accessibilityIdentifier("plex.retryDisconnect")
            } else if model.isConnecting && ticket?.window != musicWindow.id {
                Label("Sign-in in progress in another window", systemImage: "lock")
                    .accessibilityIdentifier("plex.otherWindow")
            } else if let ticket, ticket.window == musicWindow.id, let code = model.pinCode {
                if refused {
                    Label("Couldn’t open the browser", systemImage: "exclamationmark.triangle")
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("plex.browserUnavailable")
                } else {
                    Label("Waiting for browser verification", systemImage: "safari")
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("plex.verifying")
                }
                let guidance: LocalizedStringKey = refused
                    ? "Try again or cancel sign-in. Use this code if asked."
                    : "Finish signing in with Plex in your browser, then return here. Use this code if asked."
                Text(guidance)
                    .foregroundStyle(Prism.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
                Text(code)
                    .font(.title.monospaced().bold())
                    .privacySensitive()
                if model.authURL != nil {
                    let action: LocalizedStringKey = refused ? "Try again" : "Open Plex sign-in"
                    Button(action, systemImage: "arrow.up.forward") {
                        if let visit { openBrowser(visit) }
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(minHeight: 44)
                    .disabled(visit == nil)
                    .accessibilityValue(refused ? Text("Couldn’t open the browser") : Text(""))
                    .accessibilityHint("Opens Plex in your browser using the same sign-in code.")
                    .accessibilityIdentifier("plex.openBrowser")
                }
                Button("Cancel sign-in", role: .cancel) {
                    guard context == model.libraryPresentationID, code == model.pinCode else { return }
                    model.cancelSignIn(ticket, in: musicWindow.id)
                }
                .accessibilityIdentifier("plex.cancel")
            } else if model.isConnecting, let ticket {
                ProgressView("Starting sign-in…")
                Button("Cancel sign-in", role: .cancel) {
                    guard context == model.libraryPresentationID, model.isConnecting else { return }
                    model.cancelSignIn(ticket, in: musicWindow.id)
                }
                .accessibilityIdentifier("plex.cancel")
            } else if model.requiresProfileSelection {
                if model.isUnlockingProfile {
                    ProgressView("Verifying profile…")
                } else {
                    Label("Choose a profile", systemImage: "lock")
                        .accessibilityIdentifier("plex.profileRequired")
                    Text("Your account is saved. Your music and downloads stay private until you unlock your profile.")
                        .font(.subheadline).foregroundStyle(Prism.secondaryText)
                }
            } else if model.authorizationAccountID != nil || model.accountID != nil {
                if model.accountID != nil {
                    Label(model.connectionError == nil ? "Connected" : "Profile verified", systemImage: "checkmark.circle")
                        .accessibilityIdentifier("plex.connected")
                    if let name = model.selectedProfileName {
                        LabeledContent("Profile", value: name).privacySensitive()
                    }
                } else {
                    Label("Account saved", systemImage: "lock")
                        .accessibilityIdentifier("plex.retained")
                }
                if model.authorizationAccountID != nil {
                    Button(model.accountID == nil ? "Choose Plex profile" : "Switch Plex profile", systemImage: "person.2") {
                        Task {
                            guard context == model.libraryPresentationID, !isImporting else { return }
                            await model.beginHomeProfileSelection()
                        }
                    }
                    .disabled(isImporting || model.isLoadingDeviceLibrary || model.isUnlockingProfile)
                    .accessibilityIdentifier("plex.switchProfile")
                }
            } else if model.isLoading {
                ProgressView("Updating connection…")
            } else {
                Label(model.connectionError == nil ? "Disconnected" : "Connection interrupted", systemImage: "link")
                    .accessibilityIdentifier("plex.disconnected")
                Button(model.connectionError == nil ? "Connect with Plex" : "Reconnect Plex", systemImage: "arrow.up.forward") {
                    Task {
                        guard let mount, mountID == mount, context == model.libraryPresentationID,
                              !isImporting, !Task.isCancelled else { return }
                        await model.signIn(from: musicWindow.id)
                    }
                }
                .disabled(model.isLoadingDeviceLibrary || isImporting)
                .accessibilityIdentifier("plex.connect")
            }
            if let error = model.connectionError {
                StatusMessage(title: error)
                    .accessibilityIdentifier("services.error")
            }
        } header: {
            Text("Plex")
        } footer: {
            if model.removalNeedsRetry || model.isDisconnecting {
                Text("Music imported from Files stays on this device.")
            } else if isImporting {
                Text("Finish or cancel your music import before changing libraries.")
            } else if model.isUsingDeviceLibrary {
                Text("Music on this device stays available while you connect. Opening a verified profile switches libraries and stops local playback.")
            } else if model.accountID != nil {
                Text("Switching profiles stops playback and hides this profile’s library and downloads.")
            } else if model.pinCode == nil && !model.requiresProfileSelection {
                Text("Plex opens in your browser. You can use music from Files without an account.")
            }
        }
        .onAppear { if mountID == nil { mountID = UUID() } }
        .onDisappear {
            mountID = nil
            retireBrowserVisit()
        }
        .onChange(of: scenePhase) { _, _ in retireBrowserVisit() }
        .onChange(of: browserTicket) { _, candidate in
            guard let visit, visit.ticket == candidate else { return }
            openBrowser(visit)
        }
    }
}

private struct SourceSelectionSection: View {
    let model: AppModel

    var body: some View {
        let context = model.libraryPresentationID
        Section("Server and music library") {
            if let server = model.selectedServer, !model.servers.contains(where: { $0.id == server.id }) {
                LabeledContent("Server", value: server.name).privacySensitive()
            }
            if let library = model.selectedLibrary, !model.libraries.contains(where: { $0.id == library.id }) {
                LabeledContent("Library", value: library.title).privacySensitive()
            }
            if model.isLoading {
                ProgressView("Looking for music…")
            } else if model.connectionError == nil && model.servers.isEmpty {
                Text(model.status ?? "Refresh to find the music servers available to this profile.")
                    .foregroundStyle(Prism.secondaryText)
            } else if model.connectionError == nil && model.selectedServer == nil {
                Text("Choose a server to see its music libraries.")
                    .foregroundStyle(Prism.secondaryText)
            }
            ForEach(model.servers) { server in
                Button {
                    Task {
                        guard context == model.libraryPresentationID else { return }
                        await model.chooseServer(server)
                    }
                } label: {
                    ServiceChoice(name: server.name, symbol: "server.rack", selected: model.selectedServer?.id == server.id)
                }
                .disabled(model.isLoading || model.musicNeedsReopen || model.selectedServer?.id == server.id)
            }
            if model.selectedServer != nil {
                if model.libraries.isEmpty && !model.isLoading && model.connectionError == nil && !model.servers.isEmpty {
                    Text("No music libraries are available on this server.")
                        .foregroundStyle(Prism.secondaryText)
                }
                ForEach(model.libraries) { library in
                    Button {
                        Task {
                            guard context == model.libraryPresentationID else { return }
                            await model.chooseLibrary(library)
                        }
                    } label: {
                        ServiceChoice(name: library.title, symbol: "music.note.house", selected: model.selectedLibrary?.id == library.id)
                    }
                    .disabled(model.isLoading || model.musicNeedsReopen || model.selectedLibrary?.id == library.id)
                }
            }
            if model.musicNeedsReopen {
                Text(AppModel.MusicPageAction.reopenMessage)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("plex.reopen")
            } else {
                Button(model.connectionError == nil ? "Refresh servers" : "Retry connection", systemImage: "arrow.clockwise") {
                    Task {
                        guard context == model.libraryPresentationID else { return }
                        await model.refresh()
                    }
                }
                .disabled(model.isLoading)
                .accessibilityIdentifier("plex.refresh")
            }
        }
    }
}

private struct ServiceChoice: View {
    let name: String
    let symbol: String
    let selected: Bool

    var body: some View {
        HStack(spacing: 12) {
            Label(name, systemImage: symbol)
                .privacySensitive()
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            if selected { Image(systemName: "checkmark.circle.fill").accessibilityHidden(true) }
        }
        .frame(minHeight: 44)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

private struct DisconnectSection: View {
    let model: AppModel
    @State private var confirmsSignOut = false

    var body: some View {
        let context = model.libraryPresentationID
        Section {
            Button("Disconnect Plex", role: .destructive) { confirmsSignOut = true }
                .frame(minHeight: 44)
                .accessibilityIdentifier(model.requiresProfileSelection ? "home.profiles.signout" : "plex.disconnect")
                .confirmationDialog("Disconnect Plex?", isPresented: $confirmsSignOut, titleVisibility: .visible) {
                    Button("Disconnect", role: .destructive) {
                        guard context == model.libraryPresentationID else { return }
                        model.signOut()
                    }
                } message: {
                    if model.isUsingDeviceLibrary {
                        Text("You’ll need to reconnect to access Plex downloads. Music on this device will keep playing.")
                    } else {
                        Text("Plex playback will stop. Your profile and downloads will be unavailable until you reconnect.")
                    }
                }
        }
    }
}

private struct DeviceSourceSection: View {
    @Environment(MusicWindow.self) private var musicWindow
    let model: AppModel

    var body: some View {
        let context = model.libraryPresentationID
        Section {
            if model.isLoadingDeviceLibrary {
                ProgressView("Opening your device library…")
            } else if model.isUsingDeviceLibrary && model.canUseSelectedLibrary {
                Label("On this device", systemImage: "checkmark.circle.fill")
                    .accessibilityAddTraits(.isSelected)
                    .accessibilityIdentifier("services.device.active")
                if model.requiresProfileSelection {
                    Button("Keep using this device") {
                        guard context == model.libraryPresentationID,
                              model.requiresProfileSelection, model.isUsingDeviceLibrary else { return }
                        model.cancelProfileUnlock()
                    }
                    .frame(minHeight: 44)
                    .accessibilityIdentifier("services.device.cancelSelection")
                }
            } else {
                Button("On this device", systemImage: "internaldrive") {
                    let onOpen = musicWindow.afterDeviceSelection()
                    Task {
                        guard context == model.libraryPresentationID else { return }
                        await model.selectDeviceLibrary(onOpen: onOpen)
                    }
                }
                .frame(minHeight: 44)
                .accessibilityIdentifier("services.device.select")
            }
            if let error = model.musicImportError { StatusMessage(title: error) }
        } header: {
            Text("Local library")
        } footer: {
            if model.isUsingDeviceLibrary {
                Text("Open Library and choose Add Music to copy songs from Files.")
            } else if model.pinCode != nil {
                Text("Choosing this library cancels the current sign-in.")
            } else if model.accountID != nil {
                Text("Switching stops playback. Your account stays saved and your profile locks.")
            } else {
                Text("Listen to imported originals in Library without signing in.")
            }
        }
    }
}
