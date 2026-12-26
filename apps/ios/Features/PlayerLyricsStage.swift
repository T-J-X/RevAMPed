import SwiftUI
import UniformTypeIdentifiers
import DesignSystem
import RevAMPedDomain

/// Uses the app's one lyrics session; supplied files remain the saved-content authority.
@MainActor
struct PlayerLyricsStage: View {
    let model: AppModel
    let isPresented: Bool
    let onCoverageChange: (Bool) -> Void
    @Environment(\.scenePhase) private var scenePhase
    @State private var isVisible = false
    @State private var requesterID = UUID()
    @State private var interestedContext: UUID?
    @State private var lookupActionFailure: String?
    @State private var importSelection: LyricsImportSelection?
    @State private var confirmation: LyricsChangeConfirmation?
    @State private var showsConfirmation = false
    @State private var actionTask: Task<Void, Never>?
    @State private var actionOperation: UUID?

    init(model: AppModel, isPresented: Bool, onCoverageChange: @escaping (Bool) -> Void = { _ in }) {
        self.model = model
        self.isPresented = isPresented
        self.onCoverageChange = onCoverageChange
    }

    var body: some View {
        let session = model.lyrics
        let context = LyricsStageContext(id: session.contextID, recording: session.recording)
        let lookupAction = session.lookupDescriptor.map {
            LyricsLookupAction(context: context, descriptor: $0, revision: session.displayRevision,
                               occurrence: model.playback.currentEntryID, producer: model.lyricsProducerID)
        }
        VStack(alignment: .leading, spacing: 16) {
            PlayerLyricsHeader(content: visibleResolvedContent)
            if let content = visibleResolvedContent {
                PlayerLyricsReading(model: model, isPresented: isPresented && isVisible && !isCovered)
                    .id(LyricsReadingIdentity(context: context.id, occurrence: model.playback.currentEntryID,
                                             producer: model.lyricsProducerID, revision: session.displayRevision))
                PlayerLyricsReadingNote(content: content)
            } else if context.recording != nil, context.recording == model.currentLyricsRecording,
                      !model.isLyricsProducerCurrent {
                ProgressView("Checking this recording…")
            } else if session.isLoading {
                ProgressView("Loading saved lyrics…")
            } else {
                if context.recording == nil || context.recording != model.currentLyricsRecording
                    || !session.isStorageAvailable || session.error != nil {
                    PlayerLyricsAbsence(hasRecording: context.recording != nil
                                        && context.recording == model.currentLyricsRecording,
                                        hasStorage: session.isStorageAvailable,
                                        hasError: session.error != nil)
                } else {
                    PlayerLyricsLookupStatus(state: session.lookupState,
                                             isConfigured: model.isLyricsLookupConfigured,
                                             hasAction: lookupAction != nil,
                                             retry: { if let lookupAction { retryLookup(lookupAction) } },
                                             cancel: { if let lookupAction { cancelLookup(lookupAction) } })
                        .disabled(!isLookupActive(context))
                }
            }
            if let lookupActionFailure {
                Text(lookupActionFailure).font(.caption).foregroundStyle(.primary)
                    .accessibilityIdentifier("player.lyrics.lookup.actionError")
            }
            if let error = session.error {
                Text(error).font(.callout).foregroundStyle(.primary)
                    .accessibilityIdentifier("player.lyrics.error")
            }
            if session.isImporting {
                ProgressView("Importing lyrics…")
            } else if actionTask != nil, !session.isLoading {
                ProgressView("Updating saved lyrics…")
            }
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) { actions(context: context) }
                VStack(alignment: .leading, spacing: 12) { actions(context: context) }
            }
            .disabled(!isPresented || session.isLoading || session.isImporting || actionTask != nil)
        }
        // Keep both text tiers readable over the album-derived player field.
        .foregroundStyle(Color.primary, Color.primary)
        .frame(maxWidth: .infinity, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("player.lyrics")
        .sheet(item: $importSelection) { selection in
            PlayerLyricsImportSheet(model: model, selection: selection,
                                    isCurrent: { isCurrent(selection.context) && importSelection?.id == selection.id })
        }
        .confirmationDialog(confirmation?.title ?? "Change saved lyrics?",
                            isPresented: $showsConfirmation, titleVisibility: .visible,
                            presenting: confirmation) { choice in
            switch choice.change {
            case .replace:
                Button("Replace lyrics", role: .destructive) {
                    openImport(context: choice.context, replacing: true)
                }
            case .remove:
                Button("Remove lyrics", role: .destructive) { remove(context: choice.context) }
            }
            Button("Cancel", role: .cancel) { confirmation = nil }
        } message: { choice in
            Text(choice.change == .replace
                 ? "The saved lyrics for this recording will be replaced only after the new file is accepted."
                 : "Remove the saved lyrics for this recording from this device? Your music file stays intact.")
        }
        .onAppear { isVisible = true; updateLookupInterest() }
        .onDisappear { endPresentation() }
        .onChange(of: session.contextID) { _, _ in cancelActions(); lookupActionFailure = nil }
        .onChange(of: model.lyricsProducerID) { _, _ in lookupActionFailure = nil }
        .onChange(of: lookupInterestKey, initial: true) { _, _ in updateLookupInterest() }
        .onChange(of: isCovered, initial: true) { _, covered in onCoverageChange(covered) }
        .onChange(of: isPresented) { _, presented in
            if !presented { cancelActions() }
        }
    }

    private var visibleDocument: LyricsDocument? {
        guard let document = model.lyrics.document,
              document.recording == model.lyrics.recording,
              document.recording == model.currentLyricsRecording else { return nil }
        return document
    }

    private var visibleResolvedContent: LyricsResolvedContent? {
        guard model.isLyricsProducerCurrent, let content = model.lyrics.resolvedContent,
              content.recording == model.lyrics.recording,
              content.recording == model.currentLyricsRecording else { return nil }
        if case .provider(let provenance) = content.provenance,
           provenance.descriptor != model.lyrics.lookupDescriptor { return nil }
        return content
    }

    private var lookupInterestKey: LyricsLookupInterestKey {
        .init(context: model.lyrics.contextID,
              eligible: isPresented && isVisible && !isCovered && scenePhase == .active
                && model.isLyricsProducerCurrent,
              enabled: model.findLyricsAutomatically)
    }

    private func updateLookupInterest() {
        let key = lookupInterestKey
        if let old = interestedContext, old != key.context || !key.eligible || !key.enabled {
            _ = model.lyrics.setLookupInterest(false, requester: requesterID, context: old)
            interestedContext = nil
        }
        guard key.eligible, key.enabled, model.currentLyricsRecording == model.lyrics.recording,
              model.lyrics.recording != nil else { return }
        if model.lyrics.setLookupInterest(true, requester: requesterID, context: key.context) {
            interestedContext = key.context
        }
    }

    private func isLookupActive(_ context: LyricsStageContext) -> Bool {
        isCurrent(context) && model.isLyricsProducerCurrent && !isCovered && scenePhase == .active
    }

    private func retryLookup(_ action: LyricsLookupAction) {
        guard isLookupActive(action.context), action.occurrence == model.playback.currentEntryID,
              action.producer == model.lyricsProducerID,
              model.isLyricsLookupConfigured else { return }
        let accepted = model.lyrics.retryLookup(context: action.context.id, descriptor: action.descriptor,
                                               displayRevision: action.revision)
        lookupActionFailure = accepted ? nil : "Lyrics changed. Try the current action again."
    }

    private func cancelLookup(_ action: LyricsLookupAction) {
        guard isLookupActive(action.context), action.occurrence == model.playback.currentEntryID,
              action.producer == model.lyricsProducerID else { return }
        let accepted = model.lyrics.cancelLookup(context: action.context.id, descriptor: action.descriptor,
                                                displayRevision: action.revision)
        lookupActionFailure = accepted ? nil : "Lyrics changed. Try the current action again."
    }

    private var isCovered: Bool { importSelection != nil || showsConfirmation }

    @ViewBuilder
    private func actions(context: LyricsStageContext) -> some View {
        let producer = model.lyricsProducerID
        if model.lyrics.canImport {
            if visibleDocument != nil {
                Button("Replace lyrics", systemImage: "document.badge.plus") {
                    confirm(.replace, context: context)
                }
                .buttonStyle(.glass)
            } else {
                Button("Add lyrics", systemImage: "document.badge.plus") {
                    openImport(context: context, replacing: false)
                }
                .buttonStyle(.glassProminent)
                if model.lyrics.error != nil {
                    Button("Replace stored lyrics", systemImage: "arrow.triangle.2.circlepath") {
                        confirm(.replace, context: context)
                    }
                    .buttonStyle(.glass)
                }
            }
        }
        if model.lyrics.canRemove, visibleDocument != nil {
            Button("Remove lyrics", systemImage: "trash") { confirm(.remove, context: context) }
                .buttonStyle(.glass)
        }
        if model.lyrics.canImport, context.recording != nil,
           model.lyrics.error != nil || (model.lyrics.localResolution == nil
               && !model.lyrics.isLoading && !model.lyrics.isImporting) {
            Button("Reload saved lyrics", systemImage: "arrow.clockwise") {
                reload(context: context, producer: producer)
            }
                .buttonStyle(.glass)
                .disabled(!isLookupActive(context))
                .accessibilityIdentifier("player.lyrics.saved.reload")
        }
    }

    private func isCurrent(_ context: LyricsStageContext) -> Bool {
        isPresented && isVisible && context.id == model.lyrics.contextID
            && context.recording != nil && context.recording == model.lyrics.recording
            && context.recording == model.currentLyricsRecording
    }

    private func confirm(_ change: LyricsChangeConfirmation.Change, context: LyricsStageContext) {
        guard isCurrent(context), !model.lyrics.isLoading, actionTask == nil else { return }
        confirmation = LyricsChangeConfirmation(context: context, change: change)
        showsConfirmation = true
    }

    private func openImport(context: LyricsStageContext, replacing: Bool) {
        guard isCurrent(context), model.lyrics.canImport, !model.lyrics.isLoading,
              actionTask == nil else { return }
        confirmation = nil
        importSelection = LyricsImportSelection(context: context, replacingExisting: replacing)
    }

    private func remove(context: LyricsStageContext) {
        guard isCurrent(context), model.lyrics.canRemove, actionTask == nil else { return }
        confirmation = nil
        actionTask = Task {
            _ = await model.lyrics.removeLyrics(context: context.id)
            if !Task.isCancelled, isCurrent(context) { actionTask = nil }
        }
    }

    private func reload(context: LyricsStageContext, producer: UUID) {
        guard isLookupActive(context), producer == model.lyricsProducerID,
              model.lyrics.canImport, !model.lyrics.isLoading, !model.lyrics.isImporting,
              actionTask == nil else { return }
        let operation = UUID()
        actionOperation = operation
        actionTask = Task {
            defer {
                if actionOperation == operation { actionTask = nil; actionOperation = nil }
            }
            guard !Task.isCancelled, isLookupActive(context), producer == model.lyricsProducerID,
                  model.lyrics.canImport else { return }
            await model.lyrics.reload()
            guard !Task.isCancelled, isLookupActive(context), producer == model.lyricsProducerID else { return }
        }
    }

    private func cancelActions() {
        actionTask?.cancel(); actionTask = nil
        actionOperation = nil
        importSelection = nil; confirmation = nil; showsConfirmation = false
    }

    private func endPresentation() {
        if let context = interestedContext {
            _ = model.lyrics.setLookupInterest(false, requester: requesterID, context: context)
            interestedContext = nil
        }
        isVisible = false
        cancelActions()
        onCoverageChange(false)
    }
}

