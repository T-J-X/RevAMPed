import AppKit
import Foundation
import LibraryStore
import Observation
import RevAMPedDomain
import SwiftUI

/// View request state only; the Model retains the one actual producer/player authority.
@MainActor @Observable
private final class MacDownloadedPlaylistViewActions {
    private(set) var isWorking = false
    private(set) var message: String?
    @ObservationIgnored private var task: Task<Void, Never>?
    private var request = UUID()
    private var mounted = false

    func mount() { mounted = true }
    func retire() {
        mounted = false; request = UUID(); task = nil; isWorking = false; message = nil
        // Leaving a browser does not cancel a user-requested background download.
        // Its whole handle, context retirement and explicit Cancel remain Model-owned.
    }
    func runQueue(model: MacAppModel, context: MacDownloadedPlaylistContext, snapshot: DownloadedPlaylistSnapshot,
                  revision: UUID, allIDs: Set<UUID>, selected: Set<UUID>?,
                  work: @escaping @MainActor (MacPersonalQueueStamp, UUID) async throws -> Void) {
        guard mounted, task == nil, model.matchesDownloadedPlaylistContext(context) else { return }
        let request: UUID
        do {
            request = try model.reserveSavedPlaylistCheck(snapshot, in: context,
                revision: revision, allIDs: allIDs, selected: selected)
        } catch let error as MacDownloadedPlaylistError {
            message = error.errorDescription
            return
        } catch { return }
        let stamp = model.personalQueueStamp
        run(model: model, context: context, reportCancellation: false) {
            try await work(stamp, request)
        }
    }

    func run(model: MacAppModel, context: MacDownloadedPlaylistContext,
             success: String? = nil, reportCancellation: Bool = true,
             work: @escaping @MainActor () async throws -> Void) {
        guard mounted, model.matchesDownloadedPlaylistContext(context), task == nil else { return }
        let owner = UUID(); request = owner; isWorking = true; message = nil
        task = Task { @MainActor [self] in
            defer { if request == owner { task = nil; isWorking = false } }
            do {
                try await work()
                guard mounted, request == owner, model.matchesDownloadedPlaylistContext(context) else { return }
                message = success
            } catch {
                guard mounted, request == owner, model.matchesDownloadedPlaylistContext(context) else { return }
                if error is CancellationError {
                    // A later queue action in another window can supersede a
                    // check without changing the saved copy or the library.
                    if reportCancellation { message = "The action was cancelled. Check the current saved copy in Downloads." }
                } else if let error = error as? MacDownloadedPlaylistError { message = error.errorDescription }
                else if let error = error as? LibraryStoreError { message = error.errorDescription }
                else { message = "The saved copy could not be updated. Try again when your library is available." }
            }
        }
    }
}

/// Only a reviewed detail can request a fresh, matching saved copy.
struct MacDownloadedPlaylistCaptureButton: View {
    let model: MacAppModel
    let playlist: MusicPlaylist
    let review: MacPlaylistSaveReview
    let context: MacDownloadedPlaylistContext
    @State private var actions = MacDownloadedPlaylistViewActions()

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button("Download Saved Copy", systemImage: "arrow.down.circle") {
                actions.run(model: model, context: context, success: "Saved in Downloads → Playlists.") {
                    _ = try await model.captureDownloadedPlaylist(playlist, review: review, expectedContext: context)
                }
            }
            .buttonStyle(.glass)
            .disabled(actions.isWorking || !model.canDownload || !model.matchesDownloadedPlaylistContext(context))
            .help("Save the entire playlist in its Plex order, including repeated songs, and download its Original recordings. Later Plex edits do not replace this copy.")
            .accessibilityIdentifier("download-playlist-copy-" + playlist.id.key)
            if let message = actions.message { MacDownloadedPlaylistNotice(message: message) }
        }
        .onAppear { actions.mount() }
        .onDisappear { actions.retire() }
        .id(context.id)
    }
}

struct MacDownloadedMusicDestinationHeader: View {
    let model: MacAppModel
    @Binding var viewMode: String
    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .bottom, spacing: 18) {
                MacDestinationHeading(title: "Downloads", subtitle: "Originals and saved playlists on this Mac", symbol: "arrow.down.circle")
                Spacer(minLength: 12)
                MacDownloadedMusicDestinationControls(model: model, viewMode: $viewMode)
            }
            VStack(alignment: .leading, spacing: 16) {
                MacDestinationHeading(title: "Downloads", subtitle: "Originals and saved playlists on this Mac", symbol: "arrow.down.circle")
                MacDownloadedMusicDestinationControls(model: model, viewMode: $viewMode)
            }
        }
    }
}

private struct MacDownloadedMusicDestinationControls: View {
    let model: MacAppModel
    @Binding var viewMode: String
    private var picker: some View {
        Picker("Browse downloads", selection: $viewMode) {
            Text("Albums").tag("albums")
            Text("Artists").tag("artists")
            Text("Songs").tag("songs")
            Text("Playlists").tag("playlists")
        }.labelsHidden()
    }

    var body: some View {
        HStack(spacing: 12) {
            ViewThatFits(in: .horizontal) {
                picker.pickerStyle(.segmented).fixedSize()
                picker.pickerStyle(.menu)
            }
            MacDownloadedPlaylistTransferButton(model: model)
        }
    }
}

