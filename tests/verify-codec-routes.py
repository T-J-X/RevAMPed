#!/usr/bin/env python3
"""Reproduce reference transport routes from a current synthetic codec receipt.

Exit zero requires byte equality on every planned route. The separate strict
FFmpeg gate and all native qualifications retain their original verdicts.
"""
import argparse
import io
import json
import runpy
import tempfile
from dataclasses import replace
from pathlib import Path

ROUTES = Path(__file__).resolve().parent / "NativeCodecs/transport_routes.py"
api = runpy.run_path(str(ROUTES))
proof, Original = api["proof"], api["Original"]
seek, forward = api["seek"], api["forward"]
require, sha, lengths = (proof[key] for key in ("require", "sha", "LENGTHS"))
LONG = 90_017


def encoded(case, directory, frames, index):
    """Build the original fixture or a separate, longer decoder-state control."""
    source, canonical = proof["signal"](case.depth, case.channels)
    start = sum(lengths[:index])
    stride = case.channels * case.depth // 8
    count = (start + frames) // sum(lengths) + 1
    pcm = (source * count)[start * stride:(start + frames) * stride]
    path = directory / f"{case.name}-{frames}.bin"
    require(not path.exists(), "duplicate-fixture")
    proof["encode"](case, path, pcm)
    step = case.channels * 4
    return path, (canonical * count)[start * step:(start + frames) * step]


