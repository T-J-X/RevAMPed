import DesignSystem
import LibraryStore
import PlaybackKit
import RevAMPedDomain
import SwiftUI
import UIKit

/// Retain ownership across a navigation push. Destroying a scene releases
/// only its own browser, leaving the shared player and queue writer intact.
@MainActor
private final class PersonalBrowser {
    let id = UUID()
    private weak var lists: PersonalPlaylists?

    func claim(_ lists: PersonalPlaylists) -> Bool {
        guard lists.claimBrowser(id) else { return false }
        self.lists = lists
        return true
    }

    func release() {
        lists?.releaseBrowser(id)
        lists = nil
    }

    isolated deinit { lists?.releaseBrowser(id) }
}

private extension PersonalPlaylistCommand {
    @MainActor func isCurrent(in model: AppModel, browserID: UUID) -> Bool {
        model.personalPlaylistContext == context && model.personalPlaylists.browserID == browserID &&
            model.personalPlaylists.accepts(self)
    }
}

private struct PersonalBrowserKey: EnvironmentKey {
    static let defaultValue: UUID? = nil
}

private extension EnvironmentValues {
    var personalBrowserID: UUID? {
        get { self[PersonalBrowserKey.self] }
        set { self[PersonalBrowserKey.self] = newValue }
    }
}

/// The active browser owns navigation. A second window never observes
/// the first window's selection as a request to navigate.
struct PersonalPlaylistsView: View {
    let model: AppModel
    let context: PersonalPlaylistContext
    @State private var browser = PersonalBrowser()
    @State private var opening = true
    @State private var openRequest = UUID()
    @ScaledMetric(relativeTo: .title3) private var sleeveSymbolSize: CGFloat = 20
    @State private var name: PersonalNameRequest?
    @State private var play: PersonalPlayRequest?
    @State private var openQueue = false

    private var lists: PersonalPlaylists { model.personalPlaylists }
    private var isCurrent: Bool {
        model.personalPlaylistContext == context && lists.context == context && lists.browserID == browser.id
    }

    var body: some View {
        ZStack {
            if model.personalPlaylistContext != context {
                PersonalLibraryChanged()
            } else if isCurrent {
                gallery
            } else if lists.browserID != nil {
                ContentUnavailableView("Open in another window", systemImage: "rectangle.on.rectangle",
                    description: Text("Return to that window to continue editing, or close Personal Playlists there first."))
                    .accessibilityIdentifier("personal.otherWindow")
            } else if opening || lists.isWorking {
                ProgressView("Opening playlists…")
            } else {
                ContentUnavailableView {
                    Label("Personal playlists", systemImage: "music.note.list")
                } description: {
                    Text("Continue browsing your playlists in this window.")
                } actions: {
                    Button("Open here") {
                        opening = true
                        openRequest = UUID()
                    }
                    .buttonStyle(.glassProminent)
                }
            }
        }
        .privacySensitive()
        .navigationTitle("Personal playlists")
        .scrollContentBackground(.hidden)
        .background { PrismBackground() }
        .scrollEdgeEffectStyle(.soft, for: .bottom)
        .task(id: [context.presentationID, openRequest]) { await open() }
        .navigationDestination(isPresented: detailBinding) {
            PersonalPlaylistDetail(model: model, context: context, browserID: browser.id)
        }
        .sheet(item: $name) { PersonalNameEditor(model: model, request: $0) }
        .sheet(isPresented: $openQueue) {
            QueueView(model: model).environment(\.personalBrowserID, browser.id)
        }
        .personalPlayback(model: model, browserID: browser.id, request: $play, showQueue: { openQueue = true })
        .onChange(of: isCurrent) { _, current in
            if !current { name = nil; play = nil; openQueue = false }
        }
        .onDisappear {
            if isCurrent, lists.selected == nil, name == nil, !openQueue { browser.release() }
        }
    }

