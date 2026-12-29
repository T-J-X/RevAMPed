// Uses QueueLifetime's store-backed A/B/A world. The player records calls,
// never sound. Remote events enter after the OS delivery boundary.
import Foundation
import LibraryStore
import PlaybackKit
import RevAMPedDomain

extension QueueLifetime {
  static func start(_ w: World, at index: Int = 0) async throws -> SystemPlaybackAdapter {
    try await play(w, index)
    await w.model.playback.preparationTask?.value
    return try unwrap(w.model.systemPlayback)
  }

  static func activation(_ w: World) async throws {
    let model = w.model
    let player = model.playback.player
    let session = AVAudioSession.shared
    let before = session.attempts
    session.denyActivation = true
    let denied = await model.playPersonal(try admit(w))
    check("activation.attempt", session.attempts == before + 1)
    check("activation.no-dispatch", !denied && player.playPositions.isEmpty)
    check("activation.preserves-queue", model.playback.snapshot == w.legacy)
    check("activation.visible", model.error != nil)

    session.denyActivation = false
    let adapter = try await start(w)
    check("activation.retry", player.playPositions == [0] && model.isPlaying)
    check("activation.retry-clears-warning", model.error == nil)

    adapter.interrupt()
    session.denyActivation = true
    check("activation.attached", player.currentItem != nil && !model.isPlaying)
    model.togglePlayback()
    check("activation.local-retry-denied", model.error != nil && player.playPositions == [0])
    await adapter.receive(.play)
    check("activation.remote-retry-denied", model.error != nil && player.playPositions == [0])
    session.denyActivation = false
    await adapter.receive(.play)
    await adapter.receive(.play)
    check("activation.attached-once", player.playPositions == [0, 0] && model.isPlaying)
    check("activation.attached-clears-warning", model.error == nil)

    // Controller-initiated preparation can also arrive through the observer
    // without going through a new button action.
    adapter.interrupt(reset: true)
    session.denyActivation = true
    let attempts = session.attempts
    model.playback.resume()
    await model.playback.preparationTask?.value
    check("activation.observer-attempt", session.attempts == attempts + 1)
    check("activation.observer-reports", model.error != nil && !model.isPlaying)
    check("activation.observer-no-output", player.playPositions == [0, 0])
  }

  static func retry(_ w: World, remote: Bool) async throws {
    let model = w.model
    let controller = model.playback
    let session = AVAudioSession.shared
    let tag = remote ? "retry.remote" : "retry.local"
    let other = "Unrelated library warning"
    model.error = other
    session.denyActivation = true
    let denied = await model.playPersonal(try admit(w))
    check("\(tag).denied", !denied && controller.snapshot == w.legacy && !model.isPlaying)
    check("\(tag).warning", model.error != nil && model.error != other)
    session.denyActivation = false
    if remote { await model.systemPlayback?.receive(.play) } else { model.togglePlayback() }
    await controller.preparationTask?.value
    check("\(tag).resumed", model.isPlaying && controller.player.playPositions.count == 1)
    check("\(tag).preserves-unrelated-warning", model.error == other)
  }

  // A request may spend time verifying the originals before it configures
  // an audio session. Suspend it without first priming the player.
  static func firstPlay(_ w: World, tag: String, suspend: (SystemPlaybackAdapter) -> Void)
    async throws
  {
    let model = w.model
    let controller = model.playback
    let session = AVAudioSession.shared
    let before = session.attempts
    let categories = session.categoryRequests
    let request = try admit(w)
    let observer = model.systemPlayback
    check(
      "\(tag).observer", observer?.observedSession != nil && observer?.commandRegistration == nil)
    check("\(tag).passive", session.categoryRequests == categories && session.attempts == before)
    if let observer { suspend(observer) }
    let accepted = await model.playPersonal(request)
    await controller.preparationTask?.value
    check("\(tag).preserved", !accepted && controller.snapshot == w.legacy)
    check(
      "\(tag).silent",
      !model.isPlaying && controller.player.playPositions.isEmpty
        && session.attempts == before && session.categoryRequests == categories)
    let adapter = try await start(w)
    check(
      "\(tag).explicit-retry",
      controller.player.playPositions == [0] && session.attempts == before + 1
        && adapter.commandRegistration != nil
        && adapter.commandRegistration == adapter.observedSession)
  }

  enum Suspension: String, CaseIterable {
    case pause, stop, toggle, interruption, reset, unplug
  }

