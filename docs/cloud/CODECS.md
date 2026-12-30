# Codec and transition evidence

**Linux cloud, 26–30 December 2026 · C14, C24b, C36, C77, C86, C90–C93, C98**

The [reference harness](../../scripts/verify-codecs.py) measures locally generated signals with FFmpeg and the app's [shared C renderer](../../packages/PlaybackKit/Sources/AudioDSP/AudioDSP.c). Sequential codec pairs and render checks passed. **Direct seeking and forward-only parity failed** on some reference paths. Native player qualification remains open.

## Reproduce

Run from the project root with Python 3.10+, Swift 6 (`swiftc` on PATH), a C11 compiler, FFmpeg and ffprobe. The last three must be on the system executable path. The output directory must exist. The second command is a strict gate. On the reported environment it returns 1.

```sh
receipt_dir="$(mktemp -d)"
python3 scripts/verify-codecs.py --json "$receipt_dir/revamped-codecs.json"
python3 scripts/verify-codecs.py --require-all-paths --json "$receipt_dir/revamped-codecs-strict.json"
```

Use a fresh output path per wave. The command replaces its named receipt atomically. The normal command returns 0 for successful baseline tests, 1 for a baseline failure and 2 for missing tools. Check `directSeek`, `forwardOnly` and `parity.status` even on exit 0. With `--require-all-paths`, any coverage failure also makes the command fail. A stable JSON receipt includes source and tool-report hashes, host versions, generated input and encoded hashes, measured stream facts, counts, failure categories and unresolved native checks. It omits filenames from the host filesystem, raw tool output, machine identities, user data and sample bytes.

The harness accepts no media inputs. Every signal is deterministic filtered numerical noise with authored zero runs and isolated impulses. Temporary files have generic extensions. FFmpeg and ffprobe can read only file and pipe protocols. The harness uses private temporary storage and opens no audio output or account. FFmpeg 7.1.5 from the Debian host is a test tool only. No app package, binary, encoder or decoder dependency was added.

### Interpreting a cloud run

The cloud verifier compares the process exit with the reported result. A successful reference run with a failed seek or forward-only path is **PARTIAL**. A missing tool with a matching diagnostic is **BLOCKED**. A crash or an inconsistent exit and receipt is **FAILED**, even if a complete receipt was written before the process stopped. Only a successful reference run can proceed to receipt controls. Use strict mode to require all paths.

## Reference results

Linux x86-64, Python 3.12.14, GCC 14.2 and FFmpeg/ffprobe 7.1.5. The matrix uses two separately encoded parts of 8,191 and 11,027 frames from one continuous sample sequence. The probe checks codec, container, rate, channels and a Unicode title from the encoded stream. The first part of each pair also supplies the pipe, truncation and selected seek probes. A missing channel-layout tag remains unknown. Independent channel signals still test the decoded sample order.

| Path | Pairs | Verification |
| --- | ---: | --- |
| FLAC, ALAC in M4A, integer WAV and AIFF | 40 | Stereo 16/24-bit at 44.1, 48, 88.2, 96 and 192 kHz |
| WAV, AIFF, FLAC and ALAC channel/width cases | 6 | Mono 16-bit WAV/AIFF and stereo 32-bit WAV/AIFF at 48 kHz. Mono 24-bit FLAC/ALAC at 44.1 kHz |
| FLAC in Ogg, ALAC in CAF, WavPack and TTA | 4 | Stereo 24-bit input at 96 kHz for Ogg FLAC and 48 kHz for the other three |
| MP3, AAC-LC in M4A, Vorbis in Ogg and Opus in Ogg | 7 | Stereo 24-bit input with a 192 kbps target at 44.1 and 48 kHz. Opus at 48 kHz only |

- **50 lossless pairs passed.** Every decoded sample matched independently packed left-aligned signed 32-bit PCM. This comparison checks sample values and order. A container rewrite still changes file bytes. WavPack reported a 32-bit representation of the 24-bit signal. ALAC in CAF reported 8,192 and 12,288 frames while the exact decoded counts were 8,191 and 11,027.
- **7 lossy pairs passed sequentially.** For each channel the signal-to-error ratio must exceed 3 dB over the interior and both 512-frame edge windows. Zero offset must beat a one-frame shift in either direction. The lowest sequential result was 7.883 dB. These are alignment checks on numerical noise. They do not rate perceived sound quality.
- **Timing is file-specific.** The script records raw decoder frames, stream duration in frames and packet skip/discard evidence. MP3 and Opus reached the expected count directly. AAC exposed 1 extra frame in the first part and 237 in the second. Vorbis exposed 1 and 109. The harness retained the verified presentation interval once, after matching the file's duration to independently known counts. These observations cannot supply trim constants for other files. Authored silence remains intact.
- **11 negative controls passed.** The checks detect swapped channels, loss of a low bit, added and missing frames, shifted and silent lossy data, a partial sample, missing or excessive decoder output and incorrect presentation length.

