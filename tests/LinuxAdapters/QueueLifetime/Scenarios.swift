// Generated silence, one impulse and fixture-only metadata. No service or player.
import Foundation
import PlexKit
import RevAMPedDomain
import Synchronization

@testable import LibraryStore
@testable import PlaybackKit

extension QueueLifetime {
  enum FixtureError: Error { case setup, unavailable, invalidSource }
  static var passes = 0
  static var failures = 0
  static var reads = 0
  static var released = 0
  static var providerAttempts = 0
  static func check(_ id: String, _ ok: Bool) {
    if ok {
      passes += 1
      print("PASS \(id)")
    } else {
      failures += 1
      print("FAIL \(id)")
    }
  }
  static func unwrap<T>(_ item: T?) throws -> T {
    guard let item else { throw FixtureError.unavailable }
    return item
  }
  struct World {
    let root: URL
    let store: LibraryStore
    let device: DeviceLibraryID
    let context: PersonalPlaylistContext
    let model: AppModel
    let legacy: QueueSnapshot
    let local: ListeningCandidate
    let saved: ListeningCandidate
    let bytes: Data
    let access: ListeningAccess
    let personalIDs: [UUID]
  }
  static func setup() async throws -> World {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let (file, bytes) = try fixture(root)
    let store = try LibraryStore(root: root)
    let device = try await store.deviceLibrary()
    _ = try await store.importLocalMusic(
      [file], into: device, batchID: UUID(), policy: .init(minimumFreeBytes: 0))
    let principal = try PlexListeningPrincipal(bootstrapAccountID: "owner", personID: "person")
    let key = MediaID(account: "person", server: "fixture", library: "music", key: "b")
    let part = MediaPart(
      id: "part", path: "/library/parts/part/fixture.wav", size: Int64(bytes.count))
    let track = Track(id: key, title: "B", artist: "Artist", album: "Fixture", parts: [part])
    _ = try await store.importOriginalFile(file, track: track, part: part, retentionID: "fixture")
    let model = AppModel()
    model.enter(store: store, principal: principal, key: key)
    let context = try unwrap(model.personalPlaylistContext)
    let legacyEntry = QueueEntry(track: track, playbackPolicy: .downloadedOnly)
    let legacy = QueueSnapshot(entries: [legacyEntry], currentID: legacyEntry.id, position: 0.03)
    model.registerLegacy(legacy)
    await model.persistQueue()
    await model.openPersonalPlaylists(in: context)
    let lists = model.personalPlaylists
    let create = try unwrap(lists.command())
    await lists.loadPicker(create)
    let local = try unwrap(lists.candidates.first(where: { $0.track.parts.isEmpty }))
    let saved = try unwrap(lists.candidates.first(where: { !$0.track.parts.isEmpty }))
    let proposed = [local.reference, saved.reference, local.reference]
    guard
      await lists.submit(
        .create(title: "Ordered fixture", references: proposed, allowUpgrade: true), using: create),
      let detail = lists.selected, let access = lists.access(for: context), detail.rows.count == 3
    else { throw FixtureError.setup }
    return World(
      root: root, store: store, device: device, context: context, model: model, legacy: legacy,
      local: local, saved: saved,
      bytes: bytes, access: access, personalIDs: detail.rows.map(\.id))
  }
  static func clean(_ w: World) async {
    await w.model.persistenceTask?.value
    await w.model.personalPlaylists.pendingSave?.value
    providerAttempts += w.model.plex.attempts
    w.model.personalPlaylists.retire()
    try? FileManager.default.removeItem(at: w.root)
  }
  static func admit(_ w: World, _ index: Int = 1) throws -> AppModel.PersonalPlaybackRequest {
    let model = w.model
    let command = try unwrap(model.personalPlaylists.command(for: w.personalIDs[index]))
    return try unwrap(
      model.admitPersonalPlayback(command, revision: model.playback.queueRevisionID))
  }
  static func play(_ w: World, _ index: Int = 1) async throws {
    guard await w.model.playPersonal(try admit(w, index)) else { throw FixtureError.setup }
    await w.model.persistQueue()
    guard w.model.queue.count == 3 else { throw FixtureError.setup }
  }
  static func read(_ entry: QueueEntry, using resolver: PlaybackSourceResolver, in world: World)
    async throws -> Bool
  {
    let ticket = PlaybackSourceResolutionTicket(generation: UUID(), entry: entry)
    let acquisition = try await PlaybackSourceResolutionPolicy.acquire(
      ticket: ticket, using: resolver, currentTicket: { ticket })
    guard let ref = entry.listeningReference,
      case .originalContent(let content) = ref.representation.evidence
    else {
      try await acquisition.close()
      throw FixtureError.invalidSource
    }
    let reader = try await acquisition.openOriginalReader(expectedContent: content)
    let data = try await reader.readRange(offset: 0, count: content.bytes)
    try await reader.close()
    reads += 1
    if acquisition.state == .released { released += 1 }
    return data == world.bytes && acquisition.state == .released
      && world.model.playbackLeaseIDs.isEmpty
  }
  static func rejected(_ entry: QueueEntry, using resolver: PlaybackSourceResolver) async -> Bool {
    guard case .acquisition(let request) = resolver else { return false }
    do {
      let acquired = try await request(entry)
      try await acquired.close()
      return false
    } catch { return true }
  }
  static func orderAndPersistence(_ w: World) async throws {
    let model = w.model
    let controller = model.playback
    let before = try unwrap(controller.resolver)
    check(
      "order.legacy-before-open", await w.store.queue(account: w.saved.track.id.account) == w.legacy
    )
    check(
      "order.original-byte-equivalence",
      w.local.reference.declaresSameOriginalBytes(as: w.saved.reference) && w.local.id != w.saved.id
    )
    let first = try admit(w, 1)
    let dispatched = await model.playPersonal(first)
    await model.persistQueue()
    check("order.app-dispatched-once", dispatched && controller.starts == 1)
    guard model.queue.count == 3 else { throw FixtureError.setup }
    let entries = model.queue
    check(
      "order.aba",
      entries.map(\.listeningReference) == [
        w.local.reference, w.saved.reference, w.local.reference,
      ])
    check(
      "order.distinct-ids",
      Set(entries.map(\.id)).count == 3 && controller.currentEntryID == entries[1].id)
    check("order.strict-local-policy", entries.allSatisfy { $0.playbackPolicy == .downloadedOnly })
    check(
      "order.mixed-control",
      entries.allSatisfy { model.canControl($0) } && !model.canPlay(w.local.track))
    check("order.control-replay-rejected", !(await model.playPersonal(first)))
    check("order.legacy-resolver-denies-personal", await rejected(entries[1], using: before))
    let resolver = try unwrap(controller.resolver)
    check(
      "order.personal-resolver-denies-legacy", await rejected(w.legacy.entries[0], using: resolver))
    check(
      "order.resolver-denies-absent-occurrence",
      await rejected(entries[0].repeatedOccurrence(), using: resolver))
    for (i, entry) in entries.enumerated() {
      check("order.read-release-\(i+1)", try await read(entry, using: resolver, in: w))
    }
    check("order.no-mixed-append", !model.appendToQueue([w.saved.track]) && model.queue == entries)
    check(
      "order.preserve-legacy", await w.store.queue(account: w.saved.track.id.account) == w.legacy)
    check("order.no-device-write", await w.store.localMusicQueue(in: w.device).entries.isEmpty)
    controller.seek(to: 0.04)
    _ = model.setQueueRepeatMode(.all)
    _ = model.setQueueShuffled(true)
    await model.persistQueue()
    let saved = try unwrap(try await w.store.listeningSession(owner: w.context.owner, in: w.access))
    check(
      "order.persist-ids-and-position",
      saved.rows.map(\.id) == model.queue.map(\.id) && saved.position == 0.04
        && saved.currentID == entries[1].id)
    check(
      "order.persist-repeat-and-shuffle",
      saved.originalOrder == entries.map(\.id) && saved.repeatMode == .all)
    let oldModelID = w.context.presentationID
    let reopened = try LibraryStore(root: w.root)
    let newModel = AppModel()
    newModel.enter(store: reopened, principal: w.context.principal, key: w.saved.track.id)
    await newModel.restoreSavedLegacy()
    check("order.cold-launch-legacy-loaded", newModel.playback.snapshot == w.legacy)
    let context = try unwrap(newModel.personalPlaylistContext)
    await newModel.openPersonalPlaylists(in: context)
    let resume = try unwrap(newModel.personalPlaylists.resumeCommand())
    let req = try unwrap(
      newModel.admitPersonalPlayback(resume, revision: newModel.playback.queueRevisionID))
    let result = await newModel.playPersonal(req)
    await newModel.persistQueue()
    check(
      "order.reopen-verified",
      context.presentationID != oldModelID && result && newModel.queue == model.queue)
    check(
      "order.reopen-shuffle-position",
      newModel.playback.isShuffled && newModel.playback.repeatMode == .all
        && newModel.elapsed == 0.04)
    check(
      "order.reopen-legacy-separate",
      await reopened.queue(account: w.saved.track.id.account) == w.legacy)
    let reregistration = try unwrap(newModel.playback.resolver)
    let resumedEntry = try unwrap(newModel.playback.currentEntry)
    // The next periodic save has not happened yet. Resume must use the
    // live playhead and must not move the revision out from under itself.
    newModel.playback.seek(to: 0.055)
    let again = try unwrap(newModel.personalPlaylists.resumeCommand())
    let againReq = try unwrap(
      newModel.admitPersonalPlayback(again, revision: newModel.playback.queueRevisionID))
    let againResult = await newModel.playPersonal(againReq)
    let oldDenied = await rejected(resumedEntry, using: reregistration)
    check("order.reject-retired-registration", againResult && oldDenied)
    check("order.resume-keeps-unsaved-progress", newModel.elapsed == 0.055)
    await newModel.persistQueue()
    let progressed = try await reopened.listeningSession(owner: context.owner, in: w.access)
    check("order.resume-saves-live-progress", progressed?.position == 0.055)
    providerAttempts += newModel.plex.attempts
  }
  static func emptyAndUndo(_ w: World) async throws {
    try await play(w)
    let m = w.model
    let p = m.playback
    let old = m.queue
    await m.removeQueueEntries(Set(old.map(\.id)))
    let removed = try await w.store.listeningSession(owner: w.context.owner, in: w.access)
    check("empty.clears-saved-session", m.queue.isEmpty && removed == nil)
    check("empty.registration-survives", m.isPersonalQueue)
    check("empty.undo-available", p.canUndoQueue)
    let accepted = m.appendToQueue([w.saved.track])
    check("empty.reject-cross-kind-append", !accepted)
    if accepted {
      let resolver = try unwrap(p.resolver)
      check(
        "empty.safe-resolver-if-accepted",
        !(await rejected(try unwrap(m.queue.first), using: resolver)))
      await m.persistQueue()
      await m.undoQueue()
    } else {
      check("empty.safe-resolver-if-accepted", true)
    }
    await m.undoQueue()
    check(
      "empty.undo-preserves-authority", m.queue == old && m.queue.allSatisfy { m.canControl($0) })
    let after = try await w.store.listeningSession(owner: w.context.owner, in: w.access)
    check("empty.undo-reinstates-session", after?.rows.map(\.id) == old.map(\.id))
    check(
      "empty.undo-keeps-legacy", await w.store.queue(account: w.saved.track.id.account) == w.legacy)
    await m.removeQueueEntries(Set(m.queue.map(\.id)))
    let claim = try unwrap(m.admitPlay([w.saved.track]))
    await m.play([w.saved.track], startingAtIndex: 0, admitted: claim)
    check(
      "empty.explicit-replacement",
      m.queue.count == 1 && !m.isPersonalQueue && p.currentTrack == w.saved.track)
    check("empty.no-cross-kind-undo", !p.canUndoQueue)
    if p.canUndoQueue { await m.undoQueue() }
    if p.canUndoQueue { await m.undoQueue() }
    check(
      "empty.undo-must-not-resurrect-rejected-rows",
      m.queue.allSatisfy { $0.listeningReference == nil })
  }
  static func noCurrent(_ id: UUID?) -> Bool { id == nil }
  static func removeLastSelected(_ w: World) async throws {
    try await play(w, 2)
    let m = w.model
    let p = m.playback
    let old = m.queue
    let remaining = Array(old.prefix(2))
    await m.removeQueueEntries([old[2].id])
    check("selection.retained-order-no-selection", m.queue == remaining && p.currentEntryID == nil)
    let saved = try unwrap(try await w.store.listeningSession(owner: w.context.owner, in: w.access))
    check("selection.persist-retained-pair", saved.rows.map(\.id) == remaining.map(\.id))
    check("selection.persist-no-selected-row", noCurrent(saved.currentID) && saved.position == 0)
    let resume = try unwrap(m.personalPlaylists.resumeCommand())
    let req = try unwrap(m.admitPersonalPlayback(resume, revision: p.queueRevisionID))
    let starts = p.starts
    let restored = await m.playPersonal(req)
    check(
      "selection.resume-stays-paused",
      restored && p.starts == starts && p.currentEntryID == nil && m.queue == remaining)
    check("selection.no-implicit-resume", m.admitQueueCommand(.resume) == nil)
    await m.selectQueueEntry(remaining[1].id)
    check(
      "selection.explicit-selection-recovers",
      p.currentEntryID == remaining[1].id && m.canControl(remaining[1]))
    check(
      "selection.legacy-preserved",
      await w.store.queue(account: w.saved.track.id.account) == w.legacy)
  }
  static func libraryLifetime(_ w: World) async throws {
    try await play(w)
    let m = w.model
    let p = m.playback
    let previous = m.queue
    let resolver = try unwrap(p.resolver)
    let oldRequest = try admit(w)
    let first = try unwrap(m.selectedLibrary)
    let second = MusicLibrary(id: "alternate", title: "Other")
    m.libraries = [first, second]
    p.seek(to: 0.07)
    await m.chooseLibrary(second)
    await m.persistenceTask?.value
    let departed = try await w.store.listeningSession(owner: w.context.owner, in: w.access)
    check("switch.captures-departing-playhead", departed?.position == 0.07)
    check(
      "switch.tears-down-old-presentation",
      m.queue.isEmpty && m.personalPlaylists.selected == nil
        && m.personalPlaylists.resumeRevision == nil)
    check("switch.old-resolver-cancelled", await rejected(previous[0], using: resolver))
    check("switch.old-command-cancelled", !(await m.playPersonal(oldRequest)))
    let alternate = try unwrap(m.personalPlaylistContext)
    await m.openPersonalPlaylists(in: alternate)
    guard let list = m.personalPlaylists.summaries.first else { throw FixtureError.setup }
    await m.personalPlaylists.show(list, in: alternate)
    let rows = try unwrap(m.personalPlaylists.selected?.rows)
    check(
      "switch.foreign-server-hidden",
      rows.count == 3 && rows[1].track == nil && rows[1].reference == nil)
    check("switch.partial-cannot-play", m.personalPlaylists.selected?.canPlayAll == false)
    check("switch.locked-session-is-not-empty", m.personalPlaylists.savedQueueUnavailable)
    check("switch.no-restore-command-for-locked-session", m.personalPlaylists.resumeCommand() == nil)
    m.personalPlaylists.closeDetail()
    let create = try unwrap(m.personalPlaylists.command())
    let made = await m.personalPlaylists.submit(
      .create(title: "Synthetic 2", references: [w.local.reference], allowUpgrade: false),
      using: create)
    guard made, let row = m.personalPlaylists.selected?.rows.first,
      let button = m.personalPlaylists.command(for: row.id),
      let request = m.admitPersonalPlayback(button, revision: p.queueRevisionID)
    else { throw FixtureError.setup }
    let started = await m.playPersonal(request)
    await m.persistQueue()
    check(
      "switch.play-reverified-device-track",
      started && m.queue.count == 1 && m.queue[0].track == w.local.track)
    check(
      "switch.no-empty-legacy-overwrite",
      await w.store.queue(account: w.saved.track.id.account) == w.legacy)
    await m.chooseLibrary(first)
    let back = try unwrap(m.personalPlaylistContext)
    await m.openPersonalPlaylists(in: back)
    check(
      "switch.source-aba-retires-lifetime",
      back != w.context && back.library == w.context.library
        && !(m.personalPlaylists.accepts(button)))
    check("switch.source-aba-denies-old-play", !(await m.playPersonal(oldRequest)))
    check("switch.source-aba-denies-old-lease", await rejected(previous[0], using: resolver))
    check(
      "switch.source-aba-still-legacy",
      await w.store.queue(account: w.saved.track.id.account) == w.legacy)
  }
  static func commandLifetime(_ w: World) async throws {
    let m = w.model
    let p = m.playback
    let before = p.snapshot
    let req = try admit(w)
    let obsolete = try unwrap(m.personalPlaylists.command(for: w.personalIDs[1]))
    let summary = try unwrap(m.personalPlaylists.selected?.summary)
    m.personalPlaylists.closeDetail()
    await m.personalPlaylists.show(summary, in: w.context)
    check("commands.detail-aba", !(await m.playPersonal(req)) && p.snapshot == before)
    check(
      "commands.detached-button",
      m.admitPersonalPlayback(obsolete, revision: p.queueRevisionID) == nil)
    let blocked = try admit(w)
    m.allowAudio = false
    let rejected = await m.playPersonal(blocked)
    check("commands.refused-audio-preserves-queue", !rejected && p.snapshot == before)
    m.allowAudio = true
    let older = try admit(w)
    let newer = try admit(w)
    check(
      "commands.identical-command-retires-old",
      !(await m.playPersonal(older)) && p.snapshot == before)
    check("commands.replacement-accepted", await m.playPersonal(newer))
    await m.persistQueue()
    guard m.queue.count == 3 else { throw FixtureError.setup }
    let q = m.queue
    let request = try admit(w)
    let oldRevision = p.queueRevisionID
    p.move(q[0].id, before: nil)
    await p.undoQueue()
    check("commands.controller-aba-setup", p.queueRevisionID != oldRevision && p.queue == q)
    check("commands.controller-aba-rejects-personal-play", !(await m.playPersonal(request)))
    let claim = try unwrap(m.admitQueueCommand(.select(q[2].id)))
    _ = m.moveQueueEntry(q[0].id, before: nil)
    await m.undoQueue()
    await m.selectQueueEntry(q[2].id, admitted: claim)
    check("commands.app-reorder-aba-retired", p.currentEntryID == q[1].id && p.queue == q)
    let late = try unwrap(m.admitQueueCommand(.select(q[2].id)))
    let prior = p.queueRevisionID
    await p.next()
    await p.previous()
    check(
      "commands.controller-selection-aba-setup",
      p.queueRevisionID != prior && p.currentEntryID == q[1].id && p.queue == q)
    await m.selectQueueEntry(q[2].id, admitted: late)
    check("commands.controller-selection-aba-rejects-old-select", p.currentEntryID == q[1].id)
    if p.currentEntryID != q[1].id { await m.selectQueueEntry(q[1].id) }
    let remove = try unwrap(m.admitQueueCommand(.remove([q[2].id])))
    await p.next()
    await p.previous()
    await m.removeQueueEntries([q[2].id], admitted: remove)
    check("commands.controller-selection-aba-rejects-old-remove", m.queue == q)
    if m.queue != q { await m.undoQueue() }
    let firstChoice = try unwrap(m.admitQueueCommand(.select(q[0].id)))
    p.seek(to: 0.02)
    await m.selectQueueEntry(q[0].id, admitted: firstChoice)
    check("commands.playhead-position-alone-is-not-retirement", p.currentEntryID == q[0].id)
    await m.selectQueueEntry(q[1].id)
    let old = try unwrap(m.admitQueueCommand(.remove([q[0].id])))
    let pause = m.admitSystemPlaybackCommand(
      .pause, expectedContextID: m.libraryPresentationID,
      expectedSessionID: m.systemPlaybackSessionID)
    await m.removeQueueEntries([q[0].id], admitted: old)
    check("commands.system-pause-retires-remove", pause && m.queue == q)
    let inaccurate = m.admitSystemPlaybackCommand(
      .play, expectedContextID: UUID(), expectedSessionID: m.systemPlaybackSessionID)
    let expiredSession = m.admitSystemPlaybackCommand(
      .play, expectedContextID: m.libraryPresentationID, expectedSessionID: UUID())
    check("commands.system-rejects-retired-lifetime", !inaccurate && !expiredSession)
    let cancellation = try admit(w)
    let task = Task { @MainActor in await m.playPersonal(cancellation) }
    task.cancel()
    let cancelledResult = await task.value
    check("commands.cancellation-preserves-order", !cancelledResult && m.queue == q)
    let pending = try admit(w)
    m.prepareHook = { _ = m.admitQueueCommand(.pause) }
    let crossed = await m.playPersonal(pending)
    m.prepareHook = nil
    check("commands.reentrant-audio-guard", !crossed && m.queue == q)
  }
  static func access(_ w: World) async throws {
    try await play(w)
    let m = w.model
    let p = m.playback
    let q = m.queue
    let resolver = try unwrap(p.resolver)
    let old = try admit(w)
    let claim = try unwrap(m.admitQueueCommand(.remove([q[1].id])))
    m.requiresProfileSelection = true
    check("access.locked-hides-context", m.personalPlaylistContext == nil && !m.canControl(q[1]))
    check("access.locked-denies-source", await rejected(q[1], using: resolver))
    check(
      "access.locked-denies-legacy-controls",
      m.admitQueueCommand(.select(q[1].id)) == nil && m.admitQueueCommand(.resume) == nil)
    await m.removeQueueEntries([q[1].id], admitted: claim)
    check("access.locked-rejects-pending-mutation", m.queue == q)
    m.requiresProfileSelection = false
    let prior = m.authorizationAccountID
    m.authorizationAccountID = "other-owner"
    check("access.bootstrap-mismatch", await rejected(q[0], using: resolver))
    m.authorizationAccountID = prior
    let user = m.accountID
    m.accountID = "other-user"
    check("access.person-mismatch", await rejected(q[1], using: resolver))
    m.accountID = user
    let library = m.selectedLibrary
    m.selectedLibrary = .init(id: "unselected", title: "Other")
    check("access.library-mismatch", await rejected(q[0], using: resolver))
    m.selectedLibrary = library
    let server = m.selectedServer
    m.selectedServer = .init(id: "unselected", name: "Other", connections: [])
    check("access.server-mismatch", await rejected(q[1], using: resolver))
    m.selectedServer = server
    m.deviceLibraryID = w.device
    m.deviceRegistryValidated = true
    check("access.device-selection-denies-typed-resolver", await rejected(q[0], using: resolver))
    m.deviceLibraryID = nil
    m.deviceRegistryValidated = false
    let otherStore = try LibraryStore(root: w.root)
    m.store = otherStore
    check("access.store-instance-mismatch", await rejected(q[0], using: resolver))
    m.store = w.store
    m.profileGeneration = UUID()
    check(
      "access.profile-reopened-with-new-session",
      m.personalPlaylistContext == nil && !m.canControl(q[0]))
    check("access.pending-personal-after-profile-aba", !(await m.playPersonal(old)))
    check("access.profile-rejects-old-resolver", await rejected(q[0], using: resolver))
    check("access.no-lease-leak", m.playbackLeaseIDs.isEmpty)
  }
  static func blankSwitch(_ w: World) async throws {
    let m = w.model
    let p = m.playback
    let first = try unwrap(m.selectedLibrary)
    let second = MusicLibrary(id: "other", title: "Other")
    m.libraries = [first, second]
    await m.chooseLibrary(second)
    await m.persistenceTask?.value
    check("blank.initial-library-switch", p.queue.isEmpty && p.currentEntryID == nil)
    check(
      "blank.prior-legacy-saved", await w.store.queue(account: w.saved.track.id.account) == w.legacy
    )
    await m.chooseLibrary(first)
    await m.persistenceTask?.value
    check(
      "blank.return-without-playing-preserves-legacy",
      await w.store.queue(account: w.saved.track.id.account) == w.legacy)
  }
  static func revoke(_ w: World) async throws {
    try await play(w)
    let m = w.model
    let p = m.playback
    let q = m.queue
    let resolver = try unwrap(p.resolver)
    let command = try admit(w)
    try await w.store.removeRetention("fixture", account: w.saved.track.id.account)
    check("revoke.offline-retention-removed", await rejected(q[1], using: resolver))
    check("revoke.no-provider-fallback", m.plex.attempts == 0)
    check("revoke.local-original-independent", try await read(q[0], using: resolver, in: w))
    check(
      "revoke.preserve-queue-on-preflight-failure", !(await m.playPersonal(command)) && m.queue == q
    )
    check("revoke.no-leak", m.playbackLeaseIDs.isEmpty)
  }
  static func leased(_ w: World) async throws {
    try await play(w)
    let m = w.model
    let rows = m.queue
    let resolver = try unwrap(m.playback.resolver)
    let ticket = PlaybackSourceResolutionTicket(generation: UUID(), entry: rows[0])
    var observations = 0
    var staleClosed = false
    do {
      let acquired = try await PlaybackSourceResolutionPolicy.acquire(
        ticket: ticket, using: resolver,
        currentTicket: {
          observations += 1
          return observations == 1 ? ticket : nil
        })
      try await acquired.close()
    } catch is CancellationError {
      staleClosed = m.playbackLeaseIDs.isEmpty && observations >= 2
    }
    check("leased.stale-receipt-closes-new-handle", staleClosed)
    let source = await m.interrupt(rows[0]) { m.suspendedLeaseGeneration() }
    check("leased.source-generation-interrupted", source)
    let paused = await m.interrupt(rows[0], cancel: true) {}
    check("leased.acquisition-cancelled", paused)
    let removed = await m.interrupt(rows[2]) { await m.removeQueueEntries([rows[2].id]) }
    check("leased.rows-rechecked-after-wait", removed)
    let changed = await m.interrupt(rows[0]) { m.profileGeneration = UUID() }
    check("leased.profile-check-after-wait", changed)
  }
  static func ui(_ w: World) async throws {
    try await play(w)
    let m = w.model
    let p = m.playback
    let q = m.queue
    let view = QueueFixture(model: m)
    view.select(q[2])
    _ = m.admitQueueCommand(.pause)
    await view.wait()
    check("native-controls.late-task-cannot-beat-pause", p.currentEntryID == q[1].id)
    if p.currentEntryID != q[1].id { await m.selectQueueEntry(q[1].id) }
    view.remove(q[0])
    _ = m.admitQueueCommand(.pause)
    await view.wait()
    check("native-controls.late-remove-cannot-beat-pause", m.queue == q)
    if m.queue != q { await m.undoQueue() }
    _ = m.moveQueueEntry(q[0].id, before: nil)
    let moved = m.queue
    view.undo()
    _ = m.admitQueueCommand(.pause)
    await view.wait()
    check("native-controls.late-undo-cannot-beat-pause", m.queue == moved)
    if m.queue != q { await m.undoQueue() }
    view.select(q[2])
    view.mountID = UUID()
    await view.wait()
    check("native-controls.mount-aba-retires-selection", p.currentEntryID == q[1].id)
    view.remove(q[0])
    m.collection.accountSessionID = UUID()
    await view.wait()
    check("native-controls.session-change-retires-remove", m.queue == q)
  }
  static func staleCallbacks(_ w: World) async throws {
    try await play(w)
    let m = w.model
    let view = QueueFixture(model: m)
    let before = m.playback.queueRevisionID
    let q = m.queue
    let staleRemoval = view.captureRemove(q[0])
    let staleSeek = view.captureScrub(0.07)
    let restore = try unwrap(m.personalPlaylists.resumeCommand())
    let request = try unwrap(m.admitPersonalPlayback(restore, revision: before))
    guard await m.playPersonal(request) else { throw FixtureError.setup }
    await m.persistQueue()
    check("controls.identical-fresh-queue", m.queue == q && before != m.playback.queueRevisionID)
    staleRemoval()
    await view.wait()
    let elapsed = m.elapsed
    staleSeek()
    check("controls.reject-retired-scrub", m.elapsed == elapsed)
    check("controls.reject-retired-remove", m.queue == q)
    await m.persistQueue()
    let saved = try await w.store.listeningSession(owner: w.context.owner, in: w.access)
    check("controls.all-rows-persisted", saved?.rows.map(\.id) == q.map(\.id))
    view.captureScrub(0.03)()
    check("controls.current-scrub", m.elapsed == 0.03)
    view.captureRemove(q[0])()
    await view.wait()
    check("controls.current-remove", m.queue == Array(q.dropFirst()))
  }
  static func windowOwnership(_ w: World) async throws {
    let m = w.model
    let lists = m.personalPlaylists
    let a = UUID(), b = UUID()
    check("windows.first-editor", lists.claimBrowser(a))
    let previous = try unwrap(lists.command())
    guard await lists.loadPicker(previous) else { throw FixtureError.setup }
    let opening = lists.candidates
    await m.openPersonalPlaylists(in: w.context)
    check("windows.reopen-preserves-live-visit", lists.accepts(previous))
    check("windows.reopen-preserves-picker", lists.candidates == opening && !opening.isEmpty)
    check("windows.second-cannot-take-editor", !lists.claimBrowser(b))
    lists.releaseBrowser(b)
    check("windows.stale-close-keeps-editor", lists.browserID == a && lists.accepts(previous))
    lists.releaseBrowser(a)
    check("windows.close-retires-buttons", !lists.accepts(previous) && lists.selected == nil)
    check("windows.close-hides-candidates", lists.candidates.isEmpty && !lists.pickerFailed)
    check("windows.take-released-editor", lists.claimBrowser(b))
    await lists.show(try unwrap(lists.summaries.first), in: w.context)
    let current = try unwrap(lists.command())
    lists.releaseBrowser(a)
    check("windows.stale-close-keeps-second-editor", lists.browserID == b && lists.accepts(current))
    await m.openPersonalPlaylists(in: w.context, refresh: true)
    check("windows.refresh-renews-visit", !lists.accepts(current) && lists.browserID == b)
    lists.retire()
    check("windows.profile-retirement", lists.browserID == nil && !lists.claimBrowser(a))
  }
  final class Writer: Sendable {
    private let state = Mutex((attempts: 0, armed: false))
    var attempts: Int { state.withLock { $0.attempts } }
    func arm() { state.withLock { $0.armed = true } }
    func write(_ data: Data, to url: URL) throws {
      let fail = state.withLock { state in
        state.attempts += 1
        let armed = state.armed
        state.armed = false
        return armed
      }
      if fail { throw FixtureError.unavailable }
      try data.write(to: url, options: .atomic)
    }
  }
  static func cancellablePreflight(_ w: World) async throws {
    let model = w.model, lists = model.personalPlaylists
    let prior = model.playback.snapshot, revision = model.playback.queueRevisionID
    let first = try admit(w)
    let attempt = Task.immediate { @MainActor in await model.playPersonal(first) }
    let initial = try unwrap(lists.verification)
    check("checking.initial", initial.completed == 0 && initial.total == 0 && lists.isWorking)
    check("checking.blocks-taps", lists.command() == nil && lists.resumeCommand() == nil)
    lists.cancelVerification(initial.id)
    check("checking.cancel-visible", lists.isReady && lists.message != nil && lists.verification == nil)
    let second = try admit(w)
    let next = Task.immediate { @MainActor in await model.playPersonal(second) }
    let fresh = try unwrap(lists.verification)
    lists.cancelVerification(initial.id)
    check("checking.stale-cancel", fresh.id != initial.id && lists.verification == fresh)
    let invalid = model.admitQueueCommand(.select(UUID()))
    check("checking.invalid-command", invalid == nil && lists.verification?.id == fresh.id)
    check("checking.pause", model.admitQueueCommand(.pause) != nil && lists.verification == nil)
    check("checking.first-not-installed", !(await attempt.value))
    check("checking.second-not-installed", !(await next.value))
    check("checking.queue-preserved", model.playback.snapshot == prior && model.playback.queueRevisionID == revision)
    check("checking.no-playback", model.playback.starts == 0 && lists.resumeRevision == nil)
    let third = try admit(w)
    let task = Task.immediate { @MainActor in await model.playPersonal(third) }
    let thirdCheck = try unwrap(lists.verification)
    lists.cancelVerification(fresh.id)
    check("checking.new-attempt", lists.verification == thirdCheck)
    check("checking.retry", await task.value)
    await model.persistQueue()
    check("checking.completed", lists.isReady && lists.verification == nil && lists.message == nil)
    check("checking.installed", model.playback.starts == 1 && model.queue.count == 3)
    let resume = try unwrap(lists.resumeCommand())
    let request = try unwrap(model.admitPersonalPlayback(resume, revision: model.playback.queueRevisionID))
    let saved = model.playback.snapshot
    let pending = Task.immediate { @MainActor in await model.playPersonal(request) }
    let restoring = try unwrap(lists.verification)
    lists.cancelVerification(restoring.id)
    check("checking.restore-cancel", !(await pending.value))
    check("checking.restore-preserved", model.playback.snapshot == saved && lists.resumeCommand() != nil)
    check("checking.no-repeat", model.playback.starts == 1)
  }