  static func supersession(_ w: World, _ event: Suspension) async throws {
    let model = w.model
    let controller = model.playback
    let adapter = try await start(w)
    let pending = try admit(w, 1)
    let original = controller.snapshot
    let tag = event.rawValue
    switch event {
    case .pause: await adapter.receive(.pause)
    case .stop: await adapter.receive(.stop)
    case .toggle: await adapter.receive(.toggle)
    case .interruption: adapter.interrupt()
    case .reset: adapter.interrupt(reset: true)
    case .unplug: adapter.routeRemoved()
    }
    check("\(tag).received", !model.isPlaying && !controller.playbackRequested)
    let accepted = await model.playPersonal(pending)
    await controller.preparationTask?.value
    check("\(tag).retires-pending", !accepted && controller.snapshot == original)
    check("\(tag).stays-quiet", !model.isPlaying && controller.player.playPositions == [0])
  }

  static func staleDelivery(_ w: World) async throws {
    let model = w.model
    let adapter = try await start(w)
    let old = try unwrap(adapter.generation)
    adapter.stop()
    try adapter.start()
    check("lifetime.new-registration", adapter.generation != nil && adapter.generation != old)
    let pending = try admit(w, 1)
    await adapter.receive(.stop, from: old)
    adapter.interrupt(from: old)
    await adapter.receive(.seek(.nan))
    check("lifetime.stale-ignored", model.isPlaying && model.playback.player.playPositions == [0])
    check("lifetime.valid-still-admitted", await model.playPersonal(pending))
    await model.playback.preparationTask?.value
    check("lifetime.correct-row", model.playback.currentEntryID == model.queue[1].id)
  }

  static func preparing(_ w: World) async throws {
    let model = w.model
    let controller = model.playback
    controller.onResolve = {
      check("preparing.requested", controller.phase == .preparing && model.isPlaying)
      await model.systemPlayback?.receive(.play)
      model.togglePlayback()
      check("preparing.pause-received", !model.isPlaying && !controller.playbackRequested)
    }
    let adapter = try await start(w)
    check(
      "preparing.no-play", controller.phase == .paused && controller.player.playPositions.isEmpty)
    await adapter.receive(.toggle)
    check("preparing.explicit-resume", controller.player.playPositions == [0] && model.isPlaying)
  }

  static func latestSeek(_ w: World) async throws {
    let model = w.model
    let controller = model.playback
    let player = controller.player
    controller.onResolve = {
      check("seek.no-item", player.currentItem == nil && controller.playhead.duration > 0)
      model.seek(to: 0.015)
      await model.systemPlayback?.receive(.seek(0.035))
      await model.systemPlayback?.receive(.seek(.infinity))
      check("seek.latest-published", controller.playhead.elapsed == 0.035)
      check("seek.deferred", player.seeks.isEmpty && player.detachedSeeks == 0)
    }
    let adapter = try await start(w)
    check("seek.once-on-attachment", player.seeks == [0.035])
    check("seek.before-play", player.playPositions == [0.035])
    let older = try admit(w)
    await adapter.receive(.seek(0.05))
    check("seek.attached", player.position == 0.05 && controller.playhead.elapsed == 0.05)
    check("seek.retires-pending", !(await model.playPersonal(older)))
  }

  static func seekPrecision(_ w: World) async throws {
    let c = w.model.playback
    let output = c.player
    let adapter = try await start(w)
    let rates = [8_000, 11_025, 12_000, 16_000, 22_050, 24_000, 32_000,
                 44_100, 48_000, 64_000, 88_200, 96_000, 176_400, 192_000,
                 352_800, 384_000, 705_600, 768_000]
    for rate in rates {
      let duration = 8_191 / Double(rate)
      func delivered(_ frame: Int64, since count: Int) -> Bool {
        guard output.seekTargets.count == count + 1, let target = output.seekTargets.last,
              target.timescale > 0, target.value >= 0 else { return false }
        return target.value * Int64(rate) == frame * Int64(target.timescale)
      }
      c.onResolve = {
        c.playhead.duration = duration
        w.model.seek(to: 8_184 / Double(rate))
      }
      let before = output.seekTargets.count
      await c.loadCurrent(autoplay: false)
      check("precision.\(rate).first", delivered(8_184, since: before))
      for frame: Int64 in [1, 8_184, 8_190] {
        let count = output.seekTargets.count
        await adapter.receive(.seek(Double(frame) / Double(rate)))
        check("precision.\(rate).scrub.\(frame)", delivered(frame, since: count))
      }
      let count = output.seekTargets.count
      w.model.seek(to: duration + 1)
      check("precision.\(rate).end", delivered(8_191, since: count))
    }
    c.playhead.duration = 0
    let elapsed = c.playhead.elapsed
    let count = output.seekTargets.count
    var interruptions = 0
    c.listeningObserver = { _ in interruptions += 1 }
    for invalid in [Double.nan, .infinity, .greatestFiniteMagnitude] { c.seek(to: invalid) }
    check("precision.invalid.output", output.seekTargets.count == count)
    check("precision.invalid.intent", c.playhead.elapsed == elapsed && interruptions == 0)
    c.seek(to: -1)
    check("precision.negative", output.seekTargets.count == count + 1 && output.position == 0)
    var observed: [Double] = []
    let token = c.addStateObserver { observed.append(c.playhead.elapsed) }
    await c.loadCurrent(autoplay: true, position: .greatestFiniteMagnitude)
    c.removeStateObserver(token)
    check("precision.invalid.publication", !observed.isEmpty && observed.allSatisfy { $0 == 0 })
    check("precision.invalid.restore", output.currentItem == nil && c.phase == .failed
          && !c.playbackRequested && output.seekTargets.count == count + 1
          && c.playhead.elapsed == 0 && c.snapshot.position == 0)
    c.resume()
    await c.preparationTask?.value
    check("precision.invalid.retry", output.currentItem != nil && output.playPositions.last == 0
          && output.seekTargets.count == count + 1 && c.error == nil)
  }

