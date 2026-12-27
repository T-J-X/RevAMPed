import DesignSystem
import LibraryStore
import RevAMPedDomain
import SwiftUI
import UniformTypeIdentifiers

/// Native supplied/provider reading using the app's one shared, context-fenced LyricsSession.
@MainActor
struct MacPlayerLyricsStage: View {
    let model: MacAppModel
    let isPresented: Bool
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOverEnabled
    @State private var requesterID = UUID()
    @State private var interestedContext: UUID?
    @State private var isMounted = false
    @State private var presentationIsActive = false
    @State private var contentIsVisible = false
    @State private var windowIsActive = false
    @State private var selectedFormat = LyricsFormat.plain
    @State private var followsPlayback = false
    @State private var isChoosingFile = false
    @State private var chooserRequest: MacLyricsChooserRequest?
    @State private var replacementRequest: MacLyricsFileRequest?
    @State private var removalContext: UUID?
    @State private var failedImport: MacLyricsFileRequest?
    @State private var operationIssue: String?
    @State private var work: Task<Void, Never>?
    @State private var workID: UUID?
    @State private var isRemoving = false

    private var lyrics: LyricsSession { model.lyrics }

    private var availableDocument: LyricsDocument? {
        guard let document = lyrics.document, document.recording == lyrics.recording else { return nil }
        return document
    }

    private var availableResolvedContent: LyricsResolvedContent? {
        guard let content = lyrics.resolvedContent, content.recording == lyrics.recording else { return nil }
        return content
    }

    private var readingPresentationActive: Bool {
        isMounted && presentationIsActive && isPresented && contentIsVisible && windowIsActive
            && scenePhase == .active && !isChoosingFile && chooserRequest == nil
            && replacementRequest == nil && removalContext == nil
    }

    private var importUnavailableReason: LocalizedStringKey? {
        if !lyrics.isStorageAvailable { return "Lyrics storage is unavailable. Reopen RevAMPed to try again; existing lyrics files are preserved." }
        if lyrics.recording == nil { return "Choose a song with an available recording before adding lyrics." }
        if lyrics.isLoading { return "Loading saved lyrics…" }
        if !lyrics.canImport || workID != nil { return "A lyrics change is in progress. Your music keeps playing." }
        return nil
    }

