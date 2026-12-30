import Foundation
import RevAMPedDomain
#if !SWIFT_PACKAGE
import SwiftUI
import DesignSystem
#endif

private extension PlexLibraryScope {
    func includesRecording(_ id: MediaID) -> Bool {
        id.account.utf8.elementsEqual(account.utf8) && id.server.utf8.elementsEqual(server.utf8) &&
            id.library.utf8.elementsEqual(library.utf8)
    }
}

/// Value-only input. No player, file, service or observable object crosses into ranking.
struct DailyLibrary: Equatable, Sendable {
    let scope: MusicLibraryContext
    // Compare publication identity before arrays. Swift text equality can
    // hide a byte change in a provider key or media path.
    var catalogRevision: UUID? = nil
    let tracks: [Track]
    let records: [LocalMusicRecord]
    let retained: [Track]
    let playlists: [MusicPlaylist]
    let devicePlaylists: [DevicePlaylist]
    let queue: [QueueEntry]
    let current: MediaID?
    let downloadsOnly: Bool
    let day: Int
    var history: [MediaID: DiscoveryListening] = [:]
    var mixAnchor: Track?
    var deviceProjection: DeviceMusicProjection?
    var currentEdition: Track?

    var playbackPolicy: QueueEntryPlaybackPolicy { downloadsOnly ? .downloadedOnly : .automatic }

    struct Selection: Sendable {
        enum Basis: Equatable, Sendable {
            case favourites, ratings, favouritesAndRatings, current(String), playlists, history, historyAndPreferences
            case songMix(String)
        }
        let picks: [DiscoveryPick]
        let hasDownloads: Bool
        let basis: Basis?
    }

