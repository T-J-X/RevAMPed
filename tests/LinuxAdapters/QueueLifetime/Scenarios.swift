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
    model.nextOffset = 200
    model.hasMoreTracks = true
    model.refreshedIDs = [w.saved.track.id]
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
      !model.hasMoreTracks && model.nextOffset == nil && model.refreshedIDs.isEmpty)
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
    model.plex.next = 200
    let before = model.libraryPresentationID
    await model.refresh()
    check(
      "catalogue.first-page-ready",
      model.tracks == [w.saved.track] && model.nextOffset == 200 && model.hasMoreTracks)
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
    check("catalogue.partial-songs-active", model.collection.activatedTracks == [w.saved.track])
    model.plex.fault = nil
    model.plex.sections = [replacement]
    await model.refresh()
    check(
      "catalogue.keep-server-on-section-loss",
      model.selectedServer == server && model.selectedLibrary == nil
        && model.libraries == [replacement])
    check(
      "catalogue.no-stale-pager",
      model.nextOffset == nil && !model.hasMoreTracks && model.refreshedIDs.isEmpty)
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
      "catalogue.first-page-failure-blocks-next", model.nextOffset == nil && !model.hasMoreTracks)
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

  static func suspendedRefreshDoesNotPublish(_ w: World) async throws {
    let model = w.model
    model.plex.discovered = [try unwrap(model.selectedServer)]
    model.plex.sections = [try unwrap(model.selectedLibrary)]
    model.plex.songs = [w.saved.track]
    model.plex.next = 200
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
      model.tracks.isEmpty && model.nextOffset == nil && !model.hasMoreTracks)
    check("catalogue.no-late-preferences", model.preferences.values.isEmpty)
    check(
      "catalogue.no-late-error", model.connectionError == nil && model.musicRefreshMessage == nil)
  }
  static func main() async throws {
    let cases: [(String, @MainActor (World) async throws -> Void)] = [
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
      ("catalogue-suspension", suspendedRefreshDoesNotPublish),
    ]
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
  }
}
