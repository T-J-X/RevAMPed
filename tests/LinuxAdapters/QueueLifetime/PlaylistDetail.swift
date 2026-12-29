// Actual Play and song-row actions in a synthetic iPhone/iPad detail view.
// The two A occurrences share a recording. They must never share a position.
import Foundation
import PlexKit
import RevAMPedDomain
@testable import LibraryStore
@testable import PlaybackKit

extension QueueLifetime {
  enum DetailRead: String, CaseIterable {
    case full, empty, unknown, omitted, short, extra, duplicate, server, account, removed, renamed, session, failure, retry
  }
  enum DetailButton: String, CaseIterable { case play, song }
  enum DetailChange: String, CaseIterable {
    case intact, notes, moved, renamed, smart, count, ambiguous, removed, session, waiting, activating, pause, audio
  }

  static func prepareDetail(_ w: World) -> (MusicPlaylist, [PlaylistEntry]) {
    let a = w.saved.track, key = a.id
    let b = Track(id: .init(account: key.account, server: key.server, library: "other", key: "guest"),
                  title: "Guest", artist: "Fixture", album: "Other section", parts: a.parts)
    let rows = [PlaylistEntry(id: "one", track: a), .init(id: "two", track: b), .init(id: "three", track: a)]
    let list = MusicPlaylist(id: .init(account: key.account, server: key.server, library: key.library, key: "list"),
                             title: "Original order", totalCount: rows.count)
    let other = MusicPlaylist(id: .init(account: key.account, server: key.server, library: key.library, key: "else"),
                              title: "Other", totalCount: 1)
    w.model.playlists = [list, other]
    w.model.plex.members = rows
    return (list, rows)
  }

  static func readDetail(_ w: World, _ event: DetailRead) async throws {
    let model = w.model, tag = "detail.read." + event.rawValue + "."
    let (_, rows) = prepareDetail(w)
    switch event {
    case .empty: model.playlists[0].totalCount = 0
    case .unknown: model.playlists[0].totalCount = nil
    default: break
    }
    let list = model.playlists[0]
    let old = model.queue
    model.plex.readMembers = { [weak model] in
      guard let model else { throw FixtureError.setup }
      switch event {
      case .full, .unknown: break
      case .empty, .omitted: model.plex.members.removeAll()
      case .short: model.plex.members.removeLast()
      case .extra: model.plex.members.append(.init(id: "four", track: rows[0].track))
      case .duplicate: model.plex.members[2] = rows[0]
      case .server, .account:
        let id = rows[1].track.id
        let foreign = Track(id: .init(account: event == .account ? "else" : id.account,
                                      server: event == .server ? "else" : id.server, library: id.library, key: id.key),
                            title: "Other", artist: "Fixture", album: "Outside", parts: rows[1].track.parts)
        model.plex.members[1] = .init(id: "two", track: foreign)
      case .removed: model.playlists.removeFirst()
      case .renamed: model.playlists[0].title = "New title"
      case .session: model.libraryPresentationID = UUID()
      case .failure, .retry: throw MusicError.serverUnavailable
      }
    }
    let read = await PlaylistDetailFixture.read(model, list)
    let ok = event == .full || event == .unknown || event == .empty
    let failed = event == .failure || event == .retry
    check(tag + "outcome", read.state == (ok ? "loaded" : failed ? "failed" : "changed"))
    check(tag + "rows", read.controls?.entries == (ok ? (event == .empty ? [] : rows) : nil))
    if event == .retry {
      model.plex.readMembers = nil
      let next = await PlaylistDetailFixture.read(model, list)
      check(tag + "retry", next.state == "loaded" && next.controls?.entries == rows)
    }
    check(tag + "ownership", model.error == nil && model.queue == old && model.plex.attempts == 0
          && model.plex.requestedLists == Array(repeating: list.id, count: event == .retry ? 2 : 1))
  }

  // Drive the same view task through late delivery and out-of-order completion.
  static func detailLifetime(_ w: World) async throws {
    let (list, rows) = prepareDetail(w)
    let model = w.model, context = w.model.libraryPresentationID
    let view = PlaylistReadFixture(model, list)
    let initial = view.retry
    await view.receive(initial, context: context)
    check("detail.task.initial", view.entries == rows && model.plex.requestedLists.count == 1)
    let cancelled = Task { @MainActor in await view.receive(initial, context: context) }
    cancelled.cancel()
    await cancelled.value
    check("detail.task.cancelled", view.entries == rows && model.plex.requestedLists.count == 1)
    let revised = Array(rows.reversed())
    model.plex.members = revised
    view.retry = UUID()
    await view.receive(view.retry, context: context)
    check("detail.task.retried", view.entries == revised && model.plex.requestedLists.count == 2)
    model.plex.members = rows
    await view.receive(initial, context: context)
    check("detail.task.old", view.entries == revised && model.plex.requestedLists.count == 2)
    let gate = AppModel.LeaseGate()
    model.plex.readMembers = { await gate.wait() }
    let token = view.retry
    let pending = Task { @MainActor in await view.receive(token, context: context) }
    while gate.pending == nil { await Task.yield() }
    model.plex.readMembers = nil
    check("detail.task.pending", view.entries == nil && model.plex.requestedLists.count == 3)
    view.retry = UUID()
    await view.receive(view.retry, context: context)
    model.plex.members = revised
    gate.release()
    await pending.value
    check("detail.task.latest", view.entries == rows && model.plex.requestedLists.count == 4)
    await view.receive(view.retry, context: UUID())
    check("detail.task.context", view.entries == rows && model.plex.requestedLists.count == 4)
    check("detail.task.boundary", model.plex.attempts == 0 && model.queue == w.legacy.entries
          && !model.playback.playbackRequested)
  }

