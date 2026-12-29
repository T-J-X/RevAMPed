// Real controller decisions at the end of an occurrence. The output spy
// records intents and completions without touching a native audio route.
import Foundation
import LibraryStore
import PlaybackKit
import RevAMPedDomain

extension QueueLifetime {
  enum EndRecovery: String, CaseIterable {
    case terminal, trackSleep, reset, explicitScrub, ordinaryStop
  }

  static func replayAfterStop(_ w: World, event: EndRecovery) async throws {
    let tag = "end." + event.rawValue.lowercased() + "."
    let c = w.model.playback
    let sleeping = event == .trackSleep
    let adapter = try await start(w, at: sleeping ? 0 : 2)
    #if REPLAY_MAC_OUTPUT
    _ = adapter
    #endif
    let entry = try unwrap(c.currentEntry)
    let rows = c.queue
    let originalRevision = c.queueRevisionID
    // The last periodic observation need not equal the item's duration.
    // Only actual delivery on this occurrence can establish that it ended.
    c.playhead.elapsed = 0.039
    if sleeping { check(tag + "armed", c.setSleepTimer(endOfTrack: true)) }
    let notify = try unwrap(c.captureEndObserverDelivery())
    let queued = notify()
    if event != .ordinaryStop {
      await queued()
      await queued()
      check(tag + "ended", c.history.count == 1 && c.history[0].track == entry.track)
      check(tag + "still-selected", c.queue == rows && c.currentEntryID == entry.id)
      check(tag + "phase", c.phase == (sleeping ? .paused : .ended) && !c.sleepTimer.isActive)
      check(tag + "playhead", c.playhead.elapsed == 0.039 && !c.playbackRequested)
      if event == .explicitScrub { c.seek(to: 0.017) }
    }
    let desired: Double = event == .ordinaryStop ? 0.039 : (event == .explicitScrub ? 0.017 : 0)
    check(tag + "snapshot", c.snapshot.position == desired)
    let session = try c.listeningSession(owner: w.context.owner)
    check(tag + "typed", session.position == desired && session.currentID == entry.id)
    await w.model.persistQueue()
    let saved = try await w.store.listeningSession(owner: w.context.owner, in: w.access)
    check(tag + "durable", saved?.position == desired && saved?.currentID == entry.id)
    let restored = HarnessController()
    let reopened = try LibraryStore(root: w.root)
    let selection = try await reopened.prepareListeningSession(
      owner: w.context.owner, revision: try unwrap(saved).revision, in: w.access)
    restored.restoreListening(selection.session, tracks: selection.recordings.map(\.track),
                              acquisitionResolver: { _ in throw FixtureError.unavailable })
    check(tag + "restored", restored.snapshot == c.snapshot && restored.currentEntryID == entry.id)
    check(tag + "restored-paused", restored.phase == .paused && !restored.playbackRequested &&
          restored.starts == 0 && restored.player.currentItem == nil && restored.player.playPositions.isEmpty)

    #if REPLAY_MAC_OUTPUT
    c.stop()
    #else
    if event == .reset { adapter.interrupt(reset: true) }
    else { await adapter.receive(.stop) }
    #endif
    check(tag + "detached", c.player.currentItem == nil && !c.playbackRequested)
    check(tag + "detached-position", c.playhead.elapsed == desired && c.snapshot.position == desired)
    await queued()
    check(tag + "stale", c.currentEntryID == entry.id && c.queueRevisionID == originalRevision)
    check(tag + "history", c.history.count == (event == .ordinaryStop ? 0 : 1))
    #if REPLAY_MAC_OUTPUT
    c.resume()
    #else
    await adapter.receive(.play)
    #endif
    await c.preparationTask?.value
    check(tag + "resume", c.player.playPositions == [0, desired] && c.playhead.elapsed == desired)
    check(tag + "identity", c.currentEntryID == entry.id && c.queue == rows)
    check(tag + "one-resolution", c.starts == 2 && c.playbackRequested && c.error == nil)
  }