  static func pausedEdit(_ w: World, resume: Bool) async throws {
    let model = w.model
    let controller = model.playback
    let adapter = try await start(w, at: 1)
    adapter.interrupt()
    let session = AVAudioSession.shared
    let before = session.attempts
    let rows = model.queue
    let tag = resume ? "intent" : "edit"
    controller.onResolve = {
      check("\(tag).preparing-paused", controller.phase == .preparing && !model.isPlaying)
      check("\(tag).no-activation", session.attempts == before)
      if resume {
        do {
          try model.deliverResume()
          check("intent.accepted", controller.playbackRequested)
        } catch { check("intent.accepted", false) }
      }
    }
    await model.removeQueueEntries([rows[1].id])
    await controller.preparationTask?.value
    check("\(tag).successor", controller.currentEntryID == rows[2].id)
    if resume {
      check("intent.one-activation", session.attempts == before + 1)
      check("intent.no-repeated-preparation", controller.starts == 2)
      check("intent.one-resume", model.isPlaying && controller.player.playPositions.count == 2)
    } else {
      check("edit.remains-paused", !model.isPlaying && controller.phase == .paused)
      check("edit.no-output", session.attempts == before && controller.player.playPositions == [0])
    }
  }

  static func advance(_ w: World) async throws {
    let model = w.model
    let controller = model.playback
    let adapter = try await start(w)
    let context = model.libraryPresentationID
    let old = controller.queueRevisionID
    let rows = model.queue
    let deferred = try unwrap(
      model.requestAdvance(previous: false, expectedContextID: context, expectedRevision: old))
    model.togglePlayback()
    await deferred.value
    check("advance.newer-pause", !model.isPlaying && controller.currentEntryID == rows[0].id)
    check("advance.no-output", controller.player.playPositions == [0])

    controller.move(rows[0].id, before: nil)
    await controller.undoQueue()
    let current = controller.queueRevisionID
    check("advance.aba", old != current && model.queue == rows)
    let stale = model.requestAdvance(
      previous: false, expectedContextID: context, expectedRevision: old)
    await stale?.value
    check("advance.stale-revision", stale == nil && controller.currentEntryID == rows[0].id)
    let foreign = model.requestAdvance(
      previous: false, expectedContextID: UUID(), expectedRevision: current)
    await foreign?.value
    check("advance.stale-context", foreign == nil && controller.currentEntryID == rows[0].id)
    let live = try unwrap(
      model.requestAdvance(previous: false, expectedContextID: context, expectedRevision: current))
    await live.value
    check("advance.valid", controller.currentEntryID == rows[1].id && model.isPlaying)
    await adapter.receive(.previous)
    check("advance.remote-previous", controller.currentEntryID == rows[0].id)
    await adapter.receive(.next)
    check("advance.remote-next", controller.currentEntryID == rows[1].id)
  }

  enum QueueAction: String, CaseIterable {
    case select, remove, undo

    @MainActor func tap(_ view: QueueFixture, rows: [QueueEntry]) throws -> Task<Void, Never> {
      switch self {
      case .select: view.select(rows[2])
      case .remove: view.remove(rows[1])
      case .undo: view.undo()
      }
      return try QueueLifetime.unwrap(view.actions.values.first)
    }
  }

