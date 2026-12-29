// The actual iPhone/iPad Keep action runs against two synthetic saved files.
// The live membership reader can be suspended. No provider transfer is allowed.
import Foundation
import RevAMPedDomain
@testable import LibraryStore
@testable import PlaybackKit

extension QueueLifetime {
  enum KeepChange: String, CaseIterable {
    case intact, note, empty, unknown, partial, contradiction
    case removed, renamed, ambiguous, duplicate, reordered, shorter, replaced, edition, spelling, offline
    case expired, switched, invalidated, denied, cancelled, interrupted
  }

  static func prepareKeep(_ w: World) async throws -> (MusicPlaylist, [PlaylistEntry]) {
    let (list, rows) = prepareDetail(w)
    let file = w.root.appendingPathComponent("Guest.wav")
    try w.bytes.write(to: file)
    let b = rows[1].track
    _ = try await w.store.importOriginalFile(file, track: b, part: b.parts[0], retentionID: "also")
    w.model.plex.canRequestOfflineOriginals = true
    return (list, rows)
  }

  static func keepPlaylist(_ w: World, _ event: KeepChange) async throws {
    let model = w.model, tag = "keep." + event.rawValue + "."
    let (_, initial) = try await prepareKeep(w)
    var shown = initial
    switch event {
    case .empty:
      shown = []
      model.playlists[0].totalCount = 0
    case .unknown: model.playlists[0].totalCount = nil
    case .partial:
      let key = initial[1].track.id
      let missing = Track(id: .init(account: key.account, server: key.server, library: key.library, key: "missing"),
                          title: "Catalogue only", artist: "Artist", album: "Study", parts: [])
      shown[1] = .init(id: "two", track: missing)
    case .contradiction:
      var changed = initial[0].track
      changed.parts = [.init(id: "second", path: "/library/parts/2/other.wav")]
      shown[2] = .init(id: "three", track: changed)
    case .spelling: shown[0] = .init(id: "Café", track: initial[0].track)
    default: break
    }
    model.plex.members = shown
    let list = model.playlists[0]
    let result = await PlaylistDetailFixture.read(model, list)
    let screen = try unwrap(result.controls)
    let context = try unwrap(model.downloadsContext)
    let old = model.queue
    switch event {
    case .expired: model.libraryPresentationID = UUID()
    case .invalidated: model.playlists.removeFirst()
    case .denied: model.plex.canRequestOfflineOriginals = false
    default: break
    }
    let beforeTap = [KeepChange.expired, .invalidated, .denied].contains(event)
    let gate = AppModel.LeaseGate()
    model.plex.readMembers = { if !beforeTap { await gate.wait() } }
    // A stale screen may still supply a current context after a session change.
    let task = screen.keep(context: try unwrap(model.downloadsContext))
    if !beforeTap {
      while gate.pending == nil { await Task.yield() }
      let operation = try unwrap(model.downloadedPlaylistOperation)
      check(tag + "pending", operation.phase == .readingMembership && model.transferSummary != nil)
      switch event {
      case .note: model.playlists[0].summary = "A note"
      case .removed: model.playlists.removeFirst()
      case .renamed: model.playlists[0].title = "Later"
      case .ambiguous: model.playlists.append(list)
      case .duplicate: model.plex.members[2] = initial[0]
      case .reordered: model.plex.members.swapAt(0, 2)
      case .shorter: model.plex.members.removeLast()
      case .replaced: model.plex.members[1] = .init(id: "two", track: initial[0].track)
      case .edition:
        var track = initial[1].track
        track.parts = [.init(id: "later", path: "/library/parts/8/later.wav")]
        model.plex.members[1] = .init(id: "two", track: track)
      case .spelling: model.plex.members[0] = .init(id: "Cafe\u{301}", track: initial[0].track)
      case .switched: model.libraryPresentationID = UUID()
      case .offline: model.plex.canRequestOfflineOriginals = false
      case .cancelled:
        check(tag + "claimed", model.cancelDownloadedPlaylist(operation: operation) &&
              model.downloadedPlaylistOperation?.phase == .cancellationRequested && model.transferSummary != nil)
      case .interrupted: task.cancel()
      default: break
      }
      gate.release()
    }
    await task.value
    let stored = try await w.store.downloadedPlaylistSnapshots(account: context.accountID)
    let operation = model.downloadedPlaylistOperation
    let success = [KeepChange.intact, .note, .empty, .unknown, .partial].contains(event)
    let saved = stored.first
    let available = event == .partial ? 2 : shown.count
    check(tag + "capture", success
          ? stored.count == 1 && saved?.occurrences.map(\.track) == shown.map(\.track)
            && saved?.availableOccurrenceCount == available && saved?.collection.playlistOrigin == .plex(list.id)
            && Set(saved?.occurrences.map(\.id) ?? []).count == shown.count
          : stored.isEmpty)
    let phase: AppModel.DownloadedPlaylistOperation.Phase?
    switch event {
    case .expired, .invalidated, .switched, .denied: phase = nil
    case .cancelled, .interrupted: phase = .cancelled
    case .partial: phase = .partial
    default: phase = success ? .complete : .failed
    }
    check(tag + "phase", operation?.phase == phase && model.transferSummary == nil)
    if event == .offline {
      check(tag + "notice", operation?.message == MusicError.forbidden.localizedDescription)
    }
    let outcomes = operation?.outcomes ?? []
    let verified = outcomes.filter { if case .verifiedLocal = $0.result { return true }; return false }
    check(tag + "outcomes", success
          ? outcomes.count == (shown.isEmpty ? 0 : 2) && verified.count == (available == 3 ? 2 : available == 2 ? 1 : 0)
          : outcomes.isEmpty)
    check(tag + "boundary", old == model.queue && !model.playback.playbackRequested && model.plex.attempts == 0 &&
          model.plex.requestedLists.count == (beforeTap ? 1 : 2))
  }