    private var gallery: some View {
        List {
            Section {
                Button("New playlist", systemImage: "plus") {
                    guard isCurrent, let command = lists.command(), command.list == nil else { return }
                    name = .init(command: command, browserID: browser.id, kind: .new)
                }
                .buttonStyle(.glassProminent)
                .controlSize(.large)
                .disabled(!lists.isReady)
                .accessibilityIdentifier("personal.create")
                if lists.savedQueueUnavailable {
                    Label("The saved queue contains unavailable songs. Restore the originals, then check again.",
                          systemImage: "exclamationmark.circle")
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("personal.savedQueueUnavailable")
                }
                if model.isPersonalQueue && lists.queueConflict == nil && !model.queue.isEmpty {
                    Button("Open current queue", systemImage: "music.note.list") {
                        guard isCurrent, model.isPersonalQueue, lists.isReady, !model.queue.isEmpty else { return }
                        openQueue = true
                    }
                    .frame(minHeight: 44)
                    .disabled(!lists.isReady)
                    .accessibilityIdentifier("personal.currentQueue")
                } else if let command = lists.resumeCommand() {
                    Button(lists.hasSavedSelection ? "Resume saved queue" : "Open saved queue",
                           systemImage: lists.hasSavedSelection ? "play.circle" : "music.note.list") {
                        guard command.isCurrent(in: model, browserID: browser.id) else { return }
                        play = .init(command: command, revision: model.playback.queueRevisionID)
                    }
                    .frame(minHeight: 44)
                    .accessibilityIdentifier("personal.resume")
                }
                PersonalPlaylistMessages(lists: lists)
                if !lists.isWorking && (lists.message != nil || lists.savedQueueUnavailable || lists.queueSaveFailed || !lists.isReady) {
                    Button("Check again", systemImage: "arrow.clockwise") { Task { await refresh() } }
                        .frame(minHeight: 44)
                        .accessibilityIdentifier("personal.retry")
                }
            } footer: {
                Text("Combine imported songs and saved originals. These playlists stay on this device.")
            }
            if lists.summaries.isEmpty && lists.isReady && lists.message == nil {
                ContentUnavailableView("Make your first playlist", systemImage: "music.note.list",
                    description: Text("Give it a name, then choose music from either library."))
                    .listRowBackground(Color.clear)
            } else if !lists.summaries.isEmpty {
                Section("Playlists") {
                    ForEach(lists.summaries) { summary in
                        playlist(summary)
                    }
                }
            }
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            PersonalPlaylistProgress(lists: lists, activity: "Updating playlists…") {
                isCurrent && lists.selected == nil
            }
        }
        .refreshable { await refresh() }
    }

    private func playlist(_ summary: ListeningCollectionSummary) -> some View {
        let visit = lists.visit
        return Button {
            Task {
                guard isCurrent, lists.visit == visit, lists.selected == nil else { return }
                await lists.show(summary, in: context)
            }
        } label: {
            HStack(spacing: 14) {
                Image(systemName: "music.note.list")
                    .font(.system(size: min(sleeveSymbolSize, 26), weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 48, height: 48)
                    .background { PrismArtworkField() }
                    .clipShape(.rect(cornerRadius: 10))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text(verbatim: summary.title).font(.headline)
                    Text(PersonalText.songs(summary.count)).font(.subheadline.monospacedDigit())
                        .foregroundStyle(Prism.secondaryText)
                }
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: "chevron.forward").font(.caption.bold())
                    .foregroundStyle(.secondary).accessibilityHidden(true)
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .disabled(!lists.isReady)
        .accessibilityIdentifier("personal.list")
    }

    private func open() async {
        defer { if !Task.isCancelled { opening = false } }
        guard !Task.isCancelled, model.personalPlaylistContext == context,
              lists.browserID == nil, !lists.isWorking else { return }
        await model.openPersonalPlaylists(in: context)
        guard !Task.isCancelled, model.personalPlaylistContext == context,
              lists.context == context, browser.claim(lists) else { return }
    }

    private func refresh() async {
        guard isCurrent, lists.selected == nil, !lists.isWorking, name == nil, play == nil, !openQueue else { return }
        await model.openPersonalPlaylists(in: context, refresh: true)
    }

    private var detailBinding: Binding<Bool> {
        let displayed = isCurrent && name == nil && !openQueue ? lists.selected?.summary.id : nil
        let visit = lists.visit
        return Binding {
            isCurrent && name == nil && !openQueue && lists.selected != nil
        } set: { value in
            guard !value, isCurrent, name == nil, !openQueue, lists.visit == visit, let displayed,
                  displayed == lists.selected?.summary.id else { return }
            lists.closeDetail()
        }
    }
}

private enum PersonalText {
    static func songs(_ count: Int) -> String {
        count == 1 ? String(localized: "1 song") : String(localized: "\(count) songs")
    }

    static func reason(_ value: ListeningAvailability) -> String {
        switch value {
        case .ready: String(localized: "Available")
        case .missing: String(localized: "Original missing")
        case .removed: String(localized: "Removed from this device")
        case .unknownVersion: String(localized: "Original has changed")
        case .locked: String(localized: "Library unavailable")
        case .unsupported: String(localized: "Unsupported format")
        case .needsOriginal: String(localized: "Saved original unavailable")
        }
    }