  // Closing a surface revokes pending taps, but an accepted selection or
  // edit must finish preparing the occurrence that it already published.
  static func queueDismissal(_ w: World, action: QueueAction) async throws {
    let model = w.model
    let controller = model.playback
    _ = try await start(w, at: 1)
    let rows = model.queue
    if action == .undo { await model.removeQueueEntries([rows[1].id]) }
    let expected = action == .undo ? rows[1] : rows[2]
    let snapshot = controller.snapshot
    let previousStarts = controller.player.playPositions.count
    let tag = "dismiss.\(action.rawValue)"

    let early = QueueFixture(model: model)
    let pending = try action.tap(early, rows: rows)
    early.disappear()
    await pending.value
    check(
      "\(tag).before",
      controller.snapshot == snapshot && controller.player.playPositions.count == previousStarts)

    let live = QueueFixture(model: model)
    controller.onResolve = {
      check(
        "\(tag).published",
        controller.currentEntryID == expected.id && controller.phase == .preparing)
      live.disappear()
      check("\(tag).owned", !Task.isCancelled)
    }
    let dispatched = try action.tap(live, rows: rows)
    await dispatched.value
    await controller.preparationTask?.value
    check(
      "\(tag).plays-once",
      model.isPlaying && controller.currentEntryID == expected.id
        && controller.player.playPositions.count == previousStarts + 1)
  }

  static func searchNextPage(_ w: World) async throws {
    let model = w.model
    let a = w.saved.track
    let b = Track(id: MediaID(account: a.id.account, server: a.id.server, library: a.id.library, key: "next"),
                  title: "Next", artist: a.artist, album: "Study")
    model.plex.discovered = [try unwrap(model.selectedServer)]
    model.plex.sections = [try unwrap(model.selectedLibrary)]
    model.plex.songs = [a]
    model.plex.total = 2
    model.plex.next = 1
    await model.refresh()
    let first = try unwrap(model.musicPageAction)
    let search = SearchFixture(model: model)
    try await search.find(a.artist)
    check("search.page.has-matches", search.matchCount == 1)
    model.plex.songs = [b]
    model.plex.next = nil

    let dismissed = try unwrap(search.request(first))
    search.disappear()
    await dismissed.value
    check("search.page.dismissed", model.plex.pageStarts == [0] && model.musicPageAction == first)

    try await search.find("No matching artist")
    check("search.page.empty", search.matchCount == 0)
    let edited = try unwrap(search.request(first))
    search.edit("Different search")
    await edited.value
    check("search.page.edited", model.plex.pageStarts == [0] && model.tracks == [a])

    try await search.find(a.artist)
    let filtered = try unwrap(search.request(first))
    search.downloadsOnly(true)
    await filtered.value
    check("search.page.filter", model.plex.pageStarts == [0] && model.musicPageAction == first)
    search.downloadsOnly(false)
    try await search.find(a.artist)

    let gate = AppModel.LeaseGate()
    model.plex.suspend = { await gate.wait() }
    let waiting = try unwrap(search.request(first))
    while gate.pending == nil { await Task.yield() }
    check("search.page.loading", model.isLoading && model.plex.pageStarts == [0, 1])
    search.disappear()
    gate.release()
    await waiting.value
    model.plex.suspend = nil
    check("search.page.cancelled", model.tracks == [a] && model.musicPageAction == first && !model.isLoading)

    try await search.find(a.artist)
    model.plex.fault = .offline
    let failed = try unwrap(search.request(first))
    await failed.value
    let retry = try unwrap(model.musicPageAction)
    check("search.page.retry", retry.problem == .request && !retry.needsRefresh && retry != first)
    check("search.page.no-duplicate", search.request(first) == nil && model.plex.pageStarts == [0, 1, 1])
    model.plex.fault = nil
    let successful = try unwrap(search.request(retry))
    await successful.value
    check("search.page.recovered", model.tracks == [a, b] && model.musicPageAction == nil
      && model.plex.pageStarts == [0, 1, 1, 1])
    try await search.find(a.artist)
    check("search.page.both", search.matchCount == 2 && search.request(retry) == nil)
    check("search.page.quiet", model.playback.snapshot == w.legacy && model.playback.player.playPositions.isEmpty)
  }