    @concurrent func prepare(favourites: Set<MediaID>) async -> Selection {
        let empty = Selection(picks: [], hasDownloads: false, basis: nil)
        guard !Task.isCancelled, tracks.count <= 250_000, retained.count <= 250_000 else { return empty }
        var accessible = [Track]()
        var prepared: PersonalDiscovery.Catalog?
        var ready = Set<MediaID>()
        var retainedSeed: Track?
        switch scope {
        case .device(let library):
            // The loaded registry is authoritative even when another item looks identical.
            guard !downloadsOnly, records.count <= 250_000 else { return empty }
            if let projection = deviceProjection {
                // Never combine separately supplied rows with a generation
                // that did not validate them. The snapshot owns both arrays.
                guard projection.libraryID == library, tracks.isEmpty, records.isEmpty, retained.isEmpty,
                      mixAnchor != nil || !favourites.isEmpty || !history.isEmpty ||
                        current != nil || !devicePlaylists.isEmpty,
                      let catalog = await projection.discoveryCatalog() else { return empty }
                accessible = catalog.tracks
                prepared = catalog
                break
            }
            var allowed = [MediaID: Int](minimumCapacity: records.count)
            for (index, record) in records.enumerated() where record.id.libraryID == library {
                guard !Task.isCancelled else { return empty }
                guard record.isPlayable && record.isValid else { continue }
                guard allowed.updateValue(index, forKey: record.id.mediaID) == nil else { return empty }
            }
            for track in tracks {
                guard !Task.isCancelled else { return empty }
                guard let index = allowed[track.id], records[index].track == track else { continue }
                accessible.append(track)
            }
        case .plex(let library):
            guard deviceProjection == nil else { return empty }
            var saved = [MediaID: Track]()
            for local in retained where library.includesRecording(local.id) {
                guard !Task.isCancelled, local.matchesRetainedOriginal(local),
                      saved.updateValue(local, forKey: local.id) == nil else { return empty }
            }
            if let id = mixAnchor?.id ?? current { retainedSeed = saved[id] }
            var seen = Set<MediaID>()
            for track in tracks where library.includesRecording(track.id) {
                guard !Task.isCancelled, seen.insert(track.id).inserted else { return empty }
                if let local = saved.removeValue(forKey: track.id), track.matchesRetainedOriginal(local) {
                    ready.insert(track.id)
                } else if !track.matchesRetainedOriginal(track) {
                    continue
                }
                accessible.append(track)
            }
            // A partial online page must not hide saved music. The ranking
            // engine sorts by the scoped ID before selecting its daily mix.
            guard accessible.count + saved.count <= 250_000 else { return empty }
            ready.formUnion(saved.keys)
            accessible.append(contentsOf: saved.values)
        }
        guard !Task.isCancelled, !accessible.isEmpty else { return empty }
        let rankingTime = min(Date.now, Date(timeIntervalSince1970: (Double(day) + 1) * 86_400 - 0.001))
        let excluded = Set(queue.map(\.track.id))
        var liked = Set<MediaID>()
        var rated = false
        var listened = [MediaID: DiscoveryListening]()
        if let projection = deviceProjection {
            // Imported tracks have no provider ratings. Visit the sparse
            // preference/history sets instead of scanning every song again.
            for id in favourites {
                guard !Task.isCancelled else { return empty }
                if projection.playableTrack(for: id) != nil { liked.insert(id) }
            }
            for (id, fact) in history {
                guard !Task.isCancelled else { return empty }
                if let track = projection.playableTrack(for: id),
                   PersonalDiscovery.acceptsHistorySignal(for: track, fact: fact,
                                                          favourite: liked.contains(id), day: rankingTime) {
                    listened[id] = fact
                }
            }
        } else {
            for track in accessible {
                guard !Task.isCancelled else { return empty }
                // Set and Dictionary lookup alone accepts equivalent Unicode
                // spellings. Check the stored key before attributing a signal.
                let favourite = favourites.firstIndex(of: track.id).map {
                    favourites[$0].hasSameSource(as: track.id)
                } ?? false
                if favourite { liked.insert(track.id) }
                if (track.rating?.halfStars ?? 0) >= 8 { rated = true }
                if let index = history.index(forKey: track.id) {
                    let (id, fact) = history[index]
                    if id.hasSameSource(as: track.id), PersonalDiscovery.acceptsHistorySignal(
                        for: track, fact: fact, favourite: favourite, day: rankingTime) {
                        listened[id] = fact
                    }
                }
            }
        }
        guard mixAnchor != nil || rated || !liked.isEmpty || !listened.isEmpty || current != nil ||
                !playlists.isEmpty || !devicePlaylists.isEmpty,
              let catalog = prepared ?? PersonalDiscovery.prepare(accessible) else {
            return Selection(picks: [], hasDownloads: !ready.isEmpty, basis: nil)
        }
        if let mixAnchor {
            let picks = PersonalDiscovery.songMix(around: mixAnchor, in: catalog,
                retainedAnchor: retainedSeed, favourites: liked,
                excluding: excluded, offlineReady: ready, offlineOnly: downloadsOnly,
                history: listened, day: rankingTime)
            return Selection(picks: picks, hasDownloads: !ready.isEmpty,
                             basis: picks.isEmpty ? nil : .songMix(mixAnchor.title))
        }
        func rank(_ seeds: Set<MediaID>, basis: Selection.Basis) -> Selection {
            let picks = PersonalDiscovery.recommendations(
                in: catalog, favourites: liked, seeds: seeds, excluding: excluded,
                offlineReady: ready, offlineOnly: downloadsOnly, playlistOnly: !seeds.isEmpty,
                history: listened, day: rankingTime)
            return Selection(picks: picks, hasDownloads: !ready.isEmpty, basis: picks.isEmpty ? nil : basis)
        }

        // A listen without a useful relationship must not erase a valid mix.
        // Present only the basis of the pass which actually produced picks.
        if !listened.isEmpty || !liked.isEmpty || rated {
            let basis: Selection.Basis
            if !listened.isEmpty { basis = liked.isEmpty && !rated ? .history : .historyAndPreferences }
            else if liked.isEmpty { basis = .ratings }
            else { basis = rated ? .favouritesAndRatings : .favourites }
            let selection = rank([], basis: basis)
            if !selection.picks.isEmpty { return selection }
        }
        guard !Task.isCancelled else { return empty }
        if let current, let anchor = catalog.track(for: current),
           currentEdition.map({ anchor.matchesDiscoverySeed($0, retained: ready.contains(current) ? retainedSeed : nil) }) ?? true {
            let selection = rank([current], basis: .current(anchor.title))
            if !selection.picks.isEmpty { return selection }
        }

        var seeds = Set<MediaID>()
        // Loaded, authored membership only. Do not manufacture a signal from library order.
        switch scope {
        case .device(let library):
            for playlist in devicePlaylists where playlist.id.libraryID == library {
                guard !Task.isCancelled else { return empty }
                for entry in playlist.entries { seeds.insert(entry.recordingID.mediaID) }
            }
        case .plex(let library):
            for playlist in playlists where !playlist.isSmart &&
                playlist.id.account.utf8.elementsEqual(library.account.utf8) &&
                playlist.id.server.utf8.elementsEqual(library.server.utf8) {
                guard !Task.isCancelled else { return empty }
                for entry in playlist.entries {
                    guard !Task.isCancelled else { return empty }
                    guard let selected = catalog.track(for: entry.track.id),
                          entry.track.matchesRetainedOriginal(selected) else { continue }
                    seeds.insert(selected.id)
                }
            }
        }
        if !seeds.isEmpty, !Task.isCancelled { return rank(seeds, basis: .playlists) }
        return Selection(picks: [], hasDownloads: !ready.isEmpty, basis: nil)
    }
}