    static func source(_ value: ListeningRecordingReference) -> String {
        switch value.recordingID {
        case .device: String(localized: "Imported")
        case .plex: String(localized: "Saved original")
        }
    }
}

private struct PersonalPlaylistMessages: View {
    let lists: PersonalPlaylists
    var body: some View {
        if let message = lists.message {
            Label(message, systemImage: "exclamationmark.circle")
                .font(.callout).fixedSize(horizontal: false, vertical: true)
        }
        if let conflict = lists.queueConflict {
            Label(conflict == .needsRefresh
                  ? "The saved queue changed. Go back to Personal playlists and check again."
                  : "Your saved queue changed. Open the saved queue or choose a playlist to replace it. Playback can continue.",
                  systemImage: "externaldrive.badge.exclamationmark")
                .font(.callout).fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("personal.queueConflict")
        } else if lists.queueSaveFailed {
            Label("Couldn’t save the latest queue changes. Playback can continue.", systemImage: "externaldrive.badge.exclamationmark")
                .font(.callout).fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// Keep per-file updates out of the rows. The same visible browser must
/// still own the check when a delayed button or keyboard action arrives.
private struct PersonalPlaylistProgress: View {
    let lists: PersonalPlaylists
    let activity: LocalizedStringKey
    let ownsPage: () -> Bool
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        if lists.isWorking && ownsPage() {
            if let check = lists.verification {
                let layout = typeSize.isAccessibilitySize
                    ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
                    : AnyLayout(HStackLayout(spacing: 16))
                layout {
                    status(check)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("personal.verification")
                    Button("Cancel", role: .cancel) {
                        guard ownsPage(), lists.verification?.id == check.id else { return }
                        lists.cancelVerification(check.id)
                    }
                    .buttonStyle(.glass)
                    .controlSize(.large)
                    .layoutPriority(1)
                    .keyboardShortcut(.cancelAction)
                    .accessibilityLabel("Cancel checking originals")
                    .accessibilityHint("Keeps the current queue.")
                    .accessibilityIdentifier("personal.cancelVerification")
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 8)
                .background(.bar)
            } else {
                ProgressView(activity).frame(maxWidth: .infinity).padding(.vertical, 8).background(.bar)
            }
        }
    }

    @ViewBuilder private func status(_ check: PersonalPlaylists.Verification) -> some View {
        if check.total > 0 {
            let count = check.total == 1
                ? Text("\(check.completed) of 1 original checked")
                : Text("\(check.completed) of \(check.total) originals checked")
            VStack(alignment: .leading, spacing: 6) {
                count.font(.subheadline.weight(.medium)).monospacedDigit().accessibilityHidden(true)
                ProgressView(value: Double(check.completed), total: Double(check.total))
                    .progressViewStyle(.linear)
                    .accessibilityLabel("Checking originals for playback")
                    .accessibilityValue(count)
            }
        } else {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small).accessibilityHidden(true)
                Text("Counting originals…").font(.subheadline.weight(.medium))
            }
        }
    }
}

private struct PersonalLibraryChanged: View {
    var body: some View {
        ContentUnavailableView("Library changed", systemImage: "music.note.house",
                               description: Text("Open Playlists again from the current library."))
    }
}

private struct PersonalPlayRequest: Identifiable {
    let id = UUID()
    let command: PersonalPlaylistCommand
    let revision: UUID
}

private struct PersonalPlaybackModifier: ViewModifier {
    let model: AppModel
    let browserID: UUID
    @Binding var request: PersonalPlayRequest?
    let showQueue: () -> Void
    @State private var playTask: Task<Void, Never>?
    @State private var confirmation: PersonalPlayRequest?

    func body(content: Content) -> some View {
        content
            .onChange(of: request?.id) { _, _ in
                guard let request else { return }
                guard request.command.isCurrent(in: model, browserID: browserID),
                      model.personalPlaylists.queueConflict != .needsRefresh else { expire(request); return }
                if model.queue.isEmpty && model.personalPlaylists.queueConflict == nil { start(request) }
                else { confirmation = request }
            }
            .confirmationDialog("Replace the current queue?", isPresented: Binding(
                get: { confirmation != nil },
                set: { if !$0 { confirmation = nil } }
            ), titleVisibility: .visible, presenting: confirmation) { captured in
                Button("Replace queue") { start(captured, confirmed: true) }
                Button("Cancel", role: .cancel) { if request?.id == captured.id { request = nil } }
            } message: { captured in
                if model.personalPlaylists.queueConflict == .reviewed {
                    Text(captured.command.restoreRevision == nil
                         ? "This playlist will replace both the current queue and the changed saved queue after every original is checked."
                         : "Open the changed saved queue and discard unsaved changes to the current queue.")
                } else {
                    Text("RevAMPed checks every original before changing the queue.")
                }
            }
            .onChange(of: confirmation?.id) { old, new in
                if let old, new == nil, request?.id == old { request = nil }
            }
            .onChange(of: model.personalPlaylists.visit) { _, _ in cancel() }
            .onChange(of: model.personalPlaylistContext) { _, _ in cancel() }
            .onChange(of: model.personalPlaylists.browserID) { _, owner in
                if owner != browserID { cancel() }
            }
            .onDisappear { cancel() }
    }

    private func cancel() {
        request = nil
        confirmation = nil
        playTask?.cancel()
        playTask = nil
    }

    private func expire(_ captured: PersonalPlayRequest) {
        guard request?.id == captured.id else { return }
        request = nil
        confirmation = nil
        let lists = model.personalPlaylists
        guard model.personalPlaylistContext == captured.command.context, lists.browserID == browserID,
              lists.visit == captured.command.visit else { return }
        lists.message = "The queue or playlist changed. Check again before continuing."
    }

