# RevAMPed — Playback, cache and settings contract

**Status: proposed product/engineering specification; no app behaviour or test pass is claimed.** This expands the user's explicit first-release requirements: true gapless playback, excellent adaptive fades, a full equalizer, Wi-Fi caching, and download-quality selection with **Original** as the highest option. Both apps consume one shared policy model; platform presentation remains native.

Read with [Architecture](ARCHITECTURE.md), [Design direction and Downloads](DESIGN_DIRECTION.md#f-downloads-a-first-class-offline-library-from-release-one), [Plex/audio research](PLEX_AND_AUDIO_RESEARCH.md), [Codec audit](CODEC_DEPENDENCY_AUDIT.md), [Acceptance](ACCEPTANCE.md), and [Work packets](WORK_PACKETS.md). These requirements apply to streaming and verified offline media, not just demo files. Numeric defaults below are **proposed design choices**, not Plexamp defaults, Apple guarantees or measured optimums.

## 1. Release scope and product language

**Required in release one:** measured true gapless; album-aware Smart transitions; adjustable manual crossfade; a transition-off/gapless choice; a **full 10-band EQ with preamp, presets, per-output profiles, response curve and bypass**; bounded automatic Wi-Fi caching; separately protected Downloads; Original and actually supported smaller download qualities; independent streaming/download/cache policies; persistent, accessible settings and accurate Audio Details. CarPlay uses these same settings and playback authority without presenting a distracting settings editor while driving.

**Also required in release one:** queue restoration, disconnect behaviour, a sleep timer, normalization/ReplayGain controls for verified gain information, playlist-download snapshot/update policy, storage management, appearance/accessibility controls, and local diagnostics. These are specified below to prevent conflicting platform implementations. The companion first-release feature contract owns the additional discovery, library, personal-statistics and system-integration features; this focused specification does not defer them.

**Scope precision:** full EQ includes the required 10-band controls and per-output presets, with specific-headphone identity only where reliably exposed. This document does not imply unproved beatmatching, a closed Plex algorithm clone, a mandatory cloud backend or arbitrary hardware controls. Do not import a large DSP or cloud system just to populate a settings menu. Explain genuinely unavailable server-dependent required capabilities and keep their release gates open.

Use **Smart**, **Gapless**, **Crossfade**, **Download quality**, **Keep music ready on Wi-Fi**, and **Streaming cache** in the product. Keep decoder graph terminology in engineering records, not primary settings copy. Never advertise an exact recreation of Plexamp's private fade algorithm or promise that every musical transition is improved.

## 2. Transition modes: beautiful without changing album intent

| Setting | Proposed default and behaviour |
|---|---|
| Transition mode | **Smart**. Preserve continuous album playback; use a bounded adaptive fade for unrelated tracks when sufficient valid analysis and prepared audio exist. |
| Respect album order | **On** for Smart and Crossfade. Consecutive tracks in the same identified album/disc sequence retain their intended boundary; valid next-disc adjacency is included. Explicit per-queue override is available. |
| Gapless | No deliberate overlap or added inter-track pause. Preserve authored silence after correctly applying codec/container priming and padding trim. No automatic silence deletion. |
| Smart fade maximum | Proposed **6 seconds**, adjustable **1–12 seconds**. Actual overlap can be shorter or zero; show the maximum as a limit, not a promised duration. |
| Crossfade duration | Proposed **4 seconds**, adjustable **1–12 seconds**. Fixed requested overlap, bounded by actual track length, available audio and route capability. Gapless mode, not a misleading zero-duration fade, disables overlap. |
| One-session override | “Keep this queue gapless” or “Allow album crossfades”. Clearly scoped to the current queue and reset when replacing it; never silently rewrite the global setting. |

Album identity, occurrence order and trusted continuous-mix/live metadata take precedence over title matching. Preserve known contiguous album/live sequences even when accessed through a playlist. Merely containing “Live” in a title is not sufficient evidence. When continuity is ambiguous within an album, favour preserving the original boundary. Reordered/shuffled unrelated tracks may use Smart; never infer that every playlist is a continuous DJ mix.

The precedence is: route/backend safety → explicit current-session override → album-continuity protection → chosen mode. Show a compact explanation when the actual transition differs, such as “Album order preserved” or “Fade unavailable on this route”, in Audio Details rather than a disruptive alert at every boundary.

### True gapless invariant

Gapless means the qualified pipeline inserts **no samples and drops no intended samples** between adjacent decoded sections. It is not a very short crossfade or a fast item-ended callback. Remove priming/pre-skip/end padding exactly once using valid container/codec information; do not treat all leading/trailing silence as encoder padding. Unknown trim metadata must remain an explicit qualification limitation.

Schedule the next prepared section against the audio render timeline, not a UI timer or an asynchronous completion callback. Maintain a continuous graph where supported. A sample-rate/device reconfiguration may prevent an exact boundary; report that limitation and test the selected rate policy instead of silently calling the result gapless.

For mixed-rate material, the common render rate and resampling policy are explicit processing facts. “No audible break” and “sample-identical source continuation” are distinct tests. Continuous-album tests use an independently known reference and recorded render/output evidence, including AAC/MP3 delay and Opus pre-skip/end trim cases.

### Smart fade design — independently implemented and measurable

Analyse only authorized, locally available decoded tail/head windows or trustworthy, permitted server metadata. Keep bounded cached summaries keyed by source version, representation and analyser version. Candidate inputs are short-window RMS/loudness, peak/true-peak evidence where available, silence confidence, fade-out shape and trusted continuity cues. Do not guess beat grids, claim AI mixing, require a full-file download before first play, or treat Plex Sonic analysis availability as guaranteed.

Choose an overlap of `0…maximum`, bounded by both tracks' usable duration and prebuffered samples. Prefer natural low-energy exits/entries; protect immediate musical attacks and spoken material where confidently identified. Do not discard original samples outside the deliberate overlap. If analysis is insufficient, inaccurate or arrives too late, Smart falls back to the unaltered boundary; a missed fade is preferable to a missing intro or an underrun. Expose that reason in diagnostics.

The initial fade law is an equal-power candidate: `gA = cos(πx/2)`, `gB = sin(πx/2)`, with `x` progressing from 0 to 1 over the scheduled overlap. This does **not** guarantee peak safety: correlated signals can sum above either input. Calculate conservative overlap headroom outside the render callback, account for prior gain, and apply a documented smooth gain envelope; qualify clipping and loudness with coherent tones, correlated material and full-scale transients. Any limiter must be an explicit measured processing stage, not a hidden repair or fidelity claim.

Analysis and fade parameters must be reproducible enough to explain decisions and compare revisions. Listening panels may judge musicality, but boundary captures, sample counts, peak measurements and fault tests establish correctness. Keep a difficult corpus: quiet introductions, applause, continuous live albums, classical movements, spoken-word/music mixtures, brief interludes, silence, already-faded tracks and extreme loudness differences.

### Transport behaviour while two tracks overlap

One coordinator owns queue advancement and commands. Two scheduled decoder/render voices are allowed; two independently authoritative players are not. Phone scenes, CarPlay, Mac windows, the mini-player and remote controls observe the same state.

- Define one display/control ownership switch at the planned fade midpoint. Publish the incoming track's **actual already-rendered position**, not a fake zero; announce the track once. Account for each audible track's real progress without duplicate start/completion or play-count events.
- Pause freezes both voices and their common transition clock. Resume continues the same envelope without a gain jump. A new seek cancels overlap, invalidates obsolete buffers and seeks the currently presented queue occurrence.
- Next/Previous use the presented occurrence and the existing queue policy; rapid repeated commands cannot resurrect an abandoned incoming voice. Repeat-one, queue replacement, current-entry removal and tiny tracks have explicit fixture cases.
- A route change, interruption or media-services reset invalidates old scheduling generations, preserves queue/position, and rebuilds from verified state. Never resume two copies of a track or continue audio after a user pause.
- If the next stream stalls, do not fade out a healthy current track before enough incoming audio is ready. Finish the current track normally if possible, retain queue state and show honest buffering if a gap becomes unavoidable.

The engine-selection spike must demonstrate these behaviours for native and any selected custom-decoder path, both streamed and local. An `AVQueuePlayer` demo or a file-only engine is not sufficient evidence for the required complete pipeline.

## 3. Loudness, processing and route controls

Offer **Normalization: Off / Automatic / Track / Album**, with **Off** as the initial proposed default. Automatic selects common album gain for protected continuous album playback and track gain for unrelated music, using verified metadata or qualified analysis. Preserve dynamics within an album; never independently level every movement under Album mode. Explain when gain information is unavailable and leave that material unmodified instead of inventing values.

Track the origin, units and application of server normalization, ReplayGain, R128/Opus header gain and local processing. Apply each required/selected adjustment exactly once; do not duplicate decoder-mandated gain with an application gain. Fade headroom calculation follows the actual per-track gain stage. If a server already transformed gain, do not apply the source's recommendation blindly to the delivered representation.

**Clipping protection** accompanies enabled normalization/fades. The implementation must prove conservative gain/headroom handling; a no-DSP path remains possible in Gapless + normalization Off + other processing Off. User volume and platform mixing still mean this setting combination alone is not proof of bit-perfect output.

Route defaults follow the system. On Mac, remember an explicitly chosen output device with a recoverable missing-device state; never unexpectedly blast audio through speakers after a DAC disappears. Automatic sample-rate matching is an **advanced opt-in**, with clear interruption/system-wide implications and qualified restore behaviour. On iOS use supported session/route mechanisms; do not promise arbitrary hardware-rate control.

Audio Details separates **Source → Delivered/stored representation → Processing → Output**. During fades say “Crossfade active”; when armed but not used, distinguish “Smart transitions enabled” from applied processing. Crossfade, normalization, EQ, resampling or DSD-to-PCM conversion prevents an unqualified bit-perfect label. DoP requires its own compatible unmodified route; disable incompatible DSP or offer an explicit qualified PCM-conversion path, never mix DoP marker data as ordinary audio.

### Full EQ — required in both first-release apps

Provide a genuine **10-band equalizer**, not a preset menu over unconnected sliders. Proposed centres are **31 / 63 / 125 / 250 / 500 Hz and 1 / 2 / 4 / 8 / 16 kHz**, with **−12…+12 dB** band gain and **−24…0 dB** preamp. These are proposed user-control ranges; actual filter centres, bandwidth and stable coefficients depend on the verified render sample rate. Bands beyond a stream/render Nyquist limit cannot pretend to alter nonexistent frequencies; explain any limited range without silently resampling to fabricate content.

- **EQ Off initially; quick bypass always reachable.** Flat and bypass are different states: Flat sets neutral bands, while bypass removes EQ processing, subject to a documented click-free handoff. Preserve settings when bypassed and restore predictably.
- Supply Flat and restrained, measured factory presets such as Bass Boost, Vocal and Bright, plus named custom presets with save, rename, duplicate, delete and reset. Preview edits live, distinguish unsaved changes and permit reverting to the saved preset. Do not imply that a generic preset corrects a user's hearing or a measured headphone response.
- Show an immediately updating, labelled **frequency-response curve derived from the actual filter configuration**, with log-frequency axis and dB scale. This is the filter response, not a fake live spectrum visualizer. Pair touch/pointer drag with accessible sliders/numeric gain entry, keyboard adjustment and per-band reset. VoiceOver announces frequency, gain and bypass state.
- Let the user assign profiles to System default, a chosen Mac output device, and distinguishable iOS routes/accessories where public APIs provide stable identity. Do not invent a unique headphone ID from a transient route name. If only a route category is dependable, disclose the broader scope and offer manual profile selection.
- Profile switching has a defined priority: explicit current-session override → recognized output assignment → global default. Route loss uses the disconnect policy, not unexpected speaker playback. Ramp gains and interpolate/crossfade stable filter configurations over a short qualified interval; rapid slider/profile changes must not click, zipper, explode filter state or allocate on the real-time thread.
- Provide **Auto headroom On** by default when EQ is enabled, plus the manual preamp and an understandable clipping/headroom indicator. Estimate combined filter response and transition/normalization gain, apply conservative attenuation and verify worst-case peaks. Manual overrides expose headroom risk clearly; a hidden limiter is not proof that arbitrary boosted content is unclipped or bit-perfect.

Every qualified PCM playback path—direct server streams, server conversions, native/fallback decoder output and downloaded files—must enter the same controlled DSP policy. Do not implement a functional EQ for local files but a decorative EQ for streaming. Define and record stage order for required codec gain, normalization, preamp/EQ, transition mix/headroom and output conversion; avoid applying the same global EQ twice during a two-voice overlap. A platform player backend that cannot satisfy this must be replaced or bridged through a verified path, not silently exempted.

Applying EQ never re-encodes stored downloads or changes Plex source media. Process on-device during playback, preserve stereo/channel mapping, and measure filter response, latency, CPU, thermal/energy, background continuity and route-change recovery. Retain selected presets across launch and respect account-independent versus account-specific settings deliberately. CarPlay uses the phone's current/assigned preset through the one shared engine; its driving templates do not contain the full editor.

## 4. Download quality: Original is the ceiling

| Choice | Contract |
|---|---|
| **Original — maximum quality** | Retain the selected original media bytes when an authorized direct transfer supports this. Preserve codec, sample rate, bit depth and channels. An originally lossy MP3 remains lossy; Original does not mean lossless or upsampled. |
| Smaller, server-verified profiles | Offer only actual permitted server-produced representations that the app can store and play offline. Candidate targets include AAC or Opus at **320 / 256 / 192 / 128 kbps**, but no codec/bitrate combination is promised until the server and client prove it. |
| Per-download override | A track/album/playlist can use another available quality without changing the global default. Show the override in that collection's download details. |

“Original” is selected by default and remains the highest quality preference. Remuxing preserves audio coding but not original file bytes; if required, label the actual action explicitly rather than calling a remux a byte-identical original. Never substitute a lossy transcode because an original request is denied or the codec unsupported. Preserve the request and offer the known supported choices; do not mark an unplayable original as ready-to-listen merely because its transfer completed.

Probe audio decision/start/download behaviour, output container, actual codec/profile, target or maximum bitrate semantics, duration, seeking, completion/resumability, permissions and offline usability. A streaming-only/HLS endpoint is not automatically a durable download endpoint. Do not present AAC and Opus as equal-quality at equal bitrate or claim that choosing a higher number restores detail lost in the source.

Profile availability is account/server/version/media dependent. Use approachable names with actual details, for example **Smaller · AAC · target 256 kbps**, only after validation. VBR target/ceiling and observed average bitrate are different values. If the server produces another representation, show the difference and do not silently label it the requested one. No client encoder is required merely to request a verified server transcode.

Persist desired policy, chosen source part/version, actual stored representation, entity validators, byte count, local integrity hash, verification state and membership references. Source, stored-file and output qualities are never conflated. Estimated size is labelled estimated; unknown duration/rate/overhead produces a range or “Size available after preparation”, not a fabricated exact total.

Changing the default affects **new requests only**. Existing downloads remain usable. **Replace download quality…** is a separate deliberate action with scope, estimated additional temporary space and network policy. Download to temporary storage, validate the new representation, then atomically switch the manifest/reference; retain the old playable copy until successful commit and release any active playback lease before cleanup. Cancelling, running out of disk or crashing cannot erase the last valid copy.

## 5. Wi-Fi caching without making Downloads unreliable

Keep three distinct concepts: a short-lived playback buffer, an evictable **Streaming cache**, and explicit retained **Downloads**. A downloaded playlist/album stays downloaded until its retention policy or the user removes it; reducing a cache budget never deletes it. Downloads remains the premium top-level music destination described in the design contract, with transfer activity separate.

**Keep music ready on Wi-Fi** is proposed On with an obvious first-use summary and immediate Off control. Default budget: **1 GiB**, a **7-day** recently-played retention limit, and a proposed **2 GiB minimum free-space reserve**. These limits require measurement and device-appropriate calibration; the budget is a ceiling, not a demand to fill storage. Turning the feature off stops speculative fills; a separate “Clear streaming cache” action removes eligible stored cache bytes.

- On an allowed unmetered, unconstrained Wi-Fi path, cache verified played bytes and prepare only a bounded upcoming queue window. Proposed look-ahead: at most **3 tracks or 15 minutes**, whichever bounds first; hard byte/disk limits always win. Wired networking can be independently enabled on Mac and is initially allowed.
- Merely being connected to Wi-Fi is insufficient: honour expensive/personal-hotspot and constrained/Low Data Mode signals. Automatic cache fills are off on cellular, metered and constrained paths by default. VPN interface names do not establish cost. Unknown cost uses conservative behaviour.
- Distinguish necessary buffering for explicitly requested streaming, including a bounded next-boundary prebuffer permitted by the playback/network policy, from speculative persistent prefetch. Disable speculative cellular prefetch by default. Switching to cellular stops or pauses Wi-Fi-only cache jobs without unnecessarily stopping permitted current playback.
- Prioritize current playback, next-boundary readiness, then explicit downloads, then speculative cache. Throttle/cancel lower-priority work under memory, thermal, power or network pressure. Proposed “Pause automatic caching in Low Power Mode” is On; the user-selectable “Cache only while charging” toggle defaults to Off.
- Never sweep or download the entire library because the device joined Wi-Fi. Discovery-based suggestions do not become automatic download requests. Respect account/server permissions and device background limits; cached media is not an entitlement workaround.
- Evict incomplete/expired/unreferenced cache before least-recently-used complete cache. Protect active decoder leases and explicit retention reasons. Persist and reconcile cleanup decisions so interruption cannot leave ready metadata pointing at missing bytes.
- Namespace bytes, metadata and jobs by account/server. Logout/account change suspends old jobs and follows the explicit offline-media privacy policy; another account cannot browse or play the old cache.

A fully verified cached representation may be promoted to an explicit download **only** when source/version and actual representation exactly satisfy the requested quality, integrity evidence is valid, and required sidecars/metadata are retained. A cached AAC stream cannot fulfil an Original FLAC request. A partial range or expired transcode session cannot be relabelled a complete download. Promotion changes durable retention/membership, not merely the icon.

Playback may reuse complete verified cached bytes when policy permits, but cache alone never promises future offline availability. Label it “Cached · may be removed” outside the dedicated retained Downloads filter. Show unique physical storage once, even where cache/download references share an asset. Clearing cache excludes assets retained by downloads or active playback.

## 6. Settings information architecture

iOS uses native grouped settings reached from the account/app menu, not a sixth primary tab. Mac uses a native Settings window with stable categories and keyboard navigation. Both include search for important labels and a plain-language summary of effective choices. Use full native Liquid Glass on appropriate controls/chrome, vivid Prism accents, and clear content backgrounds; do not turn every setting row into a glass tile.

| Category | Basic controls and defaults | Advanced or contextual detail |
|---|---|---|
| **Playback** | Smart/Gapless/Crossfade; Respect album order On; fade length; normalization Off; sleep timer Off | Current-queue override; clipping/gain explanation; route policy; applied processing |
| **Equalizer** | EQ Off; 10 bands; preamp; response curve; factory/custom presets; quick bypass | Auto headroom On when enabled; per-output assignment; live preview/revert; accessible fine adjustment; actual processing state |
| **Streaming** | Wi-Fi quality **Original when supported**; separate mobile quality; mobile playback permission; prefer playable downloaded copy | Proposed mobile target at/below 192 kbps only where verified; if unavailable, offer a conscious choice, not silent Original data use. Separate metered/Low Data policies; show LAN/remote/relay status without equating it with quality. |
| **Downloads** | Quality **Original**; Wi-Fi-only transfers On; per-collection override; storage usage | Snapshot default; explicit Keep updated option; replacement quality, storage reserve, update network policy and duplicate physical-byte accounting |
| **Streaming cache** | Keep music ready on Wi-Fi On; budget; occupied space; clear cache | Retention/look-ahead limits; allow wired; low-power/charging policy; cache representation follows its own visible policy, initially the Wi-Fi streaming quality |
| **Queue and behaviour** | Restore queue On; autoplay on cold launch Off; pause on route disconnect On; sleep timer | Resume after interruption only when previously playing and platform/user intent allows; external Next/Previous semantics; end-of-track/end-of-album timer options |
| **Appearance and interaction** | System/Light/Dark; artwork colour On; album motion On subject to accessibility; haptics follow system | Motion intensity constrained by Reduce Motion; reduced transparency/contrast respected; Mac density/text size; iOS Dynamic Type; no disabling essential feedback |
| **Library and artwork** | Refresh status; local search; rating display; downloaded-playlist policy | Metadata/art refresh frequency on allowed networks; provider/source and local override reset; never imply that refresh guarantees newer portraits or mutates Plex metadata invisibly |
| **Privacy and support** | Account/server; no telemetry by default; local storage policy; diagnostics export | Redacted local log retention/clear; permissions and decoder capability report; credential removal; support facts without secret URLs or listening uploads |

“Prefer downloaded copy” does not secretly replace an explicit high-quality request with a smaller offline variant. If a lower-quality downloaded representation is preferred for data saving, show **Playing downloaded AAC** and permit **Stream Original** when allowed. An Offline-only switch never falls through to a network stream; explain missing local tracks and offer **Play downloaded tracks** for a partial collection.

Per-collection **Snapshot** retains the chosen membership/order. **Keep updated** is opt-in, obeys download quality/network policy and exposes pending changes; complete additions safely before removing obsolete retention references. Remote playlist deletion, revoked access or a failed update does not silently erase a retained snapshot. Other album/playlist/manual pins continue protecting shared media.

Settings persist locally with versioned migrations. Partition account-sensitive policies and scope per-server overrides explicitly; appearance may be device-wide. Draft and effective values must be distinguishable when a server capability or route prevents applying a selection. A reset action states its category/scope and never clears the queue, downloads, ratings or playlist edits as a side effect.

Controls have accessible names, values, explanations and keyboard/VoiceOver operation. Unsupported options show a specific reason; no dead toggles, giant codec checkbox wall, hidden destructive gesture or constantly animating switch row. Motion follows system accessibility and pauses when offscreen/backgrounded. CarPlay receives the resulting policy and system-safe playback state, not the rich settings screen.

## 7. Required verification gates

All gates below are **NOT RUN** at specification time and supplement, rather than replace, the central [Acceptance](ACCEPTANCE.md) matrix. Use its evidence schema, actual SDK/runtime distinction and physical-versus-simulator rules. Required capability missing on a backend, route or server remains an explicit gap; do not call a fallback an implementation of the absent feature.

| ID | Required proof |
|---|---|
| S01 | **True gapless:** known continuous split material reconstructs the expected boundary/sample count with no inserted/dropped intended samples; encoder trim applied exactly once. Cover streamed and downloaded qualified AAC/MP3/lossless/Opus variants; document mixed-format/rate limits. |
| S02 | **Album policy:** album/live/disc adjacency preserves boundaries in Smart and default Crossfade; shuffled/noncontiguous queues and the explicit session override follow the documented precedence. Authored silence remains in Gapless. |
| S03 | **Smart decisions:** hard musical corpus produces bounded reproducible fades or an explained zero-overlap fallback; missing/late metadata or next-track data never clips an intro, discards samples outside the overlap or prematurely fades away healthy playback. |
| S04 | **Crossfade and peak safety:** manual duration and smart envelopes run against the render clock; coherent/full-scale signals, short tracks and mixed gains establish headroom/clipping behaviour. Audio Details reports actual DSP; no contradictory bit-perfect label. |
| S05 | **Transport during overlap:** seek, pause/resume, repeated skip, queue replacement/removal, repeat-one, interruption and route removal leave one correct playback authority. Phone/CarPlay/Mac surfaces agree; progress, occurrence identity and timeline events are not duplicated. |
| S06 | **Original download identity:** authorized original reference and stored bytes/representation match where byte-identical Original is claimed; no silent remux, resampling or lossy conversion. Unsupported or denied Originals remain explicit, not falsely ready. |
| S07 | **Smaller download profiles:** each exposed profile is proven on the named server/version, stored codec/container/rate semantics are inspected, and disconnected cold-launch play/seek succeeds. Requested and actual quality differences are visible. |
| S08 | **Default versus replacement:** changing quality defaults leaves old downloads unchanged; deliberate replacement survives cancel, low disk, crash and playback leases while retaining a last-known-good copy and correct membership. |
| S09 | **Network policy:** Wi-Fi→cellular, hotspot, expensive/constrained, wired and unknown paths honour independent streaming/download/cache choices. Explicitly permitted playback continues; speculative cache stops; no whole-library surprise fill. |
| S10 | **Cache budget/lifecycle:** byte, age, look-ahead and reserve limits hold under relaunch, concurrent playback/download and pressure; no active lease or explicit download is evicted. Unknown file size cannot bypass the budget. |
| S11 | **Cache promotion and accounting:** exact verified representation promotes without retransfer where safe; partial/stale/wrong-quality assets are rejected. Cache clearing and shared references preserve retained media, privacy and truthful unique/reclaimable bytes. |
| S12 | **Downloaded playlist update:** Snapshot/Keep updated, removed/reordered/duplicate occurrences, remote deletion, failed refresh and shared pins preserve the advertised membership and last playable copy without a silent cellular transfer or Plex mutation. |
| S13 | **Normalization/output truth:** Track/Album/Automatic/Off, missing gain, Opus/R128/ReplayGain and server-processed media avoid double application. Mixed sources and opt-in rate/device policies are measured; DoP cannot enter incompatible DSP. |
| S14 | **Behaviour controls:** queue restores without unsolicited cold-start audio; disconnect/interruption policies respect pause and route changes. Sleep duration/current-track/current-contiguous-album-pass stops expose genuine remaining/pending state and reachable Cancel. Qualify Repeat One, Repeat All wrap, queue edits/replacement, pause/seek, prepared overlap and locked/background stopping with no next-track audio leak/restart. Genuine timer revision and source/accepted-command fencing prevent stale actions cancelling or replacing a newer timer. |
| S15 | **Settings UX and persistence:** both native settings surfaces pass light/dark/system, contrast, reduced transparency/motion, VoiceOver, keyboard and appropriate text-size cases. Restart, migration, account change, capability loss, per-item overrides and scoped reset retain correct effective policy. |
| S16 | **Whole journey and resource cost:** stream on Wi-Fi with Smart enabled → build bounded cache → request Original or a verified smaller download → cold-launch disconnected → preserve an album gaplessly → use CarPlay/remote commands. Measure underruns, startup, memory, energy, overlap analysis and concurrent transfer cost on real iPhone/Mac paths; simulator-only results do not establish physical audio or CarPlay correctness. |
| S17 | **Actual EQ response and coverage:** independent impulse/sweep/known-tone fixtures verify all 10 bands, preamp, sample-rate-aware coefficients, Flat and true bypass across every qualified streamed/downloaded PCM backend. Displayed curve matches configured response; source/download bytes are unchanged; active EQ removes bit-perfect claims. |
| S18 | **EQ stability/headroom:** extreme boosts, coherent full-scale content, normalization+crossfade, rapid gestures, bypass/profile changes and route reconfiguration produce stable finite output with qualified headroom/clipping behaviour and no clicks/zipper noise. Capture audio and record latency, underruns, CPU/energy and locked-phone/background results. |
| S19 | **EQ presets and surfaces:** factory/custom preset lifecycle, unsaved-edit revert, stable per-output assignment/fallback, global/session precedence, persistence/migration, accessible curve/controls and light/dark rendering work on both apps. Phone/CarPlay/Mac windows remain one-policy/one-engine views; no editor is inserted into driving templates. |

Release evidence must identify source fixtures/rights and hashes, server version, actual representations, engine/decoder configuration, gain/fade policies, device/runtime, route and retained captures. A pleasing listening impression complements measurements; a successful build, downloaded decoder source or simulator animation does not close these gates.

## 8. Research and implementation boundaries

The existing [Plex research §6](PLEX_AND_AUDIO_RESEARCH.md#6-audio-architecture-native-first-measured-capability) establishes the candidate system/custom PCM approaches and official Plex audio decision parameters; it does not certify a specific engine or server profile. The [codec audit §6–7](CODEC_DEPENDENCY_AUDIT.md#6-streaming-and-offline-are-transport-contracts-not-extra-codecs) supplies byte-source, download integrity, trim and output qualification obligations. Inspect installed SDK declarations and conduct the shared engine spike before committing both apps to an adapter.

The Smart design and album-preservation policy above are RevAMPed's own proposals. Public Plex feature descriptions establish advertised gapless playback, fades, leveling and pre-caching, not the closed implementation or a guaranteed third-party Sonic API. Public Apple scheduling APIs establish mechanisms; only qualified streamed/offline and physical-output tests establish this app's behaviour.

Primary public references checked **2026-09-27**:

- [Plexamp](https://www.plex.tv/plexamp/) explicitly advertises true gapless playback, Sweet Fades, loudness leveling and custom pre-caching. It does not disclose the fade algorithm, thresholds, album policy or loudness target; RevAMPed's defaults above are independent proposals.
- [Apple: AVAudioPlayerNode](https://developer.apple.com/documentation/avfaudio/avaudioplayernode) describes buffer/segment scheduling and immediate continuation after prior scheduled commands, with format assumptions. `stop()` unschedules content and resets the timeline; Apple warns against calling it inside a completion handler because it can deadlock. These are mechanisms and lifecycle constraints, not end-to-end gapless proof.
- [Apple: completion callback types](https://developer.apple.com/documentation/avfaudio/avaudioplayernodecompletioncallbacktype) distinguishes consumed, rendered and played-back data. [Data played back](https://developer.apple.com/documentation/avfaudio/avaudioplayernodecompletioncallbacktype/dataplayedback) accounts for downstream processing/device latency when rendering to/from a device. Define queue/progress/resource-release events accordingly; do not equate buffer consumption with audible completion.
