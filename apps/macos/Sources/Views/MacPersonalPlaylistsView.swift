import LibraryStore
import RevAMPedDomain
import SwiftUI

struct MacPersonalPlaylistsLink: View {
    let open: () -> Void

    var body: some View {
        Button(action: open) {
            HStack(spacing: 16) {
                Image(systemName: "music.note.list")
                    .font(.title.weight(.semibold))
                    .foregroundStyle(.tint)
                    .frame(width: 48, height: 48)
                    .glassEffect(.regular, in: .circle)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text("Personal playlists").font(.title3.bold())
                    Text("Combine imported songs and saved originals. These playlists stay on this device.")
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 4)
                Image(systemName: "chevron.right").foregroundStyle(.secondary).accessibilityHidden(true)
            }
            .padding(16)
            .background(.quaternary.opacity(0.4), in: .rect(cornerRadius: 20))
            .contentShape(.rect(cornerRadius: 20))
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("personal.open")
    }
}

/// Each view visit owns its commands. Another window can explicitly take
/// over the shelf without stopping the independently owned playing queue.
struct MacPersonalPlaylistsView: View {
    let model: MacAppModel
    let context: PersonalPlaylistContext
    let window: UUID
    @Environment(\.openWindow) private var openWindow
    @State private var query = ""
    @State private var editor: MacPersonalEditorTicket?
    @State private var removing: PersonalPlaylistCommand?
    @State private var replacing: MacPersonalRequest?
    @State private var rows: [MacPersonalRow] = []
    @State private var rendered: MacPersonalFilter?
    @State private var failed: MacPersonalFilter?
    @State private var opening = true

    private var host: MacPersonalListening { model.personal }
    private var lists: PersonalPlaylists { host.lists }
    private var visible: Bool {
        model.personalPlaylistContext == context && host.window == window && lists.browserID == window && lists.context == context
    }

    private var filter: MacPersonalFilter {
        .init(visit: lists.visit, revision: lists.selected?.summary.revision, query: query,
              ready: visible && lists.isReady && editor == nil)
    }

    var body: some View {
        Group {
            if visible {
                shelf
            } else if opening {
                ProgressView("Opening personal playlists…")
            } else if model.personalPlaylistContext == context {
                ContentUnavailableView {
                    Label("Personal playlists", systemImage: "music.note.list")
                } description: {
                    Text(host.editorWindow == nil
                         ? "Opening here closes the playlist view in the other window."
                         : "A playlist draft is open in another window. Save or cancel that draft before switching.")
                } actions: {
                    Button("Open Here") { Task { await reload(takeOwnership: true) } }
                        .disabled(host.editorWindow != nil || lists.isWorking)
                }
            }
        }
        .privacySensitive()
        .task { await reload() }
        .onDisappear { host.leave(window) }
        .onChange(of: host.window) { if !visible { reset() } }
        .onChange(of: lists.visit) { reset() }
        .onChange(of: query) { replacing = nil }
        .sheet(item: $editor, onDismiss: { host.finishEditor(window: window) }) { ticket in
            if visible, lists.accepts(ticket.command) {
                MacPersonalPlaylistEditor(model: model, window: window, ticket: ticket)
            }
        }
        .alert("Delete this personal playlist?", isPresented: presented($removing), presenting: removing) { command in
            Button("Delete Playlist", role: .destructive) { submit(.delete, using: command) }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("This removes the playlist on this device. Your music files stay in the library.")
        }
        .alert("Replace the queue?", isPresented: presented($replacing), presenting: replacing) { request in
            Button(request.restoresPaused ? "Restore Paused" : "Play Playlist") { dispatch(request, confirmed: true) }
            Button("Cancel", role: .cancel) {}
        } message: { request in
            if lists.queueConflict == .reviewed {
                Text(request.restoresPaused
                     ? "Restore the changed saved queue paused and discard unsaved changes to the current queue."
                     : "After verification, this playlist will replace the current queue and the changed saved queue.")
            } else {
                Text(request.restoresPaused
                     ? "Restore your previous personal queue and leave it paused."
                     : "All songs will be checked first. Playback starts at the selected song in playlist order.")
            }
        }
        .accessibilityIdentifier("personal.playlists")
    }

    private func presented<Value>(_ binding: Binding<Value?>) -> Binding<Bool> {
        Binding(get: { binding.wrappedValue != nil }, set: { if !$0 { binding.wrappedValue = nil } })
    }

    private func reset() {
        host.finishEditor(window: window)
        editor = nil
        removing = nil
        replacing = nil
        query = ""
        rows = []
        rendered = nil
        failed = nil
    }

    private func reload(refresh: Bool = false, takeOwnership: Bool = false) async {
        guard context == model.personalPlaylistContext, !Task.isCancelled else { return }
        opening = true
        await model.openPersonalPlaylists(context, window: window, refresh: refresh, takeOwnership: takeOwnership)
        opening = false
    }

