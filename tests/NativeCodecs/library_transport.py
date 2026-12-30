"""Additional synthetic files for the isolated FFmpeg study. No paths from a media library."""
import hashlib
import json
import re
from fractions import Fraction
from pathlib import Path
import runpy
import struct
import zlib

# Independent expected packet spans for the C helper. Include the slowest
# zero clamp at 24 kHz and both variants with 576 samples per packet.
HISTORY = {8000: 9, 11025: 12, 12000: 14, 16000: 23, 22050: 88, 24000: 258,
           32000: 8, 44100: 11, 48000: 12}


def noise(rate, frames, channels=2):
    """Uninterrupted, non-repeating sparse, dense and correlated spans."""
    seed, history, data = [1937, 314159], [[0] * 5 for _ in range(2)], bytearray()
    for frame in range(frames):
        block = 4 * frame // rate
        values = []
        for channel in range(channels):
            seed[channel] = 48271 * seed[channel] % 2147483647
            history[channel][frame % 5] = seed[channel] - (1 << 30)
            value = sum(history[channel]) // 5
            if block in (0, 1, 2, 5, 8, 9, 10, 13, 18, 19, 22, 23, 24):
                value >>= 12
                if frame % (197 + 6 * channel) == 0:
                    value += (seed[channel] - (1 << 30)) // 3
            elif block in (4, 7, 14, 20, 27) and channel == 1:
                value = values[0] // 2 + value // 64
            if frame in (rate + 32 + channel, 4 * rate + 211 + channel, frames - 991 + channel):
                value = (1 if channel else -1) * (1 << 30)
            values.append(value)
            data.extend((value >> 8).to_bytes(3, "little", signed=True))
    return bytes(data)


def cover_bytes():
    """A single flat 16 by 16 RGB PNG, with no external resource or profile."""
    def chunk(name, data):
        return struct.pack(">I", len(data)) + name + data + struct.pack(">I", zlib.crc32(name + data))
    pixels = (b"\0" + bytes([43, 76, 151]) * 16) * 16
    header = struct.pack(">2I5B", 16, 16, 8, 2, 0, 0, 0)
    return b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", header) + chunk(b"IDAT", zlib.compress(pixels)) + chunk(b"IEND", b"")


def top_level_boxes(data, require):
    """Only the small muxer's finite top-level boxes are in scope."""
    boxes, offset = {}, 0
    while offset < len(data):
        require(len(data) - offset >= 8, "short-movie-header")
        size, kind = struct.unpack_from(">I4s", data, offset)
        require(8 <= size <= len(data) - offset, "movie-size")
        if kind in (b"moov", b"mdat"):
            require(kind not in boxes, "duplicate-movie-box")
            boxes[kind] = offset
        offset += size
    require(len(boxes) == 2, "missing-movie-box")
    return boxes


def mpeg_marks(rate, frames, skip):
    per_packet = 1152 if rate >= 32000 else 576
    first = HISTORY[rate] * per_packet - skip
    return sorted({center + delta for center in (first, first + per_packet) for delta in (-1, 0, 1)}
                  | {1, rate + 37, frames - 1, frames - 1837})


def verify_short_padding(data, log, frames, require):
    """Catch the pinned muxer's loss of the preceding packet's partial end trim."""
    tag = max(data.find(b"Xing", 0, 512), data.find(b"Info", 0, 512))
    require(tag >= 0 and len(data) > tag + 144, "missing-mpeg-tag")
    flags = int.from_bytes(data[tag + 4:tag + 8], "big")
    count = int.from_bytes(data[tag + 8:tag + 12], "big")
    packed = int.from_bytes(data[tag + 141:tag + 144], "big")
    delay, end = packed >> 12, packed & 4095
    durations = [int(n) for n in re.findall(rb"encoder ->[^\n]*?\bduration:(-?\d+)", log)]
    require(flags == 15 and count == len(durations) == 149 and durations[-2:] == [570, 0]
            and sum(durations) - 1105 == frames == 84137, "encoder-packet-count")
    require(delay == 576 and end == 1105 and count * 576 - delay - end == frames + 6,
            "encoder-tag-changed")