  static func searchDismissal(_ w: World) async throws {
    let model = w.model
    let controller = model.playback
    let search = SearchFixture(model: model)
    model.tracks = [w.saved.track]
    try await search.find(w.saved.track.artist)
    let pending = try search.selectFirst()
    search.disappear()
    await pending.value
    check(
      "dismiss.search.before",
      controller.snapshot == w.legacy && controller.player.playPositions.isEmpty)

    try await search.find(w.saved.track.artist)
    controller.onResolve = {
      check(
        "dismiss.search.published",
        controller.currentEntryID != w.legacy.currentID
          && controller.currentTrack == w.saved.track && controller.phase == .preparing)
      search.disappear()
      check("dismiss.search.owned", !Task.isCancelled)
    }
    let dispatched = try search.selectFirst()
    await dispatched.value
    check("dismiss.search.plays-once", model.isPlaying && controller.player.playPositions == [0])
  }

  static func buttonPlay(_ w: World) async throws {
    let model = w.model
    let controller = model.playback
    _ = try await start(w)
    let context = model.libraryPresentationID
    let rows = model.queue
    let tracks = [w.saved.track]
    let deferred = try unwrap(model.requestPlayback(tracks, expectedContextID: context))
    model.togglePlayback()
    let accepted = await deferred.value
    check("button.newer-pause", !accepted && !model.isPlaying && model.queue == rows)
    check("button.no-output", controller.player.playPositions == [0])

    let foreign = model.requestPlayback(tracks, expectedContextID: UUID())
    check("button.stale-context", foreign == nil)
    // Progress between periodic publication and the new request must be
    // captured in the departing personal session, never in the ordinary queue.
    controller.playhead.elapsed = 0.023
    let live = try unwrap(model.requestPlayback(tracks, expectedContextID: context))
    check("button.accepted", await live.value)
    check("button.ordinary", !model.isPersonalQueue && model.queue.map(\.track) == tracks)
    let personal = try await w.store.listeningSession(owner: w.context.owner, in: w.access)
    check("button.departure", personal?.currentID == rows[0].id && personal?.position == 0.023)
    let ordinary = await w.store.queue(account: w.saved.track.id.account)
    check("button.new-position", ordinary == controller.snapshot && ordinary.position == 0)
  }

  static func savedPosition(_ w: World) async throws {
    let model = w.model
    let controller = model.playback
    _ = try await start(w)
    let rows = model.queue
    let prior = controller.queueRevisionID
    let button = try unwrap(model.personalPlaylists.resumeCommand())
    let request = try unwrap(model.admitPersonalPlayback(button, revision: prior))
    controller.playhead.elapsed = 0.017
    check("resume.accepted", await model.playPersonal(request))
    await controller.preparationTask?.value
    await model.persistQueue()
    check("resume.new-revision", controller.queueRevisionID != prior && rows == model.queue)
    check("resume.live-position", controller.player.playPositions == [0, 0.017])
    let saved = try await w.store.listeningSession(owner: w.context.owner, in: w.access)
    check("resume.durable", saved?.position == 0.017)
    let stale = model.requestAdvance(
      previous: false, expectedContextID: model.libraryPresentationID, expectedRevision: prior)
    await stale?.value
    check("resume.old-next-denied", stale == nil && controller.currentEntryID == rows[0].id)
  }

  static func run(_ label: String, _ scenario: @MainActor (World) async throws -> Void) async {
    AVAudioSession.shared.denyActivation = false
    do {
      let w = try await setup()
      do { try await scenario(w) } catch { check("\(label).unexpected-error", false) }
      await w.model.playback.preparationTask?.value
      w.model.systemPlayback?.stop()
      await clean(w)
    } catch { check("\(label).setup-failed", false) }
  }

  enum InitialSeek: String, CaseIterable {
    case interrupted, decoder, item, paused, stopped, newerScrub, newerInterrupted
  }