  // The retained playlist catalogue stays available for recovery. Its
  // actions must disappear even when there were no saved choices onscreen.
  static func uncertainPlaylistSave(_ w: World) async throws {
    let (list, rows) = prepareDetail(w)
    let target = try await savedControls(w)
    let writer = PageWriter()
    let live = try LibraryStore(root: w.root, manifestWriter: { data, url in try writer.write(data, to: url) })
    let model = AppModel()
    model.enter(store: live, principal: w.context.principal, key: rows[0].track.id)
    model.registerLegacy(w.legacy)
    model.playlists = [list]
    model.plex.members = rows
    model.configureSystemIntegrations()
    let bridge = IntegrationBridge.shared
    let initial = try unwrap(bridge.browse(limit: 2))
    let choice = bridge.captureSelection(.playlist(try unwrap(initial.rows.playlists.first)), in: initial.scope)
    let read = await PlaylistDetailFixture.read(model, list)
    let view = try unwrap(read.controls)
    let notices = LibraryPublications.shared.notices
    let context = try unwrap(model.downloadsContext)
    check("detail.reopen.visible", bridge.playlists.count == 1 && initial.rows.playlists.count == 1
          && model.downloadsSnapshot == nil && model.downloadedPlaylists == nil)
    writer.arm(.failAfter)
    do {
      try await live.removeRetention(target.snapshot.id, account: context.accountID)
      throw FixtureError.setup
    } catch is MusicError {}
    guard await live.manifestRequiresReopen else { throw FixtureError.setup }
    await model.refresh()
    check("detail.reopen.library", model.musicNeedsReopen && model.playlists == [list]
          && model.playlistRefreshMessage == AppModel.MusicPageAction.reopenMessage && !model.stillLists(list))
    check("detail.reopen.withdrawal", LibraryPublications.shared.notices == notices + 1)
    check("detail.reopen.voice", bridge.playlists.isEmpty)
    check("detail.reopen.car", bridge.browse(limit: 2)?.rows.playlists.isEmpty == true)
    let result = await carResult(choice)
    check("detail.reopen.stale", result != .played && view.play() == nil && view.select(rows[2]) == nil)
    check("detail.reopen.boundary", model.queue == w.legacy.entries && !model.playback.playbackRequested
          && model.plex.attempts == 0 && model.plex.requestedLists == [list.id] && model.plex.discoveryRequests == 0)
  }

  static func tapDetail(_ w: World, _ button: DetailButton, _ change: DetailChange) async throws {
    let tag = "detail." + button.rawValue + "." + change.rawValue + "."
    let model = w.model
    let (list, rows) = prepareDetail(w)
    let read = await PlaylistDetailFixture.read(model, list)
    let view = try unwrap(read.controls)
    model.plex.members = []
    let old = model.queue
    switch change {
    case .notes: model.playlists[0].summary = "A new note"
    case .moved: model.playlists.reverse()
    case .renamed: model.playlists[0].title = "Another playlist"
    case .smart: model.playlists[0].isSmart.toggle()
    case .count: model.playlists[0].totalCount = 4
    case .ambiguous: model.playlists.append(list)
    case .removed: model.playlists.removeFirst()
    case .session: model.libraryPresentationID = UUID()
    case .activating: model.prepareHook = { [weak model] in model?.playlists.removeFirst() }
    case .audio: model.allowAudio = false
    case .intact, .pause, .waiting: break
    }
    let task = button == .play ? view.play() : view.select(rows[2])
    if change == .waiting { model.playlists.removeFirst() }
    if change == .pause { phonePause(model) }
    let dispatched = await task?.value
    let accepted = [.intact, .notes, .moved].contains(change)
    let deferred = [.waiting, .activating, .pause, .audio].contains(change)
    let index = button == .play ? 0 : 2
    check(tag + "admission", (task != nil) == (accepted || deferred))
    check(tag + "result", (dispatched == true) == accepted)
    check(tag + "order", accepted ? (model.queue.map(\.track) == rows.map(\.track)
          && Set(model.queue.map(\.id)).count == 3 && model.playback.currentEntryID == model.queue[index].id)
          : model.queue == old)
    check(tag + "boundary", model.plex.attempts == 0 && model.plex.requestedLists == [list.id]
          && model.playback.playbackRequested == accepted)
  }
}
