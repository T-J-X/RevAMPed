#!/usr/bin/env python3
"""Diagnose FFmpeg transport differences on regenerated synthetic inputs only.

Pass the baseline receipt from scripts/verify-codecs.py. The output is a
measurement, never a replacement for the original strict gate.
"""
import argparse
import json
import runpy
import tempfile
from fractions import Fraction
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
proof = runpy.run_path(str(ROOT / "scripts/verify-codecs.py"))
run, require, sha = (proof[name] for name in ("run", "require", "sha"))
FFMPEG, ALLOW, LENGTHS = (proof[name] for name in ("FFMPEG", "ALLOW", "LENGTHS"))


def compare(reference, actual):
    """All controls here use two interleaved signed 32-bit channels."""
    if actual is None:
        return {"status": "refused"}
    require(len(actual) % 8 == 0, "partial-frame")
    if len(actual) != len(reference):
        return {"status": "count", "frames": len(actual) // 8}
    if actual == reference:
        return {"status": "exact"}
    indices = [i // 8 for i in range(0, len(actual), 8) if actual[i:i+8] != reference[i:i+8]]
    return {"status": "different", "first": indices[0], "last": indices[-1], "differentFrames": len(indices)}


def probe(path, *fields, mode="file"):
    source = {"file": (path,), "pipe": ("pipe:0",), "nonseekableFile": ("-seekable", "0", "-i", path)}
    # ffprobe can emit an empty JSON object on a refused input. Only its
    # metadata path accepts that envelope. Decoder stdout is always PCM.
    child = proof["completed"]("ffprobe", "-v", "error", *ALLOW, *fields, "-of", "json", *source[mode],
                               data=path.read_bytes() if mode == "pipe" else b"")
    if child.returncode:
        require(child.returncode == 1, "probe-process")
        require(not child.stdout or json.loads(child.stdout) == {}, "rejected-after-partial-metadata")
        return None
    metadata = json.loads(child.stdout)
    require(isinstance(metadata, dict) and bool(metadata), "missing-metadata")
    return metadata


def timing(path, mode):
    data = probe(path, "-show_packets", "-show_streams", "-show_format", mode=mode)
    if not data:
        return {"status": "refused"}
    side = [item for packet in data["packets"] for item in packet.get("side_data_list", [])]
    return {"sizeKnown": "size" in data["format"], "packets": len(data["packets"]),
            "skip": sum(t.get("skip_samples", 0) for t in side),
            "discard": sum(t.get("discard_padding", 0) for t in side)}


def vorbis_origin(path, case, expected):
    data = probe(path, "-show_streams", "-show_frames")
    stream, first = data["streams"][0], data["frames"][0]
    if "start_pts" not in stream or "pts" not in first:
        return {"status": "unknown-origin"}
    offset = (first["pts"] - stream["start_pts"]) * Fraction(stream["time_base"]) * case.rate
    if offset.denominator != 1 or offset < 0:
        return {"status": "unusable-origin"}
    target = case.rate // 25 + int(offset)
    # Derive the one candidate from timestamps only, then test both neighbors.
    return {"originFrames": int(offset), "beforeAtAfter": [
        compare(expected, proof["decode"](path, seek=(target + delta) / case.rate, allow_rejection=True))
        for delta in (-1, 0, 1)]}


def transport(case, index, part, directory):
    frames, start = LENGTHS[index], sum(LENGTHS[:index])
    require(case.depth == 24 and case.channels == 2, "control-layout")
    pcm = proof["signal"](24, 2)[0][start * 6:(start + frames) * 6]
    path = directory / f"{case.name}-{index}.bin"
    proof["encode"](case, path, pcm)
    require(sha(path.read_bytes()) == part["encodedSHA256"], "different-original")
    raw = proof["decode"](path)
    direct = proof["decode"](path, seek=0.04, allow_rejection=True)
    pipe = proof["decode"](data=path.read_bytes(), allow_rejection=True)
    mark = case.rate // 25
    measured = proof["PARITY"]["measure"](raw, direct, pipe, mark, frames, 8, require)
    require(measured == part["parity"], "different-transport")
    presented = None if direct is None else direct[:(frames - mark) * 8]
    row = {"directPresentation": compare(raw[mark * 8:frames * 8], presented),
           "outputTimestamp": compare(raw[mark * 8:], proof["decode"](
               path, seek=0.04, from_start=True, allow_rejection=True))}
    if case.codec == "vorbis":
        row["timestampControl"] = vorbis_origin(path, case, raw[mark * 8:])
    if case.codec == "mp3" or case.container == "caf":
        row["timing"] = {mode: timing(path, mode) for mode in ("file", "nonseekableFile", "pipe")}
        row["nonseekableFile"] = compare(raw, run(
            *FFMPEG, "-seekable", "0", "-i", path, "-map", "0:a:0", "-threads", "1",
            "-c:a", "pcm_s32le", "-f", "s32le", *ALLOW, "pipe:1", allow_rejection=True))
    if case.codec == "mp3":
        other = directory / ("control-" + path.name)
        run(*FFMPEG, "-f", "s24le", "-ar", str(case.rate), "-ac", "2", "-i", "pipe:0",
            "-threads", "1", "-fflags", "+bitexact", "-map_metadata", "-1", "-metadata",
            "title=" + proof["TITLE"], "-c:a", case.encoder, "-b:a", "192k", "-reservoir", "0",
            "-f", "mp3", *ALLOW, other, data=pcm)
        # This is a different encode. Use only its own sequential reference.
        row["withoutReservoir"] = compare(proof["decode"](other)[mark * 8:],
                                          proof["decode"](other, seek=0.04, allow_rejection=True))
    return row


def flac_layouts(case, directory):
    """Change length independently of the encoder's default block choice."""
    source, canonical = proof["signal"](24, 2)
    step = {44100: 4608, 48000: 4608, 88200: 9216, 96000: 9216, 192000: 16384}[case.rate]
    for scale in (1, 2, 3, 4, 5, 7, 10, 13):
        frames = scale * step + 17
        repeats = frames // sum(LENGTHS) + 1
        path = directory / f"{case.rate}-{frames}.bin"
        proof["encode"](case, path, (source * repeats)[:frames * 6])
        raw = proof["decode"](path)
        require(raw == (canonical * repeats)[:frames * 8], "flac-sequential")
        packets = probe(path, "-show_packets", "-show_entries", "packet=duration")["packets"]
        yield {"frames": frames, "packets": len(packets), "firstDuration": packets[0]["duration"],
               "seek": compare(raw[case.rate // 25 * 8:], proof["decode"](path, seek=0.04, allow_rejection=True))}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("receipt", type=Path)
    path = parser.parse_args().receipt
    require(path.is_file() and not path.is_symlink() and path.stat().st_size <= 4 * 1024**2, "receipt")
    data = path.read_bytes()
    report = json.loads(data)
    proof["validate_receipt"](report)
    tools = {key: proof["tool_facts"](key) for key in ("ffmpeg", "ffprobe")}
    require(all(report["tools"][key] == value for key, value in tools.items()), "different-tools")
    require(b"-seekable " in run("ffmpeg", "-hide_banner", "-h", "protocol=file")
            and b"-reservoir " in run("ffmpeg", "-hide_banner", "-h", "encoder=libmp3lame"), "missing-option")
    layouts, comparisons = {}, {}
    with tempfile.TemporaryDirectory(prefix="revamped-controls-") as work:
        proof["CHILD_ENV"]["TMPDIR"] = work
        for case in proof["matrix"]():
            if case.container == "flac" and case.depth == 24 and case.channels == 2:
                layouts[case.name] = list(flac_layouts(case, Path(work)))
            elif case.container == "caf" or not case.lossless:
                parts = report["pairs"][case.name]["parts"]
                comparisons[case.name] = [transport(case, i, p, Path(work)) for i, p in enumerate(parts)]
    print(json.dumps({"status": "MEASURED", "scope": "synthetic-transport-controls", "tools": tools,
                      "baselineSHA256": sha(data), "sourceSHA256": sha(Path(__file__).read_bytes()),
                      "defaultFLAC": layouts, "controls": comparisons}, sort_keys=True))


if __name__ == "__main__":
    main()