## Boundary and EQ measurements

The [C probe](../../tests/NativeCodecs/BoundaryProbe.c) sends these decoded samples through the real transition and EQ functions in interleaved Float64. Its 68 gapless runs include the 57 matrix pairs, five same-rate FLAC16 → ALAC24 pairs, two MP3 → AAC pairs, two repeat cases, a tiny pair and a coherent full-scale pair. It checks every rendered sample, both consumed counts, block boundaries, final position and end-of-stream. A missing incoming span, wrong rate, absent trim confirmation or stale generation must consume zero samples and leave output, clock and meter unchanged. A complete retry must then succeed.

The 67 non-tiny pairs also exercise the prepared balanced Smart and manual overlaps. They compare each output against an independent equal-power calculation with unity headroom. Late input or invalid analysis chooses zero Smart overlap. Across the 202 runs the probe checked 3,388,530 output frames. This covers the renderer's arithmetic under supplied readiness and analysis flags. The app's audio analysis, album policy, native scheduling and actual route still need separate testing.

Fifty measured impulse responses cover all ten bands at five rates. Each check compares the center-frequency response to the configured ±6 dB gain with −3 dB preamp and to the curve function after ramp settling. The silent channel stays silent. Maximum observed absolute error was below 0.001 dB. These measurements do not establish true-peak protection or physical output fidelity.

### Narrow-band headroom

A 16 kHz boost on a 32,001 Hz stream can fall between every point of a logarithmic sweep. With a +12 dB setting the old estimate let the steady response reach about +11 dB. The control thread now checks each usable center in the full filter chain and refines the highest estimate. A band within one part in 1,048,576 of Nyquist stays dormant and keeps its saved gain. The graph and filter use the same availability check.

Run `CC=gcc bash scripts/verify-native-core.sh` and repeat with `CC=clang` on Linux. Keep both results.

- [Render check](../../tests/NativeCore/EqualizerHeadroom.c) exercises 160 cases with synthetic stereo signals in Float32 and Float64, planar and interleaved. It compares two block schedules over 47,593,440 channel samples each, including 3,187,616 settled samples. Check gain, overload reporting, guards and exact bypass. The prior implementation failed 56 cases.
- [Response check](../../tests/NativeCore/EqualizerResponse.c) compares 165 profiles at 496,505 frequencies against a separate complex calculation. It also checks 48 boosts offset by the manual preamp. Record the reported reference precision alongside the largest error. On hosts where `long double` has only 53 mantissa bits, the reference has no extra precision.

The 1 dB margin applies to the estimated steady frequency response. Transients, interpolation between samples, an actual route and system-managed rendering need separate measurements.

## Cases that stayed open

| Check | Observed behavior with these short files |
| --- | --- |
| Lossless file seek to 40 ms | 39/50 matched after expanding the earlier 35/46 matrix. All 11 native-container FLAC files with the encoder's default block layout returned zero decoded samples despite exit code 0. Decoding from the beginning and discarding to the target recovered all 11 expected suffixes. Alternate FLAC encodes using 512-frame blocks also passed all 11 direct seeks. |
| Lossy file seek to 40 ms | 3/7 passed the duration and signal test. Both AAC cases and Opus passed. The MP3 cases failed the signal threshold after a jump. Both Vorbis cases returned 128 extra frames ahead of the exact sequential suffix. |
| Extra edge seeks | 40/40 matched. Exercise start, seven frames before end, exact end, beyond end and repeat at 40 ms on eight 24-bit stereo lossless cases. Include FLAC in Ogg at 96 kHz and small-block FLAC for the native container. |
| Forward-only pipe | 54/57 matched the seekable raw decode. The CAF case failed to open. Both MP3 cases retained 1,072 extra end-padding frames whose count matched the seekable file's packet evidence. Streaming paths cannot assume the same trim evidence will be available. |
| Half-file input | 29 rejected the input and 28 returned a shorter decode. A successful decoder exit with a valid prefix cannot certify a complete download. |

## Exact transport comparison

