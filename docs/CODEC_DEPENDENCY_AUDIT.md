# RevAMPed — codec, container, dependency, and acquisition audit

Research checked **2026-09-27**. This document supplements [Plex and audio research](PLEX_AND_AUDIO_RESEARCH.md), not an assertion that a playback engine already exists. Its acquisition record is [research/codecs/manifest.json](../research/codecs/manifest.json).

## 1. Decision in one page

RevAMPed should support **as many music codecs and listening use cases as practicable**, through both direct Plex streaming and offline downloads, with **native decoding first and evidence-driven open-source fallbacks**. The user's current library inventory prioritises qualification; it does **not** cap the long-term supported-format contract. “All codecs” means an explicit broad coverage roadmap across codec, container, profile, transport, and device—not an unsupported promise of perfect universal decoding or undocumented Plexamp internals.

The implementation must:

1. Inventory the authorised server's audio streams without changing the library. Count codec, container, profile, bit depth, sample rate, channels, file size, and uncommon variants. Preserve unknowns. Do not upload the inventory or music elsewhere.
2. Probe Apple decoding and demuxing on the actual iPhone, simulator, and Mac with representative authorised files. A registered format is only a candidate, not proof of correct playback.
3. Qualify required native paths, then add narrowly selected fallback libraries for demonstrated gaps. Keep one playback authority and one queue, even if several decoder adapters exist.
4. Keep downloaded original files when supported and wanted; explicitly describe any transcoded download. Never advertise a lossy transport as lossless because the source was FLAC.
5. Reverse engineer **observable interoperability behaviour** using public source and authorised requests: container bytes, Plex decisions, range responses, duration, seeking, timeline acknowledgements, and error semantics. Do not claim to reproduce private Plexamp codecs, DSP, sonic analysis, or proprietary services.
6. Retain exact source, hashes, build recipes, enabled components, notices, and runtime test evidence for each bundled native library.

**First-release playback gate:** true gapless playback **and** smart fades/manual crossfades must be implemented and verified for streaming and downloaded media. Wi-Fi-aware caching, bounded next-track prebuffering, and download quality defaulting to **Original / maximum available** with explicit lower server-supported choices are also required. See [settings and playback specification](SETTINGS_AND_PLAYBACK_SPEC.md). Codec selection must support these behaviours; successfully decoding isolated files is insufficient.

### What was actually done

| Work | Status | Evidence / limitation |
|---|---|---|
| Public upstream README, licence, headers, build configuration, and selected source inspection | **PASS** | Commit-pinned file URLs and SHA-256 hashes in the manifest |
| Complete source archives downloaded for ten research candidates | **PASS** | 28,956,284 bytes total, retained in ignored `.cache/codec-sources/`; none installed or bundled into apps |
| Release archive licence/build files inspected | **PASS** | Per-file archive hashes recorded separately from inspected upstream HEAD files |
| Native Core Audio registered-format enumeration on this Mac | **PASS** | macOS 27.2, build `26B5091g`, arm64; APIs returned success; raw results in manifest |
| Publisher signature verification / full supply-chain audit | **NOT RUN** | Recorded hashes establish acquired-byte identity, not independent publisher signature verification |
| Third-party library cross-compilation / XCFramework creation | **NOT RUN** | No application or codec binary built by this audit |
| Decode accuracy, gapless, streaming, offline, AirPlay, DAC, or CarPlay playback | **NOT RUN** | No audio sample was decoded or played by this audit |
| User-library codec inventory / authorised Plex playback | **NOT RUN** | No Plex credential or library access used |
| iOS 27.2 codec qualification | **NOT RUN** | Neither host enumeration nor SDK headers establish iOS behaviour |

The repository-relative archive paths are recorded in the manifest. Source archives and inspected HEAD files are retained in `.cache/codec-sources/` for review but intentionally excluded from git; immutable upstream URLs and measured hashes support restoration. Tracked artifacts are this audit, the manifest, and the read-only native research probe. The app's future approved dependency lock must be a separate implementation artifact.

## 2. Native Apple evidence—not an outdated generic codec list

### SDK declarations inspected

The selected Xcode path was `/Applications/Xcode-beta 2.app/Contents/Developer`. The inspected macOS and iPhoneOS SDK paths were **27.0**, not 27.2. See [toolchain baseline](TOOLCHAIN_BASELINE.md) for the complete toolchain state and runtime distinctions.

The macOS SDK's `CoreAudioBaseTypes.h` declares, among others, `kAudioFormatLinearPCM`, `kAudioFormatMPEG4AAC`, `kAudioFormatMPEG4AAC_HE`, `kAudioFormatMPEG4AAC_HE_V2`, `kAudioFormatMPEGLayer3`, `kAudioFormatAppleLossless`, `kAudioFormatFLAC`, and `kAudioFormatOpus`. Merely compiling those constants does not prove any particular file/profile can be decoded or remotely streamed.

