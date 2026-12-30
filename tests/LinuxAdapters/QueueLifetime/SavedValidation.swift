// Exercise the phone controls across a suspended Store call. The fixture
// retains a button receipt for inspection, never for dispatch or replacement.
import Foundation
import RevAMPedDomain

@testable import LibraryStore
@testable import PlaybackKit

extension QueueLifetime {
  enum MixRefresh: String, CaseIterable { case deferred, reading, activating, unchanged }

  @MainActor private final class MixListing {
    var revision = UUID()
    var admissions = 0
    var activations = 0
  }

  // A mix can be rebuilt from the same titles while playback is being admitted.
  // Keep the command and verified original current. Only the listing changes.
  static func mixListing(_ world: World, change: MixRefresh) async throws {
    let tag = "mix.listing." + change.rawValue + "."
    _ = try await savedControls(world)
    let model = world.model, track = world.saved.track, listing = MixListing()
    let displayed = listing.revision, before = model.playback.queueRevisionID
    let claim = try unwrap(model.admitPlay([track], playbackPolicy: .downloadedOnly))
    let hold = SavedReadHold()
    model.prepareHook = {
      listing.activations += 1
      if change == .activating { listing.revision = UUID() }
    }
    defer { model.prepareHook = nil }
    if change == .deferred { listing.revision = UUID() }
    let task = SavedReadHold.$current.withValue(change == .deferred ? nil : hold) {
      Task { @MainActor in
        await model.play([track], startingAtIndex: 0, admitted: claim,
                         playbackPolicy: .downloadedOnly) {
          listing.admissions += 1
          return displayed == listing.revision
        }
        return model.playback.queueRevisionID != before
      }
    }
    if change != .deferred {
      try await awaitHold(hold.gate, during: task)
      if change == .reading { listing.revision = UUID() }
    }
    hold.gate.release()
    let replaced = await task.value
    let accepted = change == .unchanged
    check(tag + "verified", change == .deferred ? listing.admissions > 0 : hold.route == .song && hold.verified)
    check(tag + "activation", listing.activations == (accepted || change == .activating ? 1 : 0))
    check(tag + "queue", replaced == accepted && (accepted
      ? model.queue.count == 1 && model.queue.first?.track.id == track.id
      : model.queue == world.legacy.entries))
    let leases = await world.store.leases
    check(tag + "balanced", leases.isEmpty && model.playbackLeaseIDs.isEmpty && model.plex.attempts == 0)
  }

  enum SavedInterruption: String, CaseIterable {
    case caller, pause, advance, revision, restore, departure, rejected
  }

  private enum HoldFailure: Error { case returnedWithoutHold, timedOut }

  // Observe completion on the same actor as the gate. A refused command
  // fails immediately. The deadline only protects against a stuck command.
  private static func awaitHold(_ gate: AppModel.LeaseGate, during request: Task<Bool, Never>) async throws {
    var returned = false
    Task { @MainActor in
      _ = await request.value
      returned = true
    }
    let deadline = ContinuousClock.now + .seconds(5)
    while gate.pending == nil {
      if returned { throw HoldFailure.returnedWithoutHold }
      if ContinuousClock.now >= deadline {
        request.cancel()
        throw HoldFailure.timedOut
      }
      await Task.yield()
    }
  }

  private static func heldTap(_ ui: SavedPlaylistFixture, _ control: SavedControl?, _ hold: SavedReadHold)
    async throws -> Task<Bool, Never>
  {
    let task = try unwrap(SavedReadHold.$current.withValue(hold) { () -> Task<Bool, Never>? in
      if let control { return control.tap(ui) }
      return SavedSongFixture(model: ui.model, track: ui.snapshot.occurrences[0].track,
        context: ui.context.presentationID).play()
    })
    try await awaitHold(hold.gate, during: task)
    guard hold.route == (control == nil ? .song : .playlist) else {
      hold.gate.release()
      _ = await task.value
      throw FixtureError.setup
    }
    return task
  }

