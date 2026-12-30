// Use the application's real CarPlay selection, playlist callback, command
// fence and queue. The media device and Plex transport remain inert.
import Foundation
import PlexKit
import RevAMPedDomain
@testable import LibraryStore
@testable import PlaybackKit

extension QueueLifetime {
  enum CarOutcome: Equatable { case played, superseded, unavailable, audio, other }
  enum CarListEvent: String, CaseIterable {
    case intact, unrelated, description, moved, removed, renamed, emptied, count, shorter, longer
    case wrongServer = "wrong-server", duplicate, pause, pausedError = "paused-error"
    case cancelled, before, after, changed, notes, failure, audio
  }

  static func carResult(_ action: IntegrationBridge.CarPlaySelection) async -> CarOutcome {
    do {
      try await IntegrationBridge.shared.playSelection(action)
      return .played
    } catch is CancellationError { return .superseded }
    catch IntegrationError.contentUnavailable { return .unavailable }
    catch IntegrationError.playbackUnavailable { return .audio }
    catch { return .other }
  }

  // Pause before the audio session returns or just after queue publication.
  // In either case the driver's older task no longer owns error presentation.
  static func phonePause(_ model: AppModel) {
    guard model.admitQueueCommand(.pause) != nil else { return }
    model.playback.pause()
  }

  static func carPlaylist(_ w: World, event: CarListEvent) async throws {
    let model = w.model
    let tag = "car.list." + event.rawValue + "."
    let (list, entries) = prepareDetail(w)
    let a = entries[0].track
    model.configureSystemIntegrations()
    let bridge = IntegrationBridge.shared
    let page = try unwrap(bridge.browse(limit: 2))
    let row = try unwrap(page.rows.playlists.first)
    let action = bridge.captureSelection(.playlist(row), in: page.scope)
    model.plex.readMembers = { [weak model] in
      guard let model else { throw FixtureError.setup }
      switch event {
      case .intact: break
      case .unrelated: model.playlists.removeLast()
      case .description: model.playlists[0].summary = "Updated note"
      case .moved: model.playlists.reverse()
      case .removed: model.playlists.removeFirst()
      case .renamed: model.playlists[0].title = "Different list"
      case .emptied: model.playlists[0].totalCount = 0
      case .count: model.playlists[0].totalCount = 4
      case .shorter: model.plex.members.removeLast()
      case .longer: model.plex.members.append(.init(id: "four", track: a))
      case .wrongServer:
        model.plex.members[1] = .init(id: "two", track: anotherSong(a, key: "guest", server: "else"))
      case .duplicate: model.plex.members[2] = entries[0]
      case .pause: phonePause(model)
      case .pausedError:
        phonePause(model)
        throw MusicError.serverUnavailable
      case .cancelled: withUnsafeCurrentTask { $0?.cancel() }
      case .before: model.prepareHook = { [weak model] in if let model { phonePause(model) } }
      case .after: model.playback.afterLoad = { [weak model] in if let model { phonePause(model) } }
      case .changed: model.prepareHook = { [weak model] in model?.playlists.removeFirst() }
      case .notes: model.prepareHook = { [weak model] in model?.playlists[0].summary = "New note" }
      case .failure: throw MusicError.serverUnavailable
      case .audio: model.allowAudio = false
      }
    }
    let task = Task { @MainActor in await carResult(action) }
    let result = await task.value
    let expected: CarOutcome = switch event {
    case .intact, .unrelated, .description, .moved, .notes: .played
    case .pause, .pausedError, .before, .after, .cancelled: .superseded
    case .audio: .audio
    default: .unavailable
    }
    let committed = expected == .played || event == .after
    check(tag + "result", result == expected)
    check(tag + "order", committed ? (model.queue.map(\.track) == entries.map(\.track)
        && model.queue.allSatisfy { $0.playbackPolicy == .automatic }
        && Set(model.queue.map(\.id)).count == entries.count) : model.queue == w.legacy.entries)
    check(tag + "transport", model.playback.playbackRequested == (expected == .played))
    check(tag + "scope", model.plex.requestedLists == [list.id] && model.plex.attempts == 0
      && model.playbackLeaseIDs.isEmpty && (event == .failure || model.error == nil))
  }

