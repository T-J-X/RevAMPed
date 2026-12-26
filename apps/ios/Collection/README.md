# iOS local collection editor — U06.1

`LocalCollectionModel` is the MainActor UI facade over the shared `LibraryStore` actor. Composition injects the store and activates an account/catalog. The views never write the store directly. Each displayed playlist is explicitly **On this device · Not synced to Plex**.

Entry points:

- `LocalCollectionsView(model:play:)`: native navigation sheet with create, rename, append, select, reorder, remove, delete, undo, JSON backup and smart collections.
- `SaveQueueCollectionView(model:tracks:)`: names a frozen supplied queue snapshot and previews exact order before saving.
- `LocalCollectionModel.bookmark(track:sourcePartID:position:title:)`: stores a bookmark only for an explicitly identified source part. Bookmark navigation/resume is not implemented in this packet.

Every playlist occurrence has its own identity. The editor selects and edits those IDs, exposes their canonical positions, and resolves playback against the selected occurrence. Reorder stays in the canonical list; search is limited to the add-music picker. Batch moves preserve the original order of selected occurrences. Failed saves retain the previous committed collection.

JSON imports use the shared store's bounded, versioned preview. Unresolved entries are listed and block the whole import; they are never silently removed. The native document picker leaves the original source file unchanged. Fully matched imports preserve duplicate order and create a new local playlist. Export strips artwork and media resource paths through the shared store API.

Smart collections combine enabled rating, exact genre, year, downloaded and local unplayed rules with AND. Preview and playback use the account's cached catalog. Missing metadata remains missing. Saving a result creates an explicit fixed local snapshot; rules do not claim Plex sonic analysis or whole-server coverage.

Validation:

```sh
zsh apps/ios/Collection/Tests/run-collection-checks.sh
```

The harness compiles the actual domain, store and model in Swift 6 with warnings treated as errors, using isolated macOS 27 temporary stores. It checks duplicate ordering and occurrence edits, undo, invalid rename preservation, queue snapshots, safe export, all-or-nothing unresolved imports, missing-metadata rules, source-specific bookmarks, durable reopen, overlapping account activation and logout. It does not claim native UI interaction, Plex mutations or physical-device evidence.

Layout review uses wrapping text, natural row heights, native forms/toolbars/sheets and vertically arranged selection actions at accessibility sizes. Decorative fixed-size glyphs are hidden from VoiceOver; track occurrence positions are exposed. Actual VoiceOver and AX3XL device/simulator interaction remain **NOT RUN** by this packet. The lead owns integrated builds and screenshots.

Still outside this completed local implementation: remote playlist synchronization/conflict recovery, M3U, unresolved-entry reconciliation, smart-rule editing/deletion, queue history/current/upcoming inclusion choices, bookmark resume UI, and full physical accessibility/release qualification. These remain required v1 work, not silently deferred features.