    var body: some View {
        let context = lyrics.contextID
        let request = chooserRequest
        VStack(alignment: .leading, spacing: 16) {
            importControls(context: context)
            VStack(alignment: .leading, spacing: 16) {
                if let reason = importUnavailableReason {
                    Text(reason)
                        .font(.callout.weight(.medium))
                        .foregroundStyle(.primary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if lyrics.isImporting || isRemoving {
                    ProgressView(isRemoving ? "Removing supplied lyrics…" : "Importing lyrics…")
                        .controlSize(.small)
                        .accessibilityIdentifier("now-playing-lyrics-mutation-progress")
                }
                if let issue = operationIssue ?? lyrics.error {
                    failureControls(issue: issue, context: context)
                }
                if let issue = model.lyricsLocalResolutionError {
                    Label(issue, systemImage: "doc.badge.ellipsis")
                        .font(.callout.weight(.medium))
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let content = availableResolvedContent {
                    documentContent(content)
                } else if lyrics.error == nil && operationIssue == nil {
                    emptyContent(context: context)
                }
            }
            .padding(availableResolvedContent == nil ? 16 : 20)
            .frame(maxWidth: availableResolvedContent == nil ? 480 : .infinity, alignment: .leading)
            .fontDesign(.default)
            .foregroundStyle(.primary)
            .background {
                RoundedRectangle(cornerRadius: 20).fill(.background)
            }
            .onScrollVisibilityChange(threshold: 0.1) { visible in
                guard lyrics.contextID == context else { return }
                contentIsVisible = visible
            }
            .id(context)
        }
        .background { MacVisualizerWindowActivity(isActive: $windowIsActive, onClose: stopAfterClose) }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("now-playing-lyrics-stage")
        .fileImporter(isPresented: Binding(get: {
            isChoosingFile && isPresented && chooserRequest?.context == lyrics.contextID
        }, set: { isChoosingFile = $0 }),
                      allowedContentTypes: [.plainText, Self.lrcType], allowsMultipleSelection: false,
                      onCompletion: { result in completeChooser(result, request: request) },
                      onCancellation: { cancelChooser(request: request) })
        .confirmationDialog("Replace saved lyrics for this song?", isPresented: Binding(
            get: { replacementRequest?.context == lyrics.contextID }, set: { if !$0 { replacementRequest = nil } }
        ), titleVisibility: .visible) {
            if let request = replacementRequest {
                Button("Replace Supplied Lyrics", role: .destructive) {
                    replacementRequest = nil
                    startImport(request)
                }
            }
        } message: {
            Text("Any saved lyrics for this recording will be replaced after the new file is validated. Invalid text leaves the saved file intact. Your music is unchanged.")
        }
        .confirmationDialog("Remove supplied lyrics for this song?", isPresented: Binding(
            get: { removalContext == lyrics.contextID }, set: { if !$0 { removalContext = nil } }
        ), titleVisibility: .visible) {
            if let context = removalContext {
                Button("Remove Supplied Lyrics", role: .destructive) {
                    removalContext = nil
                    removeLyrics(context: context)
                }
            }
        } message: {
            Text("Only this recording’s saved lyrics are removed. The song, artwork and playlists are unchanged.")
        }
        .onChange(of: lyrics.document?.format, initial: true) { _, format in
            if let format, chooserRequest == nil, failedImport == nil { selectedFormat = format }
        }
        .onAppear { isMounted = true; presentationIsActive = isPresented; updateLookupInterest() }
        .onChange(of: readingPresentationActive, initial: true) { _, _ in updateLookupInterest() }
        .onChange(of: lyrics.contextID) { _, _ in
            releaseLookupInterest(); resetTransientState(); contentIsVisible = false
            updateLookupInterest()
        }
        .onChange(of: isPresented) { _, presented in
            presentationIsActive = presented
            if !presented { resetTransientState(); contentIsVisible = false }
            updateLookupInterest()
        }
        .onDisappear { stopAfterClose() }
    }

    private static var lrcType: UTType {
        UTType(importedAs: "dev.revamped.lyrics.lrc", conformingTo: .plainText)
    }

    private func importControls(context: UUID) -> some View {
        GlassEffectContainer(spacing: 12) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) { importActions(context: context) }
                VStack(alignment: .leading, spacing: 12) { importActions(context: context) }
            }
        }
        .focusSection()
    }