`AudioFormat.h` documents `kAudioFormatProperty_DecodeFormatIDs` as the formats valid as converter input. `AudioFile.h` documents `kAudioFileGlobalInfo_ReadableTypes` and `kAudioFileGlobalInfo_AvailableFormatIDs`. These provide separate decoder and file-reader discovery; neither is an end-to-end AVPlayer guarantee.

Official entrypoints:

- [AudioFormatGetProperty](https://developer.apple.com/documentation/audiotoolbox/audioformatgetproperty(_:_:_:_:_:))
- [AudioFileGetGlobalInfo](https://developer.apple.com/documentation/audiotoolbox/audiofilegetglobalinfo(_:_:_:_:_:))
- [AVAudioFile](https://developer.apple.com/documentation/avfaudio/avaudiofile)
- [AVURLAsset](https://developer.apple.com/documentation/avfoundation/avurlasset)
- [Audio Converter Services](https://developer.apple.com/documentation/audiotoolbox/audio-converter-services)

### Actual host enumeration

A read-only Python `ctypes` call loaded the system AudioToolbox framework and invoked the documented APIs. This was not a Swift app, not a playback test, and not a change to system audio settings.

| Relevant result | Observed on this host | What remains unproved |
|---|---|---|
| Converter IDs | `lpcm`, `alac`, `.mp3`, `aac `, `aach`, `aacp`, `flac`, `opus`, and **`vorb`**, among others | Input profiles, malformed-file handling, sample accuracy, CPU, seek, gapless, and streaming |
| Ogg file type `Oggf` | Available format IDs `opus`, `flac`, **`vorb`** | Particular Ogg files, chained streams, multichannel mapping, pre-skip, and remote playback |
| FLAC file type `flac` | Format ID `flac` | Actual FLAC stream subsets and seek-table behaviour |
| AIFF `AIFF` | `lpcm` | Integer/float/endian variants under other AIFF-family types |
| WAVE-family | `WAVE`, `RF64`, `BW64`, `W64f` readers reported | Individual format variants, large-file offsets, remote access |
| M4A/MP4 types | AAC variants, ALAC, FLAC and other listed formats; MP4 also reported Opus | Actual combinations and each playback API's support |

**Do not hardcode “Vorbis always needs libvorbis on Apple platforms.”** The current Mac explicitly registers a Vorbis converter and Ogg reader. Conversely, do not infer that every iOS runtime, AVPlayer URL, or chained Ogg stream now works. Re-run enumeration and decode fixtures on each supported runtime.

Reproduce with `python3 research/codecs/probe_native_formats.py`. The [retained probe](../research/codecs/probe_native_formats.py) queries property `acif` with `AudioFormatGetPropertyInfo` followed by `AudioFormatGetProperty`; queries `afrf` with `AudioFileGetGlobalInfoSize` followed by `AudioFileGetGlobalInfo`; then queries `fmid` for each four-byte file-type ID. It reports OS/build/architecture, status codes, and four-character IDs, but no device identifiers or credentials. The complete observed arrays are in `native_runtime_enumeration` in the manifest. This Python utility reproduces the actual research method; the future application's capability probe belongs in Swift.

## 3. Coverage matrix: codec is not container

Every row below is a required **investigation and disposition**; none is a blanket supported claim. Mainstream and broad legacy music formats are a proactive compatibility objective even before they appear in the current library. A format present in the user's library cannot silently disappear from scope: qualify native playback, implement a justified fallback, verify a compatible server conversion, or explicitly report the remaining release limitation. Native Swift apps may use Swift-facing C/C++ decoder adapters: rewriting mature codec algorithms into pure Swift would add substantial correctness/performance risk without making the GUI more native.

| Encoded audio / common container | First path to qualify | Fallback candidate | Required edge cases / honest status |
|---|---|---|---|
| FLAC / native `.flac` | Core Audio local decode; separately native authenticated remote path | `libFLAC` | 16/24/32-bit subsets, 44.1–192 kHz and inventory extremes, seek tables absent, oversized metadata, ID3 prefixes, CRC failure, exact lossless samples |
| FLAC / Ogg or MP4 | Container reader and decoder together | `libogg` + `libFLAC`, or narrowly configured demuxer | Native `.flac` success does not establish Ogg-FLAC/MP4-FLAC; chained logical streams need explicit treatment |
| ALAC / M4A, MP4, CAF | Apple decode/demux | Selected FFmpeg ALAC + demuxer only if a genuine gap exists; Apple's public ALAC source is another separately audited candidate | Bit depth/channels, sample tables, edit lists, seek, truncation; M4A can instead contain lossy AAC |
| AAC-LC, HE-AAC, HE-AACv2 / MP4, M4A, ADTS | Apple decode/demux | FFmpeg native AAC decoder if needed; **no automatic FAAD2/FDK-AAC addition** | SBR/PS output-rate/channel changes, priming, MP4 edit lists, ADTS duration, LATM/LOAS if inventoried; lossy regardless of bitrate |
| MPEG audio Layers I/II/III / MP1, MP2, MP3 | Apple decode/demux; host registers all three | `libmpg123` or selected FFmpeg; other candidates require separate evaluation | Version/layer/bitrate combinations, CBR/VBR, Xing/VBRI/LAME delay/padding where applicable, ID3, free-format, corrupt frames, exact track boundary trimming |
| PCM integer/float / WAV, RF64, BW64, Wave64, AIFF/AIFC, CAF | Apple file services and explicit stream descriptions | `libsndfile` only for uncovered variants, or selected FFmpeg PCM + demuxer | Container versus sample representation; endian, signedness, channel mask, 24-bit packing, float NaN/Inf, >4 GiB sizes; AIFF-C is not automatically uncompressed |
| Opus / Ogg `.opus`, `.ogg` | Native Ogg+Opus probes | `libopusfile` + `libopus` + `libogg` | Opus pre-skip/end trim, output gain, R128 gain, 48 kHz decoding convention, seek pre-roll, chained links and channel maps; not lossless |
| Opus / WebM, Matroska, MP4 | Qualify demuxer independently | Selected FFmpeg demuxer + Opus decoder if inventoried | Supporting Ogg Opus does not provide WebM/MP4 support; codec delay/discard padding differ |
| Vorbis / Ogg | **Probe current native path first**, including the observed Mac registration | `libvorbisfile` + `libvorbis` + `libogg` | Granule positions, chained streams, mid-link parameter changes, comments, seek and final sample count; not lossless |
| WavPack / `.wv`, optional `.wvc` | Probe; no native success asserted | `libwavpack` | Lossless versus hybrid/lossy; correction file presence must be verified. A `.wv` extension alone cannot justify a Lossless badge. Test float, DSD-in-WavPack, multichannel, legacy mode if present |
| Monkey's Audio / `.ape` | Probe; no native success asserted | FFmpeg `ape`; alternatively separately audited Monkey's Audio SDK/SFB integration | File-version range, compression levels, seeking, corruption; SDK licence is not inherited from SFB's MIT label |
| Musepack SV7/SV8 / `.mpc`, `.mpp`, `.mp+` | Probe; no native success asserted | FFmpeg `mpc7` / `mpc8`; or a separately audited decoder-only Musepack build | Version-specific demux/decode, duration, seek tables, ReplayGain. SFB's combined Musepack package also brings encoder licensing |
| DSD / DSF `.dsf`, DSDIFF `.dff` | Treat as specialised source data; do not label ordinary output native DSD | SFB DSD decoders/conversion; FFmpeg DSD decoder + appropriate demuxer | DSD64/128/256 coverage is separate. SFB inspected DSD-to-PCM implementation accepts DSD64 only. DFF may contain compressed DST; it is not always raw DSD |
| WMA v1/v2, WMA Pro, WMA Lossless, WMA Voice / ASF `.wma`, `.asf` | Probe; no native success asserted | FFmpeg selected WMA decoder + ASF demuxer | Codec subtype matters; WMA is not one decoder. Lossless variant needs lossless validation. Protected content requires a supported authorised path, not an invented decryption workaround |
| True Audio / TTA | Broad lossless compatibility candidate; no native success asserted | Selected FFmpeg TTA or separately audited libtta/SFB adapter | PCM accuracy, bit depth/channels, seek metadata, corrupted blocks; current archive contains candidate implementation, not a validated integration |
| TAK | Broad lossless compatibility candidate; no native success asserted | Selected FFmpeg TAK decoder/demuxer, after pinned-source/component audit | Encoding profile/version, channels, duration/seeking, checksum handling, exact PCM; do not assert a proprietary encoder is needed to decode |
| Shorten / SHN | Broad archival-music compatibility candidate | Selected FFmpeg Shorten or audited SFB decoder | Old stream variants, embedded WAV metadata, seek-table presence/absence, finite resource limits; decoding does not guarantee random access |
| Speex / Ogg | Broad legacy speech/audio candidate | libspeex plus Ogg, or selected FFmpeg/SFB module | Narrow/wide/ultrawideband and framing; not required merely because Opus is supported |
| Multichannel AC-3 / E-AC-3 / DTS in supported containers | Explicit **experimental** music/surround packet; qualify Plex byte availability and native decoding first | Selected FFmpeg modules after per-codec/component audit | Channel layout/downmix, metadata, legal/licence and actual decoder-profile scope; do not claim Dolby Atmos/DTS:X object rendering or bitstream passthrough from base audio decode |
| Tracker/game audio: MOD/XM/IT/S3M, selected game formats | Explicit **experimental** packet only where Plex actually exposes playable bytes and identity | Audited focused tracker/game library or selected SFB/FFmpeg support | Subsongs, looping, finite duration, synthesis, embedded samples, CPU and sandboxing; not ordinary lossless music decoding; no blanket support claim |

### Coverage tiers and scheduling

- **Core release qualification:** PCM families, FLAC, ALAC, AAC-LC/HE variants, MPEG audio, Opus and Vorbis through both direct streaming and downloads; prioritise popular representations plus the user's actual library.
- **Broad compatibility programme:** WavPack, APE, Musepack, WMA variants, TTA, TAK, Shorten, DSD containers and applicable DST, unusual containers/chained streams and profile extremes. Investigate in parallel; mark each path planned, native-candidate, fallback-candidate, verified, or blocked with exact reasons. Do not drop a row because today's inventory lacks it. Needed library formats rise to release gates.
- **Experimental extension:** surround/object-related representations and tracker/game audio where Plex delivery is proven. Product and physical-output semantics must be defined before claiming support.

Support is earned per codec/container/profile/transport/platform tuple. “Perfect reverse engineering” is a quality goal, not a test result: use versioned observations, reference fixtures, fuzz/corruption cases, deterministic failures, and source-level review to make claims increasingly precise.

HLS is a delivery/playlist protocol, not a codec; M3U/M3U8, PLS, and CUE are playlist/index descriptions, not audio decoders. A CUE sheet may describe track regions in one file; preserving those boundaries is a queue/metadata responsibility as well as a seek test. An audio extension is never sufficient identification.

## 4. Exact source acquisitions

Full archive URLs and SHA-256 values are in the manifest. These are **research pins**, not a claim that each dependency belongs in the apps. Development HEAD files were inspected first; release archives were then downloaded and key files inspected independently. Do not conflate their hashes.

| Candidate archive downloaded | Release commit, where established | Licence finding from inspected files | Selection rule |
|---|---|---|---|
| [SFBAudioEngine 0.14.0](https://github.com/sbooth/SFBAudioEngine/tree/7dea577e74723a182189687ab84d962c4607c3d5) | `7dea577e74723a182189687ab84d962c4607c3d5` | Top-level MIT; dependencies retain their own licences | Integration spike, not automatic default package adoption |
| [FLAC 1.5.0](https://github.com/xiph/flac/tree/1507800de4b70e21be71f38caa0d9079d0bc6e45) | `1507800de4b70e21be71f38caa0d9079d0bc6e45` | `libFLAC`/`libFLAC++` Xiph BSD-style; tools/docs have different licences | Decoder library only if native path misses a requirement |
| [Opus 1.6.1](https://github.com/xiph/opus/tree/22244de5a79bd1d6d623c32e72bf1954b56235be) | `22244de5a79bd1d6d623c32e72bf1954b56235be` | BSD-style copyright terms; patent statements linked by upstream | Needed with fallback Opus decoding, not assumed from Ogg container alone |
| [opusfile 0.12](https://github.com/xiph/opusfile/tree/a55c164e9891a9326188b7d4d216ec9a88373739) | `a55c164e9891a9326188b7d4d216ec9a88373739` | Xiph BSD-style | Seek, chaining, header/output-gain and trimming wrapper; use app-owned transport callbacks |
| [Ogg 1.3.6](https://github.com/xiph/ogg/tree/be05b13e98b048f0b5a0f5fa8ce514d56db5f822) | `be05b13e98b048f0b5a0f5fa8ce514d56db5f822` | Xiph BSD-style | Ogg framing/container library; not a decoder |
| [Vorbis 1.3.7](https://github.com/xiph/vorbis/tree/0657aee69dec8508a0011f47f3b69d7538e9d262) | `0657aee69dec8508a0011f47f3b69d7538e9d262` | Xiph BSD-style | Link decoder/convenience reader, not unused encoder, if native probes require it |
| [WavPack 5.9.0](https://github.com/dbry/WavPack/tree/5803634a030e2a11dba602ba057b89cc34486c67) | `5803634a030e2a11dba602ba057b89cc34486c67` | BSD-style, three-condition text | Strong focused candidate when `.wv` actually exists |
| [FFmpeg 9.0.2](https://github.com/FFmpeg/FFmpeg/tree/946fcce07b6dcd0331c8cc609192aeff5e1924f8) | `946fcce07b6dcd0331c8cc609192aeff5e1924f8` (`n9.0.2`) | Baseline LGPL 2.1-or-later; optional GPL/version3/nonfree changes matter | A minimal demux/decode fallback for identified legacy gaps, not the whole default distribution |
| [libsndfile 1.2.2](https://github.com/libsndfile/libsndfile/tree/72f6af15e8f85157bd622ed45b979025828b7001) | `72f6af15e8f85157bd622ed45b979025828b7001` | LGPL 2.1 text; inspect selected source and transitive codecs | Uncommon file variants only if Apple services and existing dependencies are insufficient |
| [mpg123 1.33.7](https://www.mpg123.de/download/mpg123-1.33.7.tar.bz2) | Official tarball content hash recorded; **no asserted git mapping** | `COPYING` says LGPL v2.1, with per-file exceptions to inspect | MP3 decoding only when native qualification demonstrates need |

The mpg123 GitHub mirror HEAD was also inspected, but it must not be substituted for the official 1.33.7 tarball without a verified mapping. A GitHub “latest release” response is not necessarily the newest upstream release: it returned Opus 1.5.2 while the official [Opus downloads page](https://opus-codec.org/downloads/) and repository tags established 1.6.1. [FFmpeg's official downloads page](https://ffmpeg.org/download.html) established the 9.0.2 release; the annotated tag was resolved to its commit using `git ls-remote`.

Hash failures must stop acquisition. A moving tag, changed archive bytes, or upstream replacement is a dependency-update event, not a reason to rewrite expected hashes silently. GitHub-generated archive compression can change; resolve any mismatch using audited extracted-file/tree identity and publisher evidence, then record an intentional lock update.

### 4.1 SFBAudioEngine: attractive, but not free integration

The inspected 0.14.0 README and `Package.swift` establish useful facts:

- Swift/Objective-C interfaces; C11 and C++20 code; declared minimum macOS 11 / iOS 15 / tvOS 15. These old minimums do not prove compatibility with the current Swift concurrency mode or SDK 27.
- Player built around `AVAudioEngine` and `AVAudioSourceNode`; public decoder abstractions, PCM/DSD separation, region decoding, and DSD-over-PCM support.
- **“Only file URLs are supported.”** Its input model discusses file, buffer, and data sources. Native URLSession-backed ranged input is a RevAMPed integration project, not a feature to assume from `AudioPlayer.play(url)`.
- DSD-to-PCM source explicitly rejects rates other than DSD64. A broader “supports DSD” badge must not imply conversion support for DSD128/256.
- The default SwiftPM manifest has unconditional dependencies for broad format support, metadata, encoders, and utility libraries. It includes `CXXMonkeysAudio`, `CXXTagLib`, `CDUMB`, WavPack/Xiph binaries, Speex, plus LAME, Musepack, mpg123, libsndfile, and TTA binary packages.
- The README's LGPL notes call for dynamic linking for its listed LGPL dependencies. That is upstream integration guidance, not a substitute for reviewing the actual linked binaries, licence version, obligations, and distribution model. An MIT top-level label is not a licence for all transitive contents.

Spike acceptance: resolve and lock every transitive source/binary; verify each XCFramework checksum, slice, deployment target, signing, and notices; compile with the selected toolchain; demonstrate local gapless playback and cancellation; then prove the required bounded streaming-input path and two-source overlap for smart/manual fades, including cancellation and mixed-codec transitions. Measure binary size and compare an audited reduced integration against focused decoder adapters. Do not add SFB and a full FFmpeg distribution simultaneously without a concrete coverage/cost justification.

### 4.2 Focused Xiph / WavPack builds

Inspected source flags are useful **starting points**, not tested build recipes:

- FLAC 1.5.0 offers `BUILD_CXXLIBS`, `BUILD_PROGRAMS`, `BUILD_EXAMPLES`, `BUILD_TESTING`, `BUILD_DOCS`, `WITH_OGG`, and `BUILD_SHARED_LIBS`. Decide whether Ogg-FLAC is needed. Keep validation tools out of shipped apps; licence scope differs across repository components.
- Opus 1.6.1 offers `OPUS_BUILD_PROGRAMS`, `OPUS_BUILD_TESTING`, `OPUS_HARDENING`, architecture options, and newer optional features. Do not enable nonessential model/ML features merely because the release contains them; choose the tested standard music-decoding configuration. Do not invent a “decoder-only” switch without inspecting whether this release supplies one.
- opusfile 0.12's inspected release uses autotools and documents `--disable-http`. Its newer HEAD contains a CMake file that the inspected release archive does not. **Do not write a 0.12 CMake build by copying a HEAD-only instruction.** Prefer its callbacks with RevAMPed's credential-aware transport rather than a second HTTP/TLS stack.
- Vorbis separates `libvorbis`, `libvorbisfile`, and `libvorbisenc`; playback does not require shipping the encoder library. libogg supplies framing, not audio decoding.
- WavPack 5.9.0 offers `WAVPACK_BUILD_PROGRAMS`, `WAVPACK_ENABLE_LEGACY` (off by default), `WAVPACK_ENABLE_DSD`, thread and assembly options. The source inventory determines whether legacy and DSD support are needed. A correction-file capability needs its own two-object availability/download contract.

Do not strip upstream error checking or hardening to achieve a smaller binary. Performance tuning follows exact-output, corruption, and fuzz-regression evidence.

### 4.3 Minimal FFmpeg alternative

FFmpeg is a plausible way to avoid separate wrappers for APE, Musepack, DSD containers, and WMA. It is not evidence that Plexamp ships the same build or that its private integration can be copied.

Inspected source identifies APE in `libavcodec/apedec.c` (not `ape.c`), Musepack in `mpc7.c` / `mpc8.c`, DSD in `dsddec.c`, and distinct WMA decoders. The inspected APE/Musepack/DSD/WMA-lossless files carry LGPL-style headers; the exact selected build still requires a component-level review. `LICENSE.md` explicitly documents baseline LGPL 2.1+, optional GPL parts, `--enable-version3`, and the “nonfree and unredistributable” outcome for incompatible selections.

The pinned `configure` declares the following controls. This is a proposed shape, **not a command that has been built or qualified**:

```text
--disable-autodetect
--disable-everything
--disable-programs
--disable-doc
--disable-network
--disable-gpl
--disable-nonfree
--disable-version3
--enable-avcodec
--enable-avformat
--enable-avutil
--enable-decoder=<explicit required audio decoder allow-list>
--enable-demuxer=<explicit required container allow-list>
--enable-parser=<only proven necessary parsers>
```

The build owner supplies verified Apple cross-compile/sysroot/architecture/minimum-OS/linkage flags and checks which umbrella libraries remain enabled. Disable unused device, filter, resampler, scale, encoder, muxer, hardware, and executable components as appropriate; never assume `--disable-everything` means no libraries. Enable a resampler only if the chosen architecture actually delegates conversion to it. Custom AVIO callbacks can keep HTTP and credentials in URLSession; file-protocol needs depend on the adapter. Required decoder internal helpers may be selected automatically and belong in the final audit.

Create allow-lists from actual `configure --list-decoders`, `--list-demuxers`, and generated configuration output for the pinned source, not names guessed from file extensions. Likely investigations include `ape`, `mpc7`, `mpc8`, `wmav1`, `wmav2`, `wmapro`, `wmalossless`, `wmavoice`, and appropriate DSD variants; do not enable all of them unless the coverage plan calls for them. DFF/DST must be researched separately rather than inferred from a DSF decode.

Record `avcodec_configuration()` / `avcodec_license()` (and the corresponding other library identities), exported decoder/demuxer lists, linked objects, transitive licences, and binary sizes. There is no universal statement that “FFmpeg is GPL” or “FFmpeg is LGPL”; the selected build decides. Personal use is not a reason to lose dependency provenance. Static versus dynamic linkage, any relinking/source obligations when conveying binaries, signing, and future distribution must be resolved for the actual build; do not claim a dynamic `.framework` alone satisfies every obligation.

## 5. Acquisition and Apple packaging contract for implementation

The shared audio owner must create a reproducible dependency acquisition/build packet before importing third-party code into app targets.

1. **Select:** tie each dependency to a missing tested capability and approved formats. Keep research candidates separate from enabled runtime dependencies.
2. **Pin:** choose a reviewed release commit or official release tarball; record SHA-256, upstream URL, licence files, patch list, and security review date. Pin transitive SwiftPM revisions and binary target checksums. No `main` branch dependencies or download-and-execute installers.
3. **Acquire:** HTTPS download into a project-managed ignored cache; fail on missing/mismatched hash. Validate archive paths before extraction. Do not install global packages or replace the user's existing toolchain merely to run a codec spike.
4. **Verify:** inspect publisher signatures where supplied, source mapping, licence scope, build-system versions, generated source, assembly, optional network/model downloads, and all binaries' origin. Preserve the distinction between verification performed and deferred.
5. **Build slices:** iPhoneOS arm64, iPhoneSimulator arm64, macOS arm64. Add x86_64 simulator/Mac only if the actual target SDK and intended hardware support/need it; do not promise Intel support from a generic “universal” label. Device arm64 and simulator arm64 are different platform slices.
6. **Package:** use Xcode-supported XCFramework/static-library or framework packaging, module maps, stable C/Objective-C boundary, and correct platform/deployment metadata. Do not `lipo` device and simulator arm64 together. Swift package wrappers should expose only the required decoder API.
7. **Isolate:** C/C++ decoder objects have explicit ownership, open/read/seek/close/error semantics, and cancellation; avoid unsound blanket `@unchecked Sendable`. The control-plane actor owns the session while decoding and realtime rendering obey separately designed thread/queue rules.
8. **Render:** no network, blocking locks, allocation-heavy parsing, synchronous actor hops, filesystem access, or UI calls in realtime audio callbacks. Feed bounded buffers from workers. Measure underruns, backpressure, maximum memory, seeking latency, and cancellation.
9. **Inspect artifacts:** platform slices, minimum OS, linked dependencies, symbol visibility, checksums, notices, licences, size, and code signing. Record exact commands and outputs, not “Xcode should handle it.”
10. **Qualify:** run native and fallback fixtures against the same coverage matrix on required platforms; test real device route/background behaviour; approve the runtime dependency lock only after the packet passes.

No encoder is inherently required just to play or download an original audio file. Server transcoding also does not require bundling a client encoder. Add client conversion only when a product requirement justifies its quality, power, storage, and licence cost.

## 6. Streaming and offline are transport contracts, not extra codecs

### Byte source abstraction

The decoder consumes a bounded byte-source interface with known/unknown length, seekability, read-at/forward-read behaviour, close/cancellation, and typed errors. It must distinguish “data not here yet” from EOF and corruption. A partially downloaded file is not complete merely because its current length equals the decoder's read offset.

URLSession owns credentials, TLS, redirects, backoff, range requests, and account isolation. Validate expected content range and entity identity; do not concatenate bytes from changed server media or mix different transcode sessions. Handle servers ignoring `Range`, 401/403, 404, 416, disconnect mid-packet, retry exhaustion, and remote-to-local connection changes. Retry policies must not create endless decoder loops. Keep tokens out of decoder errors, diagnostic URLs, and metadata caches.

Native remote playback, native local decoding, and custom-decoder input have different authentication and lifecycle mechanics. Choose a tested public integration path; do not assume an undocumented AVURLAsset header option works forever. SFB's file-only player can consume validated offline files immediately in an implementation, but progressive streaming still needs a designed adapter.

### Download object truth

Store source identity, selected media/part/stream, original versus converted representation, source and stored codec/container, expected and received bytes, entity validator when present, integrity evidence, completion state, and required sidecars. Persist credential references rather than URLs containing secrets. A file becomes playable offline only after the representation has enough verified structure/data for the promised operation; “download complete” means the full selected object is durable and validated.

For transcoded downloads record actual decoded stream properties of the stored representation. Retain original source properties separately. Resume only when server entity/session semantics permit it; otherwise restart visibly without corrupting the existing playable file. HLS segments require an explicit retention/lifecycle strategy, not an assumption that caching one URL is an offline download.

Original/maximum available is the default requested download representation; selected lower-quality choices must come from verified server capabilities and name the actual stored codec/bitrate or quality tier. A server refusing original access is a visible capability/result, not permission to silently label a conversion Original. User-pinned offline downloads, automatic Wi-Fi cache, and short-lived next-track prebuffer are distinct policies and quotas. Wi-Fi-only caching must respond to connectivity changes and avoid cellular fetching without the corresponding preference. Bounded prebuffering must not turn every queued album into an unrequested permanent download.

Test disk full, cancellation, process death, device lock, network switching, changed media, logout/account change, and playback while another download runs. Use a temp-to-final atomic move and transactional manifest transition. Eviction must not delete actively leased media or user's explicitly pinned downloads unexpectedly. iOS background scheduling is not guaranteed continuous execution.

## 7. Probe and acceptance matrix

For every supported codec/container/profile path, record input fixture hash and rights/source, OS and build, physical/simulator, native or fallback adapter, dependency/config identity, measured decoded stream, route, processing, and result. Include the inventory's rare variants, not just convenient stereo examples.

### Decode and seek

- Open by actual stream/container identification; correctly reject misleading extensions and MIME types.
- Decode full file; detect truncated/corrupt packets and boundedly fail. Exercise zero-length, oversized tags/chunks, metadata-only content, and hostile size/offset arithmetic.
- Lossless decode: compare sample count, channel mapping and appropriately canonicalised integer PCM against independently generated/reference output with resampling/DSP/dither disabled. Do not hash differently packed buffers and call differences audio corruption.
- Lossy decode: verify duration, priming/padding trim, channel mapping and tolerance-based reference output. Different standards-compliant floating-point implementations are not required to produce byte-identical PCM.
- Seek to beginning, near end, exact EOF, repeated random positions and unavailable ranges; check audible and timestamp alignment. Cancellation of a seek must not publish old audio into the new queue entry.
- Ogg: chain transitions, serial numbers, pre-skip, gain and last-page trimming. MP3/AAC: encoder delay/padding/edit-list cases. WavPack: correction file missing or mismatched. DSD: conversion limits, filter/level behaviour and sample-rate reporting.

### Gapless and playback continuity

- Use a known continuous signal split into adjacent tracks with documented encoder trim; inspect rendered PCM boundary and sample counts. Listening alone and “queue advances quickly” are insufficient.
- Test same format/rate, different bit depth, mixed rate, mixed codec, tiny tracks, repeated tracks, seek near boundary, offline/remote mixtures, and loss of connectivity while preparing the next item.
- Keep gapless scheduling, crossfade, loudness normalisation, EQ, and route sample-rate policy distinct. Crossfade is not gapless proof. Trimming twice causes missing samples; no trimming causes silence/overlap.
- Smart/manual fades are a first-release requirement, not an optional replacement for gapless. Implement adjacent decoder preparation with two overlapping PCM sources, explicit timing/envelopes and bounded next-track buffering under one playback authority. Qualify each selected engine's real scheduling/mixing capability; an engine's single-file API or “gapless” README is not proof of crossfade support.
- Define smart transition inputs and fallbacks honestly: use available trusted metadata or locally measured audio features; missing beat/tempo analysis cannot be described as Plexamp's proprietary smart-fade algorithm. Silence trimming, loudness changes and fade decisions must be deterministic/testable and respect the selected album-continuity mode.
- Measure overlap output for clipping, abrupt gain change, excess silence and accidentally dropped/repeated samples. Exercise stream-to-stream, file-to-file, stream-to-file, file-to-stream, network stall, decode failure, late next-track availability, seek, skip, repeat and user queue edit during an active fade. Failure falls back according to the documented mode without corrupting queue identity or reporting two active tracks inconsistently.
- Report when route reconfiguration or incompatible graphs prevent a seamless boundary. Do not promise sample-exact gaplessness across arbitrary physical output changes.

### Platform and output

- iPhone: background/lock screen, interruptions, route removal, Bluetooth, AirPlay where available, wired/USB DAC, CarPlay queue/commands, media-services reset, low power/thermal behaviour, and download concurrency.
- Mac: default/specific output device changes, sleep/wake, multiple app windows sharing one playback coordinator, USB DAC disappearance, sample-rate changes, and system-volume interactions.
- Simulator: UI, fixtures, state transitions and much integration logic; **not** proof of physical DAC fidelity, Bluetooth, CarPlay hardware, battery cost, or lossless output.
- DSD-over-PCM is an encoded transport requiring a compatible endpoint and an unmodified qualifying route; never feed DoP through arbitrary gain, EQ, resampling, or crossfade. DSD-to-PCM conversion must be labelled conversion. Do not equate a decoded PCM sample rate with DAC hardware behaviour.

### Quality display

Present independently: **source** (`FLAC · 24-bit/96 kHz` if verified), **delivery** (`Original` / actual converted representation), **processing** (normalisation/EQ/crossfade/resampling), and **output** (known route/device properties or `Unknown`). Never infer Bluetooth end-to-end fidelity from source properties. The application should expose useful truth without overwhelming its main listening surface with implementation details.

## 8. Protocol reverse-engineering packet

Use public Plex documentation and open-source client implementations as hypotheses. Record repository revisions and licences when code is copied; reading a client implementation does not make undocumented endpoints supported contracts. Parent protocol research owns the concrete endpoint inventory.

For the user's authorised server, capture sanitised, versioned observations of:

1. Library stream/container metadata versus actual file headers and the selected part.
2. Playback decision and selected direct-play/direct-stream/transcoded representation. Record actual codec/container; labels alone are insufficient.
3. Authenticated request/redirect/range/EOF semantics on local, remote, and relay connections where available. Never disclose tokens in fixtures.
4. Timeline and queue observations correlated with one local playback command ID; naturally generated progress reports are explicit integration side effects.
5. Seek/stop/disconnect/transcode cleanup behaviour, bounded retries, and server-version capability changes.
6. Original/downloaded bytes versus a authorised original reference where accessible; server-reported hashes are evidence with provenance, not automatically trusted integrity proof.

Differentially compare native and fallback decoders on the same authorised bytes. Distinguish a protocol failure from missing demuxing, decoder failure, bad metadata, unavailable media, and output-route limitations. Preserve minimal repro fixtures and expected results. Do not scrape closed assets, defeat access controls, impersonate entitlement availability, or claim private Sonic Adventure/DSP parity because a public library contains similar terms.

## 9. Next implementation packet and exit criteria

**Owner:** shared audio/core agent; iOS and macOS orchestrators consume the same capability model and decoder-selection decisions.

**Inputs:** this audit, Plex research, architecture, selected SDK/runtime baseline, authorised library inventory, rights-cleared fixture set, and one playback-coordinator contract.

**Deliverables:** capability enumerator/decoder fixture harness; coverage report; native-versus-fallback ADR; minimal source/build lock; any required adapters; quality/provenance model; offline representation rules; measured gapless and failure-recovery evidence. Do not start both platform teams independently importing different decoder stacks.

**Exit:** every inventoried required representation has a tested path or an explicit unresolved gate; chosen dependencies are reproducible/licensed/packaged for required slices; decoder tests and bounded failures pass; physical-device output claims are supported by physical-device evidence. If iOS 27.2 runtime or a physical route is unavailable, label that qualification **BLOCKED**, not passed by an iOS 27.0 simulator or macOS enumeration.