  static func failedDeparture(_ w: World, personal: Bool) async throws {
    let writer = Writer()
    let live = try LibraryStore(root: w.root, manifestWriter: { data, url in try writer.write(data, to: url) })
    let m = AppModel(), account = w.saved.track.id.account
    m.enter(store: live, principal: w.context.principal, key: w.saved.track.id)
    let context = try unwrap(m.personalPlaylistContext), lists = m.personalPlaylists
    await m.restoreSavedLegacy()
    await m.openPersonalPlaylists(in: context)
    await lists.show(try unwrap(lists.summaries.first), in: context)
    func request(_ index: Int) throws -> AppModel.PersonalPlaybackRequest {
      let command = try unwrap(lists.command(for: w.personalIDs[index]))
      return try unwrap(m.admitPersonalPlayback(command, revision: m.playback.queueRevisionID))
    }
    if personal {
      guard await m.playPersonal(try request(0)) else { throw FixtureError.setup }
      await m.persistQueue()
    }
    let id = personal ? "departure.personal-" : "departure.existing-"
    m.playback.seek(to: 0.061)
    let snapshot = m.playback.snapshot, revision = m.playback.queueRevisionID, starts = m.playback.starts
    writer.arm()
    let blocked = await m.playPersonal(try request(1))
    check(id + "stopped", !blocked && lists.message != nil)
    check(id + "unchanged", m.playback.snapshot == snapshot && m.playback.queueRevisionID == revision)
    check(id + "no-start", m.playback.starts == starts && m.isPersonalQueue == personal)
    check(id + "error", personal ? lists.queueSaveFailed : m.error != nil)
    let retry = await m.playPersonal(try request(1))
    await m.persistQueue()
    check(id + "retry", retry && m.isPersonalQueue && m.playback.starts == starts + 1)
    check(id + "error-cleared", !lists.queueSaveFailed && m.error == nil && lists.message == nil)
    let saved = try await live.listeningSession(owner: context.owner, in: w.access)
    check(id + "replaced-once", saved?.rows.map(\.id) == m.queue.map(\.id))
    check(id + "legacy-durable", await live.queue(account: account) == (personal ? w.legacy : snapshot))
    providerAttempts += m.plex.attempts
  }