/// A menu action belongs to the library visit and catalogue that displayed the song.
struct SongMixRequest: Identifiable, Sendable {
    let id = UUID()
    let track: Track
    let contextID: UUID
    let catalogRevision: UUID
    let retainedOnly: Bool

    func matchesPublication(contextID: UUID, catalogRevision: UUID) -> Bool {
        self.contextID == contextID && self.catalogRevision == catalogRevision
    }
}

#if !SWIFT_PACKAGE
extension SongMixRequest {
    @MainActor func isCurrent(in model: AppModel) -> Bool {
        guard matchesPublication(contextID: model.libraryPresentationID, catalogRevision: model.listeningCatalogRevision),
              model.canStart(track, policy: retainedOnly ? .downloadedOnly : .automatic) else { return false }
        if model.isUsingDeviceLibrary { return !retainedOnly }
        guard let account = model.accountID, let server = model.selectedServer?.id,
              let library = model.selectedLibrary?.id else { return false }
        return PlexLibraryScope(account: account, server: server, library: library).includesRecording(track.id)
    }
}

/// A library can be left and reopened with identical media IDs. Carry its lifetime as well.
private struct DailyRequest: Equatable, Sendable {
    let library: DailyLibrary
    let contextID: UUID
    let sessionID: UUID
    let currentOccurrence: UUID?
    let favouritesContext: AppModel.FavouritesContext?
    let favouritesRevision: UInt64?
    let downloadReadID: UUID?
    let listeningChangeID: UUID

    @MainActor init?(model: AppModel, downloadsOnly: Bool, day: Int, mix: SongMixRequest? = nil) {
        guard model.canUseSelectedLibrary else { return nil }
        if let mix, !mix.isCurrent(in: model) { return nil }
        let scope: MusicLibraryContext
        if let device = model.deviceLibraryID {
            guard model.deviceCollection.libraryID == device,
                  model.deviceMusicProjection?.libraryID == device else { return nil }
            scope = .device(device)
            sessionID = model.deviceCollection.librarySessionID
        } else {
            guard let account = model.accountID, !model.requiresProfileSelection,
                  let server = model.selectedServer?.id, let section = model.selectedLibrary?.id else { return nil }
            scope = .plex(PlexLibraryScope(account: account, server: server, library: section))
            sessionID = model.collection.accountSessionID
        }
        contextID = model.libraryPresentationID
        listeningChangeID = model.listeningHistory.changeID
        currentOccurrence = model.playback.currentEntryID
        let saved = model.favouritesPresentation
        favouritesContext = saved.context
        favouritesRevision = saved.snapshot?.revision
        downloadReadID = model.downloadsSnapshot?.readID
        let hasRetainedSnapshot = downloadReadID != nil || model.isDesignStudy
        library = DailyLibrary(
            scope: scope, catalogRevision: model.listeningCatalogRevision,
            tracks: model.isUsingDeviceLibrary ? [] : model.tracks, records: [],
            retained: hasRetainedSnapshot && !model.isUsingDeviceLibrary ? model.offlineTracks : [],
            playlists: model.libraryPlaylistChoices,
            devicePlaylists: model.isUsingDeviceLibrary ? model.deviceCollection.playlists : [],
            queue: model.queue, current: model.currentTrack?.id,
            downloadsOnly: downloadsOnly || mix?.retainedOnly == true, day: day,
            history: model.listeningHistory.history, mixAnchor: mix?.track,
            deviceProjection: model.isUsingDeviceLibrary ? model.deviceMusicProjection : nil,
            currentEdition: model.currentTrack)
    }