    @ViewBuilder private func importActions(context: UUID) -> some View {
        Picker("File format", selection: $selectedFormat) {
            Text("Plain Text (.txt)").tag(LyricsFormat.plain)
            Text("Timed LRC (.lrc)").tag(LyricsFormat.lrc)
        }
        .pickerStyle(.menu)
        .frame(maxWidth: 230)
        .disabled(!isPresented || workID != nil || isChoosingFile)
        .help("Choose the supplied file’s format. Plain text has no timing; LRC uses only its supplied timestamps.")
        .accessibilityIdentifier("now-playing-lyrics-import-format")
        Button(availableDocument == nil ? "Add Lyrics…" : "Replace Lyrics…", systemImage: "doc.badge.plus") {
            beginChooser(replacing: availableDocument != nil, context: context)
        }
        .buttonStyle(.glass)
        .disabled(!isPresented || importUnavailableReason != nil || isChoosingFile)
        .accessibilityIdentifier("now-playing-add-lyrics")
        Menu("Lyrics Actions", systemImage: "ellipsis") {
            Button("Reload Saved Lyrics", systemImage: "arrow.clockwise") { reload(context: context) }
                .disabled(!lyrics.isStorageAvailable || lyrics.recording == nil || lyrics.isLoading || !lyrics.canImport || workID != nil)
            Button("Replace Saved Lyrics…", systemImage: "doc.badge.arrow.up") {
                beginChooser(replacing: true, context: context)
            }
            .disabled(importUnavailableReason != nil || isChoosingFile)
            if availableDocument != nil {
                Divider()
                Button("Remove Supplied Lyrics…", systemImage: "trash", role: .destructive) { removalContext = context }
                    .disabled(!lyrics.canRemove || workID != nil)
            }
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .disabled(!isPresented)
        .accessibilityIdentifier("now-playing-lyrics-actions")
    }

    private func failureControls(issue: String, context: UUID) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: "exclamationmark.triangle")
                    .font(.system(size: 24, weight: .medium))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 6) {
                    Text("Lyrics need attention").font(.headline)
                    Text(issue).font(.callout).fixedSize(horizontal: false, vertical: true)
                }
            }
            .accessibilityIdentifier("now-playing-lyrics-error")
            GlassEffectContainer(spacing: 12) {
                HStack(spacing: 12) {
                    if let draft = failedImport, draft.context == context {
                        Button("Retry Import", systemImage: "arrow.clockwise") {
                            startImport(MacLyricsFileRequest(context: draft.context, recording: draft.recording,
                                url: draft.url, format: selectedFormat, replacing: draft.replacing))
                        }
                        .buttonStyle(.glass)
                        .disabled(!isPresented || importUnavailableReason != nil)
                    } else if lyrics.isStorageAvailable, lyrics.recording != nil {
                        Button("Retry Loading", systemImage: "arrow.clockwise") { reload(context: context) }
                            .buttonStyle(.glass)
                            .disabled(!isPresented || lyrics.isLoading || !lyrics.canImport || workID != nil)
                    }
                }
            }
        }
    }

    @ViewBuilder private func documentContent(_ content: LyricsResolvedContent) -> some View {
        let context = lyrics.contextID, revision = lyrics.displayRevision
        let occurrence = model.transport.currentEntryID
        let action = model.lyricsActionStamp
        let canSeek = model.transport.canSeek
        let duration = model.transport.duration
        let timing: LocalizedStringKey = content.isTimed ? "Timed lyrics · LRC" : "Plain text · no timing"
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                switch content.provenance {
                case .supplied(let source):
                    let attribution: LocalizedStringKey = source == .userImport ? "Added by you · On this Mac" : "From the audio file · On this Mac"
                    Text(attribution)
                        .font(.callout.weight(.medium))
                case .provider(let provenance):
                    Text("LRCLIB · Metadata match")
                        .font(.callout.weight(.medium))
                    Text("Fetched \(provenance.fetchedAt.formatted(date: .abbreviated, time: .shortened)) · Kept for this session")
                        .font(.caption)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Text(timing)
                    .font(.caption)
            }
            .accessibilityIdentifier("now-playing-lyrics-provenance")
            Spacer(minLength: 0)
            if content.isTimed {
                Toggle("Follow Playback", isOn: $followsPlayback)
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .fixedSize()
                    .disabled(!readingPresentationActive || voiceOverEnabled)
                    .help("Manual scrolling pauses following. VoiceOver keeps the reading position under your control.")
                    .accessibilityIdentifier("now-playing-lyrics-follow")
            }
        }
        if content.isTimed {
            MacTimedLyricsReadingView(document: content, transport: model.transport,
                isPresented: readingPresentationActive, followsPlayback: $followsPlayback, isDemo: model.isDemo,
                seek: { position in
                    guard readingPresentationActive, canSeek,
                          model.isCurrentLyricsAction(action, context: context), lyrics.contextID == context,
                          lyrics.displayRevision == revision, lyrics.recording == content.recording,
                          let occurrence, model.transport.currentEntryID == occurrence,
                          model.currentLyricsRecording == content.recording,
                          model.transport.currentTrack?.id == content.recording.mediaID,
                          position.isFinite, position >= 0, duration.isFinite, duration > 0, position <= duration,
                          model.transport.duration.isFinite, position <= model.transport.duration,
                          model.transport.canSeek, !model.isDemo else { return }
                    model.seek(to: position)
                })
                .id(MacLyricsReadingIdentity(context: context, revision: revision, occurrence: occurrence, operation: action.operation))
            Text("Select an available timed line to jump to that point in the song.")
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)
        } else {
            MacPlainLyricsReadingView(lines: content.lines)
                .id(MacLyricsReadingIdentity(context: context, revision: revision, occurrence: occurrence, operation: action.operation))
        }
    }

    private func emptyContent(context: UUID) -> some View {
        let status = emptyStatus
        return VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: status.symbol)
                    .font(.system(size: 24, weight: .medium))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 6) {
                    Text(status.title).font(.headline)
                    Text(status.detail).font(.callout).fixedSize(horizontal: false, vertical: true)
                    if status.progress { ProgressView().controlSize(.small).accessibilityLabel(status.title) }
                }
            }
            GlassEffectContainer(spacing: 12) {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 12) { lookupActions(context: context) }
                    VStack(alignment: .leading, spacing: 12) { lookupActions(context: context) }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("now-playing-lyrics-empty")
    }

    private var emptyStatus: MacLyricsStatus {
        if !lyrics.isStorageAvailable {
            return .init(symbol: "externaldrive.badge.exclamationmark", title: "Lyrics storage unavailable",
                         detail: "Your saved lyrics files are kept. Reopen RevAMPed to try again.")
        }
        if lyrics.recording == nil {
            return .init(symbol: "music.note", title: model.transport.currentTrack == nil ? "Choose a song" : "Recording unavailable",
                         detail: "Choose an available song in your library, then add a TXT or LRC file.")
        }
        if lyrics.isLoading {
            return .init(symbol: "doc.text.magnifyingglass", title: "Loading saved lyrics",
                         detail: "Checking this recording’s saved lyrics before looking online.", progress: true)
        }
        if lyrics.isImporting || !lyrics.canImport {
            return .init(symbol: "doc.badge.clock", title: "Updating saved lyrics",
                         detail: "Your saved lyrics change is finishing. Your music keeps playing.", progress: true)
        }
        if model.isResolvingLocalLyrics {
            return .init(symbol: "doc.text.magnifyingglass", title: "Checking the audio file",
                         detail: "Looking for this recording’s embedded lyrics before searching online.", progress: true)
        }
        if lyrics.localResolution == nil {
            return .init(symbol: "doc.badge.arrow.up", title: "Refresh saved lyrics",
                         detail: "The saved lyrics check did not finish. Reload saved lyrics, or add a TXT or LRC file.")
        }
        switch lyrics.lookupState {
        case .waitingForLocal:
            return .init(symbol: "doc.text.magnifyingglass", title: "Saved lyrics need a refresh",
                         detail: "Reload saved lyrics before searching online, or add your own file.")
        case .loading:
            return .init(symbol: "quote.bubble", title: "Finding lyrics",
                         detail: "Matching this song’s title, artist, album and duration with LRCLIB.", progress: true)
        case .notConfigured:
            return .init(symbol: "quote.bubble", title: "Automatic lyrics unavailable",
                         detail: "Automatic lyrics are unavailable right now. You can add a TXT or LRC lyrics file.")
        case .disabled, .idle:
            return .init(symbol: "quote.bubble", title: "Lyrics for this song",
                         detail: "Add a TXT or LRC file, or enable Find Lyrics Automatically in Settings.")
        case .offline:
            return .init(symbol: "wifi.slash", title: "Online lyrics paused",
                         detail: "Network use is disabled. Saved and embedded lyrics remain available.")
        case .incompleteMetadata:
            return .init(symbol: "info.circle", title: "More song metadata needed",
                         detail: "Online matching needs a genuine title, artist and duration. A filename is not used as song metadata.")
        case .instrumental:
            return .init(symbol: "music.note", title: "Listed as instrumental",
                         detail: "LRCLIB lists this metadata match as instrumental. You can still add your own lyrics file.")
        case .noMatch:
            return .init(symbol: "quote.bubble", title: "No matching lyrics",
                         detail: "LRCLIB did not find lyrics for this metadata. Add a file or try again.")
        case .ambiguous:
            return .init(symbol: "questionmark.circle", title: "No reliable metadata match",
                         detail: "The returned song details did not match closely enough. Add your own lyrics file or try again.")
        case .cancelled:
            return .init(symbol: "pause.circle", title: "Lyrics lookup cancelled",
                         detail: "Online lookup stays cancelled for this song until you choose Retry.")
        case .failed(let failure):
            return .init(symbol: "exclamationmark.triangle", title: "Online lyrics unavailable", detail: failureDetail(failure))
        case .available:
            return .init(symbol: "quote.bubble", title: "Lyrics unavailable", detail: "Add a TXT or LRC file for this recording.")
        }
    }

    private func failureDetail(_ failure: LyricsLookupFailure) -> LocalizedStringKey {
        switch failure {
        case .timeout: "LRCLIB did not respond in time. Your saved files are unchanged. Try again when ready."
        case .invalidResponse: "The provider response could not be used. Your saved files are unchanged."
        case .unavailable: "The network or lyrics service is unavailable. Add a file or try again when ready."
        case .busy, .tooManyRequests: "Other lyrics requests are still finishing. Try again when ready."
        case .rateLimited(let until), .serverBusy(let until), .deferred(let until):
            "The lyrics service is busy. Try again after \(until.formatted(date: .omitted, time: .shortened)), or add a lyrics file."
        }
    }

    @ViewBuilder private func lookupActions(context: UUID) -> some View {
        let descriptor = lyrics.lookupDescriptor, revision = lyrics.displayRevision
        let action = model.lyricsActionStamp
        if lyrics.localResolution == nil, !lyrics.isLoading, !lyrics.isImporting,
           lyrics.canImport, !model.isResolvingLocalLyrics {
            Button("Reload Saved Lyrics", systemImage: "arrow.clockwise") {
                guard readingPresentationActive, model.isCurrentLyricsAction(action, context: context) else { return }
                reload(context: context)
            }
            .buttonStyle(.glass)
            .disabled(!readingPresentationActive || workID != nil)
            .accessibilityIdentifier("now-playing-lyrics-reload-unresolved")
        }
        if lyrics.lookupState == .loading, let descriptor {
            Button("Cancel Lookup", systemImage: "xmark") {
                guard readingPresentationActive, model.isCurrentLyricsAction(action, context: context),
                      lyrics.contextID == context, lyrics.lookupDescriptor == descriptor,
                      lyrics.displayRevision == revision else { return }
                if !lyrics.cancelLookup(context: context, descriptor: descriptor, displayRevision: revision) {
                    operationIssue = "The lyrics context changed. Use the current song’s action."
                }
            }
            .buttonStyle(.glass)
            .accessibilityIdentifier("now-playing-lyrics-cancel-lookup")
        } else if canRetryLookup, let descriptor {
            Button("Retry Lookup", systemImage: "arrow.clockwise") {
                guard readingPresentationActive, model.isCurrentLyricsAction(action, context: context),
                      lyrics.contextID == context, lyrics.lookupDescriptor == descriptor,
                      lyrics.displayRevision == revision else { return }
                if !lyrics.retryLookup(context: context, descriptor: descriptor, displayRevision: revision) {
                    operationIssue = "Lyrics are not ready to retry. Your saved files are unchanged."
                }
            }
            .buttonStyle(.glass)
            .accessibilityIdentifier("now-playing-lyrics-retry-lookup")
        }
        if !model.findsLyricsAutomatically || !model.isAutomaticLyricsConfigured {
            SettingsLink { Label("Lyrics Settings", systemImage: "gearshape") }
                .buttonStyle(.glass)
                .accessibilityIdentifier("now-playing-lyrics-settings")
        }
    }

    private var canRetryLookup: Bool {
        guard model.findsLyricsAutomatically, model.isAutomaticLyricsConfigured,
              lyrics.document == nil, lyrics.error == nil, !lyrics.isLoading, !lyrics.isImporting else { return false }
        switch lyrics.lookupState {
        case .failed, .noMatch, .ambiguous, .instrumental, .cancelled: return true
        default: return false
        }
    }

    private func updateLookupInterest() {
        let context = lyrics.contextID
        if let old = interestedContext, old != context {
            _ = lyrics.setLookupInterest(false, requester: requesterID, context: old)
            interestedContext = nil
        }
        let interested = readingPresentationActive
        _ = lyrics.setLookupInterest(interested, requester: requesterID, context: context)
        interestedContext = interested ? context : nil
    }

    private func releaseLookupInterest() {
        if let context = interestedContext {
            _ = lyrics.setLookupInterest(false, requester: requesterID, context: context)
        }
        interestedContext = nil
    }

    private func stopAfterClose() {
        isMounted = false; presentationIsActive = false; contentIsVisible = false
        releaseLookupInterest(); resetTransientState()
    }

    private func beginChooser(replacing: Bool, context: UUID) {
        guard isPresented, context == lyrics.contextID, importUnavailableReason == nil,
              let recording = lyrics.recording else { return }
        chooserRequest = MacLyricsChooserRequest(context: context, recording: recording,
                                                 format: selectedFormat, replacing: replacing)
        operationIssue = nil
        isChoosingFile = true
    }

    private func cancelChooser(request: MacLyricsChooserRequest?) {
        guard let request, chooserRequest?.id == request.id else { return }
        chooserRequest = nil
        isChoosingFile = false
    }

    private func completeChooser(_ result: Result<[URL], any Error>, request: MacLyricsChooserRequest?) {
        guard let request, chooserRequest?.id == request.id else { return }
        chooserRequest = nil
        isChoosingFile = false
        guard isPresented, request.context == lyrics.contextID, request.recording == lyrics.recording else { return }
        switch result {
        case .success(let urls):
            guard urls.count == 1, let url = urls.first else {
                operationIssue = "Choose one lyrics file and try again."
                return
            }
            let file = MacLyricsFileRequest(context: request.context, recording: request.recording,
                                           url: url, format: request.format, replacing: request.replacing)
            if file.replacing { replacementRequest = file } else { startImport(file) }
        case .failure(let error):
            if (error as? CocoaError)?.code != .userCancelled {
                operationIssue = "The lyrics file could not be opened. Choose another file and try again."
            }
        }
    }

    private func startImport(_ request: MacLyricsFileRequest) {
        guard isPresented, request.context == lyrics.contextID, request.recording == lyrics.recording,
              lyrics.canImport, !lyrics.isLoading, workID == nil else { return }
        let operation = UUID()
        workID = operation
        operationIssue = nil
        failedImport = nil
        work = Task { @MainActor in
            guard !Task.isCancelled, workID == operation, request.context == lyrics.contextID,
                  request.recording == lyrics.recording else { return }
            let imported = await lyrics.importFile(request.url, format: request.format,
                                                   replacingExisting: request.replacing, context: request.context)
            guard !Task.isCancelled, workID == operation, isPresented,
                  request.context == lyrics.contextID, request.recording == lyrics.recording else { return }
            work = nil
            workID = nil
            if !imported {
                failedImport = request
                operationIssue = lyrics.error == nil ? "These lyrics could not be saved. Your chosen file is kept here for retry." : nil
            }
        }
    }

    private func reload(context: UUID) {
        guard isPresented, context == lyrics.contextID, lyrics.isStorageAvailable,
              lyrics.recording != nil, lyrics.canImport, !lyrics.isLoading, workID == nil else { return }
        let operation = UUID()
        workID = operation
        operationIssue = nil
        work = Task { @MainActor in
            guard !Task.isCancelled, workID == operation, context == lyrics.contextID else { return }
            await lyrics.reload()
            guard !Task.isCancelled, workID == operation, context == lyrics.contextID else { return }
            work = nil
            workID = nil
        }
    }

    private func removeLyrics(context: UUID) {
        guard isPresented, context == lyrics.contextID, lyrics.canRemove, workID == nil else { return }
        let operation = UUID()
        workID = operation
        isRemoving = true
        operationIssue = nil
        work = Task { @MainActor in
            guard !Task.isCancelled, workID == operation, context == lyrics.contextID else { return }
            let removed = await lyrics.removeLyrics(context: context)
            guard !Task.isCancelled, workID == operation, isPresented, context == lyrics.contextID else { return }
            work = nil
            workID = nil
            isRemoving = false
            if removed {
                failedImport = nil
            } else if lyrics.error == nil {
                operationIssue = "The supplied lyrics could not be removed. Try again."
            }
        }
    }

    private func resetTransientState() {
        work?.cancel()
        work = nil
        workID = nil
        isRemoving = false
        isChoosingFile = false
        chooserRequest = nil
        replacementRequest = nil
        removalContext = nil
        failedImport = nil
        operationIssue = nil
        selectedFormat = .plain
        followsPlayback = false
    }
}