struct MacDownloadedPlaylistShelf: View {
    let model: MacAppModel
    let query: String
    let clearSearch: () -> Void
    let browsePlaylists: () -> Void
    let open: (String, MacDownloadedPlaylistContext) -> Void
    @State private var cards: [MacDownloadedPlaylistCard] = []
    @State private var filtered = MacOrderedSearch<DownloadedPlaylistSnapshot>()
    @State private var readiness: MacDownloadedPlaylistReadiness = .all
    @State private var newestFirst = true
    @State private var actions = MacDownloadedPlaylistViewActions()

    private var context: MacDownloadedPlaylistContext? { model.captureDownloadedPlaylistContext() }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            MacDownloadedPlaylistShelfControls(model: model, context: context, readiness: $readiness,
                newestFirst: $newestFirst, actions: actions)
            .padding(.horizontal, 28).padding(.bottom, 16)
            if let error = actions.message ?? model.downloadedPlaylistError {
                MacDownloadedPlaylistNotice(message: error).padding(.horizontal, 28).padding(.bottom, 12)
            }
            if let context, model.downloadedPlaylistPresentationContext == context {
                if filtered.isSearching {
                    ProgressView("Searching saved playlists…").frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if cards.isEmpty, !model.canRequestOfflineOriginals, model.downloadedPlaylistSnapshots.isEmpty,
                   query.isEmpty, readiness == .all {
                    MacOfflineEmptyState(model: model, title: "No saved playlists")
                } else if cards.isEmpty {
                    MacDownloadedPlaylistShelfEmpty(isFiltered: !query.isEmpty || readiness != .all,
                        hasSavedCopies: !model.downloadedPlaylistSnapshots.isEmpty, clearSearch: {
                            readiness = .all; clearSearch()
                        }, browsePlaylists: {
                            guard model.matchesDownloadedPlaylistContext(context) else { return }
                            browsePlaylists()
                        })
                } else {
                    ScrollView {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 170, maximum: 245), spacing: 22)], alignment: .leading, spacing: 26) {
                            ForEach(cards) { card in
                                MacDownloadedPlaylistCardView(model: model, card: card, context: context) {
                                    guard model.matchesDownloadedPlaylistContext(context) else { return }
                                    open(card.id, context)
                                }
                            }
                        }.padding(.horizontal, 28).padding(.bottom, 28)
                    }
                }
            } else if model.isLoadingDownloadedPlaylists {
                ProgressView("Opening saved playlists…").frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                MacOfflineEmptyState(model: model, title: "Choose a library in Settings")
            }
        }
        .accessibilityIdentifier("downloaded-playlist-shelf")
        .onAppear { actions.mount() }
        .onDisappear { filtered.retire(); actions.retire() }
        .task(id: context?.id) {
            guard let context else { return }
            try? await model.refreshDownloadedPlaylists(expectedContext: context)
        }
        .onChange(of: model.downloadedPlaylistRevision, initial: true) { _, _ in rebuild() }
        .onChange(of: query) { _, _ in rebuild() }
        .onChange(of: readiness) { _, _ in rebuild() }
        .onChange(of: newestFirst) { _, _ in rebuild() }
    }

    private func rebuild() {
        guard let context, model.downloadedPlaylistPresentationContext == context else {
            filtered.retire()
            cards = []
            return
        }
        let ordered = model.downloadedPlaylistSnapshots.filter { snapshot in
            let ready = snapshot.availableOccurrenceCount == snapshot.totalOccurrenceCount
            guard readiness == .all || (readiness == .ready ? ready : !ready) else { return false }
            return true
        }.sorted {
            if $0.collection.savedAt == $1.collection.savedAt { return $0.id < $1.id }
            return newestFirst ? $0.collection.savedAt > $1.collection.savedAt : $0.collection.savedAt < $1.collection.savedAt
        }
        filtered.update(ordered, term: query, accepts: { snapshot, query in
            query.matches(playlistTitle: snapshot.collection.title)
                || snapshot.occurrences.contains { query.matches($0.track) }
        }, didFinish: { selected in
            guard model.matchesDownloadedPlaylistContext(context) else { return }
            cards = selected.map(MacDownloadedPlaylistCard.init)
        })
    }
}

private struct MacDownloadedPlaylistShelfControls: View {
    let model: MacAppModel
    let context: MacDownloadedPlaylistContext?
    @Binding var readiness: MacDownloadedPlaylistReadiness
    @Binding var newestFirst: Bool
    let actions: MacDownloadedPlaylistViewActions
    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) {
                MacDownloadedPlaylistReadinessPicker(readiness: $readiness)
                Spacer(minLength: 8)
                MacDownloadedPlaylistShelfMenus(model: model, context: context, newestFirst: $newestFirst, actions: actions)
            }
            VStack(alignment: .leading, spacing: 12) {
                MacDownloadedPlaylistReadinessPicker(readiness: $readiness)
                MacDownloadedPlaylistShelfMenus(model: model, context: context, newestFirst: $newestFirst, actions: actions)
            }
        }
    }
}

private struct MacDownloadedPlaylistReadinessPicker: View {
    @Binding var readiness: MacDownloadedPlaylistReadiness
    var body: some View {
        Picker("Saved playlist availability", selection: $readiness) {
            ForEach(MacDownloadedPlaylistReadiness.allCases) { value in Text(value.rawValue).tag(value) }
        }.pickerStyle(.segmented).frame(maxWidth: 260)
    }
}