    private func start(_ captured: PersonalPlayRequest, confirmed: Bool = false) {
        guard request?.id == captured.id else { return }
        guard captured.command.isCurrent(in: model, browserID: browserID) else { expire(captured); return }
        request = nil
        confirmation = nil
        let resolving = confirmed && model.personalPlaylists.queueConflict == .reviewed
        guard let admitted = model.admitPersonalPlayback(captured.command, revision: captured.revision,
                                                          resolvingConflict: resolving) else {
            if model.personalPlaylistContext == captured.command.context {
                model.personalPlaylists.message = "The queue or playlist changed. Review your selection and try again."
            }
            return
        }
        playTask?.cancel()
        playTask = Task {
            guard !Task.isCancelled, captured.command.isCurrent(in: model, browserID: browserID) else { return }
            let committed = await model.playPersonal(admitted)
            guard !Task.isCancelled, captured.command.isCurrent(in: model, browserID: browserID) else { return }
            if committed && model.playback.currentEntryID == nil { showQueue() }
            else if !committed, model.personalPlaylists.message == nil {
                model.personalPlaylists.message = "Playback changed. Choose a song again."
            }
        }
    }
}

private extension View {
    func personalPlayback(model: AppModel, browserID: UUID, request: Binding<PersonalPlayRequest?>,
                          showQueue: @escaping () -> Void) -> some View {
        modifier(PersonalPlaybackModifier(model: model, browserID: browserID, request: request, showQueue: showQueue))
    }
}

private struct PersonalPlaylistDetail: View {
    let model: AppModel
    let context: PersonalPlaylistContext
    let browserID: UUID
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var name: PersonalNameRequest?
    @State private var picking: PersonalPlaylistCommand?
    @State private var deleting: PersonalPlaylistCommand?
    @State private var play: PersonalPlayRequest?
    @State private var showsQueue = false
    private var lists: PersonalPlaylists { model.personalPlaylists }
    private var isCurrent: Bool {
        lists.browserID == browserID && model.personalPlaylistContext == context && lists.context == context
    }
    private var page: ListeningCollectionSnapshot? { isCurrent ? lists.selected : nil }