private struct MacLyricsChooserRequest: Identifiable {
    let id = UUID()
    let context: UUID
    let recording: LyricsRecording
    let format: LyricsFormat
    let replacing: Bool
}

private struct MacLyricsFileRequest {
    let context: UUID
    let recording: LyricsRecording
    let url: URL
    let format: LyricsFormat
    let replacing: Bool
}

private struct MacPlainLyricsReadingView: View {
    let lines: [LyricsLine]

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 12) {
                ForEach(lines) { line in
                    Text(line.text.isEmpty ? " " : line.text)
                        .font(.title2)
                        .lineSpacing(5)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, minHeight: 24, alignment: .leading)
                }
            }
            .frame(maxWidth: 600, alignment: .leading)
            .padding(.vertical, 12)
            .padding(.horizontal, 4)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(minHeight: 260, idealHeight: 360, maxHeight: 480)
        .accessibilityIdentifier("now-playing-lyrics-plain-text")
    }
}

/// Reading rows update on cue changes, while the tiny observer alone reads the playback clock.
private struct MacTimedLyricsReadingView: View {
    let document: LyricsResolvedContent
    let transport: MacTransportModel
    let isPresented: Bool
    @Binding var followsPlayback: Bool
    let isDemo: Bool
    let seek: (Double) -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOverEnabled
    @State private var activeIDs: [Int] = []
    @AccessibilityFocusState private var accessibilityLine: Int?
    @FocusState private var keyboardLine: Int?
    @State private var jump: Jump?

