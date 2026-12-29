"""Finite reference paths for regenerated synthetic inputs only.

These are FFmpeg probes, separate from the Apple decoder. Choose a strategy
from the container and packet timeline before looking at any decoded PCM.
"""
from __future__ import annotations

import json
import runpy
import subprocess
import tempfile
from dataclasses import dataclass
from fractions import Fraction
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
proof = runpy.run_path(str(ROOT / "scripts/verify-codecs.py"))
run, require, sha = (proof[name] for name in ("run", "require", "sha"))
FFMPEG, ALLOW = proof["FFMPEG"], proof["ALLOW"]
OUTPUT = ("-map", "0:a:0", "-threads", "1", "-c:a", "pcm_s32le", "-f", "s32le",
          "-protocol_whitelist", "pipe", "pipe:1")
MAX_BYTES = 96 * 1024
MAX_FRAMES = 96_000


@dataclass(frozen=True)
class Original:
    size: int
    digest: str

    def verify_file(self, path):
        require(0 < self.size <= MAX_BYTES, "original-size")
        with path.open("rb") as stream:
            self.check(stream.read(self.size + 1))

    def check(self, data):
        require(0 < self.size <= MAX_BYTES and len(data) == self.size, "original-size")
        require(sha(data) == self.digest, "original-identity")


def probe(path, *fields):
    return json.loads(run("ffprobe", "-v", "error", *ALLOW, *fields, "-of", "json", path))


def frame_count(ticks, stream, rate):
    frames = int(ticks) * Fraction(stream["time_base"]) * rate
    require(frames.denominator == 1, "fractional-sample")
    return int(frames)


def flac_index(packets, stream, rate, size, duration):
    """Accept only a contiguous, zero-origin native FLAC fixture."""
    index = []
    frame = 0
    byte = int(packets[0]["pos"])
    require(0 < byte < size, "flac-header")
    for packet in packets:
        length = int(packet["size"])
        samples = frame_count(packet["duration"], stream, rate)
        require(int(packet["pos"]) == byte and length > 0, "flac-byte-gap")
        require(frame_count(packet["pts"], stream, rate) == frame and samples > 0, "flac-time-gap")
        index.append((frame, byte))
        frame += samples
        byte += length
    require(byte == size and frame == duration, "flac-extent")
    return tuple(index)


@dataclass(frozen=True)
class Timeline:
    codec: str
    rate: int
    frames: int
    original: Original
    blocks: tuple = ()
    origin: int = 0
    continuous: bool = True
    packet: int = 0
    packet_count: int = 0
    skip: int = 0
    discard: int = 0

    def check_mp3(self):
        require(self.packet == 1152 and 0 < self.packet_count <= 256
                and 0 < self.skip < self.packet and 0 < self.discard < self.packet
                and 0 < self.frames <= MAX_FRAMES
                and self.frames + self.skip + self.discard == self.packet_count * self.packet, "mp3-timing")


def prepare(case, path, original):
    """Bind an independently probed timeline to this exact generated original."""
    require(0 < path.stat().st_size <= MAX_BYTES, "original-size")
    original.verify_file(path)
    info = proof["inspect"](case, path)
    frames = info["duration"]
    options = {}
    if case.container == "flac" or case.codec == "mp3":
        meta = probe(path, "-show_streams", "-show_packets")
        stream, packets = meta["streams"][0], meta["packets"]
        require(0 < len(packets) <= 256, "packet-count")
        if case.container == "flac":
            options["blocks"] = flac_index(packets, stream, case.rate, original.size, frames)
        else:
            sizes = {frame_count(p["duration"], stream, case.rate) for p in packets}
            require(sizes == {1152} and len(packets) * 1152 == frames, "mp3-packet-clock")
            require(0 < info["skip"] < frames and 0 < info["discard"] < 1152, "mp3-timing")
            frames -= info["skip"] + info["discard"]
            options.update(packet=1152, packet_count=len(packets), skip=info["skip"], discard=info["discard"])
    elif case.codec == "vorbis":
        # A single start offset is insufficient if later presentation times
        # jump at a change of block size. Check every frame of this finite input.
        meta = probe(path, "-show_streams", "-show_frames", "-show_entries",
                     "stream=start_pts,time_base:frame=pts,nb_samples")
        stream = meta["streams"][0]
        origin = frame_count(meta["frames"][0]["pts"] - stream["start_pts"], stream, case.rate)
        require(0 <= origin < frames, "vorbis-origin")
        samples, continuous = 0, True
        for frame in meta["frames"]:
            pts = frame_count(frame["pts"] - stream["start_pts"], stream, case.rate)
            require(frame["nb_samples"] > 0, "vorbis-frame")
            continuous &= pts == origin + samples
            samples += frame["nb_samples"]
        require(frames <= samples < frames + 1024, "vorbis-duration")
        options.update(origin=origin, continuous=continuous)
    else:
        require((case.container, case.codec) in {("m4a", "aac"), ("caf", "alac")}, "unsupported-layout")
    require(0 < frames <= MAX_FRAMES, "timeline-extent")
    return Timeline(case.codec, case.rate, frames, original, **options)