    /// Keep the model's recording-identity mapping, yielding in large libraries.
    @MainActor func prepare(model: AppModel) async -> DailyLibrary.Selection? {
        var favourites = Set<MediaID>()
        if let favouritesContext, let favouritesRevision, let projection = library.deviceProjection {
            let saved = model.favouritesPresentation
            guard saved.context == favouritesContext, let snapshot = saved.snapshot,
                  snapshot.scope == .device(projection.libraryID), snapshot.revision == favouritesRevision else { return nil }
            favourites = await projection.favouriteIDs(snapshot.recordingIDs)
            guard !Task.isCancelled, model.libraryPresentationID == contextID,
                  model.deviceMusicProjection == projection, model.favouritesContext == favouritesContext,
                  model.favouritesPresentation.snapshot?.revision == favouritesRevision else { return nil }
        } else if let favouritesContext, let favouritesRevision {
            for tracks in [library.tracks, library.retained] {
                for start in stride(from: 0, to: tracks.count, by: 256) {
                    guard !Task.isCancelled, model.libraryPresentationID == contextID else { return nil }
                    let batch = Array(tracks[start..<min(start + 256, tracks.count)])
                    guard let projection = model.favouritesProjection(for: batch, context: favouritesContext),
                          projection.revision == favouritesRevision else { return nil }
                    favourites.formUnion(projection.memberTrackIDs)
                    await Task.yield()
                }
            }
        }
        guard !Task.isCancelled else { return nil }
        return await library.prepare(favourites: favourites)
    }
}

struct SongMixView: View {
    let model: AppModel
    let request: SongMixRequest
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                if request.isCurrent(in: model) {
                    VStack(alignment: .leading, spacing: 0) {
                        HStack(alignment: .center, spacing: 16) {
                            CoverArt(model: model, track: request.track, pixels: 360)
                                .frame(width: 92, height: 92).accessibilityHidden(true)
                            VStack(alignment: .leading, spacing: 5) {
                                Text("Inspired by").font(.subheadline).foregroundStyle(Prism.secondaryText)
                                Text(request.track.title).font(.title3.weight(.semibold))
                                Text(request.track.artist).font(.body)
                            }
                            .fixedSize(horizontal: false, vertical: true)
                        }
                        .accessibilityElement(children: .combine)
                        DailyListening(model: model, mix: request)
                    }
                    .padding(20)
                } else {
                    ContentUnavailableView("Music Changed", systemImage: "music.note.list",
                        description: Text("Open this song again in the selected library."))
                }
            }
            .background { PrismBackground() }
            .navigationTitle("Song Mix")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }.accessibilityIdentifier("song.mix.done")
                }
            }
        }
    }
}

/// Keep confirmations, drafts and feedback on the shelf's stable host. A queue edit can
/// legitimately remove every card, including the one whose action was just admitted.
struct DailyListening: View {
    let model: AppModel
    var mix: SongMixRequest? = nil
    @Environment(\.scenePhase) private var scenePhase
    @State private var day = PersonalDiscovery.dayNumber(.now)
    @State private var downloadsOnly = false
    @State private var prepared: Prepared?
    @State private var pendingPlay: Action?
    @State private var addition: CollectionPlaylistAdditionRequest?
    @State private var feedback: String?
    @State private var mountID: UUID?