  /// A different session can reach disk between two autosaves. Refresh
  /// must never authorize the still-playing queue to overwrite that session.
  static func newerSavedQueue(_ w: World, replace: Bool) async throws {
    let m = w.model, lists = m.personalPlaylists, player = m.playback
    let tag = replace ? "review.replace-" : "review.restore-"
    try await play(w)
    let priorRevision = try unwrap(lists.resumeRevision)
    let starting = try player.listeningSession(owner: w.context.owner)
    let saved = try ListeningSession(owner: w.context.owner, entries: Array(starting.entries.reversed()),
      currentID: starting.entries[0].id, position: 0.027, repeatMode: .all)
    let revision = try await w.store.saveListeningSession(saved, replacing: priorRevision, in: w.access)
    let initial = try unwrap(lists.resumeCommand())
    if !replace {
      player.seek(to: 0.058)
      await m.persistQueue()
      check(tag + "detect", lists.queueConflict == .needsRefresh && lists.queueSaveFailed)
      check(tag + "no-stale-restore", lists.resumeCommand() == nil)
    }
    let oldIDs = m.queue.map(\.id), oldRevision = player.queueRevisionID
    let oldSession = player.snapshot
    await m.openPersonalPlaylists(in: w.context, refresh: true)
    check(tag + "review", lists.queueConflict == .reviewed && lists.resumeRevision == revision)
    check(tag + "message", lists.queueSaveFailed && !lists.savedQueueUnavailable)
    check(tag + "prior-visit", m.admitPersonalPlayback(initial, revision: oldRevision, resolvingConflict: true) == nil)
    await m.persistQueue()
    let disk = try await w.store.listeningSession(owner: w.context.owner, in: w.access)
    check(tag + "stored-order", disk?.revision == revision && disk?.rows.map(\.id) == saved.entries.map(\.id))
    check(tag + "stored-position", disk?.position == saved.position && disk?.repeatMode == saved.repeatMode)
    check(tag + "live", player.snapshot == oldSession && player.queueRevisionID == oldRevision)
    let active = try unwrap(lists.resumeCommand())
    check(tag + "explicit-only", m.admitPersonalPlayback(active, revision: oldRevision) == nil)
    if replace { await lists.show(try unwrap(lists.summaries.first), in: w.context) }
    let choice = try unwrap(replace ? lists.command(for: w.personalIDs[2]) : lists.resumeCommand())
    let verified = try unwrap(m.admitPersonalPlayback(choice, revision: oldRevision, resolvingConflict: true))
    let staged = Task.immediate { @MainActor in await m.playPersonal(verified) }
    let checkID = try unwrap(lists.verification?.id)
    lists.cancelVerification(checkID)
    check(tag + "cancel", !(await staged.value))
    await m.persistQueue()
    let untouched = try await w.store.listeningSession(owner: w.context.owner, in: w.access)
    check(tag + "preserved", untouched?.revision == revision && lists.queueConflict == .reviewed)
    let admitted = try unwrap(m.admitPersonalPlayback(choice, revision: oldRevision, resolvingConflict: true))
    check(tag + "finish", await m.playPersonal(admitted))
    await m.persistQueue()
    check(tag + "resolved", lists.queueConflict == nil && !lists.queueSaveFailed)
    if replace {
      check(tag + "new-rows", Set(m.queue.map(\.id)).isDisjoint(with: oldIDs) && player.currentEntryID == m.queue[2].id)
    } else {
      check(tag + "new-rows", m.queue.map(\.id) == saved.entries.map(\.id) && player.currentEntryID == saved.currentID)
      check(tag + "new-state", player.repeatMode == .all && player.playhead.elapsed == saved.position)
    }
    player.seek(to: 0.071)
    await m.persistQueue()
    let cold = try LibraryStore(root: w.root)
    let final = try await cold.listeningSession(owner: w.context.owner, in: w.access)
    check(tag + "durable", final?.rows.map(\.id) == m.queue.map(\.id) && final?.position == 0.071)
    check(tag + "retired", m.admitPersonalPlayback(choice, revision: player.queueRevisionID, resolvingConflict: true) == nil)
  }