    private struct Jump {
        let id = UUID()
        let line: Int
        let occurrence: UUID
    }

    var body: some View {
        let active = Set(activeIDs)
        ScrollViewReader { proxy in
            VStack(alignment: .leading, spacing: 8) {
                Button("Go to Current Line", systemImage: "scope") {
                    guard isPresented, let id = activeIDs.first, let occurrence = transport.currentEntryID else { return }
                    // Explicit navigation never starts playback or enables auto-follow.
                    jump = .init(line: id, occurrence: occurrence)
                    proxy.scrollTo(id, anchor: .center)
                }
                .keyboardShortcut("j", modifiers: [.command, .option])
                .buttonStyle(.glass)
                .disabled(!isPresented || activeIDs.isEmpty || transport.currentEntryID == nil)
                .help("Show the current lyric without changing playback (⌥⌘J)")
                .accessibilityIdentifier("now-playing-lyrics-jump")
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 12) {
                        ForEach(document.lines) { line in
                            MacTimedLyricsLine(line: line, isActive: active.contains(line.id),
                                canSeek: isPresented && !isDemo && transport.canSeek,
                                duration: transport.duration, seek: seek)
                            .accessibilityFocused($accessibilityLine, equals: line.id)
                            .focused($keyboardLine, equals: line.id)
                        }
                    }
                    .frame(maxWidth: 600, alignment: .leading)
                    .padding(.vertical, 12)
                    .padding(.horizontal, 4)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .background {
                    MacLyricsPlayheadObserver(document: document, transport: transport,
                                             isPresented: isPresented, activeCuesChanged: { activeIDs = $0 })
                }
                .onScrollPhaseChange { _, phase in
                    if phase == .interacting || phase == .tracking { followsPlayback = false }
                }
                .onChange(of: voiceOverEnabled, initial: true) { _, enabled in
                    if enabled { followsPlayback = false }
                }
                .onChange(of: activeIDs) { _, _ in follow(using: proxy) }
                .onChange(of: followsPlayback) { _, follows in
                    if follows { follow(using: proxy) }
                }
            }
            .task(id: jump?.id) {
                guard let request = jump else { return }
                // Allow the lazy stack to materialize the requested cue before moving focus.
                await Task.yield()
                guard !Task.isCancelled, isPresented, request.id == jump?.id,
                      request.occurrence == transport.currentEntryID else { return }
                if voiceOverEnabled { accessibilityLine = request.line }
                else if transport.canSeek && !isDemo { keyboardLine = request.line }
                jump = nil
            }
            .onChange(of: isPresented) { if !isPresented { jump = nil } }
            .onChange(of: transport.currentEntryID) { jump = nil }
            .focusSection()
        }
        .frame(minHeight: 260, idealHeight: 360, maxHeight: 480)
        .accessibilityIdentifier("now-playing-lyrics-timed-text")
    }

    private func follow(using proxy: ScrollViewProxy) {
        guard isPresented, followsPlayback, !voiceOverEnabled, let first = activeIDs.first else { return }
        // Large automatic scroll travel becomes instantaneous for Reduce Motion.
        withAnimation(reduceMotion ? nil : Prism.response(reduceMotion: false)) {
            proxy.scrollTo(first, anchor: .center)
        }
    }
}