    private struct Prepared {
        let id = UUID()
        let request: DailyRequest
        let selection: DailyLibrary.Selection
    }

    private struct Action: Identifiable {
        let id = UUID()
        let preparationID: UUID
        let queueRevision: UUID
        let mountID: UUID
        let tracks: [Track]
    }

    var body: some View {
        let request = DailyRequest(model: model, downloadsOnly: downloadsOnly, day: day, mix: mix)
        let lifetime = mountID
        let revision = model.playback.queueRevisionID
        VStack(alignment: .leading, spacing: 12) {
            if let prepared, request == prepared.request, let lifetime,
               !prepared.selection.picks.isEmpty || downloadsOnly || mix != nil {
                DailyShelf(model: model, selection: prepared.selection, mix: mix, downloadsOnly: $downloadsOnly) { command, tracks in
                    perform(command, action: Action(preparationID: prepared.id, queueRevision: revision, mountID: lifetime, tracks: tracks))
                }
                .padding(.top, 24)
            } else if mix != nil {
                if request == nil {
                    Text("Open this song in its library to build a mix.").foregroundStyle(Prism.secondaryText)
                        .padding(.top, 24)
                } else {
                    ProgressView("Finding related songs…").padding(.top, 24)
                }
            }
            if let feedback {
                Text(feedback)
                    .font(.subheadline)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("listen.daily.feedback")
            }
        }
        .onAppear { mountID = UUID() }
        .onDisappear { mountID = nil; pendingPlay = nil }
        .onChange(of: scenePhase) { _, phase in
            if mountID != nil { mountID = UUID() }
            if phase != .active { pendingPlay = nil }
        }
        .onChange(of: downloadsOnly) { _, _ in feedback = nil }
        .task(id: request) {
            guard let request, let selection = await request.prepare(model: model),
                  !Task.isCancelled, request == currentRequest else { return }
            prepared = Prepared(request: request, selection: selection)
        }
        .task(id: scenePhase) {
            // No polling or continuously running visual animation. Recheck after foregrounding.
            guard scenePhase == .active else { return }
            while !Task.isCancelled {
                let now = Date.now
                day = PersonalDiscovery.dayNumber(now)
                let midnight = TimeInterval(day + 1) * 86_400
                do { try await Task.sleep(for: .seconds(max(1, midnight - now.timeIntervalSince1970))) }
                catch { return }
            }
        }
        .confirmationDialog("Replace Up Next?", item: $pendingPlay, titleVisibility: .visible) { action in
            Button("Replace and play", role: .destructive) { perform(.play, action: action, confirmed: true) }
            if !model.isPersonalQueue {
                Button("Add to queue") { perform(.enqueue, action: action) }
            }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            if model.isPersonalQueue {
                Text("Playing now replaces your personal queue. Your playlists stay on this device.")
            } else {
                Text("Playing now replaces your current queue. Add to queue to keep what’s already there.")
            }
        }
        .sheet(item: $addition) { request in
            switch request {
            case .plex(let request):
                AddTracksToLocalPlaylistView(model: model.collection, request: request).id(request.id)
            case .device(let request):
                AddTracksToDevicePlaylistView(model: model, request: request).id(request.id)
            }
        }
    }

    private var currentRequest: DailyRequest? {
        DailyRequest(model: model, downloadsOnly: downloadsOnly, day: PersonalDiscovery.dayNumber(.now), mix: mix)
    }