  enum CarTrackEvent: String, CaseIterable {
    case intact, moved, genre, removed, title, artist, part, saved, before, after, audio
  }

  static func carTrack(_ w: World, _ event: CarTrackEvent) async throws {
    let model = w.model, a = w.saved.track
    let tag = "car.track." + event.rawValue + "."
    model.tracks = [a, anotherSong(a, key: "next", server: a.id.server)]
    model.configureSystemIntegrations()
    let bridge = IntegrationBridge.shared
    let page = try unwrap(bridge.browse(limit: 4))
    let action = bridge.captureSelection(.song(try unwrap(page.rows.tracks.first), .library), in: page.scope)
    switch event {
    case .intact: break
    case .before: model.prepareHook = { [weak model] in if let model { phonePause(model) } }
    case .after: model.playback.afterLoad = { [weak model] in if let model { phonePause(model) } }
    case .audio: model.allowAudio = false
    default:
      model.prepareHook = { [weak model] in
        guard let model else { return }
        switch event {
        case .moved: model.tracks.reverse()
        case .genre: model.tracks[0].genres = ["Ambient"]
        case .removed: model.tracks.removeFirst()
        case .title: model.tracks[0].title = "Renamed"
        case .artist: model.tracks[0].artist = "New artist"
        case .part: model.tracks[0].parts = []
        case .saved:
          model.offlineTracks = [a]
          model.tracks.removeFirst()
        default: break
        }
      }
    }
    let result = await carResult(action)
    let expected: CarOutcome = switch event {
    case .intact, .moved, .genre: .played
    case .before, .after: .superseded
    case .audio: .audio
    default: .unavailable
    }
    let committed = expected == .played || event == .after
    check(tag + "result", result == expected)
    check(tag + "order", committed ? (model.queue.map(\.track) == [a]
          && model.queue.first?.playbackPolicy == .automatic) : model.queue == w.legacy.entries)
    check(tag + "transport", model.playback.playbackRequested == (expected == .played))
    check(tag + "quiet", model.plex.requestedLists.isEmpty && model.plex.attempts == 0 && model.playbackLeaseIDs.isEmpty)
  }

  enum CarSourceEvent: String, CaseIterable { case part, edition, path, alternative, activation }