private struct MacDownloadedPlaylistShelfMenus: View {
    let model: MacAppModel
    let context: MacDownloadedPlaylistContext?
    @Binding var newestFirst: Bool
    let actions: MacDownloadedPlaylistViewActions
    var body: some View {
        HStack(spacing: 12) {
            Menu("Sort", systemImage: "arrow.up.arrow.down") {
                Button("Newest First") { newestFirst = true }
                Button("Oldest First") { newestFirst = false }
            }.buttonStyle(.glass).accessibilityLabel("Sort Saved Playlists")
            Button("Refresh Saved Copies", systemImage: "arrow.clockwise") {
                guard let context else { return }
                actions.run(model: model, context: context) { try await model.refreshDownloadedPlaylists(expectedContext: context) }
            }.buttonStyle(.glass).disabled(context == nil || model.isLoadingDownloadedPlaylists || actions.isWorking)
        }
    }
}

private enum MacDownloadedPlaylistReadiness: String, CaseIterable, Identifiable {
    case all = "All", ready = "Ready", partial = "Partial"
    var id: Self { self }
}

private struct MacDownloadedPlaylistCard: Identifiable {
    let id: String
    let title: String
    let count: Int
    let available: Int
    let originals: Int
    let savedAt: Date
    let covers: [Track]
    init(_ snapshot: DownloadedPlaylistSnapshot) {
        id = snapshot.id; title = snapshot.collection.title; count = snapshot.totalOccurrenceCount
        available = snapshot.availableOccurrenceCount; originals = snapshot.availableOriginalCount
        savedAt = snapshot.collection.savedAt
        var seen: Set<MediaID> = []
        covers = Array(snapshot.occurrences.lazy.map(\.track).filter { seen.insert($0.id).inserted }.prefix(4))
    }
}

private struct MacDownloadedPlaylistCardView: View {
    let model: MacAppModel
    let card: MacDownloadedPlaylistCard
    let context: MacDownloadedPlaylistContext
    let open: () -> Void

    var body: some View {
        Button(action: open) {
            VStack(alignment: .leading, spacing: 10) {
                MacDownloadedPlaylistArtwork(model: model, tracks: card.covers, context: context, size: 200)
                    .aspectRatio(1, contentMode: .fit).accessibilityHidden(true)
                Text(card.title).font(.system(size: 17, weight: .semibold)).lineLimit(2)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Label(card.available == card.count ? "Ready" : "Partial",
                      systemImage: card.available == card.count ? "checkmark.circle" : "circle.lefthalf.filled")
                    .font(.caption.weight(.medium)).foregroundStyle(card.available == card.count ? MacPalette.action : Color.secondary)
                Text("\(card.available) of \(card.count) saved occurrences · \(card.originals) Originals")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Text(card.savedAt, format: .dateTime.month().day().year()).font(.caption).foregroundStyle(.secondary)
            }.contentShape(.rect)
        }
        .buttonStyle(.plain)
        .help("Open \(card.title), including its unavailable songs")
        .accessibilityLabel("\(card.title), \(card.available) of \(card.count) saved occurrences available")
        .accessibilityIdentifier("downloaded-playlist-card-" + card.id)
    }
}

/// One quiet route to offline options. Only Settings explains provider eligibility.
struct MacOfflineEmptyState: View {
    let model: MacAppModel
    let title: String
    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: "arrow.down.circle")
                .font(.largeTitle)
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            Text(title)
                .font(.title2.weight(.semibold))
                .accessibilityAddTraits(.isHeader)
            Text("Saved copies stay with their library. See offline listening options in Settings.")
                .font(.callout).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: 360)
            MacConnectedServicesLink(model: model).buttonStyle(.glass)
        }
        .multilineTextAlignment(.center)
        .padding(28)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityIdentifier("downloads-empty")
    }
}

private struct MacDownloadedPlaylistShelfEmpty: View {
    let isFiltered: Bool
    let hasSavedCopies: Bool
    let clearSearch: () -> Void
    let browsePlaylists: () -> Void
    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: isFiltered ? "magnifyingglass" : "music.note.list").font(.system(size: 42)).foregroundStyle(MacPalette.orchid)
            Text(isFiltered ? "No saved playlists match" : "Keep a playlist for later").font(.title2.weight(.semibold))
            Text(isFiltered ? "Search playlist names, songs, artists or albums, or show all saved copies."
                 : "Open a Plex playlist and choose Download Saved Copy. Local playlists are available separately in Playlists. Saved copies keep their order and repeats, including songs still waiting for an Original.")
                .foregroundStyle(.secondary).multilineTextAlignment(.center).frame(maxWidth: 470)
                .fixedSize(horizontal: false, vertical: true)
            if isFiltered || hasSavedCopies {
                Button("Show All Saved Playlists", action: clearSearch).buttonStyle(.glass)
            } else {
                Button("Open Playlists", systemImage: "music.note.list", action: browsePlaylists)
                    .buttonStyle(.glass)
                    .accessibilityIdentifier("downloaded-playlist-open-source-playlists")
            }
        }.padding(28).frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// Every table row has the persisted occurrence UUID; sort/filter never replace saved order.