  static func changedDuringReview(_ w: World) async throws {
    try await play(w)
    let m = w.model, p = m.playback, lists = m.personalPlaylists
    let previous = try unwrap(lists.resumeRevision)
    try await w.store.clearListeningSession(owner: w.context.owner, revision: previous, in: w.access)
    await lists.open(w.context, store: w.store, refresh: true)
    check("review.clear-not-recreated", lists.resumeRevision == nil && lists.queueConflict == .reviewed)
    await m.persistQueue()
    let cleared = try await w.store.listeningSession(owner: w.context.owner, in: w.access)
    check("review.still-cleared", cleared == nil)
    await lists.show(try unwrap(lists.summaries.first), in: w.context)
    let cmd = try unwrap(lists.command(for: w.personalIDs[1]))
    let accepted = try unwrap(m.admitPersonalPlayback(cmd, revision: p.queueRevisionID, resolvingConflict: true))
    let prior = p.snapshot
    let later = try p.listeningSession(owner: w.context.owner)
    let newest = try await w.store.saveListeningSession(later, replacing: nil, in: w.access)
    check("review.changed-again", !(await m.playPersonal(accepted)))
    check("review.need-refresh", lists.queueConflict == .needsRefresh && p.snapshot == prior)
    let retained = try await w.store.listeningSession(owner: w.context.owner, in: w.access)
    check("review.newest-kept", retained?.revision == newest && lists.message != nil)
  }

  static func departingPersonalClear(_ w: World, inFlight: Bool) async throws {
    try await play(w)
    let writer = Writer()
    let live = try LibraryStore(
      root: w.root, manifestWriter: { data, url in try writer.write(data, to: url) })
    let m = AppModel()
    m.enter(store: live, principal: w.context.principal, key: w.saved.track.id)
    let context = try unwrap(m.personalPlaylistContext)
    await m.openPersonalPlaylists(in: context)
    let resume = try unwrap(m.personalPlaylists.resumeCommand())
    let request = try unwrap(m.admitPersonalPlayback(resume, revision: m.playback.queueRevisionID))
    guard await m.playPersonal(request) else { throw FixtureError.setup }
    m.playback.pause()
    await m.persistQueue()
    let prefix = inFlight ? "departing.pending-" : "departing.completed-"
    let attempts = writer.attempts
    writer.arm()
    let ids = Set(m.queue.map(\.id))
    if inFlight {
      await m.playback.remove(ids)
      _ = m.personalPlaylists.save(nil, in: context)
    } else {
      await m.removeQueueEntries(ids)
      check("departing.failed-clear-visible", m.personalPlaylists.queueSaveFailed)
      let saved = try await live.listeningSession(owner: context.owner, in: w.access)
      check("departing.retry-needed", saved?.rows.count == 3)
    }
    check(prefix + "clear-keeps-mode", m.queue.isEmpty && m.isPersonalQueue)
    let departure = m.leaveProfile()
    check(prefix + "presentation-retired", m.personalPlaylists.context == nil)
    await departure?.value
    check(prefix + "one-retry", writer.attempts == attempts + 2)
    let cold = try LibraryStore(root: w.root)
    let final = try await cold.listeningSession(owner: context.owner, in: w.access)
    check(prefix + "cold-clear-durable", final == nil)
    check(prefix + "legacy-preserved", await cold.queue(account: w.saved.track.id.account) == w.legacy)
    providerAttempts += m.plex.attempts
  }
  static func writeRetry(_ w: World) async throws {
    let writer = Writer()
    let live = try LibraryStore(
      root: w.root, manifestWriter: { data, url in try writer.write(data, to: url) })
    let model = AppModel()
    let account = w.saved.track.id.account
    model.enter(store: live, principal: w.context.principal, key: w.saved.track.id)
    let base = writer.attempts
    await model.persistQueue()
    check("write.blank-session-does-not-issue-save", writer.attempts == base)
    check("write.blank-session-keeps-legacy", await live.queue(account: account) == w.legacy)
    await model.restoreSavedLegacy()
    check("write.restore-before-clear", model.playback.snapshot == w.legacy)
    let previous = writer.attempts
    writer.arm()
    await model.removeQueueEntries(Set(w.legacy.entries.map(\.id)))
    check(
      "write.first-clear-suspended",
      writer.attempts == previous + 1 && model.queue.isEmpty && model.hasPendingEmptyWrite)
    check("write.failed-clear-surfaces-failure", model.error != nil)
    check("write.failed-clear-preserves-storage", await live.queue(account: account) == w.legacy)
    await model.persistQueue()
    check(
      "write.retried-clear-writes-once",
      writer.attempts == previous + 2 && !model.hasPendingEmptyWrite)
    check("write.retried-clear-durable", await live.queue(account: account).entries.isEmpty)
    check("write.success-clears-own-failure", model.error == nil)
    await model.persistQueue()
    check("write.idempotent-empty", writer.attempts == previous + 2)
    let reopened = try LibraryStore(root: w.root)
    check("write.cold-reopen-still-empty", await reopened.queue(account: account).entries.isEmpty)
    providerAttempts += model.plex.attempts
  }

  static func retryWithoutDismissingAnotherAlert(_ w: World) async throws {
    let writer = Writer()
    let live = try LibraryStore(
      root: w.root, manifestWriter: { data, url in try writer.write(data, to: url) })
    let model = AppModel()
    model.enter(store: live, principal: w.context.principal, key: w.saved.track.id)
    await model.restoreSavedLegacy()
    writer.arm()
    await model.removeQueueEntries(Set(w.legacy.entries.map(\.id)))
    check("write.second-clear-failure", model.hasPendingEmptyWrite && model.error != nil)
    model.error = "A different alert"
    await model.persistQueue()
    check("write.keep-new-alert", model.error == "A different alert")
    let saved = await live.queue(account: w.saved.track.id.account)
    check("write.second-retry-committed", !model.hasPendingEmptyWrite && saved.entries.isEmpty)
    providerAttempts += model.plex.attempts
  }

  static func changedServerRequiresAnExplicitChoice(_ w: World) async throws {
    let model = w.model
    try await play(w)
    let server = try unwrap(model.selectedServer)
    let source = try unwrap(model.selectedLibrary)
    let mirror = PlexServer(id: "second", name: "Second", connections: [])
    let similar = MusicLibrary(id: source.id, title: "Different music")
    let oldRevision = model.libraryPresentationID
    let oldCollection = model.collection.accountSessionID
    let oldRequest = try admit(w)
    model.tracks = [w.saved.track]
    model.libraries = [source]
    model.playlists = [MusicPlaylist(id: w.saved.track.id, title: "Old list")]
    model.plex.discovered = [server]
    model.plex.sections = [source]
    model.plex.songs = [w.saved.track]
    model.plex.lists = model.playlists
    model.plex.next = 1
    await model.refresh()
    let oldPage = try unwrap(model.musicPageAction)
    model.plex.queriedServers = []
    model.plex.pageStarts = []
    model.plex.next = nil
    model.plex.songs = []
    model.plex.lists = []
    model.plex.discovered = [mirror]
    model.plex.sections = [similar]
    await model.refresh()
    await model.persistenceTask?.value
    check(
      "catalogue.retires-server",
      model.selectedServer == nil && model.selectedLibrary == nil && model.servers == [mirror])
    check(
      "catalogue.retires-old-rows",
      model.tracks.isEmpty && model.playlists.isEmpty && model.libraries.isEmpty)
    check(
      "catalogue.retires-old-cursor",
      !model.hasMoreTracks && model.musicPageAction == nil)
    check(
      "catalogue.retires-old-actions",
      model.libraryPresentationID != oldRevision
        && model.collection.accountSessionID != oldCollection)
    check(
      "catalogue.clear-visible-queue",
      model.queue.isEmpty && model.personalPlaylists.summaries.isEmpty)
    let stored = try await w.store.listeningSession(owner: w.context.owner, in: w.access)
    check("catalogue.save-departure", stored?.rows.count == 3)
    check("catalogue.reject-old-command", !(await model.playPersonal(oldRequest)))
    check("catalogue.prompt-for-choice", model.connectionError != nil && !model.isLoading)
    await model.loadMore(oldPage)
    await model.loadMore()
    await model.refresh()
    check(
      "catalogue.no-silent-switch",
      model.selectedServer == nil && model.plex.queriedServers.isEmpty
        && model.plex.pageStarts.isEmpty)
    let restarted = AppModel()
    restarted.enter(store: w.store, principal: w.context.principal, key: w.saved.track.id)
    restarted.selectedServer = nil
    restarted.selectedLibrary = nil
    restarted.preferences = model.preferences
    restarted.plex.discovered = [mirror]
    restarted.plex.sections = [similar]
    await restarted.restoreSavedLegacy()
    await restarted.refresh()
    check(
      "catalogue.reopen-requires-choice", restarted.selectedServer == nil && restarted.queue.isEmpty
    )
    await model.chooseServer(server)
    check("catalogue.old-server-button-rejected", model.plex.queriedServers.isEmpty)
    let staleName = PlexServer(id: mirror.id, name: "Previous name", connections: [])
    await model.chooseServer(staleName)
    check(
      "catalogue.use-current-server-record",
      model.selectedServer == mirror && model.plex.queriedServers == [mirror])
    check(
      "catalogue.only-request-new-first-page",
      model.selectedLibrary == similar && model.plex.pageStarts == [0])
    check(
      "catalogue.can-remember-confirmed-selection",
      !model.preferences.bool(forKey: "reviewLibrary.\(w.saved.track.id.account)"))
  }

  static func changedSectionAndFailedRefresh(_ w: World) async throws {
    let model = w.model
    let server = try unwrap(model.selectedServer)
    let source = try unwrap(model.selectedLibrary)
    let replacement = MusicLibrary(id: "other", title: "Other")
    model.plex.discovered = [server]
    model.plex.sections = [source]
    model.plex.songs = [w.saved.track]
    model.plex.next = 1
    let before = model.libraryPresentationID
    await model.refresh()
    check(
      "catalogue.first-page-ready",
      model.tracks == [w.saved.track] && model.musicPageAction != nil && model.hasMoreTracks)
    model.plex.fault = .servers
    await model.refresh()
    check(
      "catalogue.keep-cache-on-error",
      model.tracks == [w.saved.track] && model.libraryPresentationID == before
        && model.queue == w.legacy.entries)
    check(
      "catalogue.visible-retry",
      model.musicRefreshMessage != nil && model.playlistRefreshMessage != nil)
    model.plex.fault = .playlists
    await model.refresh()
    check(
      "catalogue.playlists-only-error",
      model.musicRefreshMessage == nil && model.playlistRefreshMessage != nil)
    check("catalogue.partial-songs-active", model.tracks == [w.saved.track]
      && model.collection.activatedTracks == [w.saved.track] + model.offlineTracks)
    model.plex.fault = nil
    model.plex.sections = [replacement]
    await model.refresh()
    check(
      "catalogue.keep-server-on-section-loss",
      model.selectedServer == server && model.selectedLibrary == nil
        && model.libraries == [replacement])
    check(
      "catalogue.no-stale-pager",
      model.musicPageAction == nil && !model.hasMoreTracks)
    await model.refresh()
    check(
      "catalogue.changed-section-needs-choice",
      model.selectedLibrary == nil && model.libraryPresentationID != before)
    model.plex.fault = .songs
    model.plex.next = nil
    model.plex.songs = []
    await model.chooseLibrary(replacement)
    check(
      "catalogue.first-page-failure-not-empty",
      model.musicRefreshMessage != nil && model.playlistRefreshMessage != nil && !model.isLoading)
    check(
      "catalogue.first-page-failure-blocks-next", model.musicPageAction == nil && !model.hasMoreTracks)
    model.plex.fault = nil
    await model.refresh()
    check(
      "catalogue.empty-is-real",
      model.musicRefreshMessage == nil && model.playlistRefreshMessage == nil
        && model.tracks.isEmpty)
    model.plex.sections = [.init(id: replacement.id, title: "New title")]
    await model.refresh()
    check("catalogue.unchanged-scope-new-title", model.selectedLibrary?.title == "New title")
  }

  static func automaticSelectionKeepsOriginals(_ w: World) async throws {
    let model = w.model
    let server = try unwrap(model.selectedServer)
    let library = try unwrap(model.selectedLibrary)
    let track = w.saved.track
    model.selectedServer = nil
    model.selectedLibrary = nil
    await model.restoreDownloads()
    func available(_ stage: String) {
      let prefix = "catalogue.downloads." + stage
      check(prefix + ".visible", model.offlineTracks == [track] && model.downloadedBytes > 0)
      check(prefix + ".original", model.hasSavedOriginal(track) && model.canStart(track, policy: .downloadedOnly))
      check(prefix + ".lists", model.downloadedPlaylists?.isRefreshing == false
        && model.downloadedPlaylists?.context == model.downloadsContext)
    }
    available("restored")
    model.plex.discovered = [server]
    model.plex.fault = .libraries
    await model.refresh()
    check("catalogue.downloads.server-only", model.selectedServer == server && model.selectedLibrary == nil)
    available("server")
    model.plex.fault = nil
    model.plex.sections = [library, MusicLibrary(id: "other", title: "Also available")]
    await model.refresh()
    check("catalogue.downloads.no-default", model.selectedLibrary == nil && model.plex.pageStarts.isEmpty)
    available("choice")
    model.plex.sections = [library]
    model.plex.songs = [track]
    let gate = AppModel.LeaseGate()
    model.plex.suspend = { await gate.wait() }
    let pending = Task { @MainActor in await model.refresh() }
    while gate.pending == nil { await Task.yield() }
    check("catalogue.downloads.page-pending", model.selectedLibrary == library && model.tracks.isEmpty)
    available("pending")
    pending.cancel()
    gate.release()
    await pending.value
    check("catalogue.downloads.cancelled-page", model.tracks.isEmpty && !model.isLoading)
    available("cancelled")
    // A cancelled read can leave a valid scope without a corresponding snapshot.
    model.storedDownloadsSnapshot = nil
    model.storedDownloadedPlaylists = nil
    model.plex.suspend = nil
    model.plex.fault = .servers
    await model.refresh()
    available("retry")
    model.plex.fault = nil
    await model.refresh()
    check("catalogue.downloads.refreshed", model.selectedLibrary == library && model.tracks == [track])
    available("ready")
    let readID = model.downloadsSnapshot?.readID
    await model.refresh()
    check("catalogue.downloads.avoid-repeat", readID != nil && model.downloadsSnapshot?.readID == readID)
    model.profileGeneration = UUID()
    check("catalogue.downloads.changed-person", model.downloadsSnapshot == nil && model.downloadedPlaylists == nil
      && !model.canStart(track, policy: .downloadedOnly))
  }