    var body: some View {
        Group {
            if let page {
                let playable = page.canPlayAll
                let visit = lists.visit
                List {
                    Section {
                        controls(page, playable: playable)
                            .listRowSeparator(.hidden)
                            .listRowBackground(Color.clear)
                        PersonalPlaylistMessages(lists: lists)
                        if !playable && !page.rows.isEmpty {
                            Label("Some originals are unavailable. Restore their files or remove those songs to play this list.",
                                  systemImage: "exclamationmark.circle")
                                .font(.callout).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    Section(PersonalText.songs(page.rows.count)) {
                        if page.rows.isEmpty {
                            ContentUnavailableView("Find the first song", systemImage: "music.note",
                                description: Text("Choose imported music or an original saved on this device."))
                                .listRowBackground(Color.clear)
                        } else {
                            ForEach(page.rows.enumerated(), id: \.element.id) { index, row in
                                song(row, at: index, in: page, playable: playable)
                            }
                        }
                    }
                }
                .safeAreaInset(edge: .top, spacing: 0) {
                    PersonalPlaylistProgress(lists: lists, activity: "Checking your music…") {
                        isCurrent && lists.visit == visit && lists.selected?.summary.id == page.summary.id
                    }
                }
                .scrollContentBackground(.hidden)
                .background { PrismBackground() }
                .navigationTitle(Text(verbatim: page.summary.title))
                .toolbar {
                    ToolbarItem(placement: .primaryAction) {
                        Menu {
                            Button("Rename", systemImage: "pencil") {
                                guard let command = command(for: page, visit: visit) else { return }
                                name = .init(command: command, browserID: browserID, kind: .rename(page.summary.title))
                            }
                            Button("Undo edit", systemImage: "arrow.uturn.backward") {
                                guard let command = command(for: page, visit: visit) else { return }
                                edit(.undo, command)
                            }
                            .disabled(!page.summary.canUndo)
                            Divider()
                            Button("Delete playlist", systemImage: "trash", role: .destructive) {
                                guard let command = command(for: page, visit: visit) else { return }
                                deleting = command
                            }
                        } label: { Image(systemName: "ellipsis") }
                        .disabled(!lists.isReady)
                        .accessibilityLabel("Playlist actions")
                    }
                }
            } else { PersonalLibraryChanged() }
        }
        .scrollEdgeEffectStyle(.soft, for: .bottom)
        .sheet(item: $name) { PersonalNameEditor(model: model, request: $0) }
        .sheet(item: $picking) { command in
            PersonalSongPicker(model: model, command: command, browserID: browserID)
        }
        .onChange(of: picking) { old, new in
            if new == nil, old?.isCurrent(in: model, browserID: browserID) == true { lists.clearPicker() }
        }
        .sheet(isPresented: $showsQueue) {
            QueueView(model: model).environment(\.personalBrowserID, browserID)
        }
        .personalPlayback(model: model, browserID: browserID, request: $play, showQueue: { showsQueue = true })
        .privacySensitive()
        .onChange(of: page?.summary.id) { _, _ in
            name = nil
            picking = nil
            deleting = nil
            play = nil
            showsQueue = false
        }
        .confirmationDialog("Delete this playlist?", isPresented: Binding(
            get: { deleting != nil }, set: { if !$0 { deleting = nil } }
        ), titleVisibility: .visible, presenting: deleting) { command in
            Button("Delete playlist", role: .destructive) {
                Task {
                    guard command.isCurrent(in: model, browserID: browserID) else { return }
                    await lists.submit(.delete, using: command)
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("Only the list is removed. Your original files stay on this device.")
        }
    }

    @ViewBuilder
    private func controls(_ page: ListeningCollectionSnapshot, playable: Bool) -> some View {
        GlassEffectContainer(spacing: 8) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) { actionButtons(page, playable: playable) }
                    .fixedSize(horizontal: true, vertical: false)
                VStack(spacing: 12) { actionButtons(page, playable: playable) }
            }
        }
        .frame(maxWidth: .infinity)
    }

    @ViewBuilder
    private func actionButtons(_ page: ListeningCollectionSnapshot, playable: Bool) -> some View {
        let visit = lists.visit
        Button("Play", systemImage: "play.fill") {
            if let first = page.rows.first { requestPlayback(first.id, page: page, visit: visit) }
        }
        .buttonStyle(.glassProminent)
        .disabled(!playable || !lists.isReady)
        .controlSize(.large)
        .accessibilityIdentifier("personal.play")
        Button("Add music", systemImage: "plus") {
            guard let command = command(for: page, visit: visit) else { return }
            picking = command
        }
        .buttonStyle(.glass)
        .controlSize(.large)
        .disabled(!lists.isReady || page.rows.count >= ListeningOccurrence.maximumCount)
        .accessibilityIdentifier("personal.add")
    }

    @ViewBuilder
    private func song(_ row: ListeningRow, at index: Int, in page: ListeningCollectionSnapshot, playable: Bool) -> some View {
        let visit = lists.visit
        let position = Text("Song \(index + 1) of \(page.rows.count)")
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
            : AnyLayout(HStackLayout(spacing: 10))
        layout {
            if let ref = row.reference, let track = row.track {
                Button {
                    requestPlayback(row.id, page: page, visit: visit)
                } label: {
                    PersonalSongLine(model: model, context: context, reference: ref, track: track)
                }
                .buttonStyle(.plain)
                .disabled(!playable || !lists.isReady)
                .accessibilityValue(position)
                .accessibilityHint("Play this playlist starting here")
            } else {
                Label(PersonalText.reason(row.availability), systemImage: "music.note")
                    .foregroundStyle(.secondary).frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
                    .accessibilityValue(position)
            }
            Menu {
                if index > 0 {
                    Button("Move up", systemImage: "arrow.up") {
                        guard let command = command(for: page, visit: visit, row: row.id) else { return }
                        edit(.move(row.id, before: page.rows[index - 1].id), command)
                    }
                }
                if index + 1 < page.rows.count {
                    Button("Move down", systemImage: "arrow.down") {
                        guard let command = command(for: page, visit: visit, row: row.id) else { return }
                        let before = page.rows.indices.contains(index + 2) ? page.rows[index + 2].id : nil
                        edit(.move(row.id, before: before), command)
                    }
                }
                Button("Remove from playlist", systemImage: "minus.circle", role: .destructive) {
                    guard let command = command(for: page, visit: visit, row: row.id) else { return }
                    edit(.remove(row.id), command)
                }
            } label: {
                if typeSize.isAccessibilitySize {
                    Label("Song actions", systemImage: "ellipsis.circle")
                        .fixedSize(horizontal: false, vertical: true).frame(minHeight: 44)
                } else {
                    Image(systemName: "ellipsis").frame(width: 44, height: 44).contentShape(.rect)
                }
            }
            .accessibilityLabel(row.track.map { Text("Actions for \($0.title)") } ?? Text("Song actions"))
            .accessibilityValue(position)
            .disabled(!lists.isReady)
        }
    }

    /// Deferred Menu actions must still belong to the same visit, including
    /// when someone reopens the very same unedited playlist.
    private func command(for page: ListeningCollectionSnapshot, visit: UUID, row: UUID? = nil) -> PersonalPlaylistCommand? {
        guard isCurrent, visit == lists.visit, let command = lists.command(for: row),
              command.list == page.summary else { return nil }
        return command
    }

    private func requestPlayback(_ row: UUID, page: ListeningCollectionSnapshot, visit: UUID) {
        guard let command = command(for: page, visit: visit, row: row), page.canPlayAll else { return }
        play = .init(command: command, revision: model.playback.queueRevisionID)
    }

    private func edit(_ edit: ListeningEdit, _ captured: PersonalPlaylistCommand) {
        Task {
            guard captured.isCurrent(in: model, browserID: browserID) else { return }
            await lists.submit(.change(edit), using: captured)
        }
    }
}

private struct PersonalNameRequest: Identifiable {
    enum Kind {
        case new
        case rename(String)
        case queue(UUID, [ListeningRecordingReference])
    }
    let id = UUID()
    let command: PersonalPlaylistCommand
    let browserID: UUID
    let kind: Kind
}

/// Personal queue copies never enter a remote mutation or lose their
/// occurrence intent. Recheck the exact display revision on confirmation.
struct PersonalQueueSaveButton: View {
    let model: AppModel
    @Environment(\.personalBrowserID) private var parentBrowserID
    @State private var browser = PersonalBrowser()
    @State private var request: PersonalNameRequest?