private struct MacDownloadedPlaylistRow: Identifiable, Sendable {
    let id: UUID
    let position: Int
    let track: Track
    let available: Bool
}

private enum MacDownloadedPlaylistRowOrder: String, CaseIterable, Identifiable, Sendable {
    case saved = "Saved Order", title = "Song", artist = "Artist", album = "Album"
    var id: Self { self }
}

/// A table and its visible IDs are published together. A search can reuse the
/// sorted rows, but a saved-copy refresh must rebuild from the new revision.
private struct MacDownloadedPlaylistRows: Sendable {
    struct Request: Equatable, Sendable {
        let revision: UUID
        let order: MacDownloadedPlaylistRowOrder
        let query: String
    }
    let request: Request
    let ordered: [MacDownloadedPlaylistRow]
    let allIDs: Set<UUID>
    let rows: [MacDownloadedPlaylistRow]
    let visibleIDs: Set<UUID>
    let exceedsSearchLimit: Bool

    @concurrent static func prepare(_ snapshot: DownloadedPlaylistSnapshot, request: Request,
                                    previous: Self?) async -> Self? {
        var ordered: [MacDownloadedPlaylistRow] = []
        let allIDs: Set<UUID>
        if let previous, previous.request.revision == request.revision, previous.request.order == request.order {
            ordered = previous.ordered
            allIDs = previous.allIDs
        } else {
            ordered.reserveCapacity(snapshot.totalOccurrenceCount)
            for (index, occurrence) in snapshot.occurrences.enumerated() {
                if index.isMultiple(of: 128), Task.isCancelled { return nil }
                ordered.append(.init(id: occurrence.id, position: index + 1, track: occurrence.track,
                                     available: snapshot.availableOccurrenceIDs.contains(occurrence.id)))
            }
            allIDs = Set(ordered.map(\.id))
            if request.order != .saved {
                ordered.sort { lhs, rhs in
                    let left: String, right: String
                    switch request.order {
                    case .saved: return lhs.position < rhs.position
                    case .title: left = lhs.track.title; right = rhs.track.title
                    case .artist: left = lhs.track.artist; right = rhs.track.artist
                    case .album: left = lhs.track.album; right = rhs.track.album
                    }
                    let comparison = left.localizedStandardCompare(right)
                    return comparison == .orderedSame ? lhs.position < rhs.position : comparison == .orderedAscending
                }
            }
        }
        guard !Task.isCancelled else { return nil }
        let term = MusicSearchQuery(request.query)
        var visible = [MacDownloadedPlaylistRow]()
        if term.isEmpty {
            visible = ordered
        } else if !term.isTooLong {
            for (index, row) in ordered.enumerated() {
                if index.isMultiple(of: 128), Task.isCancelled { return nil }
                if term.matches(row.track) { visible.append(row) }
            }
        }
        return .init(request: request, ordered: ordered, allIDs: allIDs, rows: visible,
                     visibleIDs: term.isEmpty ? allIDs : Set(visible.map(\.id)), exceedsSearchLimit: term.isTooLong)
    }
}

struct MacDownloadedPlaylistDetail: View {
    let model: MacAppModel
    let collectionID: String
    let context: MacDownloadedPlaylistContext
    @State private var selection: Set<UUID> = []
    @State private var query = ""
    @State private var order: MacDownloadedPlaylistRowOrder = .saved
    @State private var projection: MacDownloadedPlaylistRows?

    private func tableSelection(_ display: MacDownloadedPlaylistRows) -> Binding<Set<UUID>> {
        let visible = display.visibleIDs
        return Binding(get: { selection.intersection(visible) }, set: { proposed in
            guard display.request == request else { return }
            selection = MacDevicePlaylistSelection.preservingHidden(
                proposed.intersection(visible), previous: selection, visible: visible)
        })
    }
    @State private var actions = MacDownloadedPlaylistViewActions()
    @State private var confirmsRemoval = false

    private var snapshot: DownloadedPlaylistSnapshot? {
        guard model.matchesDownloadedPlaylistContext(context), model.downloadedPlaylistPresentationContext == context else { return nil }
        return model.downloadedPlaylistSnapshots.first { $0.id == collectionID }
    }

    private var request: MacDownloadedPlaylistRows.Request {
        .init(revision: model.downloadedPlaylistRevision, order: order, query: query)
    }