  static func anotherSong(_ first: Track, key: String, server: String? = nil) -> Track {
    let id = MediaID(account: first.id.account, server: server ?? first.id.server, library: first.id.library, key: key)
    return Track(id: id, title: key, artist: "Fixture artist", album: "Page")
  }

  static func firstPage(_ w: World, total: Int, playlistError: Bool = false) async throws {
    let model = w.model
    model.plex.discovered = [try unwrap(model.selectedServer)]
    model.plex.sections = [try unwrap(model.selectedLibrary)]
    model.plex.songs = [w.saved.track]
    model.plex.lists = [MusicPlaylist(id: w.saved.track.id, title: "Saved playlist")]
    model.plex.next = 1
    model.plex.total = total
    model.plex.fault = playlistError ? .playlists : nil
    await model.refresh()
    guard model.hasMoreTracks, model.tracks.first == w.saved.track else { throw FixtureError.setup }
  }

  /// Inject the failure at the manifest boundary, after the page was admitted.
  final class PageWriter: Sendable {
    enum Action: String, Sendable {
      case none, cancel, failBefore = "before", failAfter = "after"
    }
    private let state = Mutex((Action.none, Action.none))
    func arm(_ action: Action, then following: Action = .none) { state.withLock { $0 = (action, following) } }
    func write(_ data: Data, to url: URL) throws {
      let action = state.withLock { current in
        let armed = current.0
        current = (current.1, .none)
        return armed
      }
      if action == .failBefore { throw FixtureError.unavailable }
      try data.write(to: url, options: .atomic)
      if action == .failAfter { throw FixtureError.unavailable }
      if action == .cancel { withUnsafeCurrentTask { $0?.cancel() } }
    }
  }

  static func catalogCommit(_ w: World, first: Bool, fault: PageWriter.Action) async throws {
    let writer = PageWriter()
    let live = try LibraryStore(root: w.root, manifestWriter: { data, url in try writer.write(data, to: url) })
    let model = AppModel()
    let a = w.saved.track, b = anotherSong(a, key: "second")
    let prefix = "catalogue.page." + (first ? "first-" : "next-") + fault.rawValue
    model.enter(store: live, principal: w.context.principal, key: a.id)
    model.registerLegacy(w.legacy)
    model.plex.discovered = [try unwrap(model.selectedServer)]
    model.plex.sections = [try unwrap(model.selectedLibrary)]
    model.plex.songs = [a]
    model.plex.lists = [MusicPlaylist(id: a.id, title: "Separate request")]
    model.plex.next = 1
    model.plex.total = 2
    if !first {
      await model.refresh()
      guard model.hasMoreTracks, model.tracks == [a] else { throw FixtureError.setup }
      model.plex.songs = [b]
      model.plex.next = nil
    }
    let prior = model.musicPageAction
    let expected = first ? [a] : [a, b]
    let requests = first ? [0] : [0, 1]
    var retired: [Bool] = []
    LibraryPublications.shared.onChange = {
      if model.musicNeedsReopen {
        retired.append(model.tracks == (first ? [] : [a]) && model.downloadsSnapshot == nil
          && model.offlineTracks.isEmpty && model.downloadedPlaylists?.canShowEmptyState == false)
      }
    }
    defer { LibraryPublications.shared.onChange = nil }
    writer.arm(fault)
    let task = Task { @MainActor in
      if first { await model.refresh() } else { await model.loadMore() }
    }
    await task.value
    let notices = model.plex.noticesAtPage
    check(prefix + ".requests", model.plex.pageStarts == requests && model.plex.playlistRequests == (first ? 0 : 1))
    check(prefix + ".queue", !model.isLoading && model.queue == w.legacy.entries)
    switch fault {
    case .cancel:
      check(prefix + ".cancelled", task.isCancelled)
      check(prefix + ".display", model.tracks == expected && model.hasMoreTracks == first)
      check(prefix + ".activated", model.collection.activatedTracks == expected + model.offlineTracks)
      check(prefix + ".notified", LibraryPublications.shared.notices == notices + 1)
      check(prefix + ".saved", await live.catalog(account: a.id.account, server: a.id.server, library: a.id.library) == expected)
      if first {
        model.plex.songs = [b]
        model.plex.next = nil
        await model.loadMore()
        check(prefix + ".next", model.tracks == [a, b] && model.plex.pageStarts == [0, 1] && !model.hasMoreTracks)
      }
    case .failBefore:
      check(prefix + ".old", await live.catalog(account: a.id.account, server: a.id.server, library: a.id.library) == [a])
      check(prefix + ".retry", model.tracks == [a] && model.musicPageAction?.problem == .save)
      await model.loadMore()
      check(prefix + ".success", model.plex.pageStarts == [0, 1, 1] && model.tracks == [a, b] && !model.hasMoreTracks)
    case .failAfter:
      check(prefix + ".ambiguous", await live.manifestRequiresReopen)
      check(prefix + ".reopen", model.musicNeedsReopen && model.musicRefreshMessage != nil && !model.hasMoreTracks)
      // Only the previously advertised downloads were withdrawn. No
      // observer may see the proposed catalogue before it is confirmed.
      check(prefix + ".unchanged", model.tracks == (first ? [] : [a]) && !model.hasSavedOriginal(a))
      check(prefix + ".withdrew", retired == [true] && LibraryPublications.shared.notices == notices + 1)
      await model.loadMore()
      await model.refresh()
      check(prefix + ".blocked", model.plex.pageStarts == requests)
    case .none:
      throw FixtureError.setup
    }
    if let prior {
      let starts = model.plex.pageStarts
      await model.loadMore(prior)
      check(prefix + ".retired", model.plex.pageStarts == starts)
    }
    let reopened = try LibraryStore(root: w.root)
    let final = fault == .failAfter ? expected : [a, b]
    check(prefix + ".disk", await reopened.catalog(account: a.id.account, server: a.id.server, library: a.id.library) == final)
  }

  static func playlistCommit(_ w: World, fault: PageWriter.Action) async throws {
    let writer = PageWriter()
    let live = try LibraryStore(root: w.root, manifestWriter: { data, url in try writer.write(data, to: url) })
    let model = AppModel(), a = w.saved.track
    let prefix = "catalogue.page.lists-" + fault.rawValue
    model.enter(store: live, principal: w.context.principal, key: a.id)
    model.registerLegacy(w.legacy)
    let old = [MusicPlaylist(id: a.id, title: "Old")]
    let fresh = [MusicPlaylist(id: a.id, title: "Refreshed")]
    try await live.saveRemotePlaylists(old, account: a.id.account, server: a.id.server, library: a.id.library)
    model.playlists = old
    model.plex.discovered = [try unwrap(model.selectedServer)]
    model.plex.sections = [try unwrap(model.selectedLibrary)]
    model.plex.songs = [a]
    model.plex.next = 1
    model.plex.total = 2
    model.plex.lists = fresh
    var retired: [Bool] = []
    LibraryPublications.shared.onChange = {
      if model.musicNeedsReopen {
        retired.append(model.playlists == old && model.tracks == [a]
          && model.downloadsSnapshot == nil && !model.hasSavedOriginal(a))
      }
    }
    defer { LibraryPublications.shared.onChange = nil }
    model.plex.beforePlaylists = { writer.arm(fault) }
    let task = Task { @MainActor in await model.refresh() }
    await task.value
    model.plex.beforePlaylists = nil
    check(prefix + ".songs", model.tracks == [a] && !model.isLoading && model.queue == w.legacy.entries)
    check(prefix + ".confirmed", model.playlists == (fault == .cancel ? fresh : old))
    // A confirmed song page is followed by either the confirmed
    // playlists, a withdrawal of stale saved songs, or no further notice.
    check(prefix + ".notified", LibraryPublications.shared.notices == model.plex.noticesAtPage + (fault == .failBefore ? 1 : 2))
    check(prefix + ".withdrawal", retired == (fault == .failAfter ? [true] : []))
    switch fault {
    case .cancel:
      check(prefix + ".cancelled", task.isCancelled && model.hasMoreTracks && model.playlistRefreshMessage == nil)
    case .failBefore:
      check(prefix + ".retry", model.hasMoreTracks && model.playlistRefreshMessage != nil
        && model.musicRefreshMessage == nil && !model.musicNeedsReopen)
      await model.refresh()
      check(prefix + ".recovered", model.playlists == fresh && model.playlistRefreshMessage == nil)
    case .failAfter:
      check(prefix + ".reopen", model.musicNeedsReopen && model.musicRefreshMessage != nil
        && model.playlistRefreshMessage == model.musicRefreshMessage && !model.hasMoreTracks)
      await model.loadMore()
      await model.refresh()
      check(prefix + ".blocked", model.plex.pageStarts == [0] && model.plex.playlistRequests == 1)
      let id = model.libraryPresentationID
      await model.chooseLibrary(try unwrap(model.selectedLibrary))
      await model.chooseServer(try unwrap(model.selectedServer))
      check(prefix + ".selection", model.libraryPresentationID == id && model.plex.pageStarts == [0])
    case .none:
      throw FixtureError.setup
    }
    let reopened = try LibraryStore(root: w.root)
    check(prefix + ".disk", await reopened.remotePlaylists(
      account: a.id.account, server: a.id.server, library: a.id.library) == fresh)
  }

  static func retryNextPage(_ w: World) async throws {
    let model = w.model
    let a = w.saved.track
    let b = anotherSong(a, key: "second"), c = anotherSong(a, key: "third")
    var previous = b
    previous.title = "Previous title"
    let missing = anotherSong(a, key: "not-on-server")
    model.tracks = [c, previous, missing]
    try await firstPage(w, total: 3)
    let lists = model.playlists
    check("catalogue.page.prefix", model.tracks == [a, c, previous, missing])
    model.plex.songs = [b]
    model.plex.next = 2
    model.plex.fault = .offline
    await model.loadMore()
    check("catalogue.page.kept", model.tracks == [a, c, previous, missing] && model.playlists == lists)
    check("catalogue.page.isolated", model.musicRefreshMessage == nil && model.playlistRefreshMessage == nil
      && model.connectionError == nil && !model.isLoading)
    check("catalogue.page.cursor", model.hasMoreTracks && model.plex.pageStarts == [0, 1])
    let retry = try unwrap(model.musicPageAction)
    check("catalogue.page.request", retry.problem == .request && !retry.needsRefresh)
    model.plex.fault = nil
    await model.loadMore(retry)
    await model.loadMore(retry)
    check("catalogue.page.retry", model.hasMoreTracks && model.plex.pageStarts == [0, 1, 1])
    check("catalogue.page.moved", model.tracks == [a, b, c, missing])
    check("catalogue.page.cleared", model.musicRefreshMessage == nil && model.playlistRefreshMessage == nil
      && model.connectionError == nil)
    model.plex.songs = [c]
    model.plex.next = nil
    await model.loadMore()
    check("catalogue.page.order", model.tracks == [a, b, c] && !model.hasMoreTracks)
    check("catalogue.page.stored", await w.store.catalog(account: a.id.account, server: a.id.server,
      library: a.id.library) == [a, b, c])
    check("catalogue.page.collection", model.collection.activatedTracks == [a, b, c] + model.offlineTracks)
    check("catalogue.page.queue", model.queue == w.legacy.entries && model.canStart(a, policy: .downloadedOnly))
    await model.loadMore()
    check("catalogue.page.terminal", model.plex.pageStarts == [0, 1, 1, 2])
  }

  static func separatePlaylistError(_ w: World) async throws {
    let model = w.model
    try await firstPage(w, total: 2, playlistError: true)
    let message = model.connectionError
    let warning = model.playlistRefreshMessage
    check("catalogue.page.playlist-failed", message != nil && warning != nil && model.musicRefreshMessage == nil)
    model.plex.songs = [anotherSong(w.saved.track, key: "second")]
    model.plex.next = nil
    model.plex.fault = .offline
    await model.loadMore()
    check("catalogue.page.playlist-kept", model.connectionError == message && model.playlistRefreshMessage == warning)
    model.plex.fault = nil
    await model.loadMore()
    check("catalogue.page.playlist-pending", model.tracks.count == 2 && model.connectionError == message
      && model.playlistRefreshMessage == warning && model.musicRefreshMessage == nil)
    model.plex.songs.insert(w.saved.track, at: 0)
    await model.refresh()
    check("catalogue.page.playlist-recovered", model.connectionError == nil && model.playlistRefreshMessage == nil)
  }