C90 adds a [byte comparison](../../tests/NativeCodecs/transport_parity.py) for **both** parts of every pair. Compare input-side `-ss 0.04` with the sequential decoder's raw suffix, and stdin with its complete sequential output. Check length and every interleaved s32le sample, including any decoder tail. Also hash the known presentation interval separately. A refusal, a successful empty decode and a different sample with the right length are distinct results. A high signal-to-noise ratio alone cannot establish accurate seeking.

On FFmpeg 7.1.5, the original first-part tests still report 15 failed direct seeks and three failed pipes. Exact comparison caught two more direct cases. Both AAC rates passed the first signal test but changed samples. Across 114 parts, 34 input seeks differed in the presentation interval and six pipes failed. These affect 17 seek pairs and three pipe pairs. MP3 appears in both, leaving **18 distinct affected pairs**. The same bounded reader recovered all 540 windows across their 36 parts. The strict command still exits 1. Recovery requires the same verified, seekable original.

C91 checks every lossy part with a fresh decode from sample zero. The entire raw output, its 40 ms suffix and the known presentation are hashed separately. Compare the full presentation with the independent sample-zero edge and the Swift whole-window read wherever available. A negative control changes the sequential and pipe hashes together and recalculates every summary. The independent origin must still disagree. The C91 checker rejected all 319 altered records and passed 24 process-exit cases. These checks detect inconsistent records. Reviewers must also verify the source and receipt digests.

Run the [diagnostic controls](../../tests/NativeCodecs/transport_controls.py) against a current baseline. They regenerate synthetic bytes and verify their source and tool hashes. They accept no media input. The controls require the file protocol's seekability option and libmp3lame's reservoir option.

```sh
python3 -B tests/verify-codec-receipt.py "$receipt_dir/revamped-codecs.json"
python3 -B tests/NativeCodecs/transport_controls.py "$receipt_dir/revamped-codecs.json" > "$receipt_dir/controls.json"
```

| Measured input | Result and implication |
| --- | --- |
| Native FLAC container | All 22 short parts yielded zero frames after the jump. Of 40 extra default-block encodes over five rates, all ten with two or three packets yielded zero and all 30 with four or more packets matched. The earlier 512-frame block controls also matched. This isolates an interaction with short files and packet layout. No universal packet threshold follows. |
| MP3 and AAC | Direct seeks changed samples from the first frame. All eight output-side timestamp seeks matched the raw sequential suffix. Disabling the MP3 bit reservoir reduced the number of differing frames but left a mismatch on each part. The bytes establish a seek discrepancy without isolating the decoder's internal cause. |
| Ogg Vorbis | The first decoded timestamp was 128 frames after stream start on all four parts. Adding that measured offset to the input timestamp matched all four suffixes. Neither one-frame neighbor matched. Output-side timestamp seeking alone retained extra frames. Derive timing per source and use sample counts for the reference. |
| MP3 on stdin | The full prefix matched, followed by 1,072 or 540 extra frames depending on the input. With file seeking disabled the byte length and discard metadata remained available and PCM matched. Stdin lost both, while keeping the initial skip. A fixed trim would corrupt a fixture. |
| ALAC in CAF | The seekable file decoded. Both stdin and a file advertising no seeking were refused on each part. This is a transport limitation on this build. |
| Ogg Opus | Direct, output-side and pipe comparisons all matched on both parts. |