    var body: some View {
        let requested = request
        let display = projection?.request == requested ? projection : nil
        VStack(alignment: .leading, spacing: 0) {
            if let snapshot {
                MacDownloadedPlaylistDetailHeader(model: model, snapshot: snapshot, context: context)
                Divider()
                MacDownloadedPlaylistDetailActions(model: model, context: context, snapshot: snapshot,
                    revision: requested.revision, allIDs: display?.allIDs ?? [], selection: selection, actions: actions, remove: { confirmsRemoval = true })
                    .disabled(display == nil)
                    .padding(.horizontal, 24).padding(.vertical, 14)
                MacDownloadedPlaylistTableControls(query: $query, order: $order, selectedCount: selection.count,
                    hiddenCount: display.map { selection.subtracting($0.visibleIDs).count } ?? 0)
                    .padding(.horizontal, 24).padding(.bottom, 12)
                if let message = actions.message ?? model.downloadedPlaylistError {
                    VStack(alignment: .leading, spacing: 6) {
                        MacDownloadedPlaylistNotice(message: message)
                        Button("Refresh Availability", systemImage: "arrow.clockwise") {
                            actions.run(model: model, context: context) {
                                try await model.refreshDownloadedPlaylists(expectedContext: context)
                            }
                        }
                        .disabled(actions.isWorking || model.isLoadingDownloadedPlaylists)
                        .help("Check which songs are saved on this Mac without starting playback.")
                    }.padding(.horizontal, 24).padding(.bottom, 12)
                }
                if let display {
                    if display.exceedsSearchLimit {
                        MacMusicSearchLimit { query = "" }
                    } else {
                        MacDownloadedPlaylistOccurrenceTable(model: model, context: context, snapshot: snapshot,
                            revision: display.request.revision, allIDs: display.allIDs,
                            rows: display.rows, visibleIDs: display.visibleIDs, selection: tableSelection(display), actions: actions,
                            emptyMessage: snapshot.occurrences.isEmpty ? "This saved copy is empty." : "No occurrences match this search.")
                    }
                } else {
                    ProgressView("Updating songs…").frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                Text("Playback and queueing use saved order, including repeats. Only available Originals are added, and playback verifies them again.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 24).padding(.vertical, 12)
            } else {
                MacEmptyState(title: "This saved copy is no longer open", symbol: "music.note.list",
                    message: "Go back to Downloads to open a copy belonging to the current person. Removing a saved copy leaves Plex unchanged.")
            }
        }
        .accessibilityIdentifier("downloaded-playlist-detail")
        .onAppear { actions.mount() }
        .onDisappear { actions.retire() }
        .task(id: context.id) { try? await model.refreshDownloadedPlaylists(expectedContext: context) }
        .task(id: requested) {
            guard let snapshot else { projection = nil; selection = []; return }
            guard let ready = await MacDownloadedPlaylistRows.prepare(snapshot, request: requested, previous: projection),
                  !Task.isCancelled, requested == request, model.matchesDownloadedPlaylistContext(context) else { return }
            selection.formIntersection(ready.allIDs)
            projection = ready
        }
        .confirmationDialog("Remove this saved copy from this Mac?", isPresented: $confirmsRemoval, titleVisibility: .visible) {
            Button("Remove Saved Copy", role: .destructive) {
                actions.run(model: model, context: context) { try await model.removeDownloadedPlaylist(collectionID, expectedContext: context) }
            }
            Button("Keep Saved Copy", role: .cancel) {}
        } message: {
            Text("Plex and other saved collections are kept. Shared Originals and recordings in use remain until their last reference is released.")
        }
    }
}

private struct MacDownloadedPlaylistTableControls: View {
    @Binding var query: String
    @Binding var order: MacDownloadedPlaylistRowOrder
    let selectedCount: Int
    let hiddenCount: Int
    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) {
                TextField("Search this saved playlist", text: $query).textFieldStyle(.roundedBorder).frame(maxWidth: 300)
                MacDownloadedPlaylistOrderPicker(order: $order)
                Spacer(minLength: 6)
                selectionStatus
            }
            VStack(alignment: .leading, spacing: 12) {
                TextField("Search this saved playlist", text: $query).textFieldStyle(.roundedBorder)
                HStack {
                    MacDownloadedPlaylistOrderPicker(order: $order)
                    Spacer(minLength: 6)
                    selectionStatus
                }
            }
        }
    }

    @ViewBuilder private var selectionStatus: some View {
        if hiddenCount > 0 {
            Button("\(selectedCount) selected · Show \(hiddenCount) hidden") { query = "" }
                .buttonStyle(.link)
                .font(.caption)
                .help("Play Selected includes songs hidden by search. Show them in the saved playlist.")
                .accessibilityIdentifier("saved-playlist-reveal-hidden")
        } else {
            Text("\(selectedCount) selected").font(.caption).foregroundStyle(.secondary)
        }
    }
}

private struct MacDownloadedPlaylistOrderPicker: View {
    @Binding var order: MacDownloadedPlaylistRowOrder
    var body: some View {
        Picker("Display song order", selection: $order) {
            ForEach(MacDownloadedPlaylistRowOrder.allCases) { value in Text(value.rawValue).tag(value) }
        }.frame(maxWidth: 210)
    }
}

private struct MacDownloadedPlaylistDetailHeader: View {
    let model: MacAppModel
    let snapshot: DownloadedPlaylistSnapshot
    let context: MacDownloadedPlaylistContext
    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .center, spacing: 22) {
                MacDownloadedPlaylistArtwork(model: model, tracks: Array(snapshot.occurrences.prefix(4).map(\.track)), context: context, size: 120)
                    .frame(width: 120, height: 120).accessibilityHidden(true)
                MacDownloadedPlaylistIdentity(collection: snapshot.collection, available: snapshot.availableOccurrenceCount, total: snapshot.totalOccurrenceCount)
            }
            VStack(alignment: .leading, spacing: 14) {
                MacDownloadedPlaylistArtwork(model: model, tracks: Array(snapshot.occurrences.prefix(4).map(\.track)), context: context, size: 72)
                    .frame(width: 72, height: 72).accessibilityHidden(true)
                MacDownloadedPlaylistIdentity(collection: snapshot.collection, available: snapshot.availableOccurrenceCount,
                    total: snapshot.totalOccurrenceCount, wrapsFullTitle: true)
            }.frame(maxWidth: .infinity, alignment: .leading)
        }.padding(24)
    }
}