    private func perform(_ command: DailyCommand, action: Action, confirmed: Bool = false) {
        guard scenePhase == .active, mountID == action.mountID, addition == nil else { return }
        guard command == .playlist || action.queueRevision == model.playback.queueRevisionID else {
            feedback = String(localized: "Your queue changed. Review it before continuing.")
            return
        }
        guard let prepared, prepared.id == action.preparationID, prepared.request == currentRequest,
              !action.tracks.isEmpty, action.tracks.allSatisfy({ model.canPlay($0) }) else {
            feedback = String(localized: "Your music changed. Check today’s picks and try again.")
            return
        }
        let context = prepared.request.contextID
        let policy = prepared.request.library.playbackPolicy
        let tracks = action.tracks
        feedback = nil
        switch command {
        case .play:
            if !confirmed && !model.queue.isEmpty { pendingPlay = action; return }
            guard let claim = model.admitPlay(tracks, expectedContextID: context, playbackPolicy: policy) else {
                feedback = String(localized: "These songs are no longer available to play.")
                return
            }
            let request = prepared.request
            Task { @MainActor in
                await model.play(tracks, startingAtIndex: 0, admitted: claim, playbackPolicy: policy) {
                    mountID == action.mountID && request == currentRequest
                }
            }
        case .enqueue, .next:
            guard model.appendToQueue(tracks, playNext: command == .next, expectedContextID: context,
                                      playbackPolicy: policy) else {
                feedback = String(localized: "Couldn’t add these songs. Check Up Next and try again.")
                return
            }
            feedback = command == .next ? String(localized: "Added to play next.") : String(localized: "Added to Up Next.")
        case .playlist:
            if model.isUsingDeviceLibrary, let request = DevicePlaylistAdditionRequest(model: model, tracks: tracks) {
                addition = .device(request)
            } else if !model.isUsingDeviceLibrary, let account = model.accountID, account == model.collection.account {
                addition = .plex(LocalPlaylistAdditionRequest(account: account, accountSessionID: prepared.request.sessionID,
                                                               tracks: tracks))
            } else {
                feedback = String(localized: "Your playlists aren’t ready. Try again in a moment.")
            }
        }
    }
}

private enum DailyCommand: Equatable { case play, next, enqueue, playlist }

private struct DailyShelf: View {
    let model: AppModel
    let selection: DailyLibrary.Selection
    let mix: SongMixRequest?
    @Binding var downloadsOnly: Bool
    let perform: (DailyCommand, [Track]) -> Void
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.horizontalSizeClass) private var sizeClass
    @State private var showsAll = false
    @State private var explainsPicks = false

    var body: some View {
        let count = selection.picks.count
        let columns = dynamicTypeSize.isAccessibilitySize ? 1 : (sizeClass == .regular ? 4 : 2)
        let visible = showsAll ? count : max(2, columns)
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
            : AnyLayout(HStackLayout(alignment: .center, spacing: 8))
        VStack(alignment: .leading, spacing: 14) {
            layout {
                VStack(alignment: .leading, spacing: 3) {
                    Text(mix == nil ? "Today’s picks" : "More like this")
                        .font(.title2.weight(.semibold))
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityAddTraits(.isHeader)
                        .accessibilityIdentifier("listen.daily.title")
                    Text(model.isUsingDeviceLibrary ? "From this device" : "From your loaded music")
                        .font(.subheadline)
                        .foregroundStyle(Prism.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if count > 0 {
                    let tracks = selection.picks.map(\.track)
                    GlassEffectContainer(spacing: 8) {
                        HStack(spacing: 12) {
                            Button("Play all", systemImage: "play.fill") { perform(.play, tracks) }
                                .buttonStyle(.glassProminent)
                                .accessibilityIdentifier("listen.daily.play")
                            Menu {
                                DailyActions(canAppend: !model.isPersonalQueue, tracks: tracks, perform: perform)
                                Button("Why these songs?", systemImage: "info.circle") { explainsPicks.toggle() }
                            } label: {
                                Label(mix == nil ? "More actions for today’s picks" : "Song mix actions", systemImage: "ellipsis")
                                    .labelStyle(.iconOnly)
                                    .frame(minWidth: 44, minHeight: 44)
                                    .contentShape(.rect)
                            }
                            .buttonStyle(.glass)
                            .accessibilityIdentifier("listen.daily.more")
                        }
                        .controlSize(.large)
                    }
                }
            }
            if explainsPicks, let basis = selection.basis {
                DailyExplanation(basis: basis) { explainsPicks = false }
            }
            if mix?.retainedOnly == true {
                Label("Downloads only", systemImage: "arrow.down.circle")
                    .font(.footnote).foregroundStyle(Prism.secondaryText)
                    .accessibilityIdentifier("song.mix.downloadedOnly")
            } else if selection.hasDownloads || downloadsOnly {
                Toggle("Downloads only", isOn: $downloadsOnly)
                    .frame(minHeight: 44)
                    .accessibilityHint("Only suggests downloaded songs and never streams them when played from here.")
                    .accessibilityIdentifier("listen.daily.downloads")
            }
            if count == 0 {
                Text(mix?.retainedOnly == true ? "No related downloads outside Up Next." :
                    downloadsOnly ? "No more downloaded matches. Turn off Downloads only to explore the rest of this library." :
                    "No more matches outside Up Next. Try a song with a known artist, album or genre.")
                    .foregroundStyle(Prism.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("listen.daily.empty")
            } else {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 16, alignment: .topLeading),
                                         count: columns), alignment: .leading, spacing: 20) {
                    ForEach(selection.picks.prefix(visible)) { pick in
                        DailyCard(model: model, pick: pick, perform: perform)
                    }
                }
                if count > max(2, columns) {
                    Button {
                        showsAll.toggle()
                    } label: {
                        if showsAll { Text("Show fewer") }
                        else { Text("Show all \(count) songs") }
                    }
                    .frame(minHeight: 44)
                    .accessibilityIdentifier("listen.daily.expand")
                }
            }
        }
    }
}