  static func undoEnd(_ w: World, scrub: Bool) async throws {
    let tag = scrub ? "end.scrub-undo." : "end.undo."
    let c = w.model.playback
    _ = try await start(w, at: 2)
    let rows = c.queue
    let selected = rows[2]
    c.playhead.elapsed = 0.039
    let ended = try unwrap(c.captureEndCompletion())
    await ended()
    if scrub { c.seek(to: 0.017) }
    let desired = scrub ? 0.017 : 0
    await c.remove(selected.id)
    check(tag + "removed", c.currentEntryID == nil && c.queue == Array(rows.prefix(2)))
    await c.undoQueue()
    await ended()
    check(tag + "second-copy", c.queue == rows && c.currentEntryID == selected.id)
    check(tag + "position", c.playhead.elapsed == desired && c.snapshot.position == desired)
    check(tag + "paused", !c.playbackRequested && c.starts == 2 && c.player.playPositions == [0])
    check(tag + "history", c.history.count == 1)
    await w.model.persistQueue()
    let saved = try await w.store.listeningSession(owner: w.context.owner, in: w.access)
    check(tag + "durable", saved?.currentID == selected.id && saved?.position == desired)
    c.resume()
    await c.preparationTask?.value
    check(tag + "resume", c.player.playPositions == [0, desired] && c.currentEntryID == selected.id)
  }

  static func ordinaryEnd(_ w: World) async throws {
    let model = w.model
    let c = model.playback
    let request = try unwrap(model.requestPlayback([w.saved.track], expectedContextID: model.libraryPresentationID))
    check("end.library.accepted", await request.value)
    await c.preparationTask?.value
    let entry = try unwrap(c.currentEntry)
    c.playhead.elapsed = 0.029
    let ended = try unwrap(c.captureEndCompletion())
    await ended()
    await model.persistQueue()
    let saved = await w.store.queue(account: w.saved.track.id.account)
    check("end.library.durable", saved.position == 0 && saved.currentID == entry.id && saved.entries == [entry])
    let restored = HarnessController()
    restored.restore(entries: saved, acquisitionResolver: { _ in throw FixtureError.unavailable })
    check("end.library.restored", restored.snapshot == saved && restored.currentEntry == entry)
    check("end.library.paused", restored.starts == 0 && !restored.playbackRequested &&
          restored.phase == .paused && restored.player.currentItem == nil && restored.player.playPositions.isEmpty)
    check("end.library.distinct", !model.isPersonalQueue && !restored.isPersonalQueue)
  }

  // The SDK-only completion study deliberately delivers the same ticket
  // while the first source is still parked, with no attached item.
  static func replayWhileResolving(_ w: World, event: EndRecovery) async throws {
    let c = w.model.playback, output = c.player
    let tag = "end.resolving." + event.rawValue.lowercased() + "."
    let desired = event == .explicitScrub ? 0.017 : 0
    c.onResolve = {
      c.seek(to: 0.039)
      if event == .trackSleep { _ = c.setSleepTimer(endOfTrack: true) }
      guard let end = c.captureEndCompletion() else { check(tag + "listener", false); return }
      await end()
      check(tag + "finished", c.history.count == 1 && !c.playbackRequested &&
            c.phase == (event == .trackSleep ? .paused : .ended))
      if event == .explicitScrub { c.seek(to: desired) }
      c.resume()
      await end()
      check(tag + "pending", c.phase == .preparing && c.playbackRequested &&
            c.starts == 1 && output.currentItem == nil && output.playPositions.isEmpty)
      check(tag + "retained", c.snapshot.position == desired && c.history.count == 1)
    }
    let index = event == .trackSleep ? 0 : 2
    _ = try await start(w, at: index)
    check(tag + "one-load", c.starts == 1 && output.playPositions == [desired] && output.detachedSeeks == 0)
    check(tag + "selected", c.currentEntryID == c.queue[index].id && c.history.count == 1)
  }

  enum Rewind: String, CaseIterable {
    case success, sleep, interrupted, sleepFailure, paused, stopped, replaced, scrub, scrubFailure, newer, route
  }