private struct LyricsStageContext: Equatable {
    let id: UUID
    let recording: LyricsRecording?
}

private struct LyricsLookupInterestKey: Equatable {
    let context: UUID
    let eligible: Bool
    let enabled: Bool
}

private struct LyricsLookupAction {
    let context: LyricsStageContext
    let descriptor: LyricsLookupDescriptor
    let revision: UUID
    let occurrence: UUID?
    let producer: UUID
}

private struct LyricsReadingIdentity: Hashable {
    let context: UUID
    let occurrence: UUID?
    let producer: UUID
    let revision: UUID
}

private struct LyricsImportSelection: Identifiable {
    let id = UUID()
    let context: LyricsStageContext
    let replacingExisting: Bool
}

private struct LyricsChangeConfirmation {
    enum Change { case replace, remove }
    let context: LyricsStageContext
    let change: Change
    var title: String { change == .replace ? "Replace saved lyrics?" : "Remove saved lyrics?" }
}

private struct PlayerLyricsHeader: View {
    let content: LyricsResolvedContent?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Lyrics").font(.title2.weight(.bold)).accessibilityAddTraits(.isHeader)
            if let content {
                switch content.provenance {
                case .supplied(let source):
                    Label(source == .userImport ? "Added from your file" : "Embedded in the music file",
                          systemImage: source == .userImport ? "document" : "music.note")
                        .font(.caption).foregroundStyle(.primary)
                case .provider:
                    Label("From LRCLIB · this session", systemImage: "text.quote")
                        .font(.caption).foregroundStyle(.primary)
                }
                Text(content.isTimed ? "Timed lyrics" : "Plain text")
                    .font(.caption).foregroundStyle(.primary)
            }
        }
    }
}