    private var shelf: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 16) {
                heading
                if let message = lists.message {
                    Label(message, systemImage: "info.circle")
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let conflict = lists.queueConflict {
                    Label(conflict == .needsRefresh
                          ? "The saved queue changed. Refresh to review it."
                          : "Your saved queue changed. Restore it or choose a playlist to replace it. Playback can continue.",
                          systemImage: "externaldrive.badge.exclamationmark")
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("personal.queueConflict")
                } else if lists.queueSaveFailed || host.saveError {
                    Label("Couldn’t save your current listening position.", systemImage: "exclamationmark.triangle")
                        .fixedSize(horizontal: false, vertical: true)
                }
                if lists.selected != nil || !lists.summaries.isEmpty {
                    TextField(lists.selected == nil ? "Find a playlist" : "Find a song in this playlist", text: $query)
                        .textFieldStyle(.roundedBorder)
                        .accessibilityIdentifier("personal.search")
                }
                if MusicSearchQuery(query).isTooLong {
                    Text("Shorten your search to see matches.").foregroundStyle(.secondary)
                } else if let snapshot = lists.selected {
                    detail(snapshot)
                } else if lists.isReady || (lists.isWorking && !lists.summaries.isEmpty) {
                    gallery
                }
            }
            .padding(24)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            MacPersonalProgress(lists: lists) { visible }
        }
        .task(id: filter) { await updateRows(filter) }
        .environment(\.macPlaybackPolicy, .downloadedOnly)
    }

    private var heading: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Label("On this device", systemImage: "internaldrive")
                    .font(.subheadline.weight(.medium)).foregroundStyle(.secondary)
                Spacer()
                Button("Refresh", systemImage: "arrow.clockwise") {
                    Task { if visible { await reload(refresh: true) } }
                }
                .labelStyle(.iconOnly)
                .help("Refresh playlists and return to the gallery")
                .disabled(lists.isWorking)
            }
            Text(lists.selected?.summary.title ?? "Personal playlists")
                .font(.system(.largeTitle, design: .rounded, weight: .bold))
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
            if let snapshot = lists.selected {
                controls(snapshot)
            } else {
                Text("Combine imported songs and saved originals. These playlists stay on this device.")
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                if lists.savedQueueUnavailable {
                    Label("Your saved queue needs originals outside the available library. Choose the matching library or restore the files, then refresh.",
                          systemImage: "exclamationmark.circle")
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("personal.savedQueueUnavailable")
                }
                ViewThatFits(in: .horizontal) {
                    HStack { galleryActions }.fixedSize()
                    VStack(alignment: .leading) { galleryActions }
                }
            }
        }
    }

    @ViewBuilder private var galleryActions: some View {
        if let command = lists.command() {
            Button("New Playlist", systemImage: "plus") { edit(.create, using: command) }
                .buttonStyle(.glassProminent)
                .accessibilityIdentifier("personal.create")
        }
        if model.transport.isPersonalQueue && lists.queueConflict == nil && !model.transport.queueEntries.isEmpty {
            Button("Show Now Playing", systemImage: "play.rectangle") {
                guard visible, model.transport.isPersonalQueue, !model.transport.queueEntries.isEmpty else { return }
                openWindow(id: "now-playing")
            }
            .buttonStyle(.glass)
            .accessibilityIdentifier("personal.currentQueue")
        } else if let restore = lists.resumeCommand() {
            Button(lists.hasSavedSelection ? "Resume saved queue" : "Open saved queue", systemImage: "clock.arrow.circlepath") { request(restore) }
                .buttonStyle(.glass)
                .help("Restore your previous personal queue without starting playback")
                .accessibilityIdentifier("personal.resume")
        }
    }

    @ViewBuilder private var gallery: some View {
        let search = MusicSearchQuery(query)
        let matches = lists.summaries.filter { search.isEmpty || search.matches(playlistTitle: $0.title) }
        if matches.isEmpty {
            Text(search.isEmpty ? "Create your first playlist to keep favorite songs together."
                                : "No playlist names match this search.")
                .foregroundStyle(.secondary)
        } else {
            let command = lists.command()
            ForEach(matches) { list in
                Button {
                    Task {
                        guard let command, accepts(command) else { return }
                        await lists.show(list, in: context)
                    }
                } label: {
                    HStack(spacing: 14) {
                        MacArtwork(seed: list.title, size: 56)
                            .clipShape(.rect(cornerRadius: 10)).accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(list.title).font(.headline).lineLimit(2).help(list.title)
                            Text(list.count == 1 ? "1 song" : "\(list.count) songs").foregroundStyle(.secondary)
                        }
                        Spacer()
                        Image(systemName: "chevron.right").foregroundStyle(.secondary).accessibilityHidden(true)
                    }
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .disabled(command == nil)
                Divider()
            }
        }
    }

    @ViewBuilder private func controls(_ snapshot: ListeningCollectionSnapshot) -> some View {
        if let command = lists.command() {
            let first = snapshot.rows.first.flatMap { lists.command(for: $0.id) }
            ViewThatFits(in: .horizontal) {
                HStack { detailActions(snapshot, command: command, first: first) }.fixedSize()
                VStack(alignment: .leading) { detailActions(snapshot, command: command, first: first) }
            }
        }
        let missing = snapshot.rows.lazy.filter { $0.availability != .ready }.count
        if missing > 0 {
            Label("\(missing) of \(snapshot.rows.count) unavailable. Restore the originals or remove those rows to play.",
                  systemImage: "exclamationmark.circle")
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder private func detailActions(_ snapshot: ListeningCollectionSnapshot,
                                            command: PersonalPlaylistCommand, first: PersonalPlaylistCommand?) -> some View {
        Button("Play Playlist", systemImage: "play.fill") { if let first { request(first) } }
            .buttonStyle(.glassProminent).disabled(!snapshot.canPlayAll || first == nil)
            .accessibilityIdentifier("personal.play")
        Button("Add Songs", systemImage: "plus") { edit(.append, using: command) }.buttonStyle(.glass)
        Button("Undo", systemImage: "arrow.uturn.backward") { submit(.change(.undo), using: command) }
            .disabled(!snapshot.summary.canUndo)
        Menu("More", systemImage: "ellipsis.circle") {
            Button("Rename Playlist") { edit(.rename, using: command) }
            Button("Delete Playlist", role: .destructive) { if accepts(command) { removing = command } }
        }
        .fixedSize()
    }

    // Keep the scroll position while commands are temporarily unavailable.
    // Only rows from this exact visit, revision and search can stay visible.
    private var hasCurrentRows: Bool {
        let key = filter
        guard let rendered else { return false }
        return rendered == key || (lists.isWorking && visible && rendered.ready &&
            rendered.visit == key.visit && rendered.revision == key.revision && rendered.query == key.query)
    }

    @ViewBuilder private func detail(_ snapshot: ListeningCollectionSnapshot) -> some View {
        if snapshot.rows.isEmpty {
            Text("Add songs to start your playlist.").foregroundStyle(.secondary)
        } else if failed == filter {
            Label("Couldn’t read songs on this device.", systemImage: "exclamationmark.circle")
            Button("Retry") { Task { if visible { await updateRows(filter) } } }
        } else if !hasCurrentRows {
            if filter.ready { ProgressView("Finding songs…") }
            else if lists.isWorking { Text("Results will update when this check ends.").foregroundStyle(.secondary) }
        } else if rows.isEmpty {
            Text("No available songs match this search.").foregroundStyle(.secondary)
        } else {
            let playable = snapshot.canPlayAll
            ForEach(rows) { row in
                song(row, in: snapshot, playable: playable)
            }
        }
    }

    private func song(_ item: MacPersonalRow, in snapshot: ListeningCollectionSnapshot, playable: Bool) -> some View {
        let command = lists.command(for: item.id)
        let occurrence = "Song \(item.number) of \(snapshot.rows.count)"
        let searchable = MusicSearchQuery(query).isEmpty
        return HStack(spacing: 12) {
            Text(item.number.formatted()).monospacedDigit().foregroundStyle(.secondary).accessibilityHidden(true)
            if let track = item.row.track, let reference = item.row.reference {
                Button {
                    if let command { request(command) }
                } label: {
                    MacPersonalSong(model: model, track: track, reference: reference, quality: item.quality)
                }
                .buttonStyle(.plain)
                .disabled(!playable || command == nil)
                .accessibilityLabel("\(occurrence), \(track.title) by \(track.artist), \(MacPersonalOrigin.name(reference.recordingID))")
                .accessibilityHint("Play the whole playlist starting at this song")
            } else {
                Label(item.unavailable, systemImage: "lock.fill").foregroundStyle(.secondary)
                    .accessibilityLabel("\(occurrence), \(item.unavailable)")
                Spacer()
            }
            Menu("Song Options", systemImage: "ellipsis.circle") {
                if let command {
                    Button("Move Up") { move(item, -1, snapshot, command) }
                        .disabled(!searchable || item.number == 1)
                    Button("Move Down") { move(item, 1, snapshot, command) }
                        .disabled(!searchable || item.number == snapshot.rows.count)
                    Divider()
                    Button("Remove from Playlist", role: .destructive) {
                        submit(.change(.remove(item.id)), using: command)
                    }
                }
            }
            .labelStyle(.iconOnly).menuIndicator(.hidden).fixedSize().disabled(command == nil)
            .accessibilityLabel("Options for \(occurrence)")
            .help(searchable ? "Move or remove this song" : "Clear the search to move songs")
        }
        .padding(.vertical, 2)
    }

    private func updateRows(_ key: MacPersonalFilter) async {
        guard key.ready, visible, let snapshot = lists.selected, let command = lists.command(),
              key == filter, !Task.isCancelled else { return }
        failed = nil
        if !key.query.isEmpty {
            do { try await Task.sleep(for: .milliseconds(140)) } catch { return }
        }
        if lists.candidates.isEmpty || lists.pickerFailed {
            let loaded = await lists.loadPicker(command)
            guard key == filter, accepts(command), !Task.isCancelled else { return }
            if !loaded || lists.pickerFailed {
                rows = []
                failed = key
                return
            }
        }
        guard key == filter, accepts(command), !Task.isCancelled else { return }
        let next = await MacPersonalRow.filtered(snapshot, candidates: lists.candidates, query: key.query)
        guard key == filter, accepts(command), !Task.isCancelled else { return }
        rows = next
        rendered = key
    }

    private func accepts(_ command: PersonalPlaylistCommand) -> Bool {
        host.accepts(command, window: window, current: model.personalPlaylistContext)
    }

    private func edit(_ mode: MacPersonalEditorTicket.Mode, using command: PersonalPlaylistCommand) {
        guard host.beginEditor(command, window: window, current: model.personalPlaylistContext) else { return }
        editor = .init(command: command, mode: mode, requiresUpgrade: mode == .create && lists.needsUpgrade)
    }

    private func move(_ item: MacPersonalRow, _ offset: Int, _ snapshot: ListeningCollectionSnapshot,
                      _ command: PersonalPlaylistCommand) {
        guard MusicSearchQuery(query).isEmpty, let edit = MacPersonalRow.move(item.id, offset: offset, in: snapshot) else { return }
        submit(.change(edit), using: command)
    }

    private func submit(_ action: PersonalPlaylists.Action, using command: PersonalPlaylistCommand) {
        Task {
            guard accepts(command) else { return }
            await lists.submit(action, using: command)
        }
    }

    private func request(_ command: PersonalPlaylistCommand) {
        guard let request = host.request(command, window: window, current: model.personalPlaylistContext,
                                         stamp: model.personalQueueStamp) else { return }
        guard lists.queueConflict != .needsRefresh else { return }
        if model.transport.queueEntries.isEmpty && lists.queueConflict == nil { dispatch(request) }
        else { replacing = request }
    }

    private func dispatch(_ request: MacPersonalRequest, confirmed: Bool = false) {
        guard accepts(request.command) else {
            if visible, lists.visit == request.command.visit { lists.message = "The queue changed. Refresh and try again." }
            return
        }
        var command = request
        command.resolvingConflict = confirmed && lists.queueConflict == .reviewed
        model.playPersonalQueue(command)
    }
}

/// The pinned progress control is independent of the disabled row actions.
/// Only the current window can inspect counts or cancel the captured check.
private struct MacPersonalProgress: View {
    let lists: PersonalPlaylists
    let ownsWindow: () -> Bool

    var body: some View {
        if lists.isWorking && ownsWindow() {
            if let check = lists.verification {
                HStack(spacing: 16) {
                    status(check)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("personal.verification")
                    Button("Cancel", role: .cancel) {
                        guard ownsWindow(), lists.verification?.id == check.id else { return }
                        lists.cancelVerification(check.id)
                    }
                    .buttonStyle(.glass)
                    .fixedSize()
                    .keyboardShortcut(.cancelAction)
                    .help("Stop checking originals and keep the current queue")
                    .accessibilityLabel("Cancel checking originals")
                    .accessibilityHint("Keeps the current queue.")
                    .accessibilityIdentifier("personal.cancelVerification")
                }
                .padding(.horizontal, 24)
                .padding(.vertical, 12)
                .background(.bar)
            } else {
                ProgressView("Checking the library…").controlSize(.small)
                    .frame(maxWidth: .infinity).padding(.vertical, 8).background(.bar)
            }
        }
    }

    @ViewBuilder private func status(_ check: PersonalPlaylists.Verification) -> some View {
        if check.total > 0 {
            let count = check.total == 1
                ? Text("\(check.completed) of 1 original checked")
                : Text("\(check.completed) of \(check.total) originals checked")
            VStack(alignment: .leading, spacing: 6) {
                count.font(.body.weight(.medium)).monospacedDigit().accessibilityHidden(true)
                ProgressView(value: Double(check.completed), total: Double(check.total))
                    .progressViewStyle(.linear)
                    .accessibilityLabel("Checking originals for playback")
                    .accessibilityValue(count)
            }
        } else {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small).accessibilityHidden(true)
                Text("Counting originals…").font(.body.weight(.medium))
            }
        }
    }
}