  // A cancellation or an unrelated cleanup failure can follow a durable write.
  // An explicit "Save a new snapshot" must allocate another copy and reread.
  static func interruptedAfterCommit(_ w: World, collector: Bool) async throws {
    let tag = collector ? "keep.cleanup." : "keep.published."
    let (list, rows) = try await prepareKeep(w)
    let writer = PageWriter()
    let store = try LibraryStore(root: w.root, manifestWriter: { data, url in try writer.write(data, to: url) })
    let model = AppModel()
    model.enter(store: store, principal: w.context.principal, key: rows[0].track.id)
    model.registerLegacy(w.legacy)
    model.playlists = [list]
    model.plex.members = rows
    model.plex.canRequestOfflineOriginals = true
    let context = try unwrap(model.downloadsContext)
    let screen = try unwrap(await PlaylistDetailFixture.read(model, list).controls)
    if collector {
      // Keep a superseded file pinned, then interrupt its first cleanup.
      // The next Store write publishes the playlist before retrying collection.
      let key = rows[1].track.id
      let extra = Track(id: .init(account: key.account, server: key.server, library: key.library, key: "retired"),
                        title: "Retired", artist: "Test", album: "Fixture", parts: rows[1].track.parts)
      _ = try await store.importOriginalFile(w.root.appendingPathComponent("Guest.wav"), track: extra,
                                            part: extra.parts[0], retentionID: "retiring")
      let master = try unwrap(try await store.acquireOriginalPlaybackLease(matching: extra))
      try await store.removeRetention("retiring", account: context.accountID)
      writer.arm(.failBefore)
      var failed = false
      do { try await store.releasePlaybackLease(master.id) } catch { failed = true }
      guard failed else { throw FixtureError.setup }
      writer.arm(.none, then: .failBefore)
    } else { writer.arm(.cancel) }
    await screen.keep(context: context).value
    let stored = try await store.downloadedPlaylistSnapshots(account: context.accountID)
    let original = try unwrap(stored.first)
    check(tag + "confirmed", stored.count == 1 && model.downloadedPlaylistOperation?.phase == (collector ? .failed : .cancelled) &&
          model.downloadedPlaylists?.snapshots.first?.id == original.id && model.plex.artworkSelections.isEmpty)
    await screen.keep(context: context).value
    let updated = try await store.downloadedPlaylistSnapshots(account: context.accountID)
    let other = updated.first { $0.id != original.id }
    check(tag + "fresh", updated.count == 2 && other?.occurrences.map(\.track) == rows.map(\.track) &&
          Set(other?.occurrences.map(\.id) ?? []).isDisjoint(with: original.occurrences.map(\.id)))
    check(tag + "read", model.plex.requestedLists.count == 3 && model.downloadedPlaylistOperation?.phase == .complete &&
          model.downloadedPlaylistOperation?.collectionID != original.id)
    check(tag + "boundary", model.queue == w.legacy.entries && model.plex.attempts == 0 && model.transferSummary == nil)
    providerAttempts += model.plex.attempts
  }