private struct PlayerLyricsReadingNote: View {
    let content: LyricsResolvedContent

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if case .provider = content.provenance {
                Text("Matched by recording metadata. Lyrics may belong to a different edition and are not saved on this device.")
            }
            Text(content.isTimed
                 ? "Lyric timestamps may not match this recording."
                 : "Plain lyrics have no timestamps.")
        }
        .font(.caption).foregroundStyle(.primary)
    }
}

private struct PlayerLyricsLookupStatus: View {
    let state: LyricsLookupState
    let isConfigured: Bool
    let hasAction: Bool
    let retry: () -> Void
    let cancel: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if state == .loading {
                ProgressView("Finding lyrics…")
            } else {
                Text(title).font(.headline)
                Text(message).font(.callout).foregroundStyle(.primary)
            }
            if state == .loading, hasAction {
                Button("Cancel search", systemImage: "xmark", action: cancel)
                    .buttonStyle(.glass).accessibilityIdentifier("player.lyrics.lookup.cancel")
            } else if offersRetry, isConfigured, hasAction {
                Button("Try again", systemImage: "arrow.clockwise", action: retry)
                    .buttonStyle(.glass).accessibilityIdentifier("player.lyrics.lookup.retry")
            }
        }
        .accessibilityIdentifier("player.lyrics.lookup.status")
    }

    private var offersRetry: Bool {
        switch state {
        case .cancelled, .noMatch, .instrumental, .ambiguous, .failed: true
        default: false
        }
    }

    private var title: LocalizedStringKey {
        switch state {
        case .idle, .disabled: "No lyrics added"
        case .waitingForLocal: "Checking saved lyrics"
        case .loading: "Finding lyrics"
        case .available: "Lyrics available"
        case .instrumental: "Marked as instrumental"
        case .noMatch: "No matching lyrics found"
        case .incompleteMetadata: "Recording details are incomplete"
        case .ambiguous: "More than one edition matches"
        case .notConfigured: "Online lyrics are unavailable"
        case .offline: "Online lyrics are off"
        case .cancelled: "Lyrics search cancelled"
        case .failed: "Lyrics could not be found"
        }
    }

    private var message: LocalizedStringKey {
        switch state {
        case .idle, .disabled:
            "Add a text or LRC file, or turn on Find Lyrics Automatically in Settings."
        case .waitingForLocal:
            "Saved and embedded lyrics are checked before an online search."
        case .loading:
            "LRCLIB is matching the recording’s title, artist, album and duration."
        case .available:
            "Lyrics are ready for this recording."
        case .instrumental:
            "LRCLIB marks the matching recording as instrumental. You can still add your own lyrics."
        case .noMatch:
            "LRCLIB has no matching lyrics for these recording details. You can add your own file."
        case .incompleteMetadata:
            "Online matching needs an actual title, artist and valid recording duration. Your own lyric files still work."
        case .ambiguous:
            "No edition was chosen automatically. Add a lyric file for the recording you have."
        case .notConfigured:
            "Automatic online lookup is not available in this version. You can still add a text or LRC file."
        case .offline:
            "You can read saved lyrics or add a file without an online search."
        case .cancelled:
            "The search stays cancelled until you choose Try again or the recording details change."
        case .failed(let failure):
            switch failure {
            case .rateLimited, .serverBusy, .deferred, .tooManyRequests, .busy:
                "LRCLIB is delaying requests. Try again later, or add a lyric file."
            case .timeout:
                "The search took too long. Try again when a connection is available."
            case .unavailable:
                "LRCLIB could not be reached. Saved lyrics remain available."
            case .invalidResponse:
                "The response could not be safely used for this recording. You can add your own file."
            }
        }
    }
}