  enum BadPage: String, CaseIterable {
    case overlap, total, missing, server, gap, storage
  }

  static func rejectChangedPage(_ w: World, _ change: BadPage) async throws {
    let model = w.model
    let a = w.saved.track
    let prefix = "catalogue.page." + change.rawValue
    try await firstPage(w, total: 2)
    let lists = model.playlists
    var song = anotherSong(a, key: "second")
    model.plex.next = nil
    switch change {
    case .overlap: song = a
    case .total: model.plex.total = 3; model.plex.next = 2
    case .missing: model.plex.total = nil
    case .server: song = anotherSong(a, key: "second", server: "elsewhere")
    case .gap: model.plex.next = 3
    case .storage: song.artworkPath = "relative"
    }
    model.plex.songs = [song]
    await model.loadMore()
    check(prefix + ".kept", model.tracks == [a] && model.hasMoreTracks)
    check(prefix + ".stored", await w.store.catalog(account: a.id.account, server: a.id.server,
      library: a.id.library) == [a])
    check(prefix + ".independent", model.playlists == lists && model.playlistRefreshMessage == nil
      && model.connectionError == nil && !model.isLoading)
    check(prefix + ".queue", model.queue == w.legacy.entries && model.canStart(a, policy: .downloadedOnly))
    let restart = try unwrap(model.musicPageAction)
    check(prefix + ".restart", restart.problem == .changed && restart.needsRefresh)
    model.plex.fault = .servers
    await model.loadMore(restart)
    let retry = try unwrap(model.musicPageAction)
    check(prefix + ".failed-refresh", retry.problem == .refresh && retry.needsRefresh
      && retry != restart && model.plex.pageStarts == [0, 1] && model.musicRefreshMessage != nil)
    model.plex.fault = nil
    model.plex.songs = [a, anotherSong(a, key: "current-second")]
    model.plex.total = 2
    model.plex.next = nil
    await model.loadMore(restart)
    check(prefix + ".stale", model.plex.pageStarts == [0, 1] && model.musicPageAction == retry)
    await model.loadMore(retry)
    check(prefix + ".recovered", model.plex.pageStarts == [0, 1, 0] && model.tracks == model.plex.songs
      && model.musicPageAction == nil && model.musicRefreshMessage == nil)
  }

  enum PlaybackReply: String, CaseIterable {
    case current, cancelled, source, visit, profile, authorization, person, device, ordinary, denied, unsupported
  }

  static func heldPlaybackReply(_ w: World, _ reply: PlaybackReply) async throws {
    let model = w.model, tag = "playback.lock." + reply.rawValue + "."
    await model.refreshDownloads(context: try unwrap(model.downloadsContext))
    let track = Track(id: .init(account: "person", server: "fixture", library: "music", key: "stream"),
                      title: "Synthetic stream", artist: "Synthetic", album: "Fixture",
                      parts: [.init(id: "p", path: "/library/parts/p/fixture.wav")])
    let row = QueueEntry(track: track, playbackPolicy: .automatic)
    guard case .acquisition(let acquire) = model.playback.resolver else { throw FixtureError.setup }
    let entered = AsyncStream<Void>.makeStream()
    let release = AsyncStream<Void>.makeStream()
    model.plex.simulatePlayback = {
      entered.continuation.finish()
      for await _ in release.stream {}
      switch reply {
      case .ordinary, .denied: throw PlexError.serverAccessRejected
      case .unsupported: throw MusicError.unsupportedMedia
      default: throw PlexError.homeProfileSelectionRequired
      }
    }
    let attempt = Task { @MainActor in
      defer { entered.continuation.finish() }
      do {
        let unexpected = try await acquire(row)
        try await unexpected.close()
        return false
      } catch is CancellationError { return reply != .denied && reply != .unsupported }
      catch PlexError.serverAccessRejected { return reply == .denied }
      catch PlaybackSourceResolutionError.directPlayUnavailable { return reply == .unsupported }
      catch { return false }
    }
    for await _ in entered.stream {}
    check(tag + "saved", model.canStart(w.saved.track, policy: .downloadedOnly))
    check(tag + "started", model.plex.simulatedPlaybackRequests == 1)
    switch reply {
    case .cancelled, .ordinary: attempt.cancel()
    case .source: model.suspendedLeaseGeneration()
    case .visit: model.libraryPresentationID = UUID()
    case .profile: model.profileGeneration = UUID()
    case .authorization: model.authorizationAccountID = "other-owner"
    case .person: model.accountID = "other-listener"
    case .device: model.deviceLibraryID = w.device
    default: break
    }
    release.continuation.finish()
    check(tag + "reply", await attempt.value)
    await model.profileTask?.value
    let revoked = [.current, .cancelled, .source, .visit].contains(reply)
    check(tag + "selection", model.requiresProfileSelection == revoked)
    check(tag + "chooser", model.chooserContinuations == (revoked ? 1 : 0))
    if revoked {
      check(tag + "hidden", model.downloadsSnapshot == nil && model.downloadedPlaylists == nil
        && !model.canStart(w.saved.track, policy: .downloadedOnly))
    } else if reply == .ordinary || reply == .denied || reply == .unsupported {
      check(tag + "retained", model.canStart(w.saved.track, policy: .downloadedOnly))
    }
    let leases = await w.store.leases
    check(tag + "quiet", model.playbackLeaseIDs.isEmpty && leases.isEmpty && model.connectionError == nil
      && model.musicRefreshMessage == nil && model.plex.attempts == 0)
  }

  enum PageInterruption: String, CaseIterable {
    case cancelled, visit, profile, bootstrap, device, ordinary, clientCancelled = "client-cancelled"
  }

  static func heldLibraryReply(_ w: World, _ mode: PageInterruption) async throws {
    let model = w.model
    let prefix = "catalogue.lock." + mode.rawValue
    model.plex.discovered = [try unwrap(model.selectedServer)]
    model.plex.sections = [try unwrap(model.selectedLibrary)]
    let gate = AppModel.LeaseGate()
    model.plex.suspend = { await gate.wait() }
    model.plex.fault = mode == .ordinary ? .songs : (mode == .clientCancelled ? .cancelled : .locked)
    let request = Task { @MainActor in await model.refresh() }
    while gate.pending == nil { await Task.yield() }
    check(prefix + ".saved", model.canStart(w.saved.track, policy: .downloadedOnly))
    switch mode {
    case .cancelled, .ordinary: request.cancel()
    case .visit: model.libraryPresentationID = UUID()
    case .profile: model.profileGeneration = UUID()
    case .bootstrap: model.authorizationAccountID = "new-owner"
    case .device: model.deviceLibraryID = w.device
    case .clientCancelled: break
    }
    gate.release()
    await request.value
    await model.profileTask?.value
    let revoked = mode == .cancelled || mode == .visit
    check(prefix + ".selection", model.requiresProfileSelection == revoked)
    check(prefix + ".continuation", model.chooserContinuations == (revoked ? 1 : 0))
    check(prefix + ".quiet", model.connectionError == nil && model.musicRefreshMessage == nil
      && model.playlistRefreshMessage == nil)
    if revoked {
      check(prefix + ".hidden", model.downloadsSnapshot == nil && model.downloadedPlaylists == nil
        && !model.canStart(w.saved.track, policy: .downloadedOnly))
    }
  }

  enum HeldAfterSave: String, CaseIterable {
    case server, library, songs, offline, playlists, locked
  }

  // Pause a real refresh at each catalogue request. A concurrent removal
  // commits on disk, then loses its reply. Only a profile lock outranks
  // recovery of this unusable Store.
  static func heldReplyAfterSave(_ w: World, _ mode: HeldAfterSave) async throws {
    let ui = try await savedControls(w)
    let writer = PageWriter()
    let live = try LibraryStore(root: w.root, manifestWriter: { data, url in try writer.write(data, to: url) })
    let model = AppModel(), song = w.saved.track
    let tag = "saved.read.held-" + mode.rawValue + "."
    model.enter(store: live, principal: w.context.principal, key: song.id)
    model.registerLegacy(w.legacy)
    let context = try unwrap(model.downloadsContext)
    model.plex.discovered = mode == .server ? [] : [try unwrap(model.selectedServer)]
    model.plex.sections = mode == .library ? [] : [try unwrap(model.selectedLibrary)]
    model.plex.songs = [song]
    model.plex.total = 1
    let gate = AppModel.LeaseGate()
    switch mode {
    case .server: model.plex.hold = .servers
    case .library: model.plex.hold = .libraries
    case .songs: break
    case .offline: model.plex.fault = .offline
    case .playlists: model.plex.hold = .playlists; model.plex.fault = .playlists
    case .locked: model.plex.fault = .locked
    }
    model.plex.suspend = { await gate.wait() }
    let task = Task { @MainActor in await model.refresh() }
    while gate.pending == nil { await Task.yield() }
    writer.arm(.failAfter)
    do {
      try await live.removeRetention(ui.snapshot.id, account: context.accountID)
      throw FixtureError.setup
    } catch is MusicError {}
    await model.refreshDownloads(context: context)
    let action = model.musicPageAction
    let state = model.tracks
    check(tag + "pending", model.musicNeedsReopen && model.downloadsSnapshot == nil && model.isLoading)
    gate.release()
    await task.value
    await model.profileTask?.value
    if mode == .locked {
      check(tag + "hidden", model.requiresProfileSelection && model.chooserContinuations == 1
        && model.downloadsSnapshot == nil && model.downloadedPlaylists == nil)
    } else {
      check(tag + "held", !model.isLoading && model.musicNeedsReopen && model.musicPageAction == action
        && model.downloadsContext == context && model.connectionError == nil)
      check(tag + "unchanged", model.queue == w.legacy.entries && model.tracks == state
        && model.downloadsSnapshot == nil && model.downloadedPlaylists?.canShowEmptyState == false)
      model.plex.suspend = nil
      await model.refresh()
      await model.loadMore()
      check(tag + "blocked", model.plex.discoveryRequests == 1 && model.plex.attempts == 0
        && model.plex.playlistRequests == (mode == .playlists ? 1 : 0))
    }
  }

  static func suspendedRefreshDoesNotPublish(_ w: World) async throws {
    let model = w.model
    model.plex.discovered = [try unwrap(model.selectedServer)]
    model.plex.sections = [try unwrap(model.selectedLibrary)]
    model.plex.songs = [w.saved.track]
    model.plex.next = 1
    let gate = AppModel.LeaseGate()
    model.plex.suspend = { await gate.wait() }
    let operation = Task { @MainActor in await model.refresh() }
    while gate.pending == nil { await Task.yield() }
    let old = model.libraryPresentationID
    model.enter(store: w.store, principal: w.context.principal, key: w.saved.track.id)
    model.isLoading = false
    gate.release()
    await operation.value
    check("catalogue.replaced-visit", model.libraryPresentationID != old)
    check(
      "catalogue.no-late-tracks",
      model.tracks.isEmpty && model.musicPageAction == nil && !model.hasMoreTracks)
    check("catalogue.no-late-preferences", model.preferences.values.isEmpty)
    check(
      "catalogue.no-late-error", model.connectionError == nil && model.musicRefreshMessage == nil)
  }
  static func coldRestore(_ w: World, leave: Bool) async throws {
    let tag = leave ? "restore.replaced." : "restore.overlap."
    let model = w.model
    let first = AppModel.LeaseGate()
    let old = Task { @MainActor in await model.restoreSavedLegacy(heldBy: first) }
    while first.pending == nil { await Task.yield() }
    check(tag + "pending", model.isRestoringLibrary && model.restoringQueue)
    if leave {
      model.enter(store: w.store, principal: w.context.principal, key: w.saved.track.id)
      check(tag + "retired", !model.isRestoringLibrary)
    } else { old.cancel() }
    let second = AppModel.LeaseGate()
    let current = Task { @MainActor in await model.restoreSavedLegacy(heldBy: second) }
    while second.pending == nil { await Task.yield() }
    first.release()
    await old.value
    check(tag + "late", model.isRestoringLibrary && model.restoringQueue)
    second.release()
    await current.value
    check(tag + "complete", !model.isRestoringLibrary && !model.restoringQueue)
    check(tag + "quiet", model.playback.snapshot == w.legacy && model.playback.starts == 0)
  }

  enum SavedControl: String, CaseIterable {
    case play, occurrence, next, append
    @MainActor func tap(_ controls: SavedPlaylistFixture) -> Task<Bool, Never>? {
      switch self {
      case .play: controls.play()
      case .occurrence: controls.select(controls.snapshot.occurrences[2])
      case .next: controls.next()
      case .append: controls.append()
      }
    }
  }

  enum SavedChange: String, CaseIterable {
    case reread, replaced, gained, removed, removing, unrelated, failed, late, cancelled, newer, person
  }

