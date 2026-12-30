#!/usr/bin/env python3
"""Exercise offline reference codecs and RevAMPed's portable DSP on generated test data.

No media paths, URLs, playback devices or credentials are accepted. Details and
limits of these checks are in docs/cloud/CODECS.md. Only the JSON receipt persists.
"""
from __future__ import annotations

import argparse
import hashlib
import json
import math
import os
import platform
import re
import runpy
import shutil
import struct
import subprocess
import sys
import tempfile
from dataclasses import dataclass
from fractions import Fraction
from functools import lru_cache, partial
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
DSP = ROOT / "packages/PlaybackKit/Sources/AudioDSP"
HARNESS = ROOT / "tests/NativeCodecs/BoundaryProbe.c"
SWIFT_READER = DSP.parent / "PlaybackKit/PCMFrameReader.swift"
WINDOW_PROBE = HARNESS.with_name("PCMWindowProbe.swift")
RECOVERY_SOURCE = HARNESS.with_name("seek_recovery.py")
RECOVERY = runpy.run_path(str(RECOVERY_SOURCE))
PARITY_SOURCE = HARNESS.with_name("transport_parity.py")
PARITY = runpy.run_path(str(PARITY_SOURCE))
RATES = (44100, 48000, 88200, 96000, 192000)
LENGTHS = (8191, 11027)  # Neither side aligns to decoder or render block sizes.
TITLE = "RevAMPed Ω"
ALLOW = ("-protocol_whitelist", "file,pipe")
FFMPEG = ("ffmpeg", "-v", "error", "-nostdin", "-threads", "1", "-filter_threads", "1", *ALLOW)
CHILD_ENV = {"PATH": os.defpath, "LC_ALL": "C.UTF-8"}


class Failure(Exception):
    """Only fixed, non-sensitive codes may appear in the receipt."""


def require(ok, code):
    if not ok:
        raise Failure(code)


def completed(*args, data=b"", timeout=30):
    """Keep abnormal process termination separate from output format policy."""
    try:
        process = subprocess.run(args, input=data, capture_output=True, timeout=timeout,
                                 env=CHILD_ENV, check=False)
    except subprocess.TimeoutExpired:
        raise Failure("timeout") from None
    require(process.returncode >= 0, "terminated-by-signal")
    return process


def run(*args, data=b"", allow_rejection=False, require_seek=False, timeout=30):
    process = completed(*args, data=data, timeout=timeout)
    if process.returncode:
        if allow_rejection:
            require(not process.stdout, "rejected-after-partial-output")
            return None
        raise Failure("process-" + Path(args[0]).name + "-" + str(process.returncode))
    if require_seek:
        require(b"could not seek" not in process.stderr.lower(), "input-seek-refused")
    return process.stdout


def sha(data):
    return hashlib.sha256(data).hexdigest()


def tool_facts(name):
    version = run(name, "-version" if name != "cc" else "--version")
    first = version.splitlines()[0].decode("ascii", errors="replace")
    number = re.search(r"\d+\.\d+[\w.\-+]*", first)
    return {"version": number.group() if number else "unknown",
            "versionReportSHA256": sha(version)}


@dataclass(frozen=True)
class Case:
    container: str
    codec: str
    rate: int
    depth: int
    channels: int = 2
    encoder: str = ""

    @property
    def lossless(self):
        return self.codec not in {"mp3", "aac", "vorbis", "opus"}

    @property
    def name(self):
        return f"{self.container}-{self.codec}-{self.rate}-{self.depth}-{self.channels}"


def matrix():
    for rate in RATES:
        for depth in (16, 24):
            yield Case("flac", "flac", rate, depth)
            yield Case("m4a", "alac", rate, depth)
            yield Case("wav", f"pcm_s{depth}le", rate, depth)
            yield Case("aiff", f"pcm_s{depth}be", rate, depth)
    for channels, depth in ((1, 16), (2, 32)):
        yield Case("wav", f"pcm_s{depth}le", 48000, depth, channels)
        yield Case("aiff", f"pcm_s{depth}be", 48000, depth, channels)
    yield Case("flac", "flac", 44100, 24, 1)
    yield Case("m4a", "alac", 44100, 24, 1)
    yield Case("ogg", "flac", 96000, 24)
    yield Case("caf", "alac", 48000, 24)
    yield Case("wv", "wavpack", 48000, 24)
    yield Case("tta", "tta", 48000, 24)
    for rate in (44100, 48000):
        yield Case("mp3", "mp3", rate, 24, encoder="libmp3lame")
        yield Case("m4a", "aac", rate, 24)
        yield Case("ogg", "vorbis", rate, 24, encoder="libvorbis")
    yield Case("ogg", "opus", 48000, 24, encoder="libopus")