private struct PlayerLyricsAbsence: View {
    let hasRecording: Bool
    let hasStorage: Bool
    let hasError: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(hasError ? "Saved lyrics could not be loaded" : "No lyrics added")
                .font(.headline)
            Text(!hasRecording
                 ? "Lyrics need the selected recording’s source identity."
                 : !hasStorage
                 ? "Lyrics storage is unavailable. Existing files have been preserved."
                 : hasError
                 ? "Retry loading, or deliberately replace the saved lyrics with a new file."
                 : "Add a plain text or LRC file for this recording. Lyrics are saved on this device.")
                .font(.callout).foregroundStyle(.primary)
        }
    }
}

@MainActor
private struct PlayerLyricsReading: View {
    let model: AppModel
    let isPresented: Bool
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @ScaledMetric(relativeTo: .body) private var readingHeight = 300
    @State private var followsPlayback = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let content = model.lyrics.resolvedContent,
               model.isLyricsProducerCurrent,
               content.recording == model.lyrics.recording,
               content.recording == model.currentLyricsRecording {
                let active = content.isTimed && isPresented && scenePhase == .active
                    ? content.activeCues(at: model.elapsed) : []
                let activeIDs = Set(active.map(\.id))
                let context = model.lyrics.contextID
                let entry = model.playback.currentEntryID
                let revision = model.lyrics.displayRevision
                let producer = model.lyricsProducerID
                ScrollViewReader { proxy in
                    VStack(alignment: .leading, spacing: 12) {
                        if content.isTimed {
                            Toggle("Follow playback", systemImage: "scope", isOn: $followsPlayback)
                                .toggleStyle(.button).buttonStyle(.glass)
                            if voiceOver {
                                Text("Automatic scrolling pauses while VoiceOver is active.")
                                    .font(.caption).foregroundStyle(.primary)
                            }
                        }
                        ScrollView {
                            LazyVStack(alignment: .leading, spacing: 8) {
                                ForEach(content.lines) { line in
                                    PlayerLyricsLine(line: line, isCurrent: activeIDs.contains(line.id),
                                                    seekable: canSeek(line)) {
                                        guard isPresented, scenePhase == .active,
                                              context == model.lyrics.contextID,
                                              entry == model.playback.currentEntryID,
                                              revision == model.lyrics.displayRevision,
                                              producer == model.lyricsProducerID,
                                              model.isLyricsProducerCurrent,
                                              content == model.lyrics.resolvedContent,
                                              content.recording == model.currentLyricsRecording,
                                              canSeek(line), let time = line.startTime else { return }
                                        model.seek(to: time)
                                    }
                                    .id(line.id)
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 4).padding(.vertical, 8)
                        }
                        .frame(height: min(readingHeight, 520))
                        .onScrollPhaseChange { _, phase in
                            if phase == .tracking || phase == .interacting { followsPlayback = false }
                        }
                        .onChange(of: active.first?.id) { _, cue in follow(cue, proxy: proxy) }
                        .onChange(of: followsPlayback) { _, enabled in
                            if enabled { follow(active.first?.id, proxy: proxy) }
                        }
                    }
                }
            }
        }
    }

    private func canSeek(_ line: LyricsLine) -> Bool {
        guard isPresented, scenePhase == .active,
              model.isLyricsProducerCurrent,
              let time = line.startTime, time.isFinite, time >= 0,
              model.duration.isFinite, model.duration > 0,
              model.currentTrack.map(model.canPlay) == true else { return false }
        return time <= model.duration
    }

    private func follow(_ cue: Int?, proxy: ScrollViewProxy) {
        guard followsPlayback, !voiceOver, isPresented, scenePhase == .active,
              let cue else { return }
        if reduceMotion { proxy.scrollTo(cue, anchor: .center) }
        else { withAnimation(.smooth) { proxy.scrollTo(cue, anchor: .center) } }
    }
}

