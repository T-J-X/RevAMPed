---
name: revamped-ffmpeg-transport
description: Reproduce RevAMPed FFmpeg seek, pipe and sample boundary failures, qualify a decoder change, or verify four independent synthetic reference reports. Use for transport diagnostics and evidence review.
---

# FFmpeg transport

Use this with [audio fidelity](../revamped-audio-fidelity/SKILL.md). The [transport study](../../../docs/cloud/CODECS.md) defines the measurements. Use a private, empty output directory outside the checkout. Only deterministic synthetic fixtures belong in these tools.

## Start with the system tool

1. Record the source tree, FFmpeg and ffprobe versions, build configuration, Swift compiler, architecture and process exits. Commands below run from the repository root. Set `out` to the absolute path of the new private directory. Stop if it is unset, relative, linked or nonempty.
2. Run `python3 -B scripts/verify-codecs.py --json "$out/stock.json"`. Check the reported scope and tool facts. A missing prerequisite blocks the measurement.
3. Run `python3 -B scripts/verify-codecs.py --require-all-paths --json "$out/strict.json"` separately. Preserve a failing exit. An ordinary baseline pass can coexist with strict failures.
4. Validate with `python3 -B tests/verify-codec-receipt.py "$out/stock.json"`. Run `python3 -B tests/verify-codec-routes.py "$out/stock.json" > "$out/routes.json"` on a compatible Linux host. Repeat with `--compare "$out/routes.json"` and a different output file. An explicit recovery route is separate evidence.

## Diagnose a discrepancy

- Compare both encoded parts by digest. For a file compare input-side `-ss` against the same decoder's full sequential suffix, including its raw tail. Count frames with the actual channel stride. Keep the signal test and the exact byte comparison. Record the first changed frame, length, exit and any seek refusal. A decoder may continue from zero.
- For forward-only input use stdin from the first byte. Compare the whole output. Reopening a temporary file would change the transport. Track rejection before PCM, failure after a prefix, short success and missing final trim separately.
- Use input and output seeks, packet timestamps, encoder priming, index layout and `atrim=start_sample` as diagnostic controls. Keep authored silence. Never search for an offset to turn a failure into a pass.
- For Plex recovery require the same authorized representation and stable validator. Discard untrusted prefixes and abort on cancellation, source replacement or exhausted byte budget. Never concatenate bytes from two representations.

## Evaluate a change

Use the [pinned offline build procedure](../../../docs/cloud/CODECS.md#reproduce-the-four-reports) only with separately reviewed local inputs. Compare upstream and patched builds using the same encoder and stock receipt. Run `python3 -B tests/verify-ffmpeg-study.py "$out/stock.json" "$out/strict.json" "$out/upstream.json" "$out/patched.json"`. Preserve each process exit, hashes, failures and remaining Apple gates. Keep builds, caches and temporary streams out of Git. Do not install or link the study into either app.

Consult the official [seek options](https://ffmpeg.org/ffmpeg.html), [protocols](https://ffmpeg.org/ffmpeg-protocols.html), [muxers](https://ffmpeg.org/ffmpeg-formats.html), [sample filters](https://ffmpeg.org/ffmpeg-filters.html#atrim) and [licensing notes](https://ffmpeg.org/legal.html). Check the exact release source when the online manual describes a newer build.