    private var lists: PersonalPlaylists { model.personalPlaylists }
    private var canPresent: Bool {
        if let parentBrowserID { return lists.browserID == parentBrowserID }
        return lists.browserID == nil || lists.browserID == browser.id
    }

    var body: some View {
        Button("Save queue as playlist", systemImage: "text.badge.plus") {
            guard canPresent, request == nil, model.isPersonalQueue,
                  let command = lists.command(), command.context == model.personalPlaylistContext else { return }
            let refs = model.queue.compactMap(\.listeningReference)
            guard !refs.isEmpty, refs.count == model.queue.count else { return }
            // A queue opened from this gallery can borrow its browser. A
            // standalone queue claims one only for the duration of the sheet.
            guard parentBrowserID != nil || browser.claim(lists) else { return }
            request = .init(command: command, browserID: parentBrowserID ?? browser.id,
                            kind: .queue(model.playback.queueRevisionID, refs))
        }
        .disabled(!canPresent || !lists.isReady || model.queue.isEmpty || model.personalPlaylistContext == nil)
        .accessibilityIdentifier("queue.savePersonalPlaylist")
        .sheet(item: $request, onDismiss: { if request == nil { browser.release() } }) {
            PersonalNameEditor(model: model, request: $0)
        }
        .onChange(of: model.personalPlaylistContext) { _, _ in request = nil }
        if !canPresent {
            Text("Close Personal Playlists before saving this queue.")
                .font(.callout).fixedSize(horizontal: false, vertical: true)
        }
    }
}

private struct PersonalNameEditor: View {
    let model: AppModel
    let request: PersonalNameRequest
    @Environment(\.dismiss) private var dismiss
    @State private var title = ""
    @State private var isSaving = false
    @State private var beganEditing = false
    @State private var mounted = false
    @FocusState private var editing: Bool

    private var lists: PersonalPlaylists { model.personalPlaylists }
    private var needsUpgrade: Bool {
        if case .new = request.kind { return lists.needsUpgrade }
        return false
    }
    private var validTitle: String? { try? ListeningCollectionSummary.normalizedTitle(title) }
    private var canSubmit: Bool {
        guard mounted, !isSaving, isCurrent, lists.isReady, let validTitle else { return false }
        if case .rename(let original) = request.kind { return original != validTitle }
        return true
    }
    private var sameBrowser: Bool {
        request.command.context == model.personalPlaylistContext && lists.browserID == request.browserID
    }
    private var isCurrent: Bool {
        guard sameBrowser, lists.accepts(request.command) else { return false }
        if case .queue(let revision, let refs) = request.kind {
            return model.isPersonalQueue && model.playback.queueRevisionID == revision &&
                model.queue.count == refs.count && model.queue.compactMap(\.listeningReference) == refs
        }
        return true
    }
    private var heading: String {
        switch request.kind {
        case .new: String(localized: "New playlist")
        case .rename: String(localized: "Rename playlist")
        case .queue: String(localized: "Save queue")
        }
    }