  static func replayAttachedEnd(_ w: World, event: Rewind) async throws {
    let tag = "end.attached." + event.rawValue.lowercased() + "."
    let sleep = event == .sleep || event == .sleepFailure
    let scrubbed = event == .scrub || event == .scrubFailure
    let c = w.model.playback, output = c.player
    let adapter = try await start(w, at: sleep ? 0 : 2)
    let rows = c.queue
    let selected = try unwrap(c.currentEntryID)
    if sleep { check(tag + "armed", c.setSleepTimer(endOfTrack: true)) }
    output.reachEnd()
    c.publishItemTime()
    let end = try unwrap(c.captureEndCompletion())
    await end()
    check(tag + "consumed", c.history.count == 1 && c.playhead.elapsed > 0 && c.snapshot.position == 0)
    output.holdScrub = true
    if scrubbed { c.seek(to: 0.017) }
    #if REPLAY_MAC_OUTPUT
    _ = adapter
    c.resume()
    #else
    await adapter.receive(.play)
    #endif
    check(tag + "held", output.heldSeeks == 1 && c.phase == .preparing && c.playbackRequested)
    c.resume()
    await end()
    c.publishItemTime()
    check(tag + "quiet", output.heldSeeks == 1 && output.playPositions == [0] && c.starts == 1)
    let desired: Double = scrubbed || event == .newer ? 0.017 : 0
    if event == .newer {
      c.seek(to: desired)
      check(tag + "superseded", output.heldSeeks == 2)
      output.finishScrub(accepted: false)
    }
    check(tag + "saved", c.snapshot.position == desired && c.currentEntryID == selected)
    if event == .paused { c.pause() }
    if event == .stopped { c.stop() }
    if event == .replaced { await c.select(rows[1].id) }
    #if REPLAY_MAC_OUTPUT
    if event == .route {
      c.suspendRoute()
      c.macOutputRouteAvailable = true
    }
    #endif
    let failure = event == .interrupted || event == .sleepFailure || event == .scrubFailure || event == .route
    output.finishScrub(accepted: !failure && event != .stopped && event != .replaced)
    try await c.settleSeek()
    await end()
    c.publishItemTime()
    check(tag + "once", output.heldSeeks == 0 && c.history.count == 1 && c.queue == rows)
    if event == .replaced {
      check(tag + "new-item", c.currentEntryID == rows[1].id && c.starts == 2 && output.playPositions == [0, 0])
      return
    }
    check(tag + "position", c.playhead.elapsed == desired && c.snapshot.position == desired &&
          c.currentEntryID == selected)
    if failure {
      check(tag + "failure", !c.playbackRequested && c.phase == .failed && c.error != nil &&
            output.playPositions == [0])
      await w.model.persistQueue()
      let saved = try await w.store.listeningSession(owner: w.context.owner, in: w.access)
      check(tag + "durable", saved?.currentID == selected && saved?.position == desired)
      c.resume()
      await c.preparationTask?.value
      check(tag + "retry", output.playPositions == [0, desired] && c.starts == 2 && c.error == nil)
    } else if event == .paused || event == .stopped {
      check(tag + "silent", !c.playbackRequested && output.playPositions == [0] &&
            c.phase == (event == .paused ? .paused : .idle))
    } else {
      check(tag + "play", c.playbackRequested && c.starts == 1 && output.playPositions == [0, desired])
    }
  }

  static func queuedEnd(_ w: World) async throws {
    let c = w.model.playback
    let adapter = try await start(w)
    let rows = c.queue
    let old = try unwrap(c.captureEndCompletion())
    await adapter.receive(.pause)
    c.move(rows[2].id, before: rows[1].id)
    await old()
    check("end.paused-advance", c.currentEntryID == rows[2].id && !c.playbackRequested)
    check("end.paused-no-output", c.player.playPositions == [0] && c.starts == 2)
    check("end.repeated", c.history.count == 1 && c.history[0].id != rows[0].id &&
          c.history[0].track == rows[2].track)
    await old()
    check("end.once", c.history.count == 1 && c.starts == 2)
    let stale = try unwrap(c.captureEndCompletion())
    c.seek(to: 0.017)
    await stale()
    check("end.scrub", c.history.count == 1 && c.playhead.elapsed == 0.017 && c.currentEntryID == rows[2].id)
    await adapter.receive(.play)
    // The real seek callback returns to the main actor asynchronously.
    // Hold-and-release cases below cover the interval before it replies.
    try await c.settleSeek()
    check("end.resume-staged", c.player.playPositions == [0, 0.017] && c.starts == 2)
  }