def seek(timeline, path, target):
    """Return the complete raw suffix. Never trim the decoder's tail here."""
    require(type(target) is int and 0 <= target <= timeline.frames, "seek-range")
    timeline.original.verify_file(path)
    before, skip = [], target
    if timeline.blocks:
        start, offset = max(row for row in timeline.blocks if row[0] <= target)
        before = ["-skip_initial_bytes", str(offset), "-f", "flac"]
        skip = target - start
        plan = {"method": "flac-block", "packetFrame": start, "byteOffset": offset}
    elif timeline.codec == "vorbis" and timeline.continuous:
        before = ["-ss", f"{(target + timeline.origin) / timeline.rate:.6f}"]
        skip = 0
        plan = {"method": "vorbis-pts", "originFrames": timeline.origin}
    elif timeline.codec == "mp3":
        # Do not jump into the first four packets. Even one full packet
        # of history left a wrong prefix on these fixtures. This bound is
        # measured here, not a general guarantee about other MP3 streams.
        timeline.check_mp3()
        skip = min(target, 4 * timeline.packet)
        if target > skip:
            before = ["-ss", f"{(target - skip) / timeline.rate:.6f}"]
        plan = {"method": "mp3-preroll", "inputFrame": target - skip}
    else:
        require(timeline.codec in {"aac", "vorbis"}, "unsupported-seek")
        # Even input -ss 0 can change AAC output. For a discontinuous
        # Vorbis clock, count samples from the same uninterrupted origin.
        plan = {"method": timeline.codec + "-from-origin"}
    after = ["-af", f"atrim=start_sample={skip}"] if skip else []
    data = run(*FFMPEG, *before, "-i", path, *after, *OUTPUT)
    return dict(plan, discardedAtStart=skip), data


def forward(timeline, read, cancelled):
    """One pass over a finite incoming byte source. No seek or reopen on it."""
    expected = timeline.original
    require(0 < expected.size <= MAX_BYTES, "original-size")

    def check():
        require(not cancelled(), "cancelled")

    payload = bytearray()
    while True:
        check()
        count = min(4096, expected.size + 1 - len(payload))
        chunk = read(count)
        require(type(chunk) is bytes and len(chunk) <= count, "invalid-chunk")
        if not chunk:
            break
        payload.extend(chunk)
        require(len(payload) <= expected.size, "original-size")
    expected.check(payload)
    check()
    if timeline.codec == "mp3":
        # FFmpeg receives a real pipe. Supply an independent end bound from
        # the hash-bound original probe. The decoder already applied its skip.
        timeline.check_mp3()
        data = run(*FFMPEG, "-i", "pipe:0", "-af", f"atrim=end_sample={timeline.frames}",
                   *OUTPUT, data=bytes(payload))
        method = "mp3-pipe-with-timing"
    else:
        require(timeline.codec == "alac", "unsupported-forward")
        # CAF needs random access to the packet table. Use only this private
        # descriptor for the duration of one probe. Never enable URL caching.
        with tempfile.TemporaryFile() as handle:
            require(handle.write(payload) == expected.size, "stage-write")
            handle.seek(0)
            require(FFMPEG[-len(ALLOW):] == ALLOW, "protocol-options")
            args = (*FFMPEG[:-len(ALLOW)], "-protocol_whitelist", "fd,pipe", "-fd", "0", "-i", "fd:", *OUTPUT)
            result = subprocess.run(args, stdin=handle, capture_output=True, env=proof["CHILD_ENV"], timeout=30)
            require(result.returncode == 0, "seekable-descriptor")
            data = result.stdout
        method = "caf-seekable-descriptor"
    check()
    return method, data