  static func savedControls(_ w: World) async throws -> SavedPlaylistFixture {
    let a = w.saved.track
    let b = Track(
      id: .init(account: a.id.account, server: a.id.server, library: a.id.library, key: "later"),
      title: "Other", artist: "Fixture", album: "Generated",
      parts: [.init(id: "later", path: "/library/parts/later/fixture.wav", size: Int64(w.bytes.count))])
    _ = try await w.store.saveDownloadedPlaylistSnapshot(
      collectionID: "downloaded-playlist:fixture", account: a.id.account, title: "As saved",
      occurrences: [a, b, a].map { DownloadedPlaylistOccurrence(track: $0) })
    await w.model.restoreDownloads()
    return SavedPlaylistFixture(model: w.model,
      snapshot: try unwrap(w.model.downloadedPlaylists?.snapshots.first),
      context: try unwrap(w.model.downloadsContext))
  }

  static func changeOriginal(_ w: World, _ track: Track) async throws {
    let url = w.root.appendingPathComponent("reimport.wav")
    var pcm = w.bytes
    pcm[1112] ^= 1
    try pcm.write(to: url)
    _ = try await w.store.importOriginalFile(
      url, track: track, part: try unwrap(track.parts.first), retentionID: "fixture")
  }

  static func savedAction(_ w: World, _ control: SavedControl, _ change: SavedChange) async throws {
    let model = w.model, ui = try await savedControls(w)
    let id = ui.snapshot.id
    let tag = "saved." + control.rawValue + "." + change.rawValue + "."
    let track = w.saved.track
    let original = try unwrap(model.downloadsSnapshot?.byRecording[track.id])
    guard ui.snapshot.availableOccurrenceCount == 2, model.appendToQueue([track]) else { throw FixtureError.setup }
    let old = model.queue
    let before = model.playback.queueRevisionID
    switch change {
    case .replaced: try await changeOriginal(w, track)
    case .gained: try await changeOriginal(w, ui.snapshot.occurrences[1].track)
    case .removed: try await w.store.removeRetention(id, account: track.id.account)
    case .removing, .unrelated, .failed:
      model.storedDownloadedPlaylistOperation = .init(
        id: UUID(), context: ui.context, sourceID: nil, collectionID: change == .unrelated ? "another" : id,
        title: "Saved", phase: change == .failed ? .failed : .removing,
        totalDistinctItems: 0, outcomes: [], message: nil)
    case .reread: await model.restoreDownloads()
    default: break
    }
    let request = control.tap(ui)
    var expected = old
    if change == .cancelled { request?.cancel() }
    if change == .newer {
      guard model.appendToQueue([track]) else { throw FixtureError.setup }
      expected = model.queue
    }
    if change == .person { model.profileGeneration = UUID() }
    let committed = await request?.value == true
    let permit = [.reread, .unrelated, .failed, .late].contains(change)
    check(tag + "receipt", committed == permit && (change != .removing || request == nil))
    if permit {
      let rows = model.queue.filter { !old.contains($0) }
      let chosen = try unwrap(rows.last)
      let expectedOrder: [QueueEntry]
      let current: UUID?
      switch control {
      case .play, .occurrence:
        expectedOrder = rows
        current = control == .occurrence ? chosen.id : rows.first?.id
      case .next:
        expectedOrder = [old[0]] + rows + [old[1]]
        current = old[0].id
      case .append:
        expectedOrder = old + rows
        current = old[0].id
      }
      check(tag + "order", rows.count == 2 && rows.map(\.track) == [track, track]
        && Set(rows.map(\.id)).count == 2 && model.queue == expectedOrder && model.playback.currentEntryID == current)
      check(tag + "choice", rows.allSatisfy {
        $0.playbackPolicy == .downloadedOnly && model.playback.selectedOriginalID(for: $0) == original.artifactID
      })
      if change == .late {
        try await changeOriginal(w, track)
        await model.restoreDownloads()
        let fresh = try unwrap(model.downloadsSnapshot?.byRecording[track.id])
        guard case .acquisition(let open) = model.playback.resolver else { throw FixtureError.setup }
        var refused = false
        do {
          let source = try await open(chosen)
          try await source.close()
        } catch PlaybackSourceResolutionError.downloadedOnlyRequiresLocalFile { refused = true }
        check(tag + "open", refused && fresh.artifactID != original.artifactID
          && fresh.track == original.track && fresh.bytes == original.bytes)
      }
    } else {
      check(tag + "preserved", expected == model.queue
        && (change == .newer || model.playback.queueRevisionID == before))
      if change == .replaced || change == .gained {
        let refreshed = try unwrap(model.downloadedPlaylists?.snapshots.first)
        check(tag + "review", model.downloadedPlaylists?.playbackNotice?.collectionID == id
          && !refreshed.hasSamePlaybackSelection(as: ui.snapshot))
        let retry = SavedPlaylistFixture(model: model, snapshot: refreshed, context: ui.context)
        let result = await control.tap(retry)?.value
        check(tag + "retry", result == true && model.downloadedPlaylists?.playbackNotice == nil)
      }
      if change == .removed { check(tag + "gone", model.downloadedPlaylists?.snapshots.isEmpty == true) }
    }
    let leases = await w.store.leases
    check(tag + "balanced", model.playbackLeaseIDs.isEmpty && leases.isEmpty && model.plex.attempts == 0)
  }

  enum DirectSelection: String, CaseIterable {
    case stored, refreshed, deferred, policy, mixed
  }

  static func savedSong(_ w: World, _ change: DirectSelection) async throws {
    let ui = try await savedControls(w)
    let m = w.model, track = w.saved.track
    let tag = "saved.song." + change.rawValue + "."
    let old = try unwrap(m.downloadsSnapshot)
    let claim = try unwrap(m.admitPlay([track], playbackPolicy: .downloadedOnly))
    let before = m.playback.queueRevisionID
    try await changeOriginal(w, track)
    if change != .stored { await m.refreshDownloads(context: ui.context) }
    switch change {
    case .stored:
      let request = try unwrap(m.requestPlayback([track], expectedContextID: ui.context.presentationID,
        playbackPolicy: .downloadedOnly))
      check(tag + "refused", await request.value == false)
    case .refreshed, .policy:
      await m.play([track], startingAtIndex: 0, admitted: claim,
        playbackPolicy: change == .policy ? .automatic : .downloadedOnly)
      check(tag + "refused", !m.musicIntentCommands.didDispatch(claim))
    case .deferred:
      let fresh = m.downloadsSnapshot
      m.storedDownloadsSnapshot = old
      let request = try unwrap(m.requestPlayback([track], expectedContextID: ui.context.presentationID,
        playbackPolicy: .downloadedOnly))
      m.storedDownloadsSnapshot = fresh
      check(tag + "refused", await request.value == false)
    case .mixed:
      let pending = try unwrap(m.admitPlay([track]))
      let refused = ui.play() == nil && ui.next() == nil && ui.append() == nil
      check(tag + "refused", refused && m.musicIntentCommands.isCurrent(pending))
    }
    check(tag + "preserved", m.playback.queueRevisionID == before && m.queue == w.legacy.entries)
    await m.restoreDownloads()
    let fresh = try unwrap(m.downloadsSnapshot?.byRecording[track.id])
    let retry = try unwrap(m.requestPlayback([track], expectedContextID: ui.context.presentationID,
      playbackPolicy: .downloadedOnly))
    let applied = await retry.value
    let selected = try unwrap(m.queue.first)
    check(tag + "retry", applied && m.queue.count == 1 && fresh.artifactID != old.byRecording[track.id]?.artifactID
      && m.playback.selectedOriginalID(for: selected) == fresh.artifactID)
    let leases = await w.store.leases
    check(tag + "balanced", leases.isEmpty && m.playbackLeaseIDs.isEmpty && m.plex.attempts == 0)
  }

  // Keep the first read's published shell. A second window can start a
  // refresh with that shell visible while the first Store read is suspended.
  static func overlappingSavedRead(_ w: World, confirmedEmpty: Bool) async throws {
    let model = w.model
    let tag = "saved.read." + (confirmedEmpty ? "empty" : "first") + "."
    let context = try unwrap(model.downloadsContext)
    if confirmedEmpty {
      await model.restoreDownloads()
    } else {
      _ = try await w.store.saveDownloadedPlaylistSnapshot(
        collectionID: "downloaded-playlist:first", account: context.accountID, title: "As saved",
        occurrences: [.init(track: w.saved.track)])
      await model.refreshDownloads(context: context)
    }
    var pending: AppModel.DownloadedPlaylistsPresentation?
    model.onSavedRead = { [weak model] in
      guard let model else { return }
      model.onSavedRead = nil
      pending = model.storedDownloadedPlaylists
      withUnsafeCurrentTask { $0?.cancel() }
    }
    let first = Task { @MainActor in await model.refreshDownloadedPlaylists(context: context) }
    await first.value
    let loading = try unwrap(pending)
    check(tag + "pending", first.isCancelled && loading.isRefreshing && loading.snapshots.isEmpty
      && !loading.canShowEmptyState && loading.hasConfirmedListing == confirmedEmpty)
    // Reproduce the second read's exact input without depending on executor timing.
    model.storedDownloadedPlaylists = loading
    model.onSavedRead = { [weak model] in
      model?.onSavedRead = nil
      withUnsafeCurrentTask { $0?.cancel() }
    }
    let second = Task { @MainActor in await model.refreshDownloadedPlaylists(context: context) }
    await second.value
    let settled = try unwrap(model.downloadedPlaylists)
    check(tag + "settled", second.isCancelled && !settled.isRefreshing && settled.readID != loading.readID)
    check(tag + "retryable", (settled.error == nil) == confirmedEmpty && settled.canShowEmptyState == confirmedEmpty)
    let prepared = await model.prepareCurrentSavedMusic()
    let fresh = try unwrap(model.downloadedPlaylists)
    check(tag + "restored", prepared && !fresh.isRefreshing && fresh.error == nil
      && fresh.snapshots.map(\.id) == (confirmedEmpty ? [] : ["downloaded-playlist:first"]))
    check(tag + "read", (fresh.readID == settled.readID) == confirmedEmpty)
    check(tag + "quiet", model.queue == w.legacy.entries && model.plex.attempts == 0
      && model.plex.discoveryRequests == 0)
  }

  // The file changed, then the writer lost its acknowledgement. Neither
  // the previous list nor an empty placeholder describes what is on disk.
  enum SavedReadRoute: String, CaseIterable {
    case playlists, originals, cold
  }

  static func savedReadAfterInterruptedWrite(_ w: World, route: SavedReadRoute) async throws {
    let ui = try await savedControls(w)
    let writer = PageWriter()
    let live = try LibraryStore(root: w.root, manifestWriter: { data, url in try writer.write(data, to: url) })
    let model = AppModel(), song = w.saved.track
    let tag = "saved.read.lost-" + route.rawValue + "."
    model.enter(store: live, principal: w.context.principal, key: song.id)
    model.registerLegacy(w.legacy)
    let context = try unwrap(model.downloadsContext)
    if route != .cold {
      await model.restoreDownloads()
      guard model.downloadedPlaylists?.snapshots.first?.id == ui.snapshot.id,
            model.canStart(song, policy: .downloadedOnly) else { throw FixtureError.setup }
    }
    let notifications = LibraryPublications.shared.notices
    writer.arm(.failAfter)
    do {
      try await live.removeRetention(ui.snapshot.id, account: context.accountID)
      throw FixtureError.setup
    } catch is MusicError {}
    guard await live.manifestRequiresReopen else { throw FixtureError.setup }
    switch route {
    case .playlists: await model.refreshDownloadedPlaylists(context: context)
    case .originals: await model.refreshDownloads(context: context)
    case .cold: await model.refresh()
    }
    let view = model.downloadedPlaylists
    check(tag + "reopen", model.musicNeedsReopen && view?.error == model.musicRefreshMessage
      && view?.error != nil && view?.isRefreshing == false)
    check(tag + "hidden", view?.snapshots.isEmpty == true && view?.canShowEmptyState == false
      && model.downloadsSnapshot == nil && model.offlineTracks.isEmpty && model.downloadedBytes == 0)
    check(tag + "refused", !model.canStart(song, policy: .downloadedOnly))
    let previous = model.downloadsReadID
    if let view { await SavedPlaylistRetryFixture(model: model, read: view).tap().value }
    let ready = await model.prepareCurrentSavedMusic()
    await model.refresh()
    check(tag + "blocked", !ready && !model.isLoading && model.downloadsReadID == previous
      && model.downloadedPlaylists?.readID == view?.readID && model.musicNeedsReopen)
    check(tag + "quiet", model.plex.discoveryRequests == 0 && model.plex.queriedServers.isEmpty
      && model.plex.pageStarts.isEmpty && model.plex.playlistRequests == 0 && model.plex.attempts == 0)
    check(tag + "unchanged", model.queue == w.legacy.entries && !model.playback.playbackRequested)
    check(tag + "withdrawal", LibraryPublications.shared.notices == notifications + (route == .cold ? 0 : 1))
    let reopened = try LibraryStore(root: w.root)
    let restored = AppModel()
    restored.enter(store: reopened, principal: w.context.principal, key: song.id)
    await restored.restoreDownloads()
    check(tag + "disk", restored.downloadedPlaylists?.canShowEmptyState == true
      && restored.downloadedPlaylists?.snapshots.isEmpty == true
      && restored.canStart(song, policy: .downloadedOnly) && !restored.musicNeedsReopen
      && restored.plex.discoveryRequests == 0 && restored.plex.attempts == 0)
  }