private struct PlayerLyricsLine: View {
    let line: LyricsLine
    let isCurrent: Bool
    let seekable: Bool
    let seek: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if seekable {
                Button(action: seek) { content }
                    .buttonStyle(.plain)
                    .accessibilityLabel(line.text.isEmpty ? "No text supplied" : line.text)
                    .accessibilityValue(isCurrent ? "Current lyric" : "")
                    .accessibilityHint("Seek to \(Duration.seconds(line.startTime ?? 0).formatted(.time(pattern: .minuteSecond))), using the supplied timestamp")
            } else {
                content.textSelection(.enabled)
                    .accessibilityValue(isCurrent ? "Current lyric" : "")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(line.text.isEmpty ? (line.startTime == nil ? " " : "No text supplied") : line.text)
                .font(.title3.weight(isCurrent ? .bold : .regular))
                .foregroundStyle(.primary).lineSpacing(5)
                .fixedSize(horizontal: false, vertical: true)
            if let time = line.startTime {
                Text(Duration.seconds(time).formatted(.time(pattern: .minuteSecond)))
                    .font(.caption.monospacedDigit()).foregroundStyle(.primary)
            }
        }
        .frame(maxWidth: .infinity, minHeight: line.startTime == nil ? 0 : 44, alignment: .leading)
        .padding(.horizontal, 12).padding(.vertical, 10)
        .background(.primary.opacity(isCurrent ? 0.08 : 0), in: .rect(cornerRadius: 14))
    }
}