The FFmpeg manuals explain [timestamp seeking](https://ffmpeg.org/ffmpeg.html), [file and pipe capabilities](https://ffmpeg.org/ffmpeg-protocols.html#file), [sample-count trimming](https://ffmpeg.org/ffmpeg-filters.html#atrim) and [libmp3lame options](https://ffmpeg.org/ffmpeg-codecs.html#libmp3lame). The measurements above apply to the recorded build and generated files.

**Playback decision.** Qualify a direct path against sequential output for the actual codec, container and transport. For precise recovery, require a verified origin, end and occurrence, source identity and bounded reads. Discard incomplete or cancelled work. If only a forward stream with unresolved timing is available, leave precise seeking unavailable and retain the selection for explicit retry. Never infer download authority, guess padding or persist provider-managed streams.

## Isolated FFmpeg transport study

Can the original files pass the same strict command if only the decoder build changes? C93 and C98 compare the system tools with two private builds from the same [FFmpeg 7.1.6 archive](https://ffmpeg.org/releases/ffmpeg-7.1.6.tar.xz). The second build applies a [source patch](../../tests/NativeCodecs/ffmpeg-7.1.6-transport.patch) before compilation. Nothing is installed or linked into the app. The cloud gate continues to use the system decoder.

| Decoder | Input seek failures | Pipe failures | Strict exit |
| --- | ---: | ---: | ---: |
| System 7.1.5 | 17 pairs, 34 parts | 3 pairs, 6 parts | 1 |
| Upstream 7.1.6 | 17 pairs, 34 parts | 3 pairs, 6 parts | 1 |
| Patched 7.1.6 | 0 of 114 parts | 0 of 114 parts | 0 |

Both builds use the same options, system encoder, metadata probe and original files. Each run replays the system results on all 114 parts. Sequential PCM, packet timing, the 11 small-block FLAC encodes, truncation, DSP and EQ checks must agree with the baseline. Each input seek still places `-ss` before `-i`. Stdin receives the same compressed bytes in one direction. No file substitution, remux, output-side retry or per-case change of decoder is allowed.

| Path | Why the baseline differed | What the patch measures |
| --- | --- | --- |
| Native FLAC | Timestamp search on short inputs with a partial last block could succeed with zero samples. | Build a generic index of parsed packets. Initial positioning may scan compressed data linearly. |
| MP3 | A jump lacked reservoir and filter history. On stdin an unknown size became a huge unsigned value, so concatenation handling discarded Xing timing. | Use the indexed rate and frame size to bound history. C93 used four frames on the original pairs. Keep size errors signed and honor available timing. Six untagged controls retained their entire untrimmed decode. |
| AAC-LC in M4A | Earlier signal checks missed differences from stateful decoding. | Start at the first indexed packet, including negative priming timestamps. This replays the preceding audio and offers no constant-time seek guarantee. |
| Vorbis in Ogg | Single-page origin and block history affected the first emitted sample. | Account for the first window, keep previous block state within a page and allow half a long block of preroll. |
| ALAC in CAF | The packet table follows the audio on these finite pipes. | Retain at most 1 MiB of audio plus 64 KiB of table and framing in the input buffer. Require a known extent, complete packet lengths, matching slots, no separate edits and EOF before output. This layout cannot establish low-latency live streaming. |

The [extension checks](../../tests/NativeCodecs/ffmpeg_reference.py) cover all 18 affected pairs at both original lengths and 90,017 frames. All 1,080 additional seeks matched the sequential suffix byte for byte, including the raw tail. All 54 pipes matched. Ninety structurally damaged or unsupported CAF variants exited with no PCM. A separate control moves one byte from the second packet to the first without changing the total. At all three lengths the decoder emits a 4,096-frame prefix before failing with `-xerror`. Reject the entire transfer. The ordinary rejection check also fails if a nonzero exit follows any PCM. A structurally consistent table cannot guarantee valid audio. Transfer performance, long files, arbitrary encoder settings, Plex delivery and Apple decoder behavior need independent measurement.

### Library layouts and timing

The [additional controls](../../tests/NativeCodecs/library_transport.py) use generated non-musical PCM and a synthetic solid-colour cover. Each comparison keeps the same bytes and channel layout. The seek oracle includes every frame from the requested index through the end of the sequential decode. An empty return on success cannot establish a working pipe.

| Case | Required observation |
| --- | --- |
| MPEG Layer III | 30 generated mono and stereo inputs across the nine indexed rates from 8 to 48 kHz. Include VBR, reservoir on and off, jumps around the history threshold and the final sample. Verify every packet time, the 1,105-frame initial skip for this encoder and the raw length. |
| Attached picture | Six MP3, AAC and ALAC examples at 44.1 and 48 kHz, each containing one audio stream and one static PNG. Exclude timed thumbnails, moving video and ambiguous programmes. |
| M4A layout | Eight AAC and ALAC examples over 64 KiB. With a leading index the pipe must match. For all four trailing indices, these two decoder builds returned success and no PCM on stdin. Record that as unsupported. Reopening the **same original** via a seekable file must match. Never append a failed prefix or change the recording. |
| Invalid timing | Preserve both 12 kHz fixtures whose declared end trim loses six frames. Require a timing refusal. Keep their 20 raw seeks and two pipes outside the valid-file totals. |

The valid cases require 320 exact input seeks and 40 exact forward-only comparisons. Compare the [policy probe](../../tests/NativeCodecs/TransportPolicyProbe.c) against the actual compiled helpers for 13 stream layouts, five input modes, 20 frame-history cases and ten absolute timestamps. Only normally seekable inputs can take this path. Approximate seeks are excluded. An anchor must never move beyond the requested timestamp.

For MPEG audio, the minimum indexed bitrate for the version, header, possible CRC and largest side information bound the available reservoir payload. Three extra frames cover synthesis, overlap and rounding. This gives 8 to 258 packets of history, up to 6.192 seconds at 24 kHz. C93's four packets failed on nine of 54 additional reservoir-enabled low-rate checks. Eighteen of 20 earlier seeks with attached art also differed. These are finite synthetic tests. Free-format MP3, arbitrary files, network cost and battery performance remain unqualified.

**Raw AAC comparison.** In the default movie timescale fixtures the 44.1 kHz original has 220,637 source frames, 220,632 declared frames and 221,184 raw decoded frames. At 48 kHz those counts are 240,137, 240,144 and 240,640. The receipt preserves the six AAC rows with skip and discard fields. No trim follows from this comparison. The original exact-timescale fixtures retain their strict presentation checks.

**Encoder control.** For 84,137 input samples per channel at 12 kHz and 8 kb/s, the final encoder packet durations were 570 and zero. The FFmpeg muxer wrote a tag representing 576 frames of discard after decoder delay adjustment. The input needed 582. Both files therefore expose 84,143 decoded samples. Keep these failures even when a direct jump matches that raw suffix. The adjacent 84,144-sample fixtures carry usable timing.

An optional independent CLI comparison uses the reviewed Debian amd64 LAME 3.100 executable from package `3.100-6+b3`. Its SHA-256 is `09b4b5c27915c767d9ad6591671e0d54705970ea694cfc4de0cb4df4c2133829`. With the verified executable already available on `PATH`, run `python3 -B tests/NativeCodecs/encoder_timing.py` in the same private environment and retain stdout separately. The tagged ABR 8 and CBR 32 controls recovered the source sample count in both channel configurations and lengths. All four untagged CBR 8 controls retained the full packet output. The reference records executable and version information. The two paths may share a codec library. Matching length alone establishes neither waveform identity nor the timing of untagged audio.

A failed `ffprobe` invocation can emit an empty JSON object. The [transport diagnostics](../../tests/NativeCodecs/transport_controls.py) accept only exit 1 with empty output or an empty object as a metadata refusal. Signals, timeouts, partial metadata and **any** decoded prefix on a rejected PCM path still fail.

### Reproduce the four reports

Run [both stock commands](#reproduce) first, keeping their individual exits. The optional study used x86-64 Linux, Python 3.12, GCC 14, GNU make, patch and Debian amd64 NASM 2.16.03-1. Make the verified assembler available on `PATH`. Set `archive` to a separately reviewed local source archive. The [builder](../../tests/NativeCodecs/ffmpeg_reference.py) pins its inputs before use, limits the build to two jobs, disables network support and removes its temporary build. The decoder has only file and pipe protocols. No binaries or third-party archive are distributed here.

- FFmpeg archive SHA-256 `d1406dea139dba8b99409d78222272fe25fe30cc5dad7e11c70874f45e4ed17f` matched the original tarball entry in Debian's signed trixie-security source index.
- NASM executable SHA-256 `b0e9b463a6f800117de60c0a55507b7880dfa0d4dbf15f47e1350e23c54c0128` came from the package verified against the signed trixie package index. Keep the upstream licence files and notices with any private build.

```bash
stock="$receipt_dir/revamped-codecs.json"
strict="$receipt_dir/revamped-codecs-strict.json"
args=(--require-all-paths --ffmpeg-source "$archive" --baseline "$stock")
python3 -B scripts/verify-codecs.py "${args[@]}" --json "$receipt_dir/upstream.json"
# Record the unmodified exit before running the patched build.
python3 -B scripts/verify-codecs.py "${args[@]}" --transport-patch --json "$receipt_dir/patched.json"
python3 -B tests/verify-ffmpeg-study.py "$stock" "$strict" "$receipt_dir/upstream.json" "$receipt_dir/patched.json"
```

The [four-report check](../../tests/verify-ffmpeg-study.py) binds the study to this source and the baseline digest. The checker pins the previously recorded 54-part extension digest. The patched run rejects explicit seek-refusal diagnostics across both parts and records the fixture and target frame for an extension failure. Both experimental reports carry a separate scope. The ordinary receipt validator rejects them. Keep the unmodified failure evidence alongside the experiment when reviewing an Apple implementation.

## Reference routes for exact seeking and delivery

C92 adds a separate [route check](../../tests/verify-codec-routes.py). Start with the normal receipt from [Reproduce](#reproduce). Use Linux FFmpeg with the [fd protocol](https://ffmpeg.org/ffmpeg-protocols.html#fd), [input byte skipping](https://ffmpeg.org/ffmpeg-formats.html#Format-Options) and [sample trimming](https://ffmpeg.org/ffmpeg-filters.html#atrim). The second run compares the entire report byte for byte.

```sh
python3 -B tests/verify-codec-routes.py "$receipt_dir/revamped-codecs.json" > "$receipt_dir/routes.json"
python3 -B tests/verify-codec-routes.py "$receipt_dir/revamped-codecs.json" --compare "$receipt_dir/routes.json" > "$receipt_dir/replay.json"
```

The [reference code](../../tests/NativeCodecs/transport_routes.py) regenerates the 18 affected pairs, verifies both original hashes and replays the unmodified FFmpeg calls. Each seek must match every signed 32-bit sample from its requested frame through the complete sequential decoder tail. The presentation interval has a separate comparison. The route is chosen before comparing PCM. An unexpected failure outside the tested routes fails the check.

| Input | Measured approach on FFmpeg 7.1.5 |
| --- | --- |
| Native FLAC | Verify contiguous packet offsets, timestamps, lengths and final extent. Start the demuxer at the packet containing the target and discard only preceding samples within that packet. The 40 ms targets sit in the first packet. Later-packet and boundary checks exercise the index. |
| MP3 seek | Use up to four 1,152-sample packets of decoder history. Start at the original beginning for earlier positions, including 40 ms. One packet left incorrect prefixes at frames 1,200, 1,408 and 1,600 on both rates and all three lengths. Recheck other encoders and layouts independently. |
| AAC | Decode from the uninterrupted beginning and count frames. Even input `-ss 0` changed samples in the short fixtures. |
| Ogg Vorbis | Apply the measured origin only if every frame timestamp agrees with cumulative sample counts. The short inputs used a 128-frame offset. Both longer controls had discontinuities and needed counting from the beginning. |
| MP3 pipe | Use timing from a separately probed, size- and hash-matched original. Check the packet count, delay and end padding together. FFmpeg receives a pipe and an explicit end sample. It already applies the initial skip. |
| ALAC in CAF | The direct pipe is unsupported here. After complete verification, give FFmpeg a private seekable temporary descriptor for this one decode. Close it on every exit. |

The receiver reads the incoming bytes once, checks a hard 96 KiB encoded limit, exact EOF and identity, then decodes. A cancelled operation cannot publish the result, including when cancellation is observed after the synchronous child returns. These probes require complete authorized synthetic inputs. They make no claim about immediate streaming, decoder interruption, memory use on arbitrary media or playback on Apple hardware. The app continues to use its original native decoder.

The two short lengths passed **297 seeks** on 34 parts and **six deliveries** on the two sides of three pairs. Six longer 90,017-frame controls passed **54 seeks** and two more MP3 deliveries. The check also rejected 177 invalid operations. The [original strict check](#exact-transport-comparison) remains failed for 17 seek and three forward-only pairs. Keep both verdicts in the handoff.

## Sample-indexed seek on a verified original

The reference command also decodes each generated part from the beginning, selecting the requested samples from the verified presentation timeline. It compares the bytes after 40 ms with the suffix of the sequential decode. This includes both lengths of each recording and preserves authored silence. The direct seek and forward-only measurements above stay separate.

On FFmpeg 7.1.5, all 114 parts matched. Ten representative inputs also passed nine positions each, including the last frame, the end, a position beyond it and a repeated seek. Seven deliberate changes tested early and late starts, short and padded output, silence, a channel swap and reversed frames. The C77 [receipt controls](../../tests/verify-codec-receipt.py) rejected 98 inconsistent reports. The C77 strict run failed 15 direct seeks and three pipes.

This route requires the same authorized, seekable original, a known start and a verified end for that part. Piped MP3 can lack final padding metadata and CAF can carry its packet table after the audio. Do not guess a constant trim, cache a provider stream or restart on an unverified version. If the required original is unavailable, keep the selected occurrence and requested position for retry.

The synthetic matrix is short and bounded. A full decode from the start can be expensive on long tracks. Native decoder alignment, cancellation, energy use and seek latency need measurement before enabling any such recovery for real output.

## Bounded reads from the original

The [C86 recovery check](../../tests/NativeCodecs/seek_recovery.py) keeps the original failures in the strict result. It tests a narrower question. Given the same verified file and an independently established presentation interval, can we read the requested frames exactly after reopening at the beginning?

At C86, the original 18 failures involved 16 pairs because each MP3 pair failed twice. The harness reopened both generated parts of each affected pair. It checked the encoded size and digest before and after decoding, compared the entire presentation to the first decode and passed it to the [Swift probe](../../tests/NativeCodecs/PCMWindowProbe.swift). Each part had separate 96 KiB limits for the file and decoded samples. The probe used the [same frame reader](../../packages/PlaybackKit/Sources/PlaybackKit/PCMFrameReader.swift) as the prepared boundary meter and finite voice copy. All 480 reads matched, including backward jumps, reads across chunk boundaries, a repeated 40 ms suffix, authored silence and an empty read at the exact end. The receipt checks the ordered positions, lengths and hashes against a fingerprint made before reopening.

A different FLAC block size changing the result implicates the short file and its seek path. MP3 and Vorbis need a verified decoder start and end after a jump. The pipe experiments also show what can be lost when the source cannot seek. None of these observations establishes the behavior of an Apple decoder. Keep direct and forward-only coverage open. Avoid a fixed skip, padding constant or universal pre-roll.

The reader validates the entire chunk sequence and stops on cancellation. Its caller must discard partial output. The app's existing source, memory, trim and playback gates still apply. This test cannot authorize compressed playback, seek or resume through the finite voice. On Mac, compare the first and final output frame with a sequential capture for long and short sources. Measure time to first valid frame, bytes read and peak memory. Then interrupt a seek, replace the source and skip to a repeated occurrence. Confirm no late samples, stale position or unexpected playback. Repeat on iPhone, iPad and CarPlay with the active audio route recorded.

## Prior waves and next checks

The first full run failed on a coherent negative full-scale overlap. Independent normalization of both gains led to 96 samples at −1.0000000000000002. The shared-core owner normalized the smaller gain and took its complement. The unchanged strict check passed on rerun. A separate AddressSanitizer and UndefinedBehaviorSanitizer build passed 30 coherent full-scale cases across five rates and lengths from 1+2 through 65,536+65,536 frames. A second build using Clang 21 reproduced the 30 cases and the 50 EQ checks and rejected six malformed inputs. Further waves added negative controls, explicit failure reporting and independent seek and pipe coverage.

| Cloud wave | Outcome | Receipt SHA-256 |
| --- | --- | --- |
| 1 | FAILED coherent overlap | `752251c2be9e40e39dfc8e7376d5e82becbeeb75a946a3bc6bf34665a80db73f` |
| 5 | PASS baseline, seek and pipe failures retained | `10879a3d2d1c2d029ed0f8483879c90714c9c17198e6d21173cbc67dbc6e5325` |
| 6 | FAILED strict coverage | `62efbfd8deddbdb9db1e5c723199c946b28930d680eecd0fb26670c55c52920c` |

Waves 5 and 6 ran from different working directories. Every JSON field matched except the strict-mode setting and resulting status. The four source hashes matched the inspected files, and all generated media directories were gone after completion.

C24b expanded the previous 53 direct seeks to all 57. The same 15 direct seeks and three pipes failed. The baseline passed (`807d614ff864af34044acd5e42a89f7b5131afb3f1c0059f290c1f4c588ba1be`), and strict mode exited 1 (`a24d8c8f3d958f724d8ee07a73eb2f001c89315ed7818f7c2e8a10f1c96b1374`). The original [receipt controls](../../tests/verify-codec-receipt.py) rejected 47 altered results. C36b added 20 contradictory results the earlier validator admitted. The stricter checker accepted the historical measurements using the recorded input hashes in a separate replay. Its normal path requires the current sources. The strict result remains failed.

## Positioning the Apple player

The [controller](../../packages/PlaybackKit/Sources/PlaybackKit/PlaybackController.swift) asks for a precise position on both initial attachment and later scrubs. At 192 kHz, its previous 600-tick clock rounded frame 8,184 to 8,320 on an 8,191-frame item. The [shared clock](../../packages/PlaybackKit/Sources/PlaybackKit/QueuePolicy.swift) uses 112,896,000 ticks per second to represent common whole-frame positions through 768 kHz. Restored queues keep their original seconds. A position outside the clock range resets to zero without dropping the selected occurrence.

The [transport replay](../../tests/LinuxAdapters/TransportOrdering/Scenarios.swift) checks rational targets with an output spy. It sends local and remote commands at 18 sample rates, including an edit during resolution, a clamp at the end and an invalid resume. Run [PlaybackCompletionTests](../../packages/PlaybackKit/Tests/PlaybackKitTests/PlaybackCompletionTests.swift) on Apple platforms to compare the actual Core Media times. Decoded sample alignment, encoder delay, seek completion and hardware output require separate evidence. These clock changes cannot clear the FFmpeg failures above.

## P04 recovery and finite boundary proof

The [recovery table](../../contracts/decode-origin-v1.json) records the source digests. Before extending the path, C01 checked the seven-file decode freeze, [production queue](../POLISH_WORK_QUEUE.md) and continuous-host readiness packet against the private recovery archive. Six files matched the original freeze directly. The seventh is the 17,933-byte test with digest `b1945ef429bcc7787562358857ce7afaaef32ffe5d222a6c4d4f82b49523a260` from the independently reviewed compiler correction. Its predecessor was a 17,836-byte test. All three readiness rows also matched, with one overlapping file. The underlying freeze manifest was absent. Verification used the recorded per-file hashes. The October test-compilation stop provides no playback result.

Run `python3 scripts/verify-decode-lineage.py --archive /private/path/Drive-source.zip` with the unmodified recovery archive. The report distinguishes baseline hashes from current working files. The original [decoder](../../packages/PlaybackKit/Sources/PlaybackKit/DecodedPCMSource.swift) and decoded lookahead tests remain intact. After the initial proof the prepared asset factory gained one expected-content argument for selected personal originals. The check reverses only that exact change and verifies every other byte against the original digest. Subsequent cloud changes include boundary measurement, bounded copy accounting, controller and coordinator work, DSP changes and test assertions.

[PCMPlaybackTransport](../../packages/PlaybackKit/Sources/PlaybackKit/PCMPlaybackTransport.swift) takes both complete, qualified heads from existing claims. The sole managed byte borrower remains with the acquisition owner. A fresh two-occurrence queue in one scope, verified linear PCM, compatible packed Float32 mono or stereo, frame-zero start, no repeat, no timer and gapless mode are required. Changed stamps or insufficient budget retire or reject work. [FinitePCM](../../packages/PlaybackKit/Sources/AudioDSP/FinitePCM.c) calls the existing transition kernel on one serialized output clock with one EQ state. The [manual session](../../packages/PlaybackKit/Sources/PlaybackKit/PCMManualSession.swift) adopts the detached incoming source once and retires the exact outgoing claim at the split. Its copy budget and release joins are bounded to the two original claims. This is a manual, in-memory measurement with no realtime Swift callback or change to the app's output route.

| Synthetic journey | Observation |
| --- | --- |
| Two fully decoded signed 16-bit stereo WAV occurrences at 48 kHz | 4,093 + 4,109 frames. All 16,404 output samples checked, including source silence. |
| Pause immediately before the split | Position held at frame 4,092. The next 127 frames contained one outgoing frame and 126 incoming frames. |
| Skip at the same point | 4,092 frames counted. No samples from the next occurrence appeared on the retired clock. The new user selection stayed at zero. |
| Pause on the incoming track | Hold B at frame 126, then resume without another selection. The final queue position is 4,109 frames into B. |
| Ownership in each case | Two resolutions, two releases. No reacquisition on pause, boundary or skip. |

The same [finite-pair fixture](../../packages/PlaybackKit/Tests/PlaybackKitTests/PCMNativePairTests.swift) now also checks distinct impulses at the last two outgoing and first two incoming frames. It renders through the end while the asynchronous release of the first original is held. Four tests silence one marked stereo frame each. A fifth swaps the two frames at the cut. All five changes must fail the sample comparison. The original authored silence and skip paths remain separate cases. The provenance check pins the full reviewed measurement test before reversing the five added lines.

The [Linux journey](../../tests/LinuxAdapters/FiniteRenderJourney.swift) exercises the actual coordinator, loader, copy budget and transport with FFmpeg replacing only the Apple decoding adapter in this fixture. [PCMNativePairTests](../../packages/PlaybackKit/Tests/PlaybackKitTests/PCMNativePairTests.swift) targets the actual Apple factory. Only the former has run here. The existing decoder keeps compressed timelines unqualified and verifies linear PCM length only after native end-of-stream. Realtime scheduling, drain, output-route replacement, compression trim and hardware capture remain prerequisites for an audible handoff. This work applies to authorized personal sources alone. Provider-managed streams have no admission to this path.

## Native integration gate

**NOT RUN** for native iOS/iPadOS, CarPlay, macOS, Android and Windows decoders, queues, real-time audio scheduling, hardware output, resampling, live Plex ranges, account state and verified offline cold starts. Test those paths on each target with known trim and independently captured output. Keep protected download identity checks separate. HE-AAC, more containers, chained streams, multichannel, large files, corruption and additional long-tail codecs remain open in the [codec audit](../CODEC_DEPENDENCY_AUDIT.md). This evidence contributes to [A01, A03, A04 and A17](../ACCEPTANCE.md) and [S01, S03, S04, S17 and S18](../SETTINGS_AND_PLAYBACK_SPEC.md). All remain subject to native release gates.