  static func retrySavedRead(_ w: World) async throws {
    let ui = try await savedControls(w), model = w.model
    let issue = AppModel.DownloadedPlaylistsPresentation(
      context: ui.context, readID: UUID(), snapshots: [], isRefreshing: false,
      error: "Reading was interrupted.", hasConfirmedListing: false)
    let control = SavedPlaylistRetryFixture(model: model, read: issue)
    model.storedDownloadedPlaylists = issue
    let previous = model.downloadsReadID
    let cancelled = control.tap()
    cancelled.cancel()
    await cancelled.value
    check("saved.read.button.cancelled", model.downloadsReadID == previous
      && model.downloadedPlaylists?.readID == issue.readID)
    await control.tap().value
    let restored = try unwrap(model.downloadedPlaylists)
    let originals = model.downloadsReadID
    check("saved.read.button.restored", originals != previous && restored.readID != issue.readID
      && restored.snapshots.first?.id == ui.snapshot.id && restored.error == nil
      && restored.hasConfirmedListing && !restored.isRefreshing)
    await control.tap().value
    check("saved.read.button.superseded", model.downloadsReadID == originals
      && model.downloadedPlaylists?.readID == restored.readID)
    model.storedDownloadedPlaylists = issue
    model.profileGeneration = UUID()
    await control.tap().value
    check("saved.read.button.visitor", model.downloadsReadID == originals
      && model.downloadedPlaylists == nil && model.downloadsSnapshot == nil)
    check("saved.read.button.quiet", model.queue == w.legacy.entries && model.plex.attempts == 0
      && model.plex.discoveryRequests == 0 && model.plex.playlistRequests == 0 && model.plex.pageStarts.isEmpty)
  }

  static func interruptedSavedRead(_ w: World) async throws {
    let ui = try await savedControls(w)
    let model = w.model
    let id = ui.snapshot.id
    for stage in ["confirmed", "error", "newer"] {
      let issue = stage == "error" ? "Retry the saved songs." : nil
      model.storedDownloadedPlaylists = .init(context: ui.context, readID: UUID(),
        snapshots: [ui.snapshot], isRefreshing: false, error: issue)
      let next = UUID()
      model.onSavedRead = { [weak model] in
        guard let model else { return }
        model.onSavedRead = nil
        withUnsafeCurrentTask { $0?.cancel() }
        if stage == "newer" {
          model.downloadedPlaylistsReadID = next
          model.storedDownloadedPlaylists = .init(context: ui.context, readID: next,
            snapshots: [], isRefreshing: false, error: nil)
        }
      }
      let task = Task { @MainActor in await model.refreshDownloadedPlaylists(context: ui.context) }
      await task.value
      let read = try unwrap(model.downloadedPlaylists)
      check("saved.read." + stage + ".settled", task.isCancelled && !read.isRefreshing && read.error == issue)
      check("saved.read." + stage + ".current", stage == "newer"
        ? read.readID == next && read.snapshots.isEmpty : read.snapshots.first?.id == id)
    }
    await model.restoreDownloads()
    check("saved.read.retry", await ui.play()?.value == true)
  }

  // Match the native factory handoff from lease admission to descriptor open.
  // A second lease acts as a sentinel so an extra release cannot hide at zero.
  static func originalAtOpen(
    _ w: World, device: Bool, policy: QueueEntryPlaybackPolicy, replace: Bool
  ) async throws {
    let m = w.model
    let selected = device ? w.local : w.saved
    guard case .originalContent(let expected) = selected.reference.representation.evidence
    else { throw FixtureError.invalidSource }
    let entry = QueueEntry(track: selected.track, playbackPolicy: policy)
    let sentinel: (id: UUID, url: URL)
    if device {
      m.deviceLibraryID = w.device
      m.deviceRegistryValidated = true
      let local = try unwrap(await w.store.localMusicRecord(for: entry.track.id, in: w.device))
      sentinel = try unwrap(try await w.store.acquireLocalMusicPlaybackLease(for: local.id, in: w.device))
    } else {
      sentinel = try unwrap(try await w.store.acquirePlaybackLease(matching: entry.track))
    }
    m.registerLegacy(QueueSnapshot(entries: [entry], currentID: entry.id, position: 0))
    let resolver = try unwrap(m.playback.resolver)
    let ticket = PlaybackSourceResolutionTicket(generation: UUID(), entry: entry)
    let lifecycle = PlaybackSourceLifecycle()
    let loader = ManagedLocalMediaLoader()
    let kind = device ? "device" : "saved"
    let mode = policy == .automatic ? "automatic" : "offline"
    let prefix = "original.\(kind).\(mode)." + (replace ? "replaced" : "intact")
    var admitted: PlaybackSourceClaim?
    var received: Data?
    var mismatched = false
    let initial = await w.store.leases[sentinel.id]
    do {
      let (claim, _) = try await lifecycle.prepare(
        ticket: ticket, using: resolver, currentTicket: { ticket }
      ) { claim in
        admitted = claim
        let source = claim.acquisition
        guard case .local(let url) = source.source, url == sentinel.url,
          url.resolvingSymlinksInPath().path.hasPrefix(w.root.resolvingSymlinksInPath().path + "/"),
          try Data(contentsOf: url) == w.bytes
        else { throw FixtureError.invalidSource }
        let during = await w.store.leases[sentinel.id]
        check(prefix + ".captured", initial == 1 && during == 2 && m.playbackLeaseIDs.count == 1)
        check(prefix + ".identity", source.expectedOriginal == expected && source.listeningReference == nil)
        if replace {
          var different = w.bytes
          different[1112] ^= 1
          try different.write(to: url, options: .atomic)
        }
        try source.register(loader, receipt: claim.receipt)
        try await loader.prepare(fileURL: url, expectedContent: source.expectedOriginal)
        try await loader.readRange(offset: 0, count: expected.bytes) { data, _ in received = data }
      }
      lifecycle.retire(claim)
    } catch PlaybackOriginalByteReaderError.contentMismatch {
      mismatched = true
    }
    let claim = try unwrap(admitted)
    try await lifecycle.waitForRetirement(of: claim)
    check(prefix + ".open", mismatched == replace)
    check(prefix + ".delivery", replace ? received == nil : received == w.bytes)
    check(prefix + ".closed", loader.isFileClosed && !loader.hasActiveByteOperations)
    let remaining = await w.store.leases[sentinel.id]
    check(prefix + ".released", claim.acquisition.state == .released && remaining == 1
      && lifecycle.lastReleaseFailure == nil && m.playbackLeaseIDs.isEmpty)
    try await w.store.releasePlaybackLease(sentinel.id)
    check(prefix + ".balanced", await w.store.leases.isEmpty)
  }

  static func main() async throws {
    var cases: [(String, @MainActor (World) async throws -> Void)] = [
      ("order", orderAndPersistence), ("empty", emptyAndUndo), ("selection", removeLastSelected),
      ("switch", libraryLifetime), ("commands", commandLifetime), ("access", access),
      ("blank", blankSwitch), ("revoke", revoke), ("leased", leased), ("native-controls", ui),
      ("stale-callbacks", staleCallbacks), ("windows", windowOwnership),
      ("cleared", { try await departingPersonalClear($0, inFlight: false) }),
      ("pending", { try await departingPersonalClear($0, inFlight: true) }),
      ("checking", cancellablePreflight),
      ("newer-restore", { try await newerSavedQueue($0, replace: false) }),
      ("newer-replace", { try await newerSavedQueue($0, replace: true) }),
      ("changed-during-review", changedDuringReview),
      ("departure-existing", { try await failedDeparture($0, personal: false) }),
      ("departure-personal", { try await failedDeparture($0, personal: true) }),
      ("write", writeRetry), ("alerts", retryWithoutDismissingAnotherAlert),
      ("catalogue-change", changedServerRequiresAnExplicitChoice),
      ("catalogue-refresh", changedSectionAndFailedRefresh),
      ("catalogue-downloads", automaticSelectionKeepsOriginals),
      ("catalogue-page-retry", retryNextPage),
      ("catalogue-page-playlist", separatePlaylistError),
      ("catalogue-suspension", suspendedRefreshDoesNotPublish),
      ("cold-restore", { try await coldRestore($0, leave: false) }),
      ("changed-restore", { try await coldRestore($0, leave: true) }),
    ]
    cases.append(("saved.read", interruptedSavedRead))
    cases.append(("saved.read.button", retrySavedRead))
    for route in SavedReadRoute.allCases {
      cases.append(("saved.read.lost-" + route.rawValue, { try await savedReadAfterInterruptedWrite($0, route: route) }))
    }
    for confirmedEmpty in [true, false] {
      cases.append(("saved.read.overlap", { try await overlappingSavedRead($0, confirmedEmpty: confirmedEmpty) }))
    }
    for change in MixRefresh.allCases {
      cases.append(("mix.listing." + change.rawValue, { try await mixListing($0, change: change) }))
    }
    for change in DirectSelection.allCases {
      cases.append(("saved.song." + change.rawValue, { try await savedSong($0, change) }))
    }
    for playlist in [false, true] {
      for event in SavedInterruption.allCases {
        cases.append(("validation." + event.rawValue, { try await interruptValidation($0, playlist: playlist, event: event) }))
      }
      cases.append(("validation.committed", { try await pauseAfterValidation($0, playlist: playlist) }))
      cases.append(("validation.failed", { try await replacementFailure($0, playlist: playlist) }))
    }
    for control in [nil] + SavedControl.allCases.map(Optional.some) {
      for late in [false, true] {
        cases.append(("validation.replaced", { try await supersedeValidation($0, first: control, late: late) }))
      }
    }
    for control in SavedControl.allCases {
      for change in SavedChange.allCases {
        cases.append(("saved." + control.rawValue + "." + change.rawValue, {
          try await savedAction($0, control, change)
        }))
      }
    }
    for fault in [PageWriter.Action.cancel, .failBefore, .failAfter] {
      cases.append(("catalogue-playlist-commit", { try await playlistCommit($0, fault: fault) }))
      for first in [false, true] where !first || fault != .failBefore {
        cases.append(("catalogue-page-commit", { try await catalogCommit($0, first: first, fault: fault) }))
      }
    }
    for change in BadPage.allCases {
      cases.append(("catalogue-page-rejected", { try await rejectChangedPage($0, change) }))
    }
    for mode in HeldAfterSave.allCases {
      cases.append(("saved.read.held-" + mode.rawValue, { try await heldReplyAfterSave($0, mode) }))
    }
    for reply in PlaybackReply.allCases {
      cases.append(("playback-lock-" + reply.rawValue, { try await heldPlaybackReply($0, reply) }))
    }
    for mode in PageInterruption.allCases {
      cases.append(("catalogue-lock", { try await heldLibraryReply($0, mode) }))
    }
    for device in [true, false] {
      for policy in [QueueEntryPlaybackPolicy.automatic, .downloadedOnly] {
        for replace in [false, true] {
          cases.append(("original-at-open", {
            try await originalAtOpen($0, device: device, policy: policy, replace: replace)
          }))
        }
      }
    }
    cases.append(("detail.task", { try await detailLifetime($0) }))
    cases.append(("detail.reopen", { try await uncertainPlaylistSave($0) }))
    for event in DetailRead.allCases {
      cases.append(("detail.read." + event.rawValue, { try await readDetail($0, event) }))
    }
    for button in DetailButton.allCases {
      for event in DetailChange.allCases {
        cases.append(("detail." + button.rawValue + "." + event.rawValue, { try await tapDetail($0, button, event) }))
      }
    }
    for collector in [false, true] {
      cases.append(("keep.published", { try await interruptedAfterCommit($0, collector: collector) }))
    }
    for artwork in [false, true] {
      cases.append(("keep.retire", { try await retireKeep($0, artwork: artwork) }))
    }
    for event in KeepChange.allCases {
      cases.append(("keep." + event.rawValue, { try await keepPlaylist($0, event) }))
    }
    for event in KeepRetry.allCases {
      cases.append(("keep.retry." + event.rawValue, { try await retryKeep($0, event) }))
    }
    for event in CarTrackEvent.allCases {
      cases.append(("car.track." + event.rawValue, { try await carTrack($0, event) }))
    }
    for event in CarSourceEvent.allCases {
      cases.append(("car.source." + event.rawValue, { try await carSource($0, event) }))
    }
    for event in CarListEvent.allCases {
      cases.append(("car.list." + event.rawValue, { try await carPlaylist($0, event: event) }))
    }
    for source in CarSavedSource.allCases {
      for event in CarSavedEvent.allCases {
        cases.append(("car." + source.rawValue + "." + event.rawValue, { try await carSaved($0, source, event) }))
      }
    }
    for (name, test) in cases {
      do {
        let w = try await setup()
        do { try await test(w) } catch { check(name + ".unexpected-error", false) }
        await clean(w)
      } catch { check(name + ".setup-failed", false) }
    }
    check("boundaries.provider-requests-zero", providerAttempts == 0)
    print(
      "RESULT passed=\(passes) failed=\(failures) reader_checks=\(reads) released=\(released) provider_requests=\(providerAttempts)"
    )
    if failures != 0 { exit(1) }
  }
}