def exercise(root, decoder, env, study, require):
    """Use each file's own independent raw sequential oracle, including the last sample."""
    proof = runpy.run_path(str(Path(__file__).resolve().parents[2] / "scripts/verify-codecs.py"))
    proof["CHILD_ENV"].update(env)
    try:
        return measure(root, decoder, study, require, proof)
    except proof["Failure"]:
        # run_path creates a distinct exception type. Report failures through
        # the caller's fixed-code channel without including paths or stderr.
        require(False, "library-proof-refused")


def measure(root, decoder, study, require, proof):
    run, sha, decode = (proof[key] for key in ("run", "sha", "decode"))
    ffmpeg, protocol = proof["FFMPEG"], proof["ALLOW"]
    totals = dict(mp3=0, covers=0, movies=0, seeks=0, pipes=0, emptyPipes=0, reopened=0,
                  invalidTags=0, invalidTagRawSeeks=0, invalidTagRawPipes=0)
    evidence = hashlib.sha256()
    aac = {}

    def compare(name, path, case, source, frames, marks, group, picture=False, trailing=False):
        context = study["probe"] = dict(case=name, frames=frames)
        require(0 < path.stat().st_size <= 2 * 1024**2 and not path.is_symlink(), "library-size")
        original = path.read_bytes()
        metadata = json.loads(run("ffprobe", "-v", "error", *protocol, "-show_packets",
                                  "-show_streams", "-show_format", "-of", "json", path))
        streams = metadata["streams"]
        audio = [s for s in streams if s["codec_type"] == "audio"]
        require(len(audio) == 1 and len(streams) == 1 + int(picture), "library-stream-count")
        stream = audio[0]
        require(stream["codec_name"] == case.codec and int(stream["sample_rate"]) == case.rate
                and stream["channels"] == case.channels
                and int(metadata["format"]["size"]) == len(original), "library-stream")
        if picture:
            video = next((s for s in streams if s["codec_type"] == "video"), None)
            require(video and video["codec_name"] == "png" and video["disposition"]["attached_pic"] == 1
                    and not video["disposition"].get("timed_thumbnails"), "library-cover")
        if case.container == "m4a":
            boxes = top_level_boxes(original, require)
            require((boxes[b"moov"] > boxes[b"mdat"]) == trailing, "movie-layout")
            if group == "movies":
                require(len(original) > 65536 and (not trailing or boxes[b"moov"] > 65536), "short-movie")
        packets = [p for p in metadata["packets"] if p["stream_index"] == stream["index"]]
        duration = int(stream["duration_ts"]) * Fraction(stream["time_base"]) * case.rate
        require(duration.denominator == 1, "library-timescale")
        side = [item for packet in packets for item in packet.get("side_data_list", [])]
        skip = sum(item.get("skip_samples", 0) for item in side)
        discard = sum(item.get("discard_padding", 0) for item in side)
        stride = 4 * case.channels
        raw = decode(path)
        require(len(raw) % stride == 0 and len(raw) > 0, "library-alignment")
        invalid = group == "invalidTags"
        if case.codec == "mp3":
            packet_frames = 1152 if case.rate >= 32000 else 576
            # These fixtures use this exact encoder and muxer. Do not infer
            # this skip for other recordings from their length or codec.
            scale = Fraction(stream["time_base"]) * case.rate
            require(duration == len(packets) * packet_frames and skip == 1105 and discard >= 0
                    and all(int(p["pts"]) * scale == i * packet_frames
                            and int(p["duration"]) * scale == packet_frames for i, p in enumerate(packets))
                    and sum(x.get("skip_samples", 0) for x in packets[0].get("side_data_list", [])) == 1105,
                    "library-packet-count")
            facts = {"duration": int(duration), "skip": skip, "discard": discard}
            if invalid:
                # A file declaring six extra samples must still fail the original
                # length check. Compare its raw suffixes in a separate count.
                require(case.rate == 12000 and frames == 84137 and skip == 1105 and discard == 576
                        and duration - skip - discard == len(raw) // stride == frames + 6, "encoder-mismatch")
                try:
                    proof["check_timing"](case, frames, facts, len(raw) // stride)
                except proof["Failure"] as failure:
                    require(str(failure) == "mp3-delay-or-padding", "wrong-timing-refusal")
                else:
                    require(False, "accepted-incorrect-mp3-tag")
            else:
                proof["check_timing"](case, frames, facts, len(raw) // stride)
                require(len(raw) == frames * stride, "library-mp3-raw-length")
            if marks is None:
                marks = mpeg_marks(case.rate, frames, skip)
        elif case.lossless:
            require(duration == frames and len(raw) == frames * stride
                    and raw == b"".join(b"\0" + source[i:i + 3] for i in range(0, len(source), 3)), "library-alac")
        else:
            # Default MP4 movie time can round to milliseconds. Keep the full
            # raw oracle and record the difference. Do not invent a trim.
            require(case.codec == "aac" and stream.get("profile") == "LC" and skip == 1024 and discard == 0
                    and abs(duration - frames) <= (0 if picture else (case.rate + 999) // 1000)
                    and frames <= len(raw) // stride < frames + 1024, "library-aac-timing")
            require(name not in aac, "library-aac-duplicate")
            aac[name] = dict(sampleRate=case.rate, sourceFrames=frames, durationFrames=int(duration),
                             rawFrames=len(raw) // stride, skip=skip, discard=discard)
        require(decode(path, decoder=decoder) == raw, "library-sequential")
        require(marks and len(set(marks)) == len(marks), "library-duplicate-mark")
        for mark in marks:
            context["targetFrame"] = mark
            require(0 <= mark < frames and decode(path, seek=mark / case.rate, require_seek=True,
                    decoder=decoder) == raw[mark * stride:], "library-input-seek")
            totals["invalidTagRawSeeks" if invalid else "seeks"] += 1
        del context["targetFrame"]
        forward = decode(data=original, decoder=decoder)
        if trailing:
            # This pinned CLI returns success and zero PCM after reading the
            # late index from a pipe. Classify it explicitly as unsupported.
            require(forward == b"" and decode(data=original) == b"", "movie-pipe-changed")
            totals["emptyPipes"] += 1
            require(path.read_bytes() == original and decode(path, decoder=decoder) == raw, "movie-reopen")
            totals["reopened"] += 1
        else:
            require(forward == raw, "library-pipe")
            totals["invalidTagRawPipes" if invalid else "pipes"] += 1
        require(path.read_bytes() == original, "library-changed")
        evidence.update(json.dumps([name, frames, int(duration), skip, discard, marks, sha(source),
                                    sha(original), sha(raw), sha(forward)], separators=(",", ":")).encode())
        totals[group] += 1
        path.unlink()
        del study["probe"]

    path = root / "compression.bin"
    for rate in HISTORY:
        for channels in (1, 2):
            # Keep the original failing length. Also exercise the next
            # one-sample final packet, where this muxer writes a valid trim.
            frames = 7 * rate + 137 + (7 if rate == 12000 else 0)
            source = noise(rate, frames, channels)
            case = proof["Case"]("mp3", "mp3", rate, 24, channels, "libmp3lame")
            variants = [("32k" if rate >= 32000 else "8k", True, None)]
            if channels == 2 and rate in (44100, 48000):
                nine = [rate // 25, rate // 3 + 17, rate + 37, rate * 2 + 93, rate * 3 + 59,
                        rate * 4 + 211, rate * 5 + 1, rate * 6 + 777, frames - 1837]
                for quality in ("vbr4", "32k", "48k"):
                    variants.extend([(quality, True, nine), (quality, False, [nine[i] for i in (2, 3, 5, 7)])])
            for quality, reservoir, marks in variants:
                mode = ("-q:a", "4") if quality == "vbr4" else ("-b:a", quality)
                name = f"{case.name}-{quality}-{int(reservoir)}-{'edge' if marks is None else 'long'}"
                encode = ("-f", "s24le", "-ar", str(rate), "-ac", str(channels), "-i", "pipe:0",
                          "-map", "0:a:0", "-threads", "1", "-fflags", "+bitexact", "-map_metadata", "-1",
                          "-c:a", "libmp3lame", "-ar", str(rate), "-ac", str(channels), *mode, "-reservoir",
                          str(int(reservoir)), "-write_xing", "1", "-f", "mp3", "-protocol_whitelist", "file", path)
                if rate == 12000:
                    shorter = noise(rate, 84137, channels)
                    study["probe"] = dict(case=name + "-bad-tag", frames=84137)
                    result = proof["completed"](*ffmpeg, "-debug_ts", "-v", "verbose", *encode, data=shorter)
                    require(result.returncode == 0, "encoder-trace")
                    verify_short_padding(path.read_bytes(), result.stderr, 84137, require)
                    compare(name + "-bad-tag", path, case, shorter, 84137, marks, "invalidTags")
                study["probe"] = dict(case=name, frames=frames)
                run(*ffmpeg, *encode, data=source)
                compare(name, path, case, source, frames, marks, "mp3")

    still, bare = root / "swatch.png", root / "without-art.bin"
    still.write_bytes(cover_bytes())
    for case in proof["matrix"]():
        if (case.rate not in (44100, 48000) or case.depth != 24 or case.channels != 2
                or (case.container, case.codec) not in (("mp3", "mp3"), ("m4a", "aac"), ("m4a", "alac"))):
            continue
        source = proof["signal"](24, 2)[0]
        frames = len(source) // 6
        study["probe"] = dict(case="cover-" + case.name, frames=frames)
        proof["encode"](case, bare, source)
        if case.container == "m4a":
            mux = ("-movie_timescale", str(case.rate), "-movflags", "+faststart", "-f", "ipod")
        else:
            mux = ("-id3v2_version", "3", "-f", "mp3")
        run(*ffmpeg, "-i", bare, "-i", still, "-map", "0:a:0", "-map", "1:v:0", "-c", "copy",
            "-disposition:v", "attached_pic", *mux, *protocol, path)
        marks = [1, case.rate // 25, 8000, 12001, 19000]
        compare("cover-" + case.name, path, case, source, frames, marks, "covers", picture=True)
        bare.unlink()
    still.unlink()

    for rate in (44100, 48000):
        frames = 5 * rate + 137
        source = noise(rate, frames)
        for codec in ("alac", "aac"):
            case = proof["Case"]("m4a", codec, rate, 24)
            options = ("-sample_fmt", "s32p") if case.lossless else ("-b:a", "192k")
            for trailing in (False, True):
                name = f"{case.name}-{'late' if trailing else 'early'}"
                study["probe"] = dict(case=name, frames=frames)
                layout = () if trailing else ("-movflags", "+faststart")
                run(*ffmpeg, "-f", "s24le", "-ar", str(rate), "-ac", "2", "-i", "pipe:0", "-threads", "1",
                    "-fflags", "+bitexact", "-map_metadata", "-1", "-metadata", "title=" + proof["TITLE"],
                    "-c:a", codec, *options, *layout, "-f", "ipod", *protocol, path, data=source)
                marks = [1, rate // 25, rate * 2 + 5, frames - 70]
                compare(name, path, case, source, frames, marks, "movies", trailing=trailing)
    require(totals == dict(mp3=30, covers=6, movies=8, seeks=320, pipes=40, emptyPipes=4, reopened=4,
                           invalidTags=2, invalidTagRawSeeks=20, invalidTagRawPipes=2),
            "library-coverage")
    require(len(aac) == 6, "library-aac-coverage")
    return dict(totals, aacRawParity=aac, evidenceSHA256=evidence.hexdigest())