@lru_cache(maxsize=8)
def signal(depth, channels):
    """One deterministic, non-periodic noise trace across both sides of the cut.

    Include sparser passages, authored zeros and impulses. Distinct generators
    per channel catch swaps. Build canonical signed 32-bit words independently
    of the input byte packing and the demuxer.
    """
    source, canonical = bytearray(), bytearray()
    seeds = [1937, 314159]
    history = [[0] * 5 for _ in range(channels)]
    for i in range(sum(LENGTHS)):
        for ch in range(channels):
            seeds[ch] = (48271 * seeds[ch]) % 2147483647
            history[ch][i % 5] = seeds[ch] - (1 << 30)
            value = sum(history[ch]) // 5
            if 2731 <= i < 2860 or 12257 <= i < 12386:
                value = 0
            elif i in (3629 + ch, 14723 + ch):
                value = (1 if ch else -1) * (1 << 30)
            elif 4100 <= i < 5000:
                value //= 128
            sample = value >> (32 - depth)
            source.extend(sample.to_bytes(depth // 8, "little", signed=True))
            canonical.extend(struct.pack("<i", sample << (32 - depth)))
    return bytes(source), bytes(canonical)


def encode(case, path, source, *, flac_block=None):
    options = [] if flac_block is None else ["-frame_size", str(flac_block)]
    if case.codec == "alac":
        options += ["-sample_fmt", "s16p" if case.depth == 16 else "s32p"]
    if case.container == "m4a":
        # Avoid millisecond rounding of the MP4 presentation timeline.
        options += ["-movie_timescale", str(case.rate), "-movflags", "+faststart"]
    if not case.lossless:
        options += ["-b:a", "192k"]
    muxer = "ipod" if case.container == "m4a" else case.container
    run(*FFMPEG, "-f", f"s{case.depth}le", "-ar", str(case.rate), "-ac", str(case.channels),
        "-i", "pipe:0", "-threads", "1", "-fflags", "+bitexact", "-map_metadata", "-1",
        "-metadata", "title=" + TITLE, "-c:a", case.encoder or case.codec, *options,
        "-f", muxer, *ALLOW, path, data=source)


def inspect(case, path):
    # Files have a generic extension. Read actual headers and packet side data.
    meta = json.loads(run("ffprobe", "-v", "error", *ALLOW, "-show_packets", "-show_streams",
                          "-show_format", "-of", "json", path))
    require(len(meta["streams"]) == 1 and meta["packets"], "unexpected-stream-count")
    stream, fmt = meta["streams"][0], meta["format"]
    require(case.container in fmt["format_name"].split(","), "container")
    require(stream["codec_type"] == "audio" and stream["codec_name"] == case.codec, "codec")
    if case.codec == "aac":
        require(stream.get("profile") == "LC", "aac-profile")
    require(int(stream["sample_rate"]) == case.rate, "unexpected-resampling")
    require(stream["channels"] == case.channels, "channels")
    layout = stream.get("channel_layout")
    require(layout in (None, "mono" if case.channels == 1 else "stereo"), "channel-layout")
    require(TITLE in [row.get("tags", {}).get("title") for row in (stream, fmt)], "title")
    bits = int(stream.get("bits_per_raw_sample") or stream.get("bits_per_sample") or 0)
    if case.lossless:
        require(bits == case.depth or (case.codec == "wavpack" and bits == 32), "sample-width")
    frames = int(stream["duration_ts"]) * Fraction(stream["time_base"]) * case.rate
    require(frames.denominator == 1, "fractional-presentation")
    side = [x for p in meta["packets"] for x in p.get("side_data_list", [])]
    # Preserve the container probe's own byte count. The subsequent read
    # must agree with both the count and the separately captured file hash.
    size = int(fmt["size"])
    require(size == path.stat().st_size and size > 0, "container-extent")
    return {"encodedBytes": size, "sampleFormat": stream["sample_fmt"], "bits": bits or None, "layout": layout,
            "profile": stream.get("profile"),
            "duration": int(frames), "skip": sum(x.get("skip_samples", 0) for x in side),
            "discard": sum(x.get("discard_padding", 0) for x in side)}


def decode(path=None, *, data=b"", seek=None, from_start=False, allow_rejection=False, decoder=FFMPEG,
           require_seek=False):
    if require_seek:
        require(seek is not None and not from_start, "input-seek-required")
        decoder = (*decoder, "-v", "warning")
    options = [] if seek is None else ["-ss", f"{seek:.6f}"]
    before, after = ([], options) if from_start else (options, [])
    return run(*decoder, *before, "-i", path or "pipe:0", *after, "-map", "0:a:0", "-threads", "1",
               "-c:a", "pcm_s32le", "-f", "s32le", *ALLOW, "pipe:1",
               data=data, allow_rejection=allow_rejection, require_seek=require_seek)


def check_timing(case, frames, facts, raw):
    duration = facts["duration"]
    if case.codec == "mp3":
        require(facts["skip"] > 0 and duration - facts["skip"] - facts["discard"] == frames,
                "mp3-delay-or-padding")
    elif case.codec == "opus":
        require(facts["skip"] > 0 and duration - facts["skip"] == frames, "opus-pre-skip")
    elif case.container == "caf":
        # CAF may describe whole packets even where the final ALAC frame is partial.
        require(frames <= duration < frames + 4096, "caf-bounds")
    else:
        require(duration == frames, "presentation-count")
    if case.codec in ("aac", "vorbis"):
        # Use only this generated file's verified presentation duration. No
        # second subtraction of packet skip or discard, no silence heuristic.
        require(duration <= raw < duration + 1024, "unexpected-decoder-tail")
    else:
        require(raw == frames, "decoded-count")


def presentation(case, frames, facts, decoded):
    require(len(decoded) % (4 * case.channels) == 0, "partial-sample")
    raw = len(decoded) // (4 * case.channels)
    check_timing(case, frames, facts, raw)
    decoded = decoded[:frames * case.channels * 4]
    facts.update(raw=raw, tail=raw - frames)
    return decoded


def fidelity(case, reference, decoded):
    require(len(reference) == len(decoded), "sample-count")
    if case.lossless:
        require(reference == decoded, "sample-mismatch")
        return None
    original, actual = ([x[0] for x in struct.iter_unpack("<i", buf)] for buf in (reference, decoded))
    worst = math.inf
    for channel in range(case.channels):
        x, y = original[channel::case.channels], actual[channel::case.channels]
        require(max(map(abs, y)) < 2147483647, "lossy-clipped")
        for start, stop in ((1, len(x)-1), (1, 513), (len(x)-513, len(x)-1)):
            power = sum(v * v for v in x[start:stop])
            errors = [sum((x[i] - y[i + k]) ** 2 for i in range(start, stop)) for k in (-1, 0, 1)]
            require(0 < errors[1] < min(errors[0], errors[2]), "lossy-shift")
            worst = min(worst, 10 * math.log10(power / errors[1]))
    require(worst > 3, "lossy-snr")
    return round(worst, 3)


def controls():
    """Make sure the comparison detects swaps, low-bit loss and timing errors."""
    lossless = Case("wav", "pcm_s24le", 48000, 24)
    lossy = Case("m4a", "aac", 48000, 24)
    length = LENGTHS[0]
    ref = signal(24, 2)[1][:length * 8]
    swapped = b"".join(ref[i+4:i+8] + ref[i:i+4] for i in range(0, len(ref), 8))
    altered = ref[:21] + bytes([ref[21] ^ 1]) + ref[22:]
    checks = [
        ("sample-mismatch", fidelity, lossless, ref, swapped),
        ("sample-mismatch", fidelity, lossless, ref, altered),
        ("sample-count", fidelity, lossless, ref, ref[:-8]),
        ("sample-count", fidelity, lossless, ref, ref + bytes(8)),
        ("lossy-shift", fidelity, lossy, ref, swapped),
        ("lossy-shift", fidelity, lossy, ref, ref[8:] + ref[:8]),
        ("lossy-shift", fidelity, lossy, ref, bytes(len(ref))),
        ("partial-sample", presentation, lossless, length, {"duration": length}, ref[:-1]),
        ("unexpected-decoder-tail", presentation, lossy, length, {"duration": length}, ref[:-8]),
        ("unexpected-decoder-tail", presentation, lossy, length, {"duration": length}, ref + bytes(8192)),
        ("presentation-count", presentation, lossy, length, {"duration": length+1}, ref),
    ]
    for code, function, *args in checks:
        try:
            function(*args)
        except Failure as error:
            require(str(error) == code, "wrong-control-failure")
        else:
            raise Failure("missed-control")
    return len(checks)


def lossy_seek(case, result, reference, sequential_raw):
    """Observe raw input seeks independently of verified sequential playback."""
    stride = case.channels * 4
    position = (case.rate // 25) * stride
    expected = reference[position:]
    facts = {"status": "FAILED", "targetFrames": len(expected) // stride}
    if result is None:
        facts["reason"] = "rejected"
        return facts
    facts["returnedFrames"] = len(result) // stride
    if len(result) < len(expected):
        facts["reason"] = "short"
        return facts
    # Probe whether a seek changed the decoder origin. Never hide an unwanted
    # shift by selecting the best offset before comparison.
    tail = sequential_raw[position:]
    extra = len(result) - len(tail)
    if extra >= 0 and result[extra:] == tail:
        facts["exactSuffixOffset"] = extra // stride
    if len(result) % stride or len(result) != len(tail):
        facts["reason"] = "unexpected-presentation-length"
        return facts
    try:
        facts["minimumSNRdB"] = fidelity(case, expected, result[:len(expected)])
    except Failure as error:
        facts["reason"] = str(error)
    else:
        facts["status"] = "PASS"
    return facts


def forward_only(case, path, raw, timing, piped, read=decode):
    """Read again without random access. Preserve any trim or open failure."""
    encoded = path.read_bytes()
    short = read(data=encoded[:len(encoded)//2], allow_rejection=True)
    require(short is None or len(short) < len(raw), "truncation-undetected")
    facts = {"truncated": "rejected" if short is None else "incomplete",
             "pipe": "PASS" if piped == raw else "FAILED"}
    if piped != raw:
        if case.container == "caf" and piped is None:
            facts["reason"] = "rejected"
        elif case.codec == "mp3" and piped is not None:
            # Check the discrepancy against the seekable file's packet evidence.
            # Do not assume a standalone pipe knows this trim, or use it as-is.
            require(piped.startswith(raw) and len(piped) == len(raw) +
                    timing["discard"] * case.channels * 4, "mp3-pipe-padding")
            facts["untrimmedFrames"] = timing["discard"]
        else:
            raise Failure("pipe-round-trip")
    return facts


def edge_positions(case):
    # One stereo 24-bit case per lossless container, including Ogg FLAC
    # at its actual fixture rate. Keep the repeated 40 ms seek last.
    if case.lossless and case.channels == 2 and case.depth == 24 and (
            case.rate == 48000 or case.container == "ogg"):
        return (0, LENGTHS[0] - 7, LENGTHS[0], LENGTHS[0] + 2000, case.rate // 25)
    return ()


def lossless_seek(case, path, source, reference, result, read=decode):
    stride = 4 * case.channels
    expected = reference[(case.rate // 25) * stride:]
    facts = {"seek40ms": "PASS" if result == expected else "FAILED"}
    target = path
    if case.container == "flac":
        # Keep a second real layout. A short default-block FLAC can return
        # no samples on input-side seek, even with a successful exit.
        target = path.with_name("small-block.bin")
        encode(case, target, source, flac_block=512)
        facts["smallBlockSHA256"] = sha(target.read_bytes())
        require(read(target) == reference, "small-block-round-trip")
        require(read(target, seek=0.04) == expected, "small-block-seek")
        facts["seek512Block"] = "PASS"
    if positions := edge_positions(case):
        for frame in positions:
            require(read(target, seek=frame / case.rate) == reference[frame * stride:], "seek-edge")
        facts["edgeSeeks"] = len(positions)
    if result != expected:
        require(case.container == "flac", "seek")
        facts["returnedFrames"] = None if result is None else len(result) // stride
        require(read(path, seek=0.04, from_start=True) == expected, "decode-from-start")
        facts["decodeFromStart40ms"] = "PASS"
    return facts


def sample_edges(case, index):
    """Independent repeats on ten representative original files. Keep the first part's own end."""
    if index == 0 and (not case.lossless or case.container == "caf"
                       or case.container == "flac" and case.depth == 24 and case.channels == 2
                       and case.rate in (44100, 48000)):
        end = LENGTHS[index]
        return (0, 1, case.rate // 25, end // 2, end - 7, end - 1, end, end + 101, case.rate // 25)
    return ()


def decode_samples(path, start, end, extra="", *, decoder=FFMPEG):
    # Count decoded frames from origin. A timestamp seek can count from a
    # nonzero PTS instead. The exclusive end is verified for this fixture.
    return run(*decoder, "-i", path, "-map", "0:a:0", "-threads", "1",
               "-af", f"atrim=start_sample={start}:end_sample={end}" + extra,
               "-c:a", "pcm_s32le", "-f", "s32le", *ALLOW, "pipe:1")


def sample_controls(case, index, reference):
    """Seven actual CLI variants of the same bounded stereo FLAC, with an independent byte oracle."""
    if index != 0 or case != Case("flac", "flac", 48000, 24):
        return {}
    start, end = case.rate // 25, LENGTHS[index]
    wanted = reference[start * 8:]
    swap = b"".join(wanted[i+4:i+8] + wanted[i:i+4] for i in range(0, len(wanted), 8))
    reverse = b"".join(wanted[i:i+8] for i in reversed(range(0, len(wanted), 8)))
    return {
        "early": (start - 1, end - 1, "", reference[(start - 1) * 8:-8]),
        "late": (start + 1, end, ",apad=pad_len=1", wanted[8:] + bytes(8)),
        "short": (start, end - 1, "", wanted[:-8]),
        "extra": (start, end, ",apad=pad_len=1", wanted + bytes(8)),
        "silence": (start, end, ",volume=0", bytes(len(wanted))),
        "channels": (start, end, ",pan=stereo|c0=c1|c1=c0", swap),
        "reverse": (start, end, ",areverse", reverse),
    }


def sample_seek(case, index, path, reference, presented, raw, read_samples=decode_samples):
    """Only generated, bounded, seekable originals. Never infer trim from silence or a pipe."""
    start, end = case.rate // 25, LENGTHS[index]
    stride = case.channels * 4

    def matches(actual, position):
        return actual == presented[position * stride:]

    suffix = read_samples(path, start, end)
    require(matches(suffix, start), "sample-seek-mismatch")
    fidelity(case, reference[start * stride:], suffix)
    result = {"startFrame": start, "frames": len(suffix) // stride, "suffixSHA256": sha(suffix)}
    if not case.lossless:
        # A lossy decode cannot use the encoder input as its byte oracle.
        # Independently replay the entire raw output, including decoder tail,
        # then bind the presentation and raw suffix to these exact bytes.
        origin = read_samples(path, 0, len(raw) // stride)
        require(origin == raw and origin[start * stride:end * stride] == suffix, "lossy-origin")
        result["origin"] = {"rawSHA256": sha(origin), "suffixSHA256": sha(origin[start * stride:]),
                            "presentationSHA256": sha(origin[:end * stride])}
    if edges := sample_edges(case, index):
        result["edgeSHA256"] = []
        for position in edges:
            actual = read_samples(path, position, end)
            require(matches(actual, position), "sample-edge-mismatch")
            result["edgeSHA256"].append(sha(actual))
    if variants := sample_controls(case, index, reference):
        result["controlSHA256"] = {}
        for name, (first, last, extra, expected) in variants.items():
            actual = read_samples(path, first, last, extra)
            require(actual == expected and not matches(actual, start), "sample-control")
            result["controlSHA256"][name] = sha(actual)
    return result


def sample_report(rows, summary):
    # Bind the sample evidence to the original parts and their sequential
    # decode, independently of the observed direct and pipe gates.
    parts = [part["sampleSeek"] for row in rows.values() for part in row["parts"]]
    inputs = {key: [row["decodedSHA256"], [[p["encodedSHA256"], p["sampleSeek"]] for p in row["parts"]]]
              for key, row in rows.items()}
    return {
        "status": "PASS", "method": "decode-from-origin-by-sample-v1",
        "requires": "same-authorized-seekable-original",
        "parts": len(parts), "edgeSeeks": sum(len(p.get("edgeSHA256", [])) for p in parts),
        "negativeControls": sum(len(p.get("controlSHA256", {})) for p in parts),
        "directFailuresCovered": summary["losslessInputSeekFailed"] + summary["lossyInputSeekFailed"],
        "pipeFailuresConditional": summary["pipeFailed"],
        "evidenceSHA256": sha(json.dumps(inputs, sort_keys=True, separators=(",", ":")).encode()),
    }


def render(exe, rate, channels, joined, lengths=LENGTHS):
    receipt = json.loads(run(exe, str(rate), str(channels), *map(str, lengths), data=joined))
    require(receipt["frames"] == sum(lengths), "render-count")
    return receipt


def recovery_support(read=decode):
    return dict(require=require, sha=sha, LENGTHS=LENGTHS, Failure=Failure, decode=read,
                presentation=presentation, fidelity=fidelity, run=run, valid_hash=valid_hash,
                sample_edges=sample_edges)


def recovery_report(rows):
    # Bind every request to the independently measured presentation and the
    # encoded original. An MP3 pair can account for two different raw failures.
    affected = {key: row for key, row in rows.items() if RECOVERY["kinds"](row)}
    inputs = {key: [row["decodedSHA256"], [
        [p["encodedSHA256"], p["encodedBytes"], p["sampleSeek"], p["sequentialWindowsSHA256"],
         p["recovery"]] for p in row["parts"]
    ]] for key, row in affected.items()}
    parts = [part["recovery"] for row in affected.values() for part in row["parts"]]
    return {
        "status": "PASS", "method": "verified-origin-swift-pcm-v1",
        "requires": "same-authorized-seekable-original", "byteLimit": RECOVERY["CAP"],
        "failedPaths": sum(len(RECOVERY["kinds"](row)) for row in affected.values()),
        "pairs": len(affected), "parts": len(parts), "reads": sum(len(p["windowSHA256"]) for p in parts),
        "evidenceSHA256": sha(json.dumps(inputs, sort_keys=True, separators=(",", ":")).encode()),
    }


def verify_pair(case, directory, exe, window_probe, decoder=FFMPEG, baseline=None, *, require_seek=False):
    # One decoder for every path in the pair, including the sequential oracle.
    # The system encoder and metadata probe always generate the same inputs.
    read = partial(decode, decoder=decoder)
    read_samples = partial(decode_samples, decoder=decoder)
    source, canonical = signal(case.depth, case.channels)
    row = {"codec": case.codec, "container": case.container, "encoder": case.encoder or case.codec,
           "sourceBits": case.depth, "channels": case.channels, "rate": case.rate,
           "sourceSHA256": sha(source), "lossless": case.lossless, "parts": []}
    start, joined = 0, bytearray()
    for index, length in enumerate(LENGTHS):
        stop = start + length * case.channels
        stride = case.depth // 8
        pcm = source[start*stride:stop*stride]
        reference = canonical[start*4:stop*4]
        path = directory / f"generated-{index}.bin"
        encode(case, path, pcm)
        facts = inspect(case, path)
        raw = read(path)
        decoded = presentation(case, length, facts, raw)
        facts["encodedSHA256"] = sha(path.read_bytes())
        snr = fidelity(case, reference, decoded)
        if snr is not None:
            facts["minimumSNRdB"] = snr
        # Keep the original signal/length observations and also require
        # exact transport parity for both lengths, using the very same bytes.
        direct = read(path, seek=0.04, allow_rejection=True, require_seek=require_seek)
        pipe = read(data=path.read_bytes(), allow_rejection=True)
        facts["parity"] = PARITY["measure"](raw, direct, pipe, case.rate // 25, length, case.channels * 4, require)
        if baseline is not None:
            # Independently remeasure the system seek and pipe on these bytes.
            # An edited or relabelled receipt cannot supply the stock result.
            original = decode(path)
            stock_jump = decode(path, seek=0.04, allow_rejection=True)
            stock_pipe = decode(data=path.read_bytes(), allow_rejection=True)
            repeated = PARITY["measure"](original, stock_jump, stock_pipe, case.rate // 25,
                                         length, case.channels * 4, require)
            require(raw == original and repeated == baseline["pairs"][case.name]["parts"][index]["parity"],
                    "stock-replay")
        if index == 0:
            row["transport"] = forward_only(case, path, raw, facts, pipe, read)
            if case.lossless:
                row["losslessSeek"] = lossless_seek(case, path, pcm, reference, direct, read)
            else:
                row["lossySeek"] = lossy_seek(case, direct, reference, raw)
        # Keep the raw transport evidence even if the separate replay fails.
        try:
            facts["sampleSeek"] = sample_seek(case, index, path, reference, decoded, raw, read_samples)
            require(sha(path.read_bytes()) == facts["encodedSHA256"], "sample-source-changed")
        except Failure as error:
            facts["sampleSeek"] = {"error": str(error)}
        row["parts"].append(facts)
        joined.extend(decoded)
        start = stop

    # A discrepancy in either part requires a verified replay of the pair.
    # Fingerprint both initial presentations before reopening either file.
    if paths := RECOVERY["kinds"](row):
        stride = case.channels * 4
        for index, facts in enumerate(row["parts"]):
            start = sum(LENGTHS[:index]) * stride
            stop = start + LENGTHS[index] * stride
            facts["sequentialWindowsSHA256"] = RECOVERY["reference_digest"](
                case, LENGTHS[index], joined[start:stop], sha)
        for index, facts in enumerate(row["parts"]):
            path = directory / f"generated-{index}.bin"
            start = sum(LENGTHS[:index]) * stride
            stop = start + LENGTHS[index] * stride
            decoded = bytes(joined[start:stop])
            reference = canonical[start:stop]
            try:
                facts["recovery"] = RECOVERY["run_case"](case, index, path, reference, decoded, facts,
                                                         paths, window_probe, recovery_support(read))
            except Failure as error:
                facts["recovery"] = {"error": str(error)}
    row["decodedSHA256"] = sha(joined)
    row["render"] = render(exe, case.rate, case.channels, joined)
    return row, bytes(joined)


def special_pairs(exe, decoded):
    result = {}
    for rate in RATES:
        a = decoded[Case("flac", "flac", rate, 16)]
        b = decoded[Case("m4a", "alac", rate, 24)]
        cut = LENGTHS[0] * 8
        result[f"flac16-alac24-{rate}"] = render(exe, rate, 2, a[:cut] + b[cut:])
    for rate in (44100, 48000):
        a = decoded[Case("mp3", "mp3", rate, 24, encoder="libmp3lame")]
        b = decoded[Case("m4a", "aac", rate, 24)]
        first = a[:LENGTHS[0] * 8]
        result[f"mp3-aac-{rate}"] = render(exe, rate, 2, first + b[len(first):])
        result[f"mp3-repeat-{rate}"] = render(exe, rate, 2, first * 2, (LENGTHS[0],) * 2)
    result["tiny"] = render(exe, 48000, 1, struct.pack("<iii", 0, -1, 1), (1, 2))
    coherent = struct.pack("<ii", (1 << 31)-1, -(1 << 31)) * sum(LENGTHS)
    result["coherentFullScale"] = render(exe, 48000, 2, coherent)
    return result


def summarize(rows, special):
    pipes = [v["transport"] for v in rows.values()]
    pipe_failed = sum(t["pipe"] == "FAILED" for t in pipes)
    stats = [v["losslessSeek"] for v in rows.values() if "losslessSeek" in v]
    lossy = [v["lossySeek"] for v in rows.values() if "lossySeek" in v]
    missing_seek = sum(t["seek40ms"] == "FAILED" for t in stats)
    lossy_failed = sum(t["status"] == "FAILED" for t in lossy)
    return {
        "losslessPairs": sum(v["lossless"] for v in rows.values()),
        "lossyPairs": sum(not v["lossless"] for v in rows.values()),
        "otherBoundaries": len(special),
        "pipePassed": len(pipes) - pipe_failed,
        "pipeFailed": pipe_failed,
        "truncatedRejected": sum(t["truncated"] == "rejected" for t in pipes),
        "truncatedIncomplete": sum(t["truncated"] == "incomplete" for t in pipes),
        "losslessInputSeekPassed": len(stats) - missing_seek,
        "losslessInputSeekFailed": missing_seek,
        "lossyInputSeekPassed": len(lossy) - lossy_failed,
        "lossyInputSeekFailed": lossy_failed,
        "edgeSeeks": sum(t.get("edgeSeeks", 0) for t in stats),
        "decodedFromStart": sum("decodeFromStart40ms" in t for t in stats),
        "smallBlockSeekPassed": sum("seek512Block" in t for t in stats),
    }


def source_hashes():
    files = (Path(__file__).resolve(), HARNESS, DSP / "AudioDSP.c", DSP / "include/AudioDSP.h",
             SWIFT_READER, WINDOW_PROBE, RECOVERY_SOURCE, PARITY_SOURCE)
    return {str(p.relative_to(ROOT)): sha(p.read_bytes()) for p in files}


def valid_hash(value):
    return isinstance(value, str) and re.fullmatch(r"[0-9a-f]{64}", value)


def check_render(result, lengths=LENGTHS):
    limit = min(lengths) // 2
    smart = limit * 2 // 3
    require(result == {"frames": sum(lengths), "manualOverlap": limit if limit >= 2 else 0,
                       "smartOverlap": smart if smart >= 2 else 0}, "render-boundary")


def check_measurement(value, minimum, maximum):
    require(type(value) in (int, float) and math.isfinite(value) and minimum <= value < maximum,
            "invalid-measurement")


def check_lossy_seek(case, seek, tail):
    # A rejected process has no samples. All other outcomes report a count,
    # even when the decoder returned zero frames with a successful exit.
    target = LENGTHS[0] - case.rate // 25
    require(type(seek["targetFrames"]) is int and seek["targetFrames"] == target, "seek-target")
    if seek["status"] == "FAILED" and seek.get("reason") == "rejected":
        require(set(seek) == {"status", "targetFrames", "reason"}, "rejected-seek")
        return
    returned = seek["returnedFrames"]
    require(type(returned) is int and returned >= 0, "seek-count")
    raw = target + tail
    if "exactSuffixOffset" in seek:
        offset = seek["exactSuffixOffset"]
        require(type(offset) is int and offset == returned - raw >= 0, "seek-offset")
    if seek["status"] == "PASS":
        require("reason" not in seek and returned == raw, "lossy-suffix")
        check_measurement(seek["minimumSNRdB"], 3, math.inf)
        return
    require(seek["status"] == "FAILED" and "minimumSNRdB" not in seek, "lossy-seek")
    # Mirror the order of lossy_seek. Only a full raw suffix reaches fidelity().
    if returned < target:
        require(seek["reason"] == "short", "short-seek")
    elif returned != raw:
        require(seek["reason"] == "unexpected-presentation-length", "seek-length")
    else:
        require(seek["reason"] in {"lossy-clipped", "lossy-shift", "lossy-snr"}, "seek-fidelity")


def check_sample_seek(case, index, measured, reference):
    start, length = case.rate // 25, LENGTHS[index]
    stride = case.channels * 4
    keys = {"startFrame", "frames", "suffixSHA256"}
    require(type(measured["startFrame"]) is int and measured["startFrame"] == start
            and type(measured["frames"]) is int and measured["frames"] == length - start,
            "sample-range")
    suffix = measured["suffixSHA256"]
    require(valid_hash(suffix) and suffix != sha(b""), "sample-suffix")
    if case.lossless:
        require(suffix == sha(reference[start * stride:]), "sample-canonical")
    else:
        keys.add("origin")
        origin = measured["origin"]
        require(isinstance(origin, dict) and set(origin) == {"rawSHA256", "suffixSHA256", "presentationSHA256"}
                and all(valid_hash(h) and h != sha(b"") for h in origin.values()), "sample-origin")
    if positions := sample_edges(case, index):
        keys.add("edgeSHA256")
        hashes = measured["edgeSHA256"]
        require(isinstance(hashes, list) and len(hashes) == len(positions), "sample-edges")
        for position, digest in zip(positions, hashes):
            require(valid_hash(digest) and (digest == sha(b"")) == (position >= length)
                    and (digest == suffix) == (position == start), "sample-edge")
            if case.lossless:
                require(digest == sha(reference[position * stride:]), "sample-edge-canonical")
            elif position == 0:
                require(digest == origin["presentationSHA256"], "sample-origin-edge")
    if variants := sample_controls(case, index, reference):
        keys.add("controlSHA256")
        expected = {key: sha(values[-1]) for key, values in variants.items()}
        require(measured["controlSHA256"] == expected and suffix not in expected.values(), "sample-controls")
    require(set(measured) == keys, "sample-fields")


def check_pair(case, row):
    metadata = {"codec": case.codec, "container": case.container, "encoder": case.encoder or case.codec,
                "sourceBits": case.depth, "channels": case.channels, "rate": case.rate, "lossless": case.lossless}
    require(all(type(row[k]) is type(v) and row[k] == v for k, v in metadata.items()), "case-mismatch")
    source, canonical = signal(case.depth, case.channels)
    require(row["sourceSHA256"] == sha(source) and valid_hash(row["decodedSHA256"]), "signal-hash")
    if case.lossless:
        require(row["decodedSHA256"] == sha(canonical), "lossless-hash")
    check_render(row["render"])
    parts = row["parts"]
    require(isinstance(parts, list) and len(parts) == len(LENGTHS), "missing-part")
    stride = case.channels * 4
    for index, (part, length) in enumerate(zip(parts, LENGTHS)):
        offset = sum(LENGTHS[:index])
        reference = canonical[offset * stride:(offset + length) * stride]
        check_sample_seek(case, index, part["sampleSeek"], reference)
        require(type(part["encodedBytes"]) is int and part["encodedBytes"] > len(TITLE.encode()), "container-extent")
        PARITY["check"](case, index, part, reference, row, recovery_support())
        RECOVERY["check_case"](case, index, part, reference, RECOVERY["kinds"](row), recovery_support())
        require(valid_hash(part["encodedSHA256"]) and part["sampleFormat"]
                and part["layout"] in (None, "mono" if case.channels == 1 else "stereo"), "stream-facts")
        require(all(type(part[key]) is int and part[key] >= 0
                    for key in ("raw", "duration", "skip", "discard", "tail")), "timing-facts")
        check_timing(case, length, part, part["raw"])
        require(part["tail"] == part["raw"] - length, "presentation-tail")
        if case.lossless:
            require(part["bits"] == case.depth or case.codec == "wavpack" and part["bits"] == 32, "sample-width")
        else:
            # The producer checks > 3 before rounding to three decimal places.
            check_measurement(part["minimumSNRdB"], 3, math.inf)
            require(case.codec != "aac" or part["profile"] == "LC", "aac-profile")
    transport = row["transport"]
    require(transport["truncated"] in ("rejected", "incomplete"), "truncation-check")
    if transport["pipe"] == "PASS":
        require(set(transport) == {"truncated", "pipe"}, "contradictory-pipe")
    elif case.container == "caf":
        require(transport["pipe"] == "FAILED" and set(transport) == {"truncated", "pipe", "reason"}
                and transport["reason"] == "rejected", "caf-pipe")
    else:
        require(transport["pipe"] == "FAILED" and case.codec == "mp3"
                and set(transport) == {"truncated", "pipe", "untrimmedFrames"}
                and type(transport["untrimmedFrames"]) is int
                and transport["untrimmedFrames"] == parts[0]["discard"] > 0, "mp3-pipe")
    require(("losslessSeek" in row) == case.lossless and ("lossySeek" in row) != case.lossless, "seek-kind")
    if case.lossless:
        seek = row["losslessSeek"]
        edges = seek.get("edgeSeeks", 0)
        require(type(edges) is int and edges == len(edge_positions(case)), "edge-seeks")
        if case.container == "flac":
            require(seek["seek512Block"] == "PASS" and valid_hash(seek["smallBlockSHA256"]), "small-block")
        if seek["seek40ms"] == "PASS":
            require("decodeFromStart40ms" not in seek and "returnedFrames" not in seek, "contradictory-seek")
        else:
            returned = seek["returnedFrames"]
            require(seek["seek40ms"] == "FAILED" and case.container == "flac"
                    and (returned is None or type(returned) is int and returned >= 0)
                    and seek["decodeFromStart40ms"] == "PASS", "lossless-seek")
    else:
        check_lossy_seek(case, row["lossySeek"], parts[0]["tail"])


def validate_receipt(data):
    """Check a successful baseline against this source tree, including partial path results.

    A missing probe must never count as a passed path. Validate the expected
    matrix independently of the rows present, then derive the totals and gates.
    This checks consistency, not whether an external report is authentic.
    """
    try:
        require("decoderStudy" not in data and data["schema"] == 1
                and data["scope"] == "synthetic-offline-codec-harness"
                and data["status"] == "PASS" and data["failures"] == {} and "error" not in data
                and all(data[k] == "NOT RUN" for k in ("nativeApp", "physicalOutput", "plex")), "scope")
        require(data["fixture"] == {"generator": "filtered-noise-impulses-v1", "sourceFrames": list(LENGTHS),
                                    "canonical": "left-aligned s32le", "render": "interleaved float64"}, "fixture")
        require(data["sources"] == source_hashes(), "source-version")
        for tool in ("ffmpeg", "ffprobe", "cc", "swiftc"):
            facts = data["tools"][tool]
            require(facts["version"] and valid_hash(facts["versionReportSHA256"]), "tool-facts")
        require(data["negativeControls"] == 11 and set(data["eq"]) == {str(rate) for rate in RATES}, "controls")
        for result in data["eq"].values():
            require(result["bands"] == 10, "eq-bands")
            check_measurement(result["maxErrorDB"], 0, 0.001)
        rows, special = data["pairs"], data["specialPairs"]
        cases = list(matrix())
        require(len(rows) == len(cases) == 57 and set(rows) == {case.name for case in cases}, "pair-coverage")
        for case in cases:
            check_pair(case, rows[case.name])
        expected = {f"flac16-alac24-{rate}": LENGTHS for rate in RATES}
        for rate in (44100, 48000):
            expected[f"mp3-aac-{rate}"] = LENGTHS
            expected[f"mp3-repeat-{rate}"] = (LENGTHS[0],) * 2
        expected.update(tiny=(1, 2), coherentFullScale=LENGTHS)
        require(set(special) == set(expected), "special-coverage")
        for key, lengths in expected.items():
            check_render(special[key], lengths)
        summary = summarize(rows, special)
        require(data["summary"] == summary and all(type(v) is int for v in data["summary"].values())
                and summary["losslessPairs"] == 50 and summary["lossyPairs"] == 7
                and summary["edgeSeeks"] == 40 and summary["smallBlockSeekPassed"] == 11, "coverage-totals")
        measured = sample_report(rows, summary)
        require(measured["parts"] == 114 and measured["edgeSeeks"] == 90 and measured["negativeControls"] == 7
                and data["sampleSeek"] == measured
                and all(type(data["sampleSeek"][k]) is type(v) for k, v in measured.items()), "sample-summary")
        bad_seek = summary["losslessInputSeekFailed"] + summary["lossyInputSeekFailed"]
        parity = PARITY["report"](rows)
        require(data["parity"] == parity and parity["parts"] == measured["parts"]
                and all(type(data["parity"][k]) is type(v) for k, v in parity.items()), "parity-summary")
        recovery = recovery_report(rows)
        require(recovery["failedPaths"] == bad_seek + summary["pipeFailed"] + parity["additionalPaths"]
                and data["recovery"] == recovery
                and all(type(data["recovery"][k]) is type(v) for k, v in recovery.items()), "recovery-summary")
        require(data["directSeek"] == ("FAILED" if bad_seek else "PASS")
                and data["forwardOnly"] == ("FAILED" if summary["pipeFailed"] else "PASS"), "path-status")
        require(type(data["requireAllPaths"]) is bool
                and not (data["requireAllPaths"] and (bad_seek or summary["pipeFailed"] or parity["status"] != "PASS")), "strict-status")
    except (Failure, KeyError, IndexError, TypeError, AttributeError, OverflowError) as error:
        raise ValueError("Incomplete or inconsistent codec receipt") from error


def check(report, directory, decoder=FFMPEG, baseline=None, *, require_seek=False):
    missing = [tool for tool in ("cc", "ffmpeg", "ffprobe")
               if shutil.which(tool, path=CHILD_ENV["PATH"]) is None]
    swiftc = shutil.which("swiftc")
    if not swiftc:
        missing.append("swiftc")
    if missing:
        report.update(status="BLOCKED", missing=missing)
        return
    report["tools"] = {name: tool_facts(name) for name in ("cc", "ffmpeg", "ffprobe")}
    report["tools"]["swiftc"] = tool_facts(swiftc)
    report["sources"] = source_hashes()
    window_probe = directory / "pcm-window"
    run(os.path.abspath(swiftc), "-swift-version", "6", "-parse-as-library", "-strict-concurrency=complete",
        "-warnings-as-errors", "-j", "1", "-module-cache-path", directory / "modules",
        "-o", window_probe, WINDOW_PROBE, SWIFT_READER, timeout=180)
    exe = directory / "boundary-probe"
    run("cc", "-std=c11", "-O2", "-Wall", "-Wextra", "-Werror", "-I", DSP / "include",
        HARNESS, DSP / "AudioDSP.c", "-lm", "-o", exe)
    report["negativeControls"] = controls()
    report["eq"] = {str(rate): json.loads(run(exe, str(rate))) for rate in RATES}
    rows, decoded, failed = {}, {}, {}
    for case in matrix():
        with tempfile.TemporaryDirectory(dir=directory) as work:
            try:
                rows[case.name], decoded[case] = verify_pair(
                    case, Path(work), exe, window_probe, decoder, baseline, require_seek=require_seek)
            except Failure as error:
                failed[case.name] = str(error)
    report.update(pairs=rows, failures=failed)
    if not failed:
        try:
            report["specialPairs"] = special_pairs(exe, decoded)
        except Failure as error:
            failed["specialPairs"] = str(error)
    summary = summarize(rows, report.get("specialPairs", {}))
    report["summary"] = summary
    completed = "NOT RUN" if failed else "PASS"
    report["directSeek"] = "FAILED" if summary["losslessInputSeekFailed"] or summary["lossyInputSeekFailed"] else completed
    report["forwardOnly"] = "FAILED" if summary["pipeFailed"] else completed
    sample_failures = {f"{key}:{i}": p["sampleSeek"]["error"] for key, row in rows.items()
                       for i, p in enumerate(row["parts"]) if "error" in p["sampleSeek"]}
    if sample_failures or failed:
        report["sampleSeek"] = {"status": "FAILED" if sample_failures else "NOT RUN", "failures": sample_failures}
    else:
        report["sampleSeek"] = sample_report(rows, summary)
        report["parity"] = PARITY["report"](rows)
    recovery_failures = {f"{key}:{i}": p["recovery"]["error"] for key, row in rows.items()
                         for i, p in enumerate(row["parts"]) if "error" in p.get("recovery", {})}
    if recovery_failures or sample_failures or failed:
        report["recovery"] = {"status": "FAILED" if recovery_failures else "NOT RUN",
                              "failures": recovery_failures}
    else:
        report["recovery"] = recovery_report(rows)
    require(source_hashes() == report["sources"], "source-changed-during-run")
    report["status"] = "FAILED" if failed or sample_failures or recovery_failures else "PASS"


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--json", type=Path, metavar="FILE", help="write the redacted JSON receipt")
    parser.add_argument("--require-all-paths", action="store_true",
                        help="also fail the command on direct seek or forward-only discrepancies")
    parser.add_argument("--ffmpeg-source", type=Path, help="offline, pinned FFmpeg archive for a separate strict study")
    parser.add_argument("--baseline", type=Path, help="ordinary stock receipt required for the decoder study")
    parser.add_argument("--transport-patch", action="store_true", help="apply the reviewed test-only transport changes")
    args = parser.parse_args()
    if args.ffmpeg_source or args.baseline or args.transport_patch:
        if not (args.ffmpeg_source and args.baseline and args.require_all_paths):
            parser.error("decoder study requires --ffmpeg-source, --baseline and --require-all-paths")
        if args.json and args.json.resolve() in {args.ffmpeg_source.resolve(), args.baseline.resolve()}:
            parser.error("use a separate study receipt")
    study = {}
    reference = {}
    report = {
        "schema": 1, "scope": "synthetic-offline-codec-harness",
        "host": [platform.system(), platform.release(), platform.machine(), platform.python_version()],
        "fixture": {"generator": "filtered-noise-impulses-v1", "sourceFrames": list(LENGTHS),
                    "canonical": "left-aligned s32le", "render": "interleaved float64"},
        "nativeApp": "NOT RUN", "physicalOutput": "NOT RUN", "plex": "NOT RUN",
    }
    try:
        with tempfile.TemporaryDirectory(prefix="revamped-reference-") as directory:
            CHILD_ENV["TMPDIR"] = directory
            root = Path(directory)
            if args.ffmpeg_source:
                reference = runpy.run_path(str(HARNESS.with_name("ffmpeg_reference.py")))
                baseline, binary = reference["prepare"](args, root, study, validate_receipt)
                decoder = (str(binary), *FFMPEG[1:])
                check(report, root, decoder, baseline, require_seek=args.transport_patch)
                if report["status"] == "PASS":
                    reference["compare"](baseline, report, study, binary)
                    if args.transport_patch:
                        study["stage"] = "extended-checks"
                        study["controls"] = reference["exercise"](root, decoder, baseline, matrix(), signal, encode,
                                                                  decode, CHILD_ENV, LENGTHS, study, inspect,
                                                                  check_timing)
                        study["stage"] = "library-layouts"
                        module = HARNESS.with_name("library_transport.py")
                        before = sha(module.read_bytes())
                        library = runpy.run_path(str(module))
                        study["library"] = library["exercise"](root, decoder, CHILD_ENV, study, require)
                        require(sha(module.read_bytes()) == before, "changed-library-control")
                        study["library"]["sourceSHA256"] = before
                    require(sha(binary.read_bytes()) == study["binarySHA256"], "changed-decoder")
                    study["stage"] = "measured"
            else:
                check(report, root)
    except Failure as error:
        report.update(status="FAILED", error=str(error))
    except (OSError, ValueError, KeyError, TypeError, IndexError, subprocess.SubprocessError) as error:
        # Only the fixed study reasons may supply text. Other exceptions can
        # contain user paths, subprocess arguments or raw decoding diagnostics.
        code = str(error) if type(error) is reference.get("StudyFailure") else type(error).__name__
        report.update(status="FAILED", error=code)
    # Validate every complete measurement before applying the stricter exit
    # policy. A known seek failure must never mask a malformed receipt.
    report["requireAllPaths"] = False
    if report["status"] == "PASS":
        try:
            validate_receipt(report)
        except ValueError:
            report.update(status="FAILED", error="invalid-receipt")
    report["requireAllPaths"] = args.require_all_paths
    if args.require_all_paths and (report.get("directSeek") == "FAILED" or report.get("forwardOnly") == "FAILED"
                                   or report.get("parity", {}).get("status") == "FAILED"):
        report["status"] = "FAILED"
    # A private study must never be mistaken for a system or native receipt.
    if args.ffmpeg_source:
        report["scope"] = "synthetic-ffmpeg-transport-study"
        report["decoderStudy"] = study
        print("Isolated FFmpeg decoder study", "patched" if args.transport_patch else "unmodified",
              study.get("stage", "setup"))
    if args.json:
        try:
            # Never follow an existing output symlink or leave a partial receipt.
            if args.json.is_symlink() or (args.json.exists() and not args.json.is_file()):
                raise ValueError
            with tempfile.TemporaryDirectory(dir=args.json.parent) as directory:
                target = Path(directory) / "receipt"
                target.write_text(json.dumps(report, sort_keys=True, separators=(",", ":"), allow_nan=False) + "\n",
                                  encoding="utf-8")
                os.replace(target, args.json)
        except (OSError, ValueError):
            print("FAILED writing codec receipt", file=sys.stderr)
            return 1
    print(f"{report['status']} synthetic reference harness",
          json.dumps(report.get("summary") or report.get("missing") or report.get("error")))
    if report.get("error"):
        print("Failure", report["error"], json.dumps(study.get("probe", {}), sort_keys=True))
    if report.get("failures"):
        print(json.dumps(report["failures"], sort_keys=True))
    if report.get("sampleSeek"):
        print("Sample-index replay requires the same authorized seekable original", json.dumps(report["sampleSeek"]))
    if report.get("parity"):
        print("Exact input seek and pipe comparison", json.dumps(report["parity"]))
    if report.get("recovery"):
        print("Swift frame reads from verified local originals", json.dumps(report["recovery"]))
    if report.get("directSeek"):
        print(f"{report['directSeek']} first-part seek length and signal checks")
        print(f"{report['forwardOnly']} first-part forward-only parity")
    print("NOT RUN native app decoders, live services and physical audio output")
    return {"PASS": 0, "FAILED": 1, "BLOCKED": 2}[report["status"]]


if __name__ == "__main__":
    sys.exit(main())