  static func interruptValidation(_ w: World, playlist: Bool, event: SavedInterruption) async throws {
    let tag = "validation." + (playlist ? "playlist." : "song.") + event.rawValue + "."
    let ui = try await savedControls(w)
    let m = w.model, p = m.playback, hold = SavedReadHold()
    if event == .advance || event == .revision {
      guard m.appendToQueue([w.saved.track], playbackPolicy: .downloadedOnly) else { throw FixtureError.setup }
    }
    p.resume()
    let revision = p.queueRevisionID, selected = p.currentEntryID
    let request = try await heldTap(ui, playlist ? .play : nil, hold)
    defer { hold.gate.release() }
    switch event {
    case .caller:
      request.cancel()
    case .pause:
      // The last-row Next button is an explicit pause even with no new row.
      let advance = m.requestAdvance(previous: false, expectedContextID: ui.context.presentationID,
                                     expectedRevision: revision)
      check(tag + "paused", advance == nil && !p.playbackRequested && p.currentEntryID == selected)
    case .advance:
      let advance = try unwrap(m.requestAdvance(previous: false, expectedContextID: ui.context.presentationID,
                                                expectedRevision: revision))
      await advance.value
      check(tag + "advanced", p.currentEntryID == m.queue.last?.id && p.currentEntryID != selected)
    case .revision:
      // Controller-driven changes can round-trip to the same visible queue
      // without admitting another button. Exercise its state observer.
      await p.next()
      m.observeQueueChange()
      await p.previous()
      m.observeQueueChange()
      check(tag + "changed", p.currentEntryID == selected && p.queueRevisionID != revision)
    case .restore:
      await m.restoreSavedLegacy()
      check(tag + "restored", p.snapshot == w.legacy && !p.playbackRequested)
    case .departure:
      await m.leaveProfile()?.value
      check(tag + "retired", m.libraryPresentationID != ui.context.presentationID)
    case .rejected:
      let stale = SavedSongFixture(model: m, track: w.saved.track, context: UUID())
      let invalid = ui.select(ui.snapshot.occurrences[1])
      let moved = m.moveQueueEntry(UUID(), before: nil)
      m.observeQueueChange()
      check(tag + "denied", stale.play() == nil && invalid == nil && !moved && p.queueRevisionID == revision)
    }
    let expected = p.snapshot, before = p.queueRevisionID, active = p.playbackRequested
    hold.gate.release()
    let dispatched = await request.value
    if event == .rejected {
      check(tag + "verified", hold.verified && !hold.storeCancelled && !hold.taskCancelled)
      check(tag + "dispatched", dispatched && p.queueRevisionID != before && p.currentEntryID != selected
        && m.queue.count == (playlist ? 2 : 1) && p.playbackRequested)
    } else {
      check(tag + "cancelled", hold.taskCancelled && hold.storeCancelled && !hold.verified)
      check(tag + "preserved", !dispatched && p.snapshot == expected && p.queueRevisionID == before
        && p.playbackRequested == active)
    }
    let leases = await w.store.leases
    check(tag + "quiet", m.error == nil && m.downloadedPlaylists?.playbackNotice == nil
      && leases.isEmpty && m.playbackLeaseIDs.isEmpty && m.plex.attempts == 0)
  }

  static func supersedeValidation(_ w: World, first: SavedControl?, late: Bool) async throws {
    let tag = "validation." + (first?.rawValue ?? "song") + (late ? ".late." : ".overlap.")
    let ui = try await savedControls(w)
    let m = w.model, old = SavedReadHold(), newer = SavedReadHold()
    let before = m.playback.snapshot
    let a = try await heldTap(ui, first, old)
    defer { old.gate.release(); newer.gate.release() }
    // Repeat the identical command or switch between a song and a playlist.
    let replacement: SavedControl? = late ? (first == nil ? .occurrence : nil) : first
    let b = try await heldTap(ui, replacement, newer)
    if late {
      newer.gate.release()
      let applied = await b.value
      check(tag + "newer", applied && newer.verified && !newer.taskCancelled && !newer.storeCancelled
        && m.playback.currentEntryID == m.queue.last?.id && m.queue.count == (replacement == nil ? 1 : 2))
    } else {
      old.gate.release()
      let applied = await a.value
      check(tag + "waiting", !applied && m.playback.snapshot == before)
      // The late cleanup of A must not clear the handle for B.
      let appended = m.appendToQueue([w.saved.track], playbackPolicy: .downloadedOnly)
      check(tag + "append", appended && m.queue.count == before.entries.count + 1)
    }
    let committed = m.playback.snapshot, revision = m.playback.queueRevisionID
    let pending = late ? a : b
    (late ? old : newer).gate.release()
    let applied = await pending.value
    check(tag + "cancelled", old.taskCancelled && old.storeCancelled && !old.verified
      && (late || (newer.taskCancelled && newer.storeCancelled && !newer.verified)))
    check(tag + "preserved", !applied && m.playback.snapshot == committed && m.playback.queueRevisionID == revision)
    await m.persistQueue()
    let stored = await w.store.queue(account: w.saved.track.id.account)
    check(tag + "stored", stored == committed && m.error == nil && m.downloadedPlaylists?.playbackNotice == nil
      && m.plex.attempts == 0)
  }

