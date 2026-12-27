import LibraryStore
import RevAMPedDomain
import SwiftUI

struct MacPersonalSong: View {
    let model: MacAppModel
    let track: Track
    let reference: ListeningRecordingReference
    let quality: AudioQuality?
    var settings = MacSongLabelSettings()

    var body: some View {
        let facts = settings.personalLine(for: track, source: quality)
        let origin = MacPersonalOrigin.name(reference.recordingID)
        HStack(spacing: 12) {
            MacTrackArtwork(model: model, track: track, size: 48, personalReference: reference)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(track.title).font(.headline).lineLimit(1).help(track.title)
                Text("\(track.artist) · \(track.album)").foregroundStyle(.secondary).lineLimit(1)
                Text(facts.isEmpty ? origin : "\(origin) · \(facts)")
                    .font(.caption).foregroundStyle(.secondary).lineLimit(2)
            }
            Spacer(minLength: 0)
        }
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
        .help("\(track.title) — \(track.artist) · \(track.album)")
    }
}

struct MacPersonalPlaylistEditor: View {
    let model: MacAppModel
    let window: UUID
    let ticket: MacPersonalEditorTicket
    @Environment(\.dismiss) private var dismiss
    @FocusState private var nameFocused: Bool
    @State private var title = ""
    @State private var query = ""
    @State private var origin = MacPersonalOrigin.all
    @State private var draft = MacPersonalDraft()
    @FocusState private var draftFocus: UUID?
    @AccessibilityFocusState private var spokenDraftFocus: UUID?
    @State private var pickerRead = UUID()
    @State private var failed = false
    @State private var choices: [ListeningCandidate] = []
    @State private var loaded = false
    @State private var offset = 0
    @State private var rendered: Search?
    @State private var warning = false
    @State private var saving = false
    @State private var reviewing = false