    var body: some View {
        NavigationStack {
            Form {
                if isCurrent {
                    Section {
                        TextField("Playlist name", text: $title)
                            .focused($editing)
                            .disabled(isSaving)
                            .submitLabel(.done)
                            .onSubmit { if !needsUpgrade { save(allowUpgrade: false) } }
                            .accessibilityIdentifier("personal.name")
                    } footer: {
                        if !title.isEmpty && validTitle == nil {
                            Text("Enter a short name without line breaks.")
                        } else {
                            Text("This playlist stays on this device with the selected profile.")
                        }
                    }
                    if needsUpgrade {
                        Section {
                            Label("Update this device’s library", systemImage: "externaldrive")
                                .font(.headline)
                            Text("Older builds can’t open the updated library. This change keeps your songs and saved originals in place.")
                                .font(.callout).fixedSize(horizontal: false, vertical: true)
                            Button("Update library and save") { save(allowUpgrade: true) }
                                .buttonStyle(.glassProminent)
                                .controlSize(.large)
                                .disabled(!canSubmit)
                                .accessibilityIdentifier("personal.upgradeConfirmation")
                        }
                    }
                    PersonalPlaylistMessages(lists: lists)
                    if isSaving { ProgressView("Saving…") }
                } else if isSaving && sameBrowser {
                    ProgressView("Updating playlists…")
                } else if sameBrowser, case .queue = request.kind {
                    ContentUnavailableView("Queue changed", systemImage: "music.note.list",
                        description: Text("Review the current queue, then choose Save queue as playlist again."))
                } else {
                    PersonalLibraryChanged()
                }
            }
            .privacySensitive()
            .navigationTitle(heading)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { mounted = false; dismiss() }.disabled(isSaving)
                }
                if !needsUpgrade {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Save") { save(allowUpgrade: false) }
                            .disabled(!canSubmit)
                            .accessibilityIdentifier("personal.save")
                    }
                }
            }
        }
        .interactiveDismissDisabled(isSaving)
        .onAppear {
            mounted = true
            guard !beganEditing else { return }
            beganEditing = true
            if case .rename(let name) = request.kind { title = name }
            editing = true
        }
        .onChange(of: sameBrowser) { _, active in
            if !active { mounted = false; title = ""; dismiss() }
        }
        .onDisappear { mounted = false }
    }

    private func save(allowUpgrade: Bool) {
        guard canSubmit, allowUpgrade == needsUpgrade else { return }
        let action: PersonalPlaylists.Action
        switch request.kind {
        case .new: action = .create(title: title, references: [], allowUpgrade: allowUpgrade)
        case .rename: action = .change(.rename(title))
        case .queue(_, let refs): action = .copyQueue(title: title, references: refs)
        }
        isSaving = true
        Task {
            guard mounted, isCurrent else { isSaving = false; return }
            let saved = await lists.submit(action, using: request.command)
            if mounted && sameBrowser && (saved || !lists.accepts(request.command)) {
                mounted = false
                dismiss()
            }
            isSaving = false
        }
    }
}

private struct PersonalSongLine: View {
    let model: AppModel
    let context: PersonalPlaylistContext
    let reference: ListeningRecordingReference
    let track: Track
    var quality: AudioQuality?
    var labels = SongLabelSettings()
    @Environment(\.dynamicTypeSize) private var typeSize
    @ScaledMetric(relativeTo: .body) private var coverSize: CGFloat = 52
    @State private var art: Cover?

    private struct Cover {
        let reference: ListeningRecordingReference
        let presentation: UUID
        let image: UIImage
    }

    var body: some View {
        let facts = labels.line(for: track, model: model, inspected: quality)
        let side: CGFloat = typeSize.isAccessibilitySize ? 40 : min(coverSize, 64)
        HStack(alignment: .top, spacing: 12) {
            ZStack {
                ArtworkPlaceholder()
                if let art, art.reference == reference, art.presentation == context.presentationID {
                    Image(uiImage: art.image).resizable().scaledToFit()
                }
            }
            .frame(width: side, height: side)
            .clipShape(.rect(cornerRadius: 9))
            .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(verbatim: track.title).font(.headline).lineLimit(typeSize.isAccessibilitySize ? nil : 2)
                Text(verbatim: track.artist).font(.subheadline).foregroundStyle(Prism.secondaryText)
                Text(PersonalText.source(reference)).font(.caption).foregroundStyle(.secondary)
                facts
            }
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(minHeight: 48)
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
        .task(id: reference) {
            guard let bytes = await model.personalArtwork(reference: reference, track: track, context: context, pixels: 240),
                  !Task.isCancelled, model.personalPlaylistContext == context,
                  let image = UIImage(data: bytes) else { return }
            art = .init(reference: reference, presentation: context.presentationID, image: image)
        }
    }
}

private struct PersonalSongPicker: View {
    let model: AppModel
    let command: PersonalPlaylistCommand
    let browserID: UUID
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var offset = 0
    @State private var choices: [ListeningRecordingReference] = []
    @State private var picked = Set<ListeningRecordingID>()
    @State private var loadID = UUID()
    @State private var loading = true
    @State private var loaded: UUID?
    @State private var matches: [ListeningCandidate] = []
    @State private var shown: SearchPage?
    @State private var saving = false
    @State private var mounted = false
    private let pageSize = 100
    private var lists: PersonalPlaylists { model.personalPlaylists }
    private var isCurrent: Bool {
        command.isCurrent(in: model, browserID: browserID)
    }
    private var capacity: Int {
        max(0, ListeningOccurrence.maximumCount - (command.list?.count ?? 0))
    }
    private struct SearchPage: Equatable {
        let library: UUID?
        let query: String
        let start: Int
    }
    private var page: SearchPage { .init(library: loaded, query: query, start: offset) }