  // A new selection can legitimately fail. Its refresh and notice must
  // survive the superseded button returning on the same page.
  static func replacementFailure(_ w: World, playlist: Bool) async throws {
    let tag = "validation." + (playlist ? "playlist." : "song.") + "failed."
    let ui = try await savedControls(w)
    let m = w.model, a = SavedReadHold(), b = SavedReadHold(), track = w.saved.track
    let prior = try unwrap(m.downloadsSnapshot?.byRecording[track.id]?.artifactID)
    var activations = 0
    m.prepareHook = { activations += 1 }
    m.playback.resume()
    let before = m.playback.snapshot, revision = m.playback.queueRevisionID
    let old = try await heldTap(ui, playlist ? nil : .play, a)
    defer { a.gate.release(); b.gate.release() }
    let newer = try await heldTap(ui, playlist ? .play : nil, b)
    try await changeOriginal(w, track)
    b.gate.release()
    let applied = await newer.value
    let fresh = try unwrap(m.downloadsSnapshot?.byRecording[track.id]?.artifactID)
    let view = try unwrap(m.downloadedPlaylists), message = m.error
    check(tag + "refresh", !applied && !b.taskCancelled && !b.storeCancelled && !b.verified && prior != fresh
      && (playlist ? view.playbackNotice?.collectionID == ui.snapshot.id && message == nil
                   : view.playbackNotice == nil && message != nil))
    a.gate.release()
    let stale = await old.value
    check(tag + "cancelled", !stale && a.taskCancelled && a.storeCancelled && !a.verified)
    check(tag + "quiet", m.error == message && m.downloadedPlaylists?.readID == view.readID
      && m.downloadedPlaylists?.playbackNotice?.text == view.playbackNotice?.text
      && m.playback.snapshot == before && m.playback.queueRevisionID == revision
      && m.playback.playbackRequested && activations == 0)
    let retry: Task<Bool, Never>?
    if playlist {
      retry = SavedPlaylistFixture(model: m, snapshot: try unwrap(view.snapshots.first), context: ui.context).play()
    } else {
      retry = SavedSongFixture(model: m, track: track, context: ui.context.presentationID).play()
    }
    let accepted = await retry?.value
    check(tag + "retry", accepted == true && activations == 1 && m.error == nil
      && m.downloadedPlaylists?.playbackNotice == nil && m.queue.count == (playlist ? 2 : 1)
      && m.queue.allSatisfy { m.playback.selectedOriginalID(for: $0) == fresh } && m.plex.attempts == 0)
  }

  static func pauseAfterValidation(_ w: World, playlist: Bool) async throws {
    let tag = "validation." + (playlist ? "playlist." : "song.") + "committed."
    let ui = try await savedControls(w)
    let m = w.model, p = m.playback, hold = SavedReadHold(), load = AppModel.LeaseGate()
    let request = try await heldTap(ui, playlist ? .occurrence : nil, hold)
    p.holdLoad = load
    defer { load.release(); p.holdLoad = nil }
    hold.gate.release()
    try await awaitHold(load, during: request)
    let committed = p.snapshot
    let pause = m.requestAdvance(previous: false, expectedContextID: ui.context.presentationID,
                                 expectedRevision: p.queueRevisionID)
    load.release()
    let receipt = await request.value
    check(tag + "paused", hold.verified && pause == nil && !receipt && !p.playbackRequested
      && !p.loadWasCancelled && !request.isCancelled && p.snapshot == committed)
    await m.persistQueue()
    let stored = await w.store.queue(account: w.saved.track.id.account)
    check(tag + "stored", stored == committed && committed.currentID == committed.entries.last?.id)
    guard let entry = p.currentEntry, case .acquisition(let open) = p.resolver else { throw FixtureError.setup }
    let source = try await open(entry)
    let selected = p.selectedOriginalID(for: entry)
    let held = !m.playbackLeaseIDs.isEmpty && source.expectedOriginal != nil
    try await source.close()
    let leases = await w.store.leases
    check(tag + "lease", held && selected == ui.snapshot.availableArtifacts[entry.track.id]
      && leases.isEmpty && m.playbackLeaseIDs.isEmpty && m.plex.attempts == 0)
  }
}