def positions(timeline, frames):
    marks = {0, 1, timeline.rate // 25, frames // 2, frames - 1, frames}
    for frame, _ in timeline.blocks[1:]:
        marks.update((frame - 1, frame, frame + 1))
    if timeline.packet:
        # One-packet preroll produced wrong PCM at all three interior marks.
        marks.update((1200, 1408, 1600))
        for frame in (timeline.packet, 4 * timeline.packet):
            marks.update((frame - 1, frame, frame + 1))
    return sorted(marks)


def seeks(timeline, path, raw, frames, stride):
    marks = positions(timeline, frames)
    results = []
    for target in marks:
        plan, actual = seek(timeline, path, target)
        require(actual == raw[target * stride:], f"raw-suffix-{timeline.codec}-{timeline.rate}-{frames}-{target}")
        presented = actual[:(frames - target) * stride]
        require(presented == raw[target * stride:frames * stride], "presentation-suffix")
        results.append(dict(plan, start=target, rawFrames=len(actual) // stride, rawSHA256=sha(actual),
                            presentationSHA256=sha(presented)))
    return {"targets": marks, "at40ms": results[marks.index(timeline.rate // 25)],
            "laterBlocks": sum(row.get("packetFrame", 0) > 0 for row in results),
            "laterMP3": sum(row.get("inputFrame", 0) > 0 and row["start"] < frames for row in results),
            "evidenceSHA256": sha(json.dumps(results, sort_keys=True).encode())}


def rejects(code, operation):
    try:
        operation()
    except proof["Failure"] as error:
        require(str(error) == code, "wrong-rejection")
        return
    raise proof["Failure"]("negative-control-accepted")


def forward_controls(timeline, data):
    def deliver(payload, clock=0, current=timeline):
        stream = io.BytesIO(payload)
        return forward(current, stream.read, lambda: stream.tell() >= clock if clock else False)

    rejects("original-size", lambda: deliver(data[:-1]))
    rejects("original-size", lambda: deliver(data + b"x"))
    rejects("original-identity", lambda: deliver(bytes([data[0] ^ 1]) + data[1:]))
    rejects("invalid-chunk", lambda: forward(timeline, lambda n: bytes(n + 1), lambda: False))
    rejects("cancelled", lambda: deliver(data, 1))
    rejects("cancelled", lambda: deliver(data, len(data)))
    oversized = replace(timeline.original, size=api["MAX_BYTES"] + 1)
    rejects("original-size", lambda: deliver(data, current=replace(timeline, original=oversized)))
    # The first check after EOF allows decoding. The second must prevent
    # publication even after the synchronous decoder has returned.
    stream, eof, checks = io.BytesIO(data), False, 0

    def receive(n):
        nonlocal eof
        chunk = stream.read(n)
        eof = not chunk
        return chunk

    def late_cancel():
        nonlocal checks
        if eof:
            checks += 1
        return checks == 2

    rejects("cancelled", lambda: forward(timeline, receive, late_cancel))
    if timeline.codec == "mp3":
        for change in ({"discard": 0}, {"frames": timeline.frames - 1}, {"frames": timeline.frames + 1},
                       {"skip": timeline.skip + 1}, {"discard": timeline.discard - 1}):
            rejects("mp3-timing", lambda: deliver(data, current=replace(timeline, **change)))
        return 13
    return 8


def flac_controls():
    # A gap in either clock invalidates the index, even with the same totals.
    first = {"pos": 8, "size": 5, "pts": 0, "duration": 10}
    second = {"pos": 13, "size": 7, "pts": 10, "duration": 9}

    def index(packet):
        return api["flac_index"]([first, packet], {"time_base": "1/48000"}, 48000, 20, 19)

    require(index(second) == ((0, 8), (10, 13)), "flac-index")
    rejects("flac-byte-gap", lambda: index(dict(second, pos=14, size=6)))
    rejects("flac-time-gap", lambda: index(dict(second, pts=9, duration=10)))
    rejects("flac-extent", lambda: index(dict(second, size=6)))
    return 3


def exercise(case, directory, frames, index, part=None):
    path, reference = encoded(case, directory, frames, index)
    data = path.read_bytes()
    original = Original(len(data), sha(data)) if part is None else Original(part["encodedBytes"], part["encodedSHA256"])
    timeline = api["prepare"](case, path, original)
    raw = proof["decode"](path)
    stride = case.channels * 4
    require(len(raw) % stride == 0 and len(raw) >= frames * stride, "sequential-size")
    proof["check_timing"](case, frames, proof["inspect"](case, path), len(raw) // stride)
    if case.lossless:
        require(raw == reference, "lossless-oracle")
    if part is not None:
        direct = proof["decode"](path, seek=0.04, allow_rejection=True)
        pipe = proof["decode"](data=data, allow_rejection=True)
        raw_paths = proof["PARITY"]["measure"](raw, direct, pipe, case.rate // 25, frames, stride, require)
        require(raw_paths == part["parity"], "different-baseline")
    result = {"encodedSHA256": original.digest, "sequentialSHA256": sha(raw), "rejections": 0}
    if case.container != "caf":
        require(timeline.frames == frames, "presentation-extent")
        result["seek"] = seeks(timeline, path, raw, frames, stride)
        rejects("seek-range", lambda: seek(timeline, path, -1))
        rejects("seek-range", lambda: seek(timeline, path, frames + 1))
        result["rejections"] += 2
    if case.container == "caf" or case.codec == "mp3":
        stream = io.BytesIO(data)
        method, actual = forward(timeline, lambda n: stream.read(min(1031, n)), lambda: False)
        require(actual == raw, "forward-pcm")
        result["forward"] = {"method": method, "frames": len(actual) // stride, "sha256": sha(actual)}
        result["rejections"] += forward_controls(timeline, data)
    return result


def run_checks(report, directory):
    regular, longer = {}, {}
    for case in proof["matrix"]():
        row = report["pairs"][case.name]
        supported = set()
        if case.container == "flac" or case.codec in {"mp3", "aac", "vorbis"}:
            supported.add("directSeek")
        if case.container == "caf" or case.codec == "mp3":
            supported.add("forwardOnly")
        require(set(proof["RECOVERY"]["kinds"](row)) <= supported, "unhandled-transport")
        if not supported:
            continue
        regular[case.name] = [exercise(case, directory, n, i, row["parts"][i]) for i, n in enumerate(lengths)]
        if case.codec in {"mp3", "aac", "vorbis"}:
            longer[case.name] = exercise(case, directory, LONG, 0)
    parts = [entry for pair in regular.values() for entry in pair]
    seeks = [part["seek"] for part in parts if "seek" in part]
    received = [part["forward"] for part in parts if "forward" in part]
    require(len(seeks) == 34 and len(received) == 6 and len(longer) == 6, "route-coverage")
    summary = {"seekParts": len(seeks), "seekChecks": sum(len(s["targets"]) for s in seeks),
               "noninitialFLAC": sum(s["laterBlocks"] for s in seeks),
               "noninitialMP3": sum(s["laterMP3"] for s in seeks),
               "forwardParts": len(received), "longFrames": LONG,
               "longSeekChecks": sum(len(s["seek"]["targets"]) for s in longer.values()),
               "longForwardParts": sum("forward" in s for s in longer.values()),
               "rejections": flac_controls() + sum(p["rejections"] for p in parts + list(longer.values()))}
    require(summary["noninitialFLAC"] > 0 and summary["noninitialMP3"] > 0, "no-later-blocks")
    return {"summary": summary, "parts": regular, "long": longer}


def read_receipt(path):
    require(path.is_file() and not path.is_symlink() and path.stat().st_size <= 4 * 1024**2, "receipt")
    return path.read_bytes()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("receipt", type=Path)
    parser.add_argument("--compare", type=Path, help="Require an exact replay of this route report")
    args = parser.parse_args()
    sources = {p.name: sha(p.read_bytes()) for p in (ROUTES, Path(__file__))}
    data = read_receipt(args.receipt)
    report = json.loads(data)
    proof["validate_receipt"](report)
    tools = {name: proof["tool_facts"](name) for name in ("ffmpeg", "ffprobe")}
    require(all(value == report["tools"][name] for name, value in tools.items()), "different-tools")
    with tempfile.TemporaryDirectory(prefix="revamped-routes-") as folder:
        proof["CHILD_ENV"]["TMPDIR"] = folder
        evidence = run_checks(report, Path(folder))
    require(proof["source_hashes"]() == report["sources"]
            and sources == {p.name: sha(p.read_bytes()) for p in (ROUTES, Path(__file__))}, "source-changed")
    result = dict(evidence, scope="synthetic-reference-routes", status="PASS", nativePlayback="NOT RUN",
                  baselineSHA256=sha(data), rawParity=report["parity"], tools=tools,
                  sources=sources)
    line = json.dumps(result, sort_keys=True)
    if args.compare:
        require(read_receipt(args.compare) == (line + "\n").encode(), "different-replay")
    print(line)


if __name__ == "__main__":
    main()