  static func pendingEnd(_ w: World, atEnd: Bool, sameEpoch: Bool = true, finished: Bool = true) async throws {
    let c = w.model.playback
    _ = try await start(w)
    let rows = c.queue
    let item = try unwrap(c.player.currentItem)
    let seek = try unwrap(c.beginSeekCompletion())
    let completion = try unwrap(c.captureEndCompletion())
    item.elapsed = CMTime(value: atEnd ? 16_382 : 16_381, timescale: 96_000, epoch: sameEpoch ? 0 : 1)
    let shouldAdvance = atEnd && sameEpoch && finished
    let tag = "end.proof.\(atEnd).\(sameEpoch).\(finished)."
    await completion()
    check(tag + "deferred", c.history.isEmpty && c.currentEntryID == rows[0].id)
    await seek(finished)
    await completion()
    check(tag + "proof", c.history.count == (shouldAdvance ? 1 : 0))
    check(tag + "identity", c.currentEntryID == rows[shouldAdvance ? 1 : 0].id)
    check(tag + "audible-intent", c.player.playPositions.count == (shouldAdvance ? 2 : 1))
  }

  enum EndDelivery: String, CaseIterable { case direct, deferred, delayed }
  enum EndStatus: String, CaseIterable { case ready, reported, pending }

  // The item can fail before its main-actor status callback runs. A captured
  // end can be direct, deferred during a scrub, or delivered after it settles.
  static func endStatus(_ w: World, delivery: EndDelivery, status: EndStatus, sleep: Bool) async throws {
    let tag = "end.status.\(delivery.rawValue).\(status.rawValue)." + (sleep ? "sleep." : "advance.")
    let c = w.model.playback, output = c.player
    let adapter = try await start(w)
    #if REPLAY_MAC_OUTPUT
    _ = adapter
    #endif
    let item = try unwrap(output.currentItem)
    let rows = c.queue, generation = c.generation, revision = c.queueRevisionID
    item.duration = CMTime(value: 3_000, timescale: 48_000)
    item.elapsed = CMTime(value: 1_500, timescale: 48_000)
    c.publishItemTime()
    let position = delivery == .direct ? item.elapsed.seconds : item.duration.seconds
    if sleep, !c.setSleepTimer(endOfTrack: true) { throw FixtureError.setup }
    let timer = c.sleepTimer.revision
    var finishes = 0
    c.listeningObserver = { if case .finished = $0 { finishes += 1 } }
    if delivery == .direct {
      output.reachEnd()
    } else {
      output.holdScrub = true
      #if REPLAY_MAC_OUTPUT
      c.seek(to: position)
      #else
      QueueFixture(model: w.model).captureScrub(position)()
      #endif
      guard output.heldSeeks == 1 else { throw FixtureError.setup }
    }
    let end = try unwrap(c.captureEndCompletion())
    let cycle = c.completionCycle
    if delivery == .deferred { await end() }
    check(tag + "before", c.currentEntryID == rows[0].id && c.snapshot.position == position &&
          c.phase == .playing && c.history.isEmpty && finishes == 0 && output.playPositions == [0])
    if status != .ready { item.status = .failed }
    if status == .reported { c.deliverStatusFailure() }
    if delivery != .direct {
      output.finishScrub(accepted: true)
      output.holdScrub = false
      try await c.settleSeek()
    }
    if status == .ready {
      if delivery != .deferred { await end() }
      await end()
      check(tag + "accepted", finishes == 1 && c.history.count == 1 && !c.sleepTimer.isActive &&
            c.currentEntryID == rows[sleep ? 0 : 1].id && output.playPositions.count == (sleep ? 1 : 2))
      return
    }
    // A queued tick sees a newer native time. Do not stamp that movement
    // onto a failed occurrence or deliver its late observer to a successor.
    if delivery != .direct { item.elapsed = CMTime(value: 3_001, timescale: 48_000) }
    if output.currentItem === item { c.publishItemTime() }
    check(tag + "tick", output.currentItem === item && c.playhead.elapsed == position)
    if delivery != .deferred { await end() }
    if status == .pending, c.generation == generation { c.deliverStatusFailure() }
    await end()
    check(tag + "selection", c.queue == rows && c.currentEntryID == rows[0].id && c.queueRevisionID == revision)
    check(tag + "position", c.playhead.elapsed == position && c.snapshot.position == position)
    check(tag + "history", c.history.isEmpty && finishes == 0 && c.consumedCompletionCycle != cycle)
    check(tag + "timer", c.sleepTimer.isActive == sleep && c.sleepTimer.revision == timer)
    check(tag + "failed", c.phase == .failed && c.error != nil && !c.playbackRequested &&
          c.starts == 1 && output.playPositions == [0])
    await w.model.persistQueue()
    let saved = try await w.store.listeningSession(owner: w.context.owner, in: w.access)
    check(tag + "durable", saved?.currentID == rows[0].id && saved?.position == position)
    #if REPLAY_MAC_OUTPUT
    c.resume()
    #else
    await adapter.receive(.play)
    #endif
    await c.preparationTask?.value
    await end()
    check(tag + "retry", c.currentEntryID == rows[0].id && c.queue == rows && c.history.isEmpty &&
          c.starts == 2 && output.playPositions == [0, position] && c.playbackRequested && c.error == nil)
  }