private struct MacDownloadedPlaylistIdentity: View {
    let collection: DownloadCollection
    let available: Int
    let total: Int
    var wrapsFullTitle = false
    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            Label("Saved on This Mac", systemImage: "arrow.down.circle").font(.caption.weight(.semibold)).foregroundStyle(MacPalette.action)
            Text(collection.title).font(.system(size: 28, weight: .bold))
                .lineLimit(wrapsFullTitle ? nil : 3)
                .fixedSize(horizontal: false, vertical: wrapsFullTitle)
                .accessibilityAddTraits(.isHeader)
            Text("\(available) of \(total) saved occurrences available · Original recordings")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Text("Saved \(collection.savedAt.formatted(date: .abbreviated, time: .shortened)) · \(origin)")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Text("A fixed copy. Later edits to its source playlist do not change these songs or their order.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
    private var origin: String {
        switch collection.playlistOrigin {
        case .plex: "From Plex"
        case .localPlaylist: "From a local playlist"
        case nil: "Source provenance unavailable"
        }
    }
}

private struct MacDownloadedPlaylistDetailActions: View {
    let model: MacAppModel
    let context: MacDownloadedPlaylistContext
    let snapshot: DownloadedPlaylistSnapshot
    let revision: UUID
    let allIDs: Set<UUID>
    let selection: Set<UUID>
    let actions: MacDownloadedPlaylistViewActions
    let remove: () -> Void
    private var selected: Set<UUID>? { selection.isEmpty ? nil : selection }
    private var hasAvailable: Bool { selection.isEmpty ? snapshot.availableOccurrenceCount > 0 : !selection.isDisjoint(with: snapshot.availableOccurrenceIDs) }
    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) {
                MacDownloadedPlaylistPlaybackActions(model: model, context: context, snapshot: snapshot,
                    revision: revision, allIDs: allIDs, selection: selected, canPlay: hasAvailable, actions: actions)
                Spacer(minLength: 12)
                MacDownloadedPlaylistStorageActions(model: model, context: context, collectionID: snapshot.id,
                    needsRetry: snapshot.availableOccurrenceCount < snapshot.totalOccurrenceCount, actions: actions, remove: remove)
            }
            VStack(alignment: .leading, spacing: 12) {
                MacDownloadedPlaylistPlaybackActions(model: model, context: context, snapshot: snapshot,
                    revision: revision, allIDs: allIDs, selection: selected, canPlay: hasAvailable, actions: actions)
                MacDownloadedPlaylistStorageActions(model: model, context: context, collectionID: snapshot.id,
                    needsRetry: snapshot.availableOccurrenceCount < snapshot.totalOccurrenceCount, actions: actions, remove: remove)
            }
        }
    }
}

private struct MacDownloadedPlaylistPlaybackActions: View {
    let model: MacAppModel
    let context: MacDownloadedPlaylistContext
    let snapshot: DownloadedPlaylistSnapshot
    let revision: UUID
    let allIDs: Set<UUID>
    let selection: Set<UUID>?
    let canPlay: Bool
    let actions: MacDownloadedPlaylistViewActions
    var body: some View {
        GlassEffectContainer(spacing: 10) {
            HStack(spacing: 10) {
                Button(selection == nil ? "Play Available" : "Play Selected", systemImage: "play.fill") {
                    actions.runQueue(model: model, context: context, snapshot: snapshot,
                        revision: revision, allIDs: allIDs, selected: selection) { stamp, request in
                        try await model.playDownloadedPlaylist(snapshot, selectedOccurrenceIDs: selection,
                                                               expectedContext: context, stamp: stamp, reservation: request)
                    }
                }.buttonStyle(.glassProminent).tint(MacPalette.action)
                Menu("Add to Queue", systemImage: "text.badge.plus") {
                    Button("Play Next") { enqueue(playNext: true) }
                    Button("Play Later") { enqueue(playNext: false) }
                }.buttonStyle(.glass).disabled(!model.canAppendToQueue)
            }
        }
        .disabled(!canPlay || actions.isWorking || !model.matchesDownloadedPlaylistContext(context))
    }
    private func enqueue(playNext: Bool) {
        guard model.canAppendToQueue else { return }
        actions.runQueue(model: model, context: context, snapshot: snapshot,
            revision: revision, allIDs: allIDs, selected: selection) { stamp, request in
            try await model.enqueueDownloadedPlaylist(snapshot, selectedOccurrenceIDs: selection,
                playNext: playNext, expectedContext: context, stamp: stamp, reservation: request)
        }
    }
}