@MainActor
private struct PlayerLyricsImportSheet: View {
    let model: AppModel
    let selection: LyricsImportSelection
    let isCurrent: () -> Bool
    @Environment(\.dismiss) private var dismiss
    @State private var format = LyricsFormat.plain
    @State private var pickerSelection: LyricsFileSelection?
    @State private var importTask: Task<Void, Never>?
    @State private var failure: String?

    var body: some View {
        NavigationStack {
            Form {
                Section("File format") {
                    Picker("Format", selection: $format) {
                        Text("Plain text (.txt)").tag(LyricsFormat.plain)
                        Text("Timed lyrics (.lrc)").tag(LyricsFormat.lrc)
                    }
                    Text(format == .plain
                         ? "Plain text is shown without timing."
                         : "LRC follows only the timestamps supplied in your file.")
                        .foregroundStyle(.primary)
                }
                Section {
                    if importTask != nil {
                        ProgressView("Importing lyrics…")
                    } else {
                        Button("Choose file", systemImage: "folder") {
                            guard isCurrent(), model.lyrics.canImport else { return }
                            failure = nil
                            pickerSelection = LyricsFileSelection(format: format)
                        }
                    }
                    if let failure { Text(failure).foregroundStyle(.primary) }
                } footer: {
                    Text("Use UTF-8 or UTF-16 with a byte-order mark, up to 1 MB. Your original file is kept intact.")
                        .foregroundStyle(.primary)
                }
            }
            .navigationTitle(selection.replacingExisting ? "Replace lyrics" : "Add lyrics")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { importTask?.cancel(); dismiss() }
                }
            }
            .interactiveDismissDisabled(importTask != nil)
            .background {
                if let fileSelection = pickerSelection {
                    PlayerLyricsFilePicker(selection: fileSelection) { result in
                        guard pickerSelection?.id == fileSelection.id, isCurrent() else { return }
                        pickerSelection = nil
                        switch result {
                        case .success(let urls):
                            if let url = urls.first { importFile(url, format: fileSelection.format) }
                        case .failure:
                            failure = "The file could not be selected. Try choosing it again."
                        }
                    } onCancellation: {
                        if pickerSelection?.id == fileSelection.id { pickerSelection = nil }
                    }
                    .id(fileSelection.id)
                }
            }
        }
        .onDisappear { importTask?.cancel(); importTask = nil }
        .onChange(of: model.lyrics.contextID) { _, _ in importTask?.cancel(); dismiss() }
    }

    private func importFile(_ url: URL, format: LyricsFormat) {
        guard isCurrent(), model.lyrics.canImport, importTask == nil else { return }
        importTask = Task {
            let imported = await model.lyrics.importFile(url, format: format,
                                                        replacingExisting: selection.replacingExisting,
                                                        context: selection.context.id)
            guard !Task.isCancelled, isCurrent() else { return }
            importTask = nil
            if imported { dismiss() }
            else { failure = model.lyrics.error ?? "The lyrics could not be imported. Try again." }
        }
    }
}

private struct LyricsFileSelection: Identifiable {
    let id = UUID()
    let format: LyricsFormat
}

private struct PlayerLyricsFilePicker: View {
    let selection: LyricsFileSelection
    let onCompletion: (Result<[URL], any Error>) -> Void
    let onCancellation: () -> Void
    @State private var isPresented = false

    var body: some View {
        Color.clear.frame(width: 0, height: 0)
            .fileImporter(isPresented: $isPresented, allowedContentTypes: contentTypes,
                          allowsMultipleSelection: false,
                          onCompletion: onCompletion, onCancellation: onCancellation)
            .onAppear { isPresented = true }
    }

    private var contentTypes: [UTType] {
        if selection.format == .plain { return [.plainText] }
        return [Self.lrcType, .plainText]
    }

    private static var lrcType: UTType {
        UTType(importedAs: "dev.revamped.lyrics.lrc", conformingTo: .plainText)
    }
}