  static func attachment(_ w: World, event: InitialSeek) async throws {
    let model = w.model, c = model.playback, output = c.player
    let tag = "attachment.\(event.rawValue.lowercased())-"
    c.onResolve = { model.seek(to: 0.035) }
    output.atInitialSeek = {
      switch event {
      case .interrupted: return false
      case .decoder: c.deliverStatusFailure(); return true
      case .item: output.currentItem?.status = .failed; return true
      case .paused: c.pause(); return true
      case .stopped: c.stop(); return false
      case .newerScrub, .newerInterrupted:
        output.holdScrub = true
        c.seek(to: 0.052)
        return false
      }
    }
    _ = try await start(w)
    check(tag + "no-early-play", output.playPositions.isEmpty)
    check(tag + "identity", c.currentEntryID == c.queue.first?.id && c.queue.count == 3)
    switch event {
    case .paused:
      check(tag + "pause-preserved", c.phase == .paused && !model.isPlaying)
      c.resume()
      check(tag + "uses-prepared-position", output.playPositions == [0.035] && c.starts == 1)
      return
    case .stopped:
      check(tag + "retired", c.phase == .idle && output.currentItem == nil && !model.isPlaying)
      return
    case .newerScrub, .newerInterrupted:
      check(tag + "newer-waits", c.phase == .preparing && c.playhead.elapsed == 0.052)
      c.pause()
      c.resume()
      check(tag + "resume-waits", output.playPositions.isEmpty && c.starts == 1)
      output.finishScrub(accepted: event == .newerScrub)
      let deadline = ContinuousClock.now.advanced(by: .seconds(3))
      while c.phase == .preparing, ContinuousClock.now < deadline { await Task.yield() }
      if event == .newerScrub {
        check(tag + "latest-only", output.playPositions == [0.052] && c.starts == 1)
        check(tag + "request-kept", c.error == nil && c.phase == .buffering && c.playbackRequested)
        return
      }
    case .interrupted, .decoder, .item: break
    }
    let position = event == .newerInterrupted ? 0.052 : 0.035
    check(tag + "failure", c.phase == .failed && c.error != nil && !model.isPlaying)
    check(tag + "recoverable", c.playhead.elapsed == position && output.playPositions.isEmpty)
    c.pause()
    check(tag + "pause-preserves-failure", c.phase == .failed)
    c.resume()
    await c.preparationTask?.value
    check(tag + "new-acquisition", c.starts == 2 && c.phase == .buffering && c.error == nil)
    check(tag + "retry-position", output.playPositions == [position])
  }

  // Reproduce the later scrub completing first. The suspended initial
  // seek has lost ownership, including ownership of subsequent Play actions.
  static func latestScrubFirst(_ w: World) async throws {
    let c = w.model.playback
    c.onResolve = { c.seek(to: 0.035) }
    c.player.atInitialSeek = {
      c.seek(to: 0.052)
      let deadline = ContinuousClock.now.advanced(by: .seconds(3))
      while c.phase == .preparing, ContinuousClock.now < deadline { await Task.yield() }
      check("latest.first", c.phase == .buffering && c.player.playPositions == [0.052])
      c.pause()
      c.resume()
      return false
    }
    _ = try await start(w)
    check("latest.resume", c.phase == .buffering && c.player.playPositions == [0.052, 0.052])
    check("latest.one-load", c.starts == 1 && c.playhead.elapsed == 0.052 && c.error == nil)
  }

  #if REPLAY_MAC_OUTPUT
  enum LostRouteScrub: String, CaseIterable {
    case accepted, rejected, latest, stale, unchanged
  }

  static func scrubWithoutOutput(_ w: World, action: LostRouteScrub) async throws {
    let c = w.model.playback
    let tag = "route.scrub.\(action.rawValue)."
    _ = try await start(w, at: 2)
    let rows = c.queue
    c.seek(to: 0.035)
    try await c.settleSeek()
    let item = try unwrap(c.player.currentItem)
    let oldEnd = try unwrap(c.captureEndCompletion())
    let oldSeek = action == .stale ? c.beginSeekCompletion() : nil
    let seeks = c.player.seeks
    let audible = c.player.playPositions
    c.suspendRoute()
    check(tag + "attached", c.player.currentItem === item && c.playhead.elapsed == 0.035)
    let edit = action != .unchanged
    let position = !edit ? 0.035 : (action == .latest ? 0.029 : 0.017)
    var heldBeforeDrain = 0
    if edit {
      c.player.holdScrub = action == .rejected
      c.seek(to: 0.017)
      // Drain a mistakenly issued native seek as a rejection. A correct
      // implementation never asks the obsolete output to position the item.
      heldBeforeDrain = c.player.heldSeeks
      if heldBeforeDrain == 1 { c.player.finishScrub(accepted: false) }
      c.player.holdScrub = false
      if action == .latest { c.seek(to: position) }
      try await c.settleSeek()
    }
    c.publishItemTime()
    check(tag + "no-seek", c.player.seeks == seeks && heldBeforeDrain == 0
          && c.player.heldSeeks == 0 && c.player.detachedSeeks == 0)
    check(tag + "attachment", edit ? c.player.currentItem == nil : c.player.currentItem === item)
    check(tag + "position", c.playhead.elapsed == position && c.snapshot.position == position)
    c.resume()
    check(tag + "unavailable", c.phase == .paused && !c.playbackRequested && c.player.playPositions == audible)
    c.macOutputRouteAvailable = true
    check(tag + "explicit", c.starts == 1 && !c.playbackRequested && c.player.playPositions == audible)
    c.resume()
    await c.preparationTask?.value
    await oldSeek?(false)
    await oldEnd()
    check(tag + "output", c.player.playPositions == audible + [position] && c.starts == (edit ? 2 : 1))
    check(tag + "ready", c.phase == .buffering && c.playbackRequested && c.error == nil)
    check(tag + "identity", c.queue == rows && c.currentEntryID == rows[2].id
          && c.snapshot.position == position && c.history.isEmpty)
  }