private struct MacLyricsPlayheadObserver: View {
    let document: LyricsResolvedContent
    let transport: MacTransportModel
    let isPresented: Bool
    let activeCuesChanged: ([Int]) -> Void
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        let ids = isPresented && scenePhase == .active
            ? document.activeCues(at: transport.position).map(\.id) : []
        Color.clear
            .frame(width: 0, height: 0)
            .accessibilityHidden(true)
            .onChange(of: ids, initial: true) { _, ids in activeCuesChanged(ids) }
    }
}

private struct MacTimedLyricsLine: View {
    let line: LyricsLine
    let isActive: Bool
    let canSeek: Bool
    let duration: Double
    let seek: (Double) -> Void

    private var seekPosition: Double? {
        guard canSeek, let start = line.startTime, start.isFinite, start >= 0,
              duration.isFinite, duration > 0, start <= duration else { return nil }
        return start
    }

    var body: some View {
        Group {
            if let position = seekPosition {
                Button { seek(position) } label: { content }
                    .buttonStyle(.plain)
                    .accessibilityHint("Seek to \(MacTime.string(position))")
            } else {
                content
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(line.text.isEmpty ? Text("Timed break") : Text(verbatim: line.text))
        .accessibilityValue(line.startTime.map { Text("At \(MacTime.string($0))") } ?? Text("Untimed"))
        .accessibilityAddTraits(isActive ? .isSelected : [])
        .accessibilityIdentifier("now-playing-lyric-line-\(line.id)")
    }

    private var content: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            RoundedRectangle(cornerRadius: 2)
                .fill(isActive ? Color.accentColor : Color.clear)
                .frame(width: 3, height: 22)
                .accessibilityHidden(true)
            Text(line.text.isEmpty ? " " : line.text)
                .font(.title2.weight(isActive ? .semibold : .regular))
                .lineSpacing(5)
                .frame(maxWidth: .infinity, minHeight: 24, alignment: .leading)
            if let start = line.startTime {
                Text(MacTime.string(start))
                    .font(.callout.monospacedDigit())
                    .fixedSize()
                    .foregroundStyle(.primary)
            }
        }
        .contentShape(.rect)
    }
}

private struct MacLyricsReadingIdentity: Hashable {
    let context: UUID
    let revision: UUID
    let occurrence: UUID?
    let operation: UUID
}

private struct MacLyricsStatus {
    let symbol: String
    let title: LocalizedStringKey
    let detail: LocalizedStringKey
    var progress = false
}