    private var lists: PersonalPlaylists { model.personal.lists }
    private var current: Bool {
        model.personal.accepts(ticket.command, window: window, current: model.personalPlaylistContext)
    }
    private var ready: Bool {
        guard current, !saving, lists.isReady,
              (ticket.mode != .create || ticket.requiresUpgrade == lists.needsUpgrade) else { return false }
        switch ticket.mode {
        case .create: return (try? ListeningCollectionSummary.normalizedTitle(title)) != nil
        case .rename: return ticket.action(title: title, references: [], confirmed: false) != nil
        case .append: return !draft.isEmpty
        }
    }
    private var heading: String {
        switch ticket.mode {
        case .create: "New personal playlist"
        case .append: "Add songs"
        case .rename: "Rename playlist"
        }
    }
    private var saveLabel: String {
        switch ticket.mode {
        case .create: "Create Playlist"
        case .append: "Add Songs"
        case .rename: "Rename"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label(heading, systemImage: "music.note.list")
                .font(.system(.title2, design: .rounded, weight: .bold))
                .accessibilityAddTraits(.isHeader)
            if ticket.mode != .append {
                TextField("Playlist name", text: $title)
                    .textFieldStyle(.roundedBorder)
                    .focused($nameFocused)
                    .accessibilityIdentifier("personal.name")
                if !title.isEmpty, (try? ListeningCollectionSummary.normalizedTitle(title)) == nil {
                    Text("Use a shorter name with no line breaks.").font(.callout).foregroundStyle(.secondary)
                }
            }
            if ticket.mode != .rename {
                musicPicker
                selectionSummary
            }
            if let message = lists.message {
                Label(message, systemImage: "info.circle").font(.callout)
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Text("On this device").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.disabled(saving)
                Button(saveLabel) {
                    if ticket.requiresUpgrade { warning = true } else { commit(confirmed: false) }
                }
                .buttonStyle(.glassProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(!ready)
                .accessibilityIdentifier("personal.commit")
            }
        }
        .privacySensitive()
        .padding(22)
        .frame(minWidth: 400, idealWidth: 470, maxWidth: 640)
        .interactiveDismissDisabled(saving)
        .environment(\.macPlaybackPolicy, .downloadedOnly)
        .task {
            guard current else { return }
            if ticket.mode == .rename { title = ticket.command.list?.title ?? "" }
            nameFocused = ticket.mode != .append
            if ticket.mode != .rename { await refresh() }
        }
        .onChange(of: query) { offset = 0 }
        .onChange(of: origin) { offset = 0 }
        .task(id: search) { await update(search) }
        .alert("Update the library on this device?", isPresented: $warning) {
            Button("Update Library and Create") { commit(confirmed: true) }
                .accessibilityIdentifier("personal.confirmUpgrade")
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Your first personal playlist updates the local library to version 3. Older builds can’t open the updated library. Your music stays on this device.")
        }
    }

    private struct Search: Equatable {
        let query: String
        let origin: MacPersonalOrigin
        let loaded: Bool
        let offset: Int
        let request: UUID
    }
    private var search: Search { .init(query: query, origin: origin, loaded: loaded, offset: offset, request: pickerRead) }

    @ViewBuilder private var musicPicker: some View {
        if reviewing {
            HStack {
                Text("In playlist order").font(.headline)
                Spacer()
                Button("Find Songs") { reviewing = false }
            }
            ScrollView {
                LazyVStack(spacing: 12) {
                    ForEach(Array(draft.items.enumerated()), id: \.element.id) { index, item in
                        HStack {
                            Text((index + 1).formatted()).monospacedDigit().foregroundStyle(.secondary)
                            song(item.song)
                            Button("Remove", systemImage: "minus.circle") {
                                remove(item.id)
                            }
                            .labelStyle(.iconOnly)
                            .focused($draftFocus, equals: item.id)
                            .accessibilityFocused($spokenDraftFocus, equals: item.id)
                            .accessibilityLabel("Remove \(item.song.track.title), song \(index + 1) of \(draft.count)")
                        }
                        .id(item.id)
                    }
                }
            }
            .frame(minHeight: 110, idealHeight: 192, maxHeight: 320)
        } else {
            Picker("Source", selection: $origin) {
                ForEach(MacPersonalOrigin.allCases, id: \.self) { value in Text(value.rawValue).tag(value) }
            }
            .pickerStyle(.segmented).labelsHidden()
            TextField("Search songs, artists, albums or codec", text: $query)
                .textFieldStyle(.roundedBorder)
                .accessibilityIdentifier("personal.pickerSearch")
                .help("Try artist, album or codec filters such as codec:flac")
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 12) {
                    results
                }
                .padding(.vertical, 2)
            }
            .id(offset)
            .frame(minHeight: 110, idealHeight: 192, maxHeight: 320)
            if offset != 0 || choices.count > 100 {
                HStack {
                    Button("Previous Page", systemImage: "chevron.left") { offset = max(0, offset - 100) }
                        .disabled(offset == 0)
                    Spacer()
                    Text("Page \(offset / 100 + 1)").monospacedDigit().foregroundStyle(.secondary)
                    Spacer()
                    Button("Next Page", systemImage: "chevron.right") { offset += 100 }
                        .disabled(choices.count <= 100)
                }
                .disabled(loaded == false || rendered != search || saving)
            }
        }
    }

    @ViewBuilder private var results: some View {
        if failed || lists.pickerFailed {
            VStack(alignment: .leading, spacing: 10) {
                Label("Couldn’t read songs on this device. Your selections are unchanged.",
                      systemImage: "exclamationmark.circle")
                    .fixedSize(horizontal: false, vertical: true)
                Button("Retry") { Task { await refresh() } }
                    .disabled(saving || !lists.isReady)
            }
        } else if !loaded || rendered != search {
            ProgressView("Finding music on this device…")
        } else if MusicSearchQuery(query).isTooLong {
            Text("Shorten your search to see matches.")
        } else if choices.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                Text(lists.candidates.isEmpty ? "Import music in On This Mac, then return to this playlist."
                                              : "No songs match. Try a different source or search.")
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Button("Refresh Songs") { Task { await refresh() } }
            }
        } else {
            ForEach(choices.prefix(100)) { candidate in
                Button {
                    guard current, rendered == search, draft.count < ticket.capacity else { return }
                    draft.append(candidate)
                } label: {
                    HStack {
                        song(candidate)
                        Image(systemName: "plus.circle.fill").foregroundStyle(.tint)
                            .font(.title3).accessibilityHidden(true)
                    }
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .disabled(saving || draft.count >= ticket.capacity)
                .accessibilityLabel("Add \(candidate.track.title) by \(candidate.track.artist), \(MacPersonalOrigin.name(candidate.id))")
                .accessibilityHint("Add again to repeat this song")
            }
        }
    }

    private func song(_ candidate: ListeningCandidate) -> some View {
        MacPersonalSong(model: model, track: candidate.track, reference: candidate.reference, quality: candidate.quality)
    }

    private var selectionSummary: some View {
        HStack {
            Text(draft.count >= ticket.capacity ? "Playlist full" : "\(draft.count) selected")
                .monospacedDigit()
            Spacer()
            if !draft.isEmpty {
                if !reviewing { Button("Review Order") { reviewing = true } }
                Button("Undo Last Add", systemImage: "arrow.uturn.backward") {
                    draft.undoLastAdd()
                    if draft.isEmpty { reviewing = false }
                }
            }
        }
        .disabled(saving)
    }

    private func remove(_ id: UUID) {
        guard current, !saving, draft.items.contains(where: { $0.id == id }) else { return }
        guard let survivor = draft.remove(id) else {
            reviewing = false
            return
        }
        Task { @MainActor in
            await Task.yield()
            guard current, reviewing, draft.items.contains(where: { $0.id == survivor }) else { return }
            draftFocus = survivor
            spokenDraftFocus = survivor
        }
    }

    private func refresh() async {
        guard current, !Task.isCancelled else { return }
        let requested = UUID()
        pickerRead = requested
        failed = false
        loaded = false
        offset = 0
        choices = []
        rendered = nil
        let read = await lists.loadPicker(ticket.command)
        guard current, pickerRead == requested, !Task.isCancelled else { return }
        failed = !read || lists.pickerFailed
        loaded = !failed
    }

    private func update(_ key: Search) async {
        guard key.loaded, current, key == search, !Task.isCancelled else { return }
        if !key.query.isEmpty {
            do { try await Task.sleep(for: .milliseconds(140)) } catch { return }
        }
        let next = await key.origin.matches(lists.candidates, query: key.query, limit: 101, offset: key.offset)
        guard key == search, current, !Task.isCancelled else { return }
        choices = next
        rendered = key
    }

    private func commit(confirmed: Bool) {
        guard ready, let action = ticket.action(title: title, references: draft.references, confirmed: confirmed)
        else { return }
        saving = true
        Task {
            defer { saving = false }
            guard current, await lists.submit(action, using: ticket.command) else { return }
            dismiss()
        }
    }
}