  enum PlayFailure: String, CaseIterable { case ready, before, between, notified, reported }

  // The status and failed-to-play-to-end observers both clear playback intent
  // on their captured generation. Play may arrive before or between deliveries.
  static func playFailure(_ w: World, event: PlayFailure) async throws {
    let tag = "end.playfailure.\(event.rawValue)."
    let c = w.model.playback, output = c.player
    let adapter = try await start(w)
    let item = try unwrap(output.currentItem)
    let rows = c.queue, revision = c.queueRevisionID, expected = c.generation
    let position = CMTime(value: 1_500, timescale: 48_000).seconds
    c.seek(to: position)
    try await c.settleSeek()
    #if REPLAY_MAC_OUTPUT
    c.pause()
    #else
    await adapter.receive(.pause)
    #endif
    guard c.setSleepTimer(endOfTrack: true) else { throw FixtureError.setup }
    let timer = c.sleepTimer.revision
    check(tag + "initial", c.phase == .paused && !c.playbackRequested && c.starts == 1 &&
          output.currentItem === item && output.playPositions == [0] && output.position == position)

    // Use the observer's generation check before the fixture's failure body.
    // A failure notification can also precede the live status transition.
    if event == .before || event == .between || event == .reported { item.status = .failed }
    if event == .between || event == .notified || event == .reported {
      if c.generation == expected { c.deliverStatusFailure() }
    }
    #if REPLAY_MAC_OUTPUT
    _ = adapter
    c.resume()
    #else
    await adapter.receive(.play)
    #endif
    let healthy = event == .ready
    check(tag + "dispatch", c.starts == 1 && output.playPositions == (healthy ? [0, position] : [0]))
    // Deliver in this same turn, before any queued source resolution can run.
    if event == .notified { item.status = .failed }
    if !healthy && event != .reported && c.generation == expected { c.deliverStatusFailure() }
    check(tag + "intent", c.playbackRequested)
    await c.preparationTask?.value
    check(tag + "item", output.currentItem?.status == .readyToPlay &&
          (output.currentItem === item) == healthy && c.starts == (healthy ? 1 : 2))
    check(tag + "position", c.playhead.elapsed == position && c.snapshot.position == position &&
          output.position == position)
    check(tag + "selection", c.currentEntryID == rows[0].id && c.queue == rows &&
          c.queueRevisionID == revision && c.history.isEmpty)
    check(tag + "timer", c.sleepTimer.isActive && c.sleepTimer.revision == timer)
    check(tag + "retry", c.playbackRequested && c.isPlaying && c.error == nil &&
          output.playPositions == [0, position])
    await w.model.persistQueue()
    let saved = try await w.store.listeningSession(owner: w.context.owner, in: w.access)
    check(tag + "durable", saved?.currentID == rows[0].id && saved?.position == position)
  }