private struct DailyExplanation: View {
    let basis: DailyLibrary.Selection.Basis
    let close: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            switch basis {
            case .favourites: Text("Based on your favourites.")
            case .ratings: Text("Based on songs you rated four stars or higher.")
            case .favouritesAndRatings: Text("Based on your favourites and songs you rated four stars or higher.")
            case .current(let title): Text("Based on the song selected in your player, “\(title)”.")
            case .songMix(let title): Text("Every pick shares an artist, album or genre with “\(title)”.")
            case .playlists: Text("Based on songs in your playlists.")
            case .history: Text("Based on your listening on this device.")
            case .historyAndPreferences: Text("Based on your listening and songs you like.")
            }
            Text("RevAMPed matches artists, albums and genres on this device. Picks rotate at midnight UTC and change with your music. Songs already in Up Next are left out.")
                .foregroundStyle(Prism.secondaryText)
            Button("Close explanation", action: close).frame(minHeight: 44)
        }
        .font(.subheadline)
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("listen.daily.explanation")
    }
}

private struct DailyCard: View {
    var labels = SongLabelSettings()
    let model: AppModel
    let pick: DiscoveryPick
    let perform: (DailyCommand, [Track]) -> Void
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        let track = pick.track
        let facts = labels.line(for: track, model: model)
        Button { perform(.play, [track]) } label: {
            VStack(alignment: .leading, spacing: 6) {
                CoverArt(model: model, track: track, pixels: 540)
                    .frame(maxWidth: dynamicTypeSize.isAccessibilitySize ? 180 : .infinity)
                Text(track.title)
                    .font(.headline)
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 2)
                Text(track.artist)
                    .font(.subheadline)
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 2)
                facts
                Text(pick.explanation)
                    .font(.footnote)
                    .foregroundStyle(Prism.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Play \(track.title) by \(track.artist)")
        .accessibilityValue(Text(verbatim: facts.spoken(after: pick.explanation)))
        .accessibilityIdentifier("listen.daily.song")
        .contextMenu { DailyActions(canAppend: !model.isPersonalQueue, tracks: [track], perform: perform) }
        .accessibilityActions { DailyActions(canAppend: !model.isPersonalQueue, tracks: [track], perform: perform) }
    }
}

private struct DailyActions: View {
    let canAppend: Bool
    let tracks: [Track]
    let perform: (DailyCommand, [Track]) -> Void

    var body: some View {
        if canAppend {
            Button("Play next", systemImage: "text.line.first.and.arrowtriangle.forward") { perform(.next, tracks) }
            Button("Add to queue", systemImage: "text.append") { perform(.enqueue, tracks) }
        }
        Button("Add to playlist", systemImage: "music.note.list") { perform(.playlist, tracks) }
    }
}
#endif