private struct MacDownloadedPlaylistStorageActions: View {
    let model: MacAppModel
    let context: MacDownloadedPlaylistContext
    let collectionID: String
    let needsRetry: Bool
    let actions: MacDownloadedPlaylistViewActions
    let remove: () -> Void
    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 10) {
                if needsRetry && model.canRequestOfflineOriginals { MacDownloadedPlaylistRetryButton(model: model, context: context, collectionID: collectionID, actions: actions) }
                MacDownloadedPlaylistRemoveButton(model: model, isWorking: actions.isWorking, remove: remove)
                MacDownloadedPlaylistTransferButton(model: model)
            }
            VStack(alignment: .leading, spacing: 10) {
                if needsRetry && model.canRequestOfflineOriginals { MacDownloadedPlaylistRetryButton(model: model, context: context, collectionID: collectionID, actions: actions) }
                HStack(spacing: 10) {
                    MacDownloadedPlaylistRemoveButton(model: model, isWorking: actions.isWorking, remove: remove)
                    MacDownloadedPlaylistTransferButton(model: model)
                }
            }
        }.disabled(!model.matchesDownloadedPlaylistContext(context))
    }
}

private struct MacDownloadedPlaylistRetryButton: View {
    let model: MacAppModel
    let context: MacDownloadedPlaylistContext
    let collectionID: String
    let actions: MacDownloadedPlaylistViewActions
    var body: some View {
        Button("Retry Missing Originals", systemImage: "arrow.clockwise") {
            actions.run(model: model, context: context) { try await model.retryDownloadedPlaylist(collectionID, expectedContext: context) }
        }.buttonStyle(.glass).disabled(actions.isWorking || !model.canDownload || !model.matchesDownloadedPlaylistContext(context))
    }
}

private struct MacDownloadedPlaylistRemoveButton: View {
    let model: MacAppModel
    let isWorking: Bool
    let remove: () -> Void
    var body: some View {
        Button("Remove Saved Copy…", systemImage: "trash", action: remove)
            .buttonStyle(.glass).disabled(isWorking || model.isRemovingDownloads)
    }
}

private struct MacDownloadedPlaylistOccurrenceTable: View {
    let model: MacAppModel
    let context: MacDownloadedPlaylistContext
    let snapshot: DownloadedPlaylistSnapshot
    let revision: UUID
    let allIDs: Set<UUID>
    let rows: [MacDownloadedPlaylistRow]
    let visibleIDs: Set<UUID>
    @Binding var selection: Set<UUID>
    let actions: MacDownloadedPlaylistViewActions
    let emptyMessage: String
    var body: some View {
        Table(rows, selection: $selection) {
            TableColumn("Order") { row in Text(row.position.formatted()).monospacedDigit().foregroundStyle(.secondary) }.width(54)
            TableColumn("Song") { row in
                VStack(alignment: .leading, spacing: 3) {
                    Text(row.track.title).font(.system(size: 13, weight: .medium)).lineLimit(1)
                    Text(row.track.artist).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }.padding(.vertical, 4).accessibilityElement(children: .combine)
                    .accessibilityLabel("\(row.track.title), \(row.track.artist), saved position \(row.position), \(row.available ? "Original available" : "Original unavailable")")
            }.width(min: 160, ideal: 290)
            TableColumn("Album") { row in Text(row.track.album).lineLimit(1) }.width(min: 100, ideal: 190)
            TableColumn("Local Copy") { row in
                Label(row.available ? "Available" : "Unavailable", systemImage: row.available ? "checkmark.circle" : "arrow.down.circle")
                    .font(.caption).foregroundStyle(.secondary)
            }.width(min: 100, ideal: 120)
        }
        .contextMenu(forSelectionType: UUID.self) { ids in
            Button("Play Selected", systemImage: "play.fill") { play(ids) }.disabled(!canUse(ids))
            Button("Play Next", systemImage: "text.badge.plus") { enqueue(ids, playNext: true) }.disabled(!model.canAppendToQueue || !canUse(ids))
            Button("Play Later", systemImage: "text.badge.plus") { enqueue(ids, playNext: false) }.disabled(!model.canAppendToQueue || !canUse(ids))
        } primaryAction: { ids in play(ids) }
        .overlay {
            if rows.isEmpty { Text(emptyMessage).foregroundStyle(.secondary).padding(24) }
        }
        .accessibilityIdentifier("downloaded-playlist-occurrences")
    }
    private func canUse(_ ids: Set<UUID>) -> Bool {
        !ids.isEmpty && !actions.isWorking && model.matchesDownloadedPlaylistContext(context)
            && ids.isSubset(of: visibleIDs) && !ids.isDisjoint(with: snapshot.availableOccurrenceIDs)
    }
    private func play(_ ids: Set<UUID>) {
        guard canUse(ids) else { return }
        actions.runQueue(model: model, context: context, snapshot: snapshot,
            revision: revision, allIDs: allIDs, selected: ids) { stamp, request in
            try await model.playDownloadedPlaylist(snapshot, selectedOccurrenceIDs: ids,
                                                   expectedContext: context, stamp: stamp, reservation: request)
        }
    }
    private func enqueue(_ ids: Set<UUID>, playNext: Bool) {
        guard canUse(ids) else { return }
        guard model.canAppendToQueue else { return }
        actions.runQueue(model: model, context: context, snapshot: snapshot,
            revision: revision, allIDs: allIDs, selected: ids) { stamp, request in
            try await model.enqueueDownloadedPlaylist(snapshot, selectedOccurrenceIDs: ids,
                playNext: playNext, expectedContext: context, stamp: stamp, reservation: request)
        }
    }
}