  // A normal item is already playing and has never reached its end. Pause
  // either side of a scrub, then request playback before the native reply.
  static func pausedScrub(_ w: World, during: Bool, accepted: Bool) async throws {
    let tag = "scrub." + (during ? "during." : "before.") + (accepted ? "success." : "failure.")
    let c = w.model.playback, output = c.player
    _ = try await start(w, at: 2)
    let rows = c.queue, selected = rows[2].id
    let prior = 0.011, target = 0.017
    c.seek(to: prior)
    try await c.settleSeek()
    c.publishItemTime()
    check(tag + "attached", output.playPositions == [0] && c.playhead.elapsed == prior &&
          c.phase == .playing && c.currentEntryID == selected && c.history.isEmpty)
    output.holdScrub = true
    #if REPLAY_MAC_OUTPUT
    if !during { c.toggle() }
    c.seek(to: target)
    if during { c.toggle() }
    #else
    if !during { w.model.togglePlayback() }
    QueueFixture(model: w.model).captureScrub(target)()
    if during { w.model.togglePlayback() }
    #endif
    check(tag + "paused", output.heldSeeks == 1 && !c.playbackRequested && c.phase == .paused &&
          c.snapshot.position == target && output.position == prior)
    #if REPLAY_MAC_OUTPUT
    c.toggle()
    #else
    w.model.togglePlayback()
    #endif
    c.publishItemTime()
    check(tag + "held", c.phase == .preparing && c.playbackRequested && output.playPositions == [0] &&
          c.playhead.elapsed == target && c.starts == 1)
    output.finishScrub(accepted: accepted)
    try await c.settleSeek()
    c.publishItemTime()
    check(tag + "position", c.playhead.elapsed == target && c.snapshot.position == target)
    check(tag + "identity", c.currentEntryID == selected && c.queue == rows && c.history.isEmpty &&
          output.heldSeeks == 0)
    if accepted {
      check(tag + "started", c.playbackRequested && c.starts == 1 && c.error == nil &&
            output.playPositions == [0, target])
    } else {
      check(tag + "silent", !c.playbackRequested && c.phase == .failed && c.error != nil &&
            output.playPositions == [0])
      c.resume()
      await c.preparationTask?.value
      check(tag + "retry", c.starts == 2 && c.currentEntryID == selected && c.error == nil &&
            output.playPositions == [0, target])
    }
  }

  enum ScrubInterruption: String, CaseIterable {
    case playing, paused, pausedFailure, pauseAgain, newer, stop, next, route, playingRoute
  }

  static func scrubInterrupted(_ w: World, _ event: ScrubInterruption) async throws {
    let c = w.model.playback, output = c.player
    _ = try await start(w, at: 2)
    let rows = c.queue, selected = rows[2].id
    let tag = "scrub.interrupt." + event.rawValue.lowercased() + "."
    let active = event == .playing || event == .playingRoute
    let route = event == .route || event == .playingRoute
    if !active { c.pause() }
    output.holdScrub = true
    c.seek(to: 0.013)
    if !active && event != .paused && event != .pausedFailure { c.resume() }
    if event == .pauseAgain { c.pause() }
    if event == .newer { c.seek(to: 0.029) }
    if event == .stop { c.stop() }
    if event == .next { await c.select(rows[1].id) }
    #if REPLAY_MAC_OUTPUT
    if route {
      c.suspendRoute()
      c.resume()
      check(tag + "unavailable", !c.playbackRequested && c.phase == .failed)
      c.macOutputRouteAvailable = true
    }
    #endif
    check(tag + "quiet", output.playPositions == (event == .next ? [0, 0] : [0]) &&
          output.heldSeeks == (event == .newer ? 2 : 1))
    let failed = event == .pausedFailure || route
    output.finishScrub(accepted: !failed && event != .stop && event != .next && event != .newer)
    if event == .newer {
      check(tag + "latest", c.snapshot.position == 0.029 && c.phase == .preparing && c.starts == 1)
      output.finishScrub(accepted: true)
    }
    try await c.settleSeek()
    c.publishItemTime()
    check(tag + "identity", c.currentEntryID == (event == .next ? rows[1].id : selected)
          && c.history.isEmpty && c.queue == rows && output.heldSeeks == 0)
    if failed {
      check(tag + "failed", c.phase == .failed && c.error != nil && !c.playbackRequested &&
            output.playPositions == [0] && c.snapshot.position == 0.013)
      c.resume()
      await c.preparationTask?.value
      check(tag + "retry", c.starts == 2 && output.playPositions == [0, 0.013] && c.error == nil)
    } else if event == .stop || event == .next {
      check(tag + "retired", event == .stop
            ? c.phase == .idle && output.playPositions == [0] && !c.playbackRequested
            : c.starts == 2 && output.playPositions == [0, 0])
    } else if event == .playing || event == .newer {
      check(tag + "playing", c.playbackRequested && c.starts == 1 && c.error == nil
            && output.playPositions == (active ? [0] : [0, 0.029])
            && c.snapshot.position == (active ? 0.013 : 0.029))
    } else {
      check(tag + "paused", !c.playbackRequested && c.phase == .paused && output.playPositions == [0]
            && c.snapshot.position == 0.013 && c.error == nil)
      c.resume()
      check(tag + "later", c.starts == 1 && output.playPositions == [0, 0.013])
    }
  }