  static func emptyWithoutOutput(_ w: World) async throws {
    let c = w.model.playback
    _ = try await start(w)
    c.seek(to: 0.035)
    try await c.settleSeek()
    c.suspendRoute()
    await c.remove(Set(c.queue.map(\.id)))
    check("route.empty.idle", c.queue.isEmpty && c.currentEntryID == nil && c.phase == .idle)
    check("route.empty.position", c.playhead.duration == 0 && c.snapshot.position == 0)
    check("route.empty.source", c.sourceDescription == "No audio selected" && c.error == nil)
    c.macOutputRouteAvailable = true
    c.resume()
    check("route.empty.quiet", !c.playbackRequested && c.player.currentItem == nil && c.starts == 1)
  }

  enum LostRouteEdit: String, CaseIterable {
    case next, previous, lastcopy, restart, undo, undoseek, scrub
  }

  // The output goes away while A, B, A is attached. Exercise the real
  // selection and Undo handlers before reconnecting and explicitly resuming.
  static func editWithoutOutput(_ w: World, edit: LostRouteEdit) async throws {
    let c = w.model.playback
    let tag = "route.edit.\(edit.rawValue)."
    _ = try await start(w, at: edit == .previous ? 1 : 0)
    let rows = c.queue
    let original = c.currentEntryID
    // Give the attached item a measured duration distinct from the catalogue.
    c.playhead.duration = 3.25
    c.sourceDescription = "Previous source"
    c.seek(to: 0.035)
    try await c.settleSeek()
    let audible = c.player.playPositions
    check(tag + "before", c.playhead.elapsed == 0.035 && c.player.currentItem != nil)
    c.suspendRoute()
    let expected: QueueEntry
    var position = 0.0
    switch edit {
    case .next, .scrub:
      expected = rows[1]
      await c.next()
    case .previous:
      expected = rows[0]
      await c.previous()
    case .lastcopy, .restart:
      expected = rows[edit == .lastcopy ? 2 : 0]
      await c.select(expected.id)
    case .undo, .undoseek:
      expected = rows[0]
      await c.remove(expected.id)
      if edit == .undoseek { c.seek(to: 0.019) }
      await c.undoQueue()
      position = 0.035
    }
    check(tag + "selected", c.currentEntryID == expected.id && c.queue == rows
          && (edit != .lastcopy || (expected.id != original && expected.track.id == rows[0].track.id)))
    check(tag + "model", c.model.snapshot.position == position)
    check(tag + "duration", c.playhead.duration == (expected.track.duration ?? 0))
    check(tag + "position", c.playhead.elapsed == position && c.snapshot.position == position)
    check(tag + "detached", c.phase == .paused && c.player.currentItem == nil && c.error != nil)
    check(tag + "source", c.sourceDescription == "No audio delivered" && c.starts == 1)
    if edit == .scrub {
      position = 0.017
      c.seek(to: position)
    }
    c.resume()
    check(tag + "silent", !c.playbackRequested && c.player.playPositions == audible)
    c.macOutputRouteAvailable = true
    check(tag + "held", c.snapshot.position == position && c.player.playPositions == audible)
    c.resume()
    await c.preparationTask?.value
    check(tag + "resume", c.player.playPositions == audible + [position] && c.player.detachedSeeks == 0)
    check(tag + "identity", c.currentEntryID == expected.id && c.snapshot.position == position
          && c.phase == .buffering && c.error == nil)
  }

  static func routeDuringLoad(_ w: World, immediateRetry: Bool) async throws {
    let c = w.model.playback
    let tag = immediateRetry ? "route.immediate." : "route.later."
    c.onResolve = {
      c.seek(to: 0.035)
      c.suspendRoute()
      check(tag + "suspended", c.phase == .paused && c.player.currentItem == nil)
      c.resume()
      check(tag + "unavailable", !c.playbackRequested && c.starts == 1)
      if immediateRetry {
        c.macOutputRouteAvailable = true
        c.resume()
      }
    }
    _ = try await start(w)
    if !immediateRetry {
      check(tag + "no-autoplay", c.player.playPositions.isEmpty && c.error == nil)
      c.macOutputRouteAvailable = true
      c.resume()
    }
    await c.preparationTask?.value
    check(tag + "new-load", c.starts == 2 && c.phase == .buffering && c.error == nil)
    check(tag + "requested-position", c.player.playPositions == [0.035] && c.currentEntryID == c.queue.first?.id)
  }