    var body: some View {
        let capturedPage = page
        NavigationStack {
            List {
                if isCurrent {
                    if !lists.pickerFailed { PersonalPlaylistMessages(lists: lists) }
                    if !choices.isEmpty {
                        Section {
                            Button("Clear selection", systemImage: "xmark.circle") {
                                choices = []
                                picked = []
                            }
                            .disabled(saving)
                        } header: {
                            Text(PersonalText.songs(choices.count))
                        } footer: {
                            Text("Songs are added in the order you choose them.")
                        }
                    }
                    if loading {
                        ProgressView("Opening saved music…")
                            .accessibilityIdentifier("personal.picker.loading")
                    } else if lists.pickerFailed || loaded == nil {
                        ContentUnavailableView {
                            Label("Couldn’t load songs", systemImage: "exclamationmark.circle")
                        } description: {
                            Text("Check that your music is available on this device and try again.")
                        } actions: {
                            Button("Try again", systemImage: "arrow.clockwise") {
                                guard isCurrent, !saving, !loading else { return }
                                loading = true
                                loadID = UUID()
                            }
                            .buttonStyle(.glass)
                            .controlSize(.large)
                            .disabled(lists.isWorking)
                            .accessibilityIdentifier("personal.picker.retry")
                        }
                        .listRowBackground(Color.clear)
                    } else if shown != capturedPage {
                        ProgressView("Finding music…")
                    } else if MusicSearchQuery(query).isTooLong {
                        Text("Shorten the search to see matching songs.")
                    } else if lists.candidates.isEmpty {
                        ContentUnavailableView("No originals on this device", systemImage: "music.note",
                            description: Text("Import music from Library or restore your saved originals."))
                            .accessibilityIdentifier("personal.picker.empty")
                    } else if matches.isEmpty {
                        ContentUnavailableView.search(text: query)
                    } else {
                        Section {
                            ForEach(matches.prefix(pageSize)) { candidate in
                                choice(candidate, page: capturedPage)
                            }
                        }
                        if offset > 0 || matches.count > pageSize {
                            Section {
                                if offset > 0 {
                                    Button("Previous songs", systemImage: "chevron.backward") {
                                        guard shown == page, !saving else { return }
                                        offset = max(0, offset - pageSize)
                                    }
                                }
                                if matches.count > pageSize {
                                    Button("Next songs", systemImage: "chevron.forward") {
                                        guard shown == page, !saving else { return }
                                        offset += pageSize
                                    }
                                }
                            }
                        }
                    }
                } else if saving {
                    ProgressView("Updating playlist…")
                } else {
                    PersonalLibraryChanged()
                }
            }
            .scrollContentBackground(.hidden)
            .background { PrismBackground() }
            .privacySensitive()
            .navigationTitle("Add music")
            .navigationBarTitleDisplayMode(.inline)
            .searchable(text: $query, prompt: "Songs, artists and albums")
            .onChange(of: query) { _, _ in offset = 0 }
            .task(id: loadID) {
                mounted = true
                let attempt = loadID
                guard isCurrent, !Task.isCancelled else { return }
                loading = true
                loaded = nil
                shown = nil
                matches = []
                let success = await lists.loadPicker(command)
                guard !Task.isCancelled, mounted, isCurrent, loadID == attempt else { return }
                loaded = success ? attempt : nil
                loading = false
            }
            .task(id: capturedPage) {
                guard capturedPage.library == loadID, isCurrent, !lists.pickerFailed else { return }
                let result = await PersonalPlaylists.matches(lists.candidates, query: capturedPage.query,
                                                             limit: pageSize + 1, offset: capturedPage.start)
                guard !Task.isCancelled, mounted, isCurrent, page == capturedPage, !lists.pickerFailed else { return }
                matches = result
                shown = capturedPage
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { mounted = false; dismiss() }.disabled(saving)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(choices.isEmpty ? String(localized: "Add") : String(localized: "Add \(choices.count)")) { add() }
                        .disabled(!canAdd)
                        .accessibilityIdentifier("personal.addSelection")
                }
            }
        }
        .interactiveDismissDisabled(saving)
        .onDisappear { mounted = false }
    }

    private func choice(_ candidate: ListeningCandidate, page captured: SearchPage) -> some View {
        let selected = picked.contains(candidate.id)
        return Button {
            guard mounted, isCurrent, !saving, !loading, !lists.pickerFailed, loaded == loadID,
                  page == captured, shown == captured else { return }
            if picked.remove(candidate.id) != nil {
                choices.removeAll { $0.recordingID == candidate.id }
            } else if choices.count < capacity {
                picked.insert(candidate.id)
                choices.append(candidate.reference)
            }
        } label: {
            HStack(spacing: 12) {
                PersonalSongLine(model: model, context: command.context, reference: candidate.reference,
                                 track: candidate.track, quality: candidate.quality)
                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                    .font(.title2).foregroundStyle(selected ? Prism.orchid : Prism.secondaryText)
                    .accessibilityHidden(true)
            }
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .disabled(saving || (!selected && choices.count >= capacity))
    }

    private var canAdd: Bool {
        mounted && isCurrent && !saving && !loading && loaded == loadID && lists.isReady &&
            !lists.pickerFailed && !choices.isEmpty && choices.count <= capacity
    }

    private func add() {
        guard canAdd else { return }
        let references = choices
        saving = true
        Task {
            guard mounted, isCurrent else { saving = false; return }
            let saved = await lists.submit(.change(.append(references)), using: command)
            if mounted, command.context == model.personalPlaylistContext, lists.browserID == browserID,
               saved || !lists.accepts(command) {
                mounted = false
                dismiss()
            }
            saving = false
        }
    }
}