  // During playback the native player keeps its old time if a seek fails.
  // Run the actual scrubber path with a pending end and a repeated song.
  static func activeScrub(_ w: World, newer: Bool, accepted: Bool) async throws {
    let c = w.model.playback, output = c.player
    _ = try await start(w, at: 2)
    let rows = c.queue, selected = rows[2].id
    let prior = 0.011, target = newer ? 0.029 : 0.017
    let tag = "scrub.live." + (newer ? "latest." : "single.") + (accepted ? "success." : "failure.")
    c.seek(to: prior)
    try await c.settleSeek()
    c.publishItemTime()
    output.holdScrub = true
    #if REPLAY_MAC_OUTPUT
    if newer { c.seek(to: 0.017) }
    c.seek(to: target)
    #else
    let view = QueueFixture(model: w.model)
    if newer { view.captureScrub(0.017)() }
    view.captureScrub(target)()
    #endif
    let end = try unwrap(c.captureEndCompletion())
    await end()
    c.publishItemTime()
    check(tag + "held", c.playbackRequested && output.heldSeeks == (newer ? 2 : 1)
          && output.position == prior && c.snapshot.position == target && c.history.isEmpty)
    // An interrupted obsolete request must never fail the new one.
    if newer { output.finishScrub(accepted: false) }
    output.finishScrub(accepted: accepted)
    try await c.settleSeek()
    await end()
    c.publishItemTime()
    check(tag + "position", c.snapshot.position == target && c.playhead.elapsed == target)
    check(tag + "identity", c.currentEntryID == selected && c.queue == rows && c.history.isEmpty &&
          output.heldSeeks == 0 && output.playPositions == [0])
    if accepted {
      check(tag + "playing", c.playbackRequested && c.phase == .playing && c.starts == 1
            && c.error == nil && output.rate > 0 && output.position == target)
    } else {
      check(tag + "silent", !c.playbackRequested && c.phase == .failed && c.error != nil
            && output.rate == 0 && output.position == prior)
      c.resume()
      await c.preparationTask?.value
      check(tag + "retry", c.starts == 2 && c.currentEntryID == selected && c.error == nil
            && output.playPositions == [0, target])
    }
  }

  static func endScenarios() async {
    for newer in [false, true] {
      for accepted in [false, true] {
        await run("scrub.live.\(newer).\(accepted)") { try await activeScrub($0, newer: newer, accepted: accepted) }
      }
    }
    for during in [false, true] {
      for accepted in [true, false] {
        await run("scrub.\(during).\(accepted)") { try await pausedScrub($0, during: during, accepted: accepted) }
      }
    }
    for event in ScrubInterruption.allCases {
      #if !REPLAY_MAC_OUTPUT
      if event == .route || event == .playingRoute { continue }
      #endif
      await run("scrub.interrupt." + event.rawValue) { try await scrubInterrupted($0, event) }
    }
    for event in [EndRecovery.terminal, .trackSleep, .explicitScrub] {
      await run("end.resolving." + event.rawValue) { try await replayWhileResolving($0, event: event) }
    }
    for event in Rewind.allCases {
      #if !REPLAY_MAC_OUTPUT
      if event == .route { continue }
      #endif
      await run("end.attached." + event.rawValue) { try await replayAttachedEnd($0, event: event) }
    }
    for event in EndRecovery.allCases {
      #if REPLAY_MAC_OUTPUT
      if event == .reset { continue }
      #endif
      await run("end." + event.rawValue) { try await replayAfterStop($0, event: event) }
    }
    await run("end.undo") { try await undoEnd($0, scrub: false) }
    await run("end.scrub-undo") { try await undoEnd($0, scrub: true) }
    await run("end.library", ordinaryEnd)
    await run("end.queued", queuedEnd)
    for event in PlayFailure.allCases {
      await run("end.playfailure." + event.rawValue) { try await playFailure($0, event: event) }
    }
    for delivery in EndDelivery.allCases {
      for status in EndStatus.allCases {
        for sleep in [false, true] {
          await run("end.status.\(delivery.rawValue).\(status.rawValue).\(sleep)") {
            try await endStatus($0, delivery: delivery, status: status, sleep: sleep)
          }
        }
      }
    }
    await run("end.boundary") { try await pendingEnd($0, atEnd: true) }
    await run("end.earlier") { try await pendingEnd($0, atEnd: false) }
    await run("end.epoch") { try await pendingEnd($0, atEnd: true, sameEpoch: false) }
    await run("end.failed") { try await pendingEnd($0, atEnd: true, finished: false) }
  }
}
