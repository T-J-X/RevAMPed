# LibraryStore

A Swift 6 actor provides durable local catalog, remote-playlist index, queue, curation and retained media state for both native apps. `LibraryStore(root:)` opens a versioned atomic JSON snapshot; corrupt snapshots are preserved with a recovery message rather than silently treated as valid. This initial snapshot implementation is not an indexed production-scale database or a Plex synchronization engine.

## Main entrypoints

- `saveCatalog(_:account:server:library:)` / `catalog(account:server:library:)`
- `saveRemotePlaylists(_:account:server:library:)` / `remotePlaylists(account:server:library:)`
- `saveQueue(_:account:)` / `queue(account:)` — restoration never starts playback
- `downloadOriginal(track:part:request:retentionID:)` — ephemeral authorized foreground transfer
- `downloads(account:)`, `downloadCollections(account:)`, `downloadJobs(account:)`
- `acquirePlaybackLease(for:)` / `releasePlaybackLease(_:)` — protect local bytes while a decoder uses them
- `saveDownloadCollection(_:)`, `retain(trackID:retentionID:)`, `removeRetention(_:account:)`
- `createLocalPlaylist`, `editLocalPlaylist`, `undoLocalPlaylistEdit`, JSON export/import preview
- account-scoped bookmarks, deduplicated listening events and local smart-rule collections

A download becomes retained only after byte-count checks, native AVFoundation audio/playability inspection, local format inspection and SHA-256 calculation. Its filename is generated independently of metadata. Listing unchanged previously verified files uses size/modification metadata; a changed file is rehashed. Resolving a playback URL always verifies the full hash. Collection removal releases only its own reference; active playback leases and other collections protect shared bytes. Generation checks prevent completion from recreating a retention reason removed during a transfer.

Credentials and authorized request URLs never enter the manifest. Relative Plex resource references in track metadata are checked before persistence. Transfers require HTTPS and their selected original path; redirects cannot change origin or path. Download originals remain separate from any future evictable streaming cache.

## Evidence and current boundaries

Run `swift test --package-path packages/LibraryStore` from the repository root. Tests use generated local PCM WAV files and isolated temporary directories. They establish local persistence/integrity/retention/occurrence behavior, not live Plex permission or physical playback evidence.

Only Original is currently implemented. Server-verified smaller profiles, background URLSession transfer relaunch, validated range resume, evictable Wi-Fi prefetch, remote playlist mutation/reconciliation, M3U import and a large-library database/index are still open work. The local playlist journal explicitly reports local-only operations. It makes no remote idempotency or synchronization promise. Native `isPlayable` plus audio format inspection is a preparation probe, not proof of end-to-end decoder fidelity, gaplessness or every codec's successful physical playback.

`apps/ios/Downloads/DownloadController.swift` adds observed foreground progress, account cancellation and conservative Wi-Fi path enforcement. It must be composed with the application's shared store and displayed separately from retained music. Force-quit/interrupted foreground jobs require a fresh retry. Actual network policy transitions and locked-device behavior require device validation.