  // Use the real epoch setter, including retirement, and then choose the same
  // account again. The next detail read must wait for the cancelled work.
  static func retireKeep(_ w: World, artwork: Bool) async throws {
    let tag = artwork ? "keep.retire.artwork." : "keep.retire.membership."
    let (list, rows) = try await prepareKeep(w)
    let model = w.model
    let old = try unwrap(model.downloadsContext)
    let screen = try unwrap(await PlaylistDetailFixture.read(model, list).controls)
    let gate = AppModel.LeaseGate()
    if artwork { model.plex.prepareArtwork = { await gate.wait() } }
    else { model.plex.readMembers = { await gate.wait() } }
    let saving = screen.keep(context: old)
    while gate.pending == nil { await Task.yield() }
    model.plex.prepareArtwork = nil
    model.plex.readMembers = nil
    await screen.keep(context: old).value
    check(tag + "busy", model.plex.requestedLists.count == 2 && model.transferSummary != nil)
    model.enter(store: w.store, principal: w.context.principal, key: rows[0].track.id)
    let next = try unwrap(model.downloadsContext)
    let read = Task { @MainActor in
      gate.started = true
      return await PlaylistDetailFixture.read(model, list)
    }
    while !gate.started { await Task.yield() }
    check(tag + "drain", old != next && model.plex.requestedLists.count == 2 &&
          model.downloadedPlaylistOperation == nil && model.transferSummary == nil)
    gate.release()
    await saving.value
    let fresh = await read.value
    let during = try await w.store.downloadedPlaylistSnapshots(account: next.accountID)
    check(tag + "retired", fresh.state == "loaded" && during.count == (artwork ? 1 : 0) &&
          model.plex.requestedLists.count == 3 && model.plex.artworkSelections.count == (artwork ? 1 : 0) &&
          model.downloadedPlaylistOperation == nil && model.downloadedPlaylists == nil)
    await screen.keep(context: next).value
    check(tag + "old", model.plex.requestedLists.count == 3 && model.downloadedPlaylistOperation == nil)
    let replacement = try unwrap(fresh.controls)
    await replacement.keep(context: next).value
    let final = try await w.store.downloadedPlaylistSnapshots(account: next.accountID)
    check(tag + "fresh", model.downloadedPlaylistOperation?.phase == .complete &&
          model.plex.requestedLists.count == 4 && final.count == (artwork ? 2 : 1) &&
          model.plex.artworkSelections.count == (artwork ? 3 : 2))
    check(tag + "boundary", model.plex.attempts == 0 && !model.playback.playbackRequested &&
          model.queue == w.legacy.entries && model.transferSummary == nil)
  }

  enum KeepRetry: String, CaseIterable { case same, reloaded, renamed, committed }

  static func retryKeep(_ w: World, _ event: KeepRetry) async throws {
    let tag = "keep.retry." + event.rawValue + "."
    var (list, rows) = try await prepareKeep(w)
    let writer = PageWriter()
    let store = try LibraryStore(root: w.root, manifestWriter: { data, url in try writer.write(data, to: url) })
    let model = AppModel()
    model.enter(store: store, principal: w.context.principal, key: rows[0].track.id)
    model.registerLegacy(w.legacy)
    model.playlists = [list]
    model.plex.members = rows
    model.plex.canRequestOfflineOriginals = true
    let context = try unwrap(model.downloadsContext)
    var screen = try unwrap(await PlaylistDetailFixture.read(model, list).controls)
    writer.arm(event == .committed ? .failAfter : .failBefore)
    await screen.keep(context: context).value
    let previous = try unwrap(model.downloadedPlaylistOperation)
    let draft = try unwrap(previous.collectionID)
    check(tag + "first", previous.phase == .failed && model.transferSummary == nil && model.plex.requestedLists.count == 2)
    if event == .committed {
      check(tag + "withdrawn", model.musicNeedsReopen && model.libraryPlaylistChoices.isEmpty &&
            !model.canRequestOfflineOriginals && model.downloadedPlaylists?.hasConfirmedListing == false)
    }
    let changed = event == .reloaded || event == .renamed
    if changed {
      if event == .reloaded { rows.swapAt(0, 1) }
      else { list.title = "Revised note set" }
      model.playlists = [list]
      model.plex.members = rows
      screen = try unwrap(await PlaylistDetailFixture.read(model, list).controls)
    }
    await screen.keep(context: context).value
    let uncertain = event == .committed
    if uncertain { check(tag + "inert", model.downloadedPlaylistOperation?.id == previous.id) }
    let reopened = try LibraryStore(root: w.root)
    let collections = try await reopened.downloadedPlaylistSnapshots(account: context.accountID)
    let latest = try unwrap(collections.first)
    check(tag + "identity", collections.count == 1 && (latest.id == draft) == !changed &&
          latest.occurrences.map(\.track) == rows.map(\.track) && latest.collection.title == list.title)
    check(tag + "phase", model.downloadedPlaylistOperation?.phase == (uncertain ? .failed : .complete) &&
          model.plex.requestedLists.count == (changed ? 4 : 2))
    if !uncertain {
      model.plex.readMembers = { throw FixtureError.setup }
      await model.retryDownloadedPlaylist(collectionID: latest.id, context: context)
      let retried = try await store.downloadedPlaylistSnapshots(account: context.accountID)
      check(tag + "saved", model.downloadedPlaylistOperation?.phase == .complete && retried.count == 1 &&
            retried.first?.hasSamePlaybackSelection(as: latest) == true && model.plex.requestedLists.count == (changed ? 4 : 2))
    }
    check(tag + "boundary", model.queue == w.legacy.entries && !model.playback.playbackRequested &&
          model.plex.attempts == 0 && model.transferSummary == nil)
    providerAttempts += model.plex.attempts
  }
}