  static func routeDuringSeek(_ w: World) async throws {
    let c = w.model.playback
    c.onResolve = { c.seek(to: 0.035) }
    c.player.atInitialSeek = {
      c.suspendRoute()
      c.macOutputRouteAvailable = true
      return true
    }
    _ = try await start(w)
    check("route.seek.retired", c.phase == .failed && !c.playbackRequested && c.error != nil)
    check("route.seek.no-output", c.player.playPositions.isEmpty && c.playhead.elapsed == 0.035)
    c.resume()
    await c.preparationTask?.value
    check("route.seek.retry", c.starts == 2 && c.player.playPositions == [0.035])
    check("route.seek.recovered", c.phase == .buffering && c.error == nil)
  }
  #endif

  static func refusalAndExplicitRetry(_ w: World) async throws {
    let c = w.model.playback
    c.refuseNextResolution = true
    _ = try await start(w, at: 2)
    let selected = c.queue[2]
    check("refused.second-copy", selected.id == c.currentEntryID && selected.track.id == c.queue[0].track.id)
    check("refused.no-output", c.starts == 1 && c.player.playPositions.isEmpty && c.player.currentItem == nil)
    check("refused.no-autoplay", c.phase == .failed && !c.playbackRequested)
    check("refused.reason", c.error == PlaybackSourceResolutionError.directPlayUnavailable.localizedDescription)
    check("refused.delivery", c.sourceDescription == "No audio delivered")
    c.resume()
    await c.preparationTask?.value
    check("refused.retry", c.starts == 2 && c.player.playPositions == [0] && c.error == nil)
    check("refused.same-queue", c.currentEntryID == selected.id && c.queue.count == 3)
  }

  static func main() async {
    await endScenarios()
    await run("refused", refusalAndExplicitRetry)
    await run("latest", latestScrubFirst)
    await run("precision", seekPrecision)
    #if REPLAY_MAC_OUTPUT
    await run("route.immediate") { try await routeDuringLoad($0, immediateRetry: true) }
    await run("route.later") { try await routeDuringLoad($0, immediateRetry: false) }
    await run("route.seek", routeDuringSeek)
    await run("route.empty", emptyWithoutOutput)
    for action in LostRouteScrub.allCases {
      await run("route.scrub." + action.rawValue) { try await scrubWithoutOutput($0, action: action) }
    }
    for edit in LostRouteEdit.allCases {
      await run("route.edit." + edit.rawValue) { try await editWithoutOutput($0, edit: edit) }
    }
    #else
    await run("activation", activation)
    await run("retry.remote") { try await retry($0, remote: true) }
    await run("retry.local") { try await retry($0, remote: false) }
    await run("first.unplug") { try await firstPlay($0, tag: "first.unplug") { $0.routeRemoved() } }
    await run("first.interruption") {
      try await firstPlay($0, tag: "first.interruption") { $0.interrupt() }
    }
    await run("first.reset") {
      try await firstPlay($0, tag: "first.reset") { $0.interrupt(reset: true) }
    }
    for event in Suspension.allCases {
      await run(event.rawValue) { try await supersession($0, event) }
    }
    await run("lifetime", staleDelivery)
    await run("preparing", preparing)
    await run("seek", latestSeek)
    for event in InitialSeek.allCases {
      await run("attachment.\(event.rawValue.lowercased())") { try await attachment($0, event: event) }
    }
    await run("edit") { try await pausedEdit($0, resume: false) }
    await run("intent") { try await pausedEdit($0, resume: true) }
    await run("advance", advance)
    for action in QueueAction.allCases {
      await run("dismiss.\(action.rawValue)") { try await queueDismissal($0, action: action) }
    }
    await run("dismiss.search", searchDismissal)
    await run("search.page", searchNextPage)
    await run("button", buttonPlay)
    await run("resume", savedPosition)
    #endif
    check("transport.no-provider", providerAttempts == 0)
    print("RESULT passed=\(passes) failed=\(failures) provider_requests=\(providerAttempts)")
    if failures != 0 || providerAttempts != 0 { exit(1) }
  }
}