struct MacDownloadedPlaylistTransferButton: View {
    let model: MacAppModel
    @State private var presented = false
    var body: some View {
        Button("Transfers", systemImage: model.isTransferringDownloads ? "arrow.down.circle.fill" : "arrow.down.circle") { presented.toggle() }
            .buttonStyle(.glass).accessibilityIdentifier("downloaded-playlist-transfers")
            .popover(isPresented: $presented) { MacDownloadedPlaylistTransferStatus(model: model).frame(width: 340).padding(20) }
    }
}

private struct MacDownloadedPlaylistTransferStatus: View {
    let model: MacAppModel
    @State private var actions = MacDownloadedPlaylistViewActions()
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Transfers").font(.headline).accessibilityAddTraits(.isHeader)
            if model.isTransferringDownloads || model.downloadedPlaylistOperation != nil {
                Text(status).font(.callout).fixedSize(horizontal: false, vertical: true)
                if case .downloading(_, _, _, let bytes, let expected) = model.downloadedPlaylistOperation?.phase {
                    if let expected, expected > 0 { ProgressView(value: Double(min(bytes, expected)), total: Double(expected)) }
                    else { ProgressView() }
                    Text("\(bytes.formatted(.byteCount(style: .file))) received").font(.caption).foregroundStyle(.secondary)
                } else if model.isTransferringDownloads { ProgressView().controlSize(.small) }
                if model.isTransferringDownloads, !model.isRemovingDownloads,
                   let context = model.captureDownloadedPlaylistContext() {
                    Button("Cancel Transfer", systemImage: "xmark.circle") {
                        actions.run(model: model, context: context) { try await model.cancelDownloadedPlaylistOperation(expectedContext: context) }
                    }.buttonStyle(.glass).disabled(actions.isWorking)
                }
            } else { Text("No active transfers.").foregroundStyle(.secondary) }
            if let message = actions.message ?? model.downloadedPlaylistError { MacDownloadedPlaylistNotice(message: message) }
            if model.canRequestOfflineOriginals {
                Text("Cancelling a download keeps its saved order and any originals already stored on this Mac.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }.onAppear { actions.mount() }.onDisappear { actions.retire() }
    }
    private var status: String {
        switch model.downloadedPlaylistOperation?.phase {
        case .readingMembership: "Reading the complete playlist…"
        case .savingSnapshot: "Saving its order and repeated songs…"
        case .retainingOriginals: "Checking retained Originals…"
        case .downloading(_, let completed, let total, _, _): "Downloading Original \(completed + 1) of \(total)…"
        case .ready: "The saved copy is ready. Playback verifies its Originals again."
        case .partial: "Some songs are missing. Only available originals can play from this copy."
        case .cancelling: "Cancelling and waiting for the current operation…"
        case .cancelled: "Operation cancelled. Check the current saved copy in Downloads."
        case .failed: "The operation could not finish. Check the current saved copy in Downloads."
        case .removing: "Removing this Mac's saved-copy reference…"
        case nil: model.isTransferringDownloads ? "Downloading music…" : "No active transfers."
        }
    }
}

private struct MacDownloadedPlaylistArtwork: View {
    let model: MacAppModel
    let tracks: [Track]
    let context: MacDownloadedPlaylistContext
    let size: CGFloat
    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 12).fill(MacPalette.orchid.opacity(0.12))
            if !tracks.isEmpty {
                MacDownloadedPlaylistCachedCover(model: model, tracks: Array(tracks.prefix(4)), context: context, pixels: min(1000, max(64, Int(size * 2))))
            } else {
                Image(systemName: "music.note.list").font(.system(size: 38, weight: .light)).foregroundStyle(MacPalette.orchid)
            }
        }.aspectRatio(1, contentMode: .fit).clipShape(.rect(cornerRadius: 12)).id(context.id)
    }
}

private struct MacDownloadedPlaylistCachedCover: View {
    let model: MacAppModel
    let tracks: [Track]
    let context: MacDownloadedPlaylistContext
    let pixels: Int
    @State private var image: NSImage?
    private struct Request: Equatable { let tracks: [Track]; let context: UUID; let pixels: Int; let revision: UUID }
    var body: some View {
        let request = Request(tracks: tracks, context: context.id, pixels: pixels, revision: model.downloadedPlaylistRevision)
        return ZStack {
            if let image, model.matchesDownloadedPlaylistContext(context) { Image(nsImage: image).resizable().scaledToFit() }
            else { Image(systemName: "music.note.list").font(.system(size: 38, weight: .light)).foregroundStyle(MacPalette.orchid) }
        }
        .task(id: request) {
            image = nil
            for track in request.tracks.prefix(4) {
                guard !Task.isCancelled, model.matchesDownloadedPlaylistContext(context),
                      model.downloadedPlaylistRevision == request.revision else { return }
                let data = try? await model.downloadedPlaylistArtworkData(for: track, expectedContext: context, pixels: request.pixels)
                guard !Task.isCancelled, model.matchesDownloadedPlaylistContext(context),
                      model.downloadedPlaylistRevision == request.revision else { return }
                if let data, let cached = NSImage(data: data) { image = cached; return }
            }
        }
        .onDisappear { image = nil }
    }
}

private struct MacDownloadedPlaylistNotice: View {
    let message: String
    var body: some View {
        Text(message).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            .textSelection(.enabled).accessibilityIdentifier("downloaded-playlist-notice")
    }
}