  static func carSource(_ w: World, _ event: CarSourceEvent) async throws {
    let model = w.model
    let tag = "car.source." + event.rawValue + "."
    var song = w.saved.track
    let first = try unwrap(song.parts.first)
    let path = "/library/parts/fixture/caf\u{e9}.wav"
    let alternate = "/library/parts/fixture/cafe\u{301}.wav"
    song.parts = [.init(id: first.id, path: path, size: first.size, mediaVersionID: "original")]
    if event == .alternative { song.parts.append(first) }
    var replacement = song
    switch event {
    case .part:
      replacement.parts[0] = .init(id: "other", path: path, size: first.size, mediaVersionID: "original")
    case .edition:
      replacement.parts[0] = .init(id: first.id, path: path, size: first.size, mediaVersionID: "revised")
    case .path, .activation:
      replacement.parts[0] = .init(id: first.id, path: alternate, size: first.size, mediaVersionID: "original")
    case .alternative:
      replacement.parts[1] = .init(id: first.id, path: first.path, size: first.size, mediaVersionID: "added")
    }
    model.tracks = [song]
    model.configureSystemIntegrations()
    let bridge = IntegrationBridge.shared
    let layout = CarPlayNavigation(maximumTabs: 4, maximumItems: 2, maximumSections: 1)
    let original = try unwrap(layout.displayPage(from: bridge))
    let old = try unwrap(original.rows.tracks.first)
    let choice = CarPlayNavigation.Choice.song(old, .library)
    let held = try unwrap(bridge.captureDisplayedSelection(choice, in: original.scope) { original })
    if event == .activation {
      model.prepareHook = { [weak model] in model?.tracks = [replacement] }
    } else {
      model.tracks = [replacement]
    }
    check(tag + "stale", await carResult(held) == .unavailable)
    model.prepareHook = nil
    check(tag + "quiet", model.queue == w.legacy.entries && !model.playback.playbackRequested)
    let fresh = try unwrap(layout.displayPage(from: bridge))
    let current = try unwrap(fresh.rows.tracks.first)
    check(tag + "stable", current.id == old.id && current.title == old.title && current.artist == old.artist)
    // A delayed handler can arrive before the observation callback updates its cached page.
    let delayed = bridge.captureDisplayedSelection(choice, in: original.scope) { original }
    check(tag + "handler", delayed == nil)
    check(tag + "refresh", current != old && fresh != original)
    let tap = try unwrap(bridge.captureDisplayedSelection(.song(current, .library), in: fresh.scope) { fresh })
    check(tag + "played", await carResult(tap) == .played && model.playback.playbackRequested)
    check(tag + "bound", model.queue.count == 1 && model.queue[0].track.matchesDisplayedTrack(replacement)
          && model.queue[0].playbackPolicy == .automatic)
    check(tag + "isolated", model.plex.requestedLists.isEmpty && model.plex.attempts == 0 && model.playbackLeaseIDs.isEmpty)
  }

  enum CarSavedSource: String, CaseIterable { case song, saved }
  enum CarSavedEvent: String, CaseIterable { case normal, replaced, refreshed, before, after, audio }

  static func carSaved(_ w: World, _ source: CarSavedSource, _ event: CarSavedEvent) async throws {
    let ui = try await savedControls(w)
    let model = w.model, a = w.saved.track
    let tag = "car." + source.rawValue + "." + event.rawValue + "."
    let original = try unwrap(model.downloadsSnapshot?.byRecording[a.id])
    model.configureSystemIntegrations()
    let bridge = IntegrationBridge.shared
    let page = try unwrap(bridge.browse(limit: 4))
    let choice: CarPlayNavigation.Choice = switch source {
    case .song: .song(try unwrap(page.rows.offline.first), .offline)
    case .saved: .saved(try unwrap(page.rows.saved.first { $0.id == ui.snapshot.id }))
    }
    let action = bridge.captureSelection(choice, in: page.scope)
    switch event {
    case .normal: break
    case .replaced, .refreshed:
      try await changeOriginal(w, a)
      if event == .refreshed { await model.restoreDownloads() }
    case .before: model.prepareHook = { [weak model] in if let model { phonePause(model) } }
    case .after: model.playback.afterLoad = { [weak model] in if let model { phonePause(model) } }
    case .audio: model.allowAudio = false
    }
    let outcome = await carResult(action)
    let expected: CarOutcome = switch event {
    case .normal: .played
    case .before, .after: .superseded
    case .replaced, .refreshed: .unavailable
    case .audio: .audio
    }
    check(tag + "result", outcome == expected)
    let committed = event == .normal || event == .after
    let count = source == .song ? 1 : 2
    check(tag + "bound", committed ? (model.queue.count == count && Set(model.queue.map(\.id)).count == count
      && model.queue.allSatisfy { $0.track == a && $0.playbackPolicy == .downloadedOnly
        && model.playback.selectedOriginalID(for: $0) == original.artifactID }) : model.queue == w.legacy.entries)
    check(tag + "transport", model.playback.playbackRequested == (event == .normal))
    check(tag + "quiet", model.plex.requestedLists.isEmpty && model.plex.attempts == 0 && model.playbackLeaseIDs.isEmpty)
  }
}
