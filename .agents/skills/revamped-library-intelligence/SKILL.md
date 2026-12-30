---
name: revamped-library-intelligence
description: Improve and test local Daily Listening, Song Mix and related queue actions with authorized metadata, stable catalog identity and private recommendations.
---

# Personal discovery

Start with [Daily Listening](../../../apps/ios/Features/DailyListening.swift), the [Mac projection](../../../apps/macos/Sources/App/MacDailyListening.swift), [Plex boundaries](../revamped-plex-integration/SKILL.md) and [playlist identity](../revamped-playlist-sync/SKILL.md). Use the shared domain to rank music. Keep the host responsible for presenting a choice and admitting its action.

1. Use synthetic metadata during development. Scope every candidate to the selected authorized account, server, library, recording and available source. A song title, normalized search term, file path or album name cannot establish identity. Preserve deliberate duplicates as distinct queue occurrences.
2. Explain suggestions with available local facts, such as a favourite, a recent play or an artist relationship. Exercise an empty library, no history, private listening, cold starts, one dominant artist and sparse offline catalogs. Never fabricate a reason or save private listening activity. Keep suggestion generation bounded, cancellable and free of provider side effects.
3. Capture the catalog revision, visible queue revision where relevant, playback context and ordered identities in the preview. Check them after every suspension and at dispatch. Cover the same visible name with different album or artist IDs, a catalog change followed by restoration, and a queue edit followed by Undo. Reject a stale action without replacing the active queue. Preserve newer Play, Pause and Skip decisions.
4. Revalidate downloads against the current saved artifact. A missing or replaced original requires an explicit recovery choice. Preserve the chosen source. Keep account login, error recovery and removal in Settings → Connected Services. Keep external playback within the specific provider’s official boundaries.
5. Any future optional analysis needs an explicit decision, suitable rights, a local cache tied to the exact source revision and a way to clear it. A cache miss is an unknown attribute. Never trigger model downloads, private media analysis or remote lookups from a discovery screen.

Run the [portable checks](../../../TASKS.md) with DailyListeningTests, MacListeningTests, domain ranking tests and queue adapters. Record fixture size, empty-state reason, duplicate and unavailable counts, ordering stability, stale actions rejected, cancellation outcomes and provider-call count. Do not retain personal titles, playback history, artwork or account identifiers in receipts. Verify the actual card, preview, Play Next, queue replacement and Undo on each authorized native host.
