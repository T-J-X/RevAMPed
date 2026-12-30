---
name: revamped-codec-qualification
description: Qualify codecs and containers for RevAMPed lossless, lossy, multichannel and long-tail playback. Use when adding an authorized format, debugging gapless trim and layouts, assessing decoder dependencies or reviewing a fidelity claim.
---

# Codec qualification

Start with [audio fidelity](../revamped-audio-fidelity/SKILL.md), the [dependency audit](../../../docs/CODEC_DEPENDENCY_AUDIT.md) and the [measured matrix](../../../docs/cloud/CODECS.md). Check the codec, profile, container, bit depth, sample rate, channel layout, stream identity and delivery method independently. Identify the actual backend and platform. A suffix, tag or build flag alone is insufficient.

## Choose the correct oracle

- Generate asymmetric non-musical channel probes, impulses, low bits, deliberate zeros, unequal part lengths and incomplete final blocks. Independently pack integer PCM. Compare every channel and sample, both edge windows, source and presentation counts and the exact split on a continuous clock. Keep the original byte stream immutable.
- For lossy codecs compare source quality separately from exact same-decoder timing. Keep raw frames, skip and discard evidence, valid frames and presented output. Apply a justified edit only once. Do not infer trim from silence.
- Test sequential read, random access, forward-only delivery, range restart, late error, cancellation, skip, pause, repeated occurrences and replacement of a saved copy. Use [FFmpeg transport](../revamped-ffmpeg-transport/SKILL.md) for the reference CLI. A partial decode cannot certify an offline original.

## Select family controls

| Family | Additional controls |
| --- | --- |
| WAV, AIFF, linear PCM and CAF | Check endianness, signed packing, valid vs stored bits, channel order, interleaved and planar storage, fractional frame tails and 24-bit low bits. |
| [FLAC](https://www.rfc-editor.org/rfc/rfc9639.html) | Exercise short and long blocks, a partial last block, absent and sparse seek tables, independent native FLAC and Ogg FLAC framing. |
| ALAC in M4A or [CAF](https://developer.apple.com/library/archive/documentation/MusicAudio/Reference/CAFSpec/CAF_spec/CAF_spec.html) | Vary edit lists, priming, final valid frames, data and packet table order. Validate positive lengths and extents. A consistent byte total can still hide a wrong packet boundary. |
| [WavPack](https://www.wavpack.com/) and [TTA](https://tta.sourceforge.net/en/tta-format-description/) | Verify correction stream identity for hybrid WavPack. Test TTA frame checksums, seek offsets and a short final frame. |
| MP3 and [AAC](https://developer.apple.com/documentation/quicktime-file-format/appendix_g_audio_priming_handling_encoder_delay_in_aac) | Check reservoir history, Xing or Info presence, untagged streams, edit lists, priming and stateful noise substitution. Separate ADTS, AAC-LC and HE-AAC. No fixed trim or universal preroll. |
| [Vorbis](https://xiph.org/vorbis/doc/Vorbis_I_spec.html) and [Opus](https://www.rfc-editor.org/rfc/rfc7845.html#section-4.6) | Vary overlap, initial timestamp, chained links, granules and end trimming. Distinguish Opus pre-skip from the recommended 80 ms seek preroll where available. |
| APE, Musepack, TAK, Shorten, ASF/WMA, trackers, DSF, DFF and DST | Separate format variants, missing indexes, decoder limits, licensing and any DSD conversion. Record unsupported cases. Validate each independently before a compatibility claim. |
| AC-3, E-AC-3, JOC, DTS and other immersive formats | Use [spatial audio](../revamped-spatial-audio/SKILL.md). Distinguish the base stream, object metadata, downmix, negotiated decoder and actual output. |

## Decide what may ship

Record the exact row, backend, tool and SDK versions, expected and actual counts, first mismatch and unresolved gate. Distinguish direct delivery, explicit remux, disclosed transcode and unsupported playback. Use synthetic inputs in the cloud. Real purchases and Plex require separate authorization and native testing. A grant to play does not grant storage or export. Exclude protected services from custom processing, crossfade and offline storage. Review dependency provenance, configuration, licences and notices before linking anything. Keep unverified formats out of compatibility claims.
