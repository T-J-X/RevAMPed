"""Offline FFmpeg transport experiment. Never install, fetch or run a supplied binary."""
from __future__ import annotations

import hashlib
import io
import json
import os
from pathlib import Path
import shutil
import subprocess
import tarfile

# FFmpeg 7.1.6 release, also in Debian's signed trixie-security Sources.
ARCHIVE = "d1406dea139dba8b99409d78222272fe25fe30cc5dad7e11c70874f45e4ed17f"
# Debian trixie amd64 nasm 2.16.03-1, checked before using the private copy.
ASSEMBLER = "b0e9b463a6f800117de60c0a55507b7880dfa0d4dbf15f47e1350e23c54c0128"
PATCH = Path(__file__).with_name("ffmpeg-7.1.6-transport.patch")
PATCH_SHA256 = "aa5e06c7ca240306aef1e6ed24c7bbeb039a7f6f5e4f0c7b289ebb4805d45ce2"
OPTIONS = """
--disable-everything --disable-autodetect --disable-doc --disable-debug
--disable-network --disable-programs --enable-ffmpeg --disable-avdevice --disable-swscale
--enable-protocol=file,pipe --enable-demuxer=aiff,caf,flac,mov,mp3,ogg,tta,wav,wv
--enable-decoder=aac,alac,flac,mp3float,opus,pcm_s16be,pcm_s16le,pcm_s24be,pcm_s24le,pcm_s32be,pcm_s32le,tta,vorbis,wavpack
--enable-parser=aac,flac,mpegaudio,opus,vorbis --enable-encoder=pcm_s32le --enable-muxer=pcm_s32le
--enable-filter=apad,areverse,aresample,pan,volume --enable-pthreads
""".split()


class StudyFailure(ValueError):
    """Only fixed reason codes, never raw subprocess messages or file paths."""


def require(ok, message):
    if not ok:
        raise StudyFailure(message)


def sha(data):
    return hashlib.sha256(data).hexdigest()


def read(path, limit):
    require(not path.is_symlink() and path.is_file() and 0 < path.stat().st_size <= limit, "input")
    with path.open("rb") as stream:
        data = stream.read(limit + 1)
    require(0 < len(data) <= limit, "size")
    return data


def unique(pairs):
    obj = dict(pairs)
    require(len(obj) == len(pairs), "duplicate-field")
    return obj


def verify_policy(src, build, command):
    """Compile the three helpers from the pinned patch against that release's types."""
    source = (src / "fftools/ffmpeg_demux.c").read_text()
    start = "static AVStream *single_audio_program("
    end = "int ifile_open("
    require(source.count(start) == source.count(end) == 1, "policy-source")
    body = source[source.index(start):source.index(end)]
    require("static int64_t layer3_history(" in body and "static int64_t earlier_anchor(" in body, "policy-source")
    (build / "studied_policy.h").write_text(body)
    probe = PATCH.with_name("TransportPolicyProbe.c").resolve()
    before = sha(probe.read_bytes())
    binary = build / "transport-policy"
    command("policy-compile", "cc", "-std=c11", "-Wall", "-Wextra", "-Werror",
            "-I", build, "-I", src, probe, "-o", binary)
    result = command("policy-run", binary)
    require(result == b"PASS 13 layouts, 5 input modes, 20 MPEG history and 10 timestamp checks\n"
            and before == sha(probe.read_bytes()), "policy-coverage")
    return dict(streamLayouts=13, inputModes=5, history=20, timestamps=10,
                sourceSHA256=before, helpersSHA256=sha(body.encode()))


def prepare(args, root, study, validate):
    """Use a fixed release, build outside the checkout and discard after this run."""
    study.update(variant="patched" if args.transport_patch else "upstream", stage="baseline",
                 harnessSHA256=sha(Path(__file__).read_bytes()))
    data = read(args.baseline, 4 * 1024**2)
    baseline = json.loads(data, object_pairs_hook=unique)
    validate(baseline)
    require(not baseline["requireAllPaths"] and "decoderStudy" not in baseline, "stock-baseline")
    study.update(baselineSHA256=sha(data), stockParity=baseline["parity"], stage="archive")
    source = read(args.ffmpeg_source, 12 * 1024**2)
    require(sha(source) == ARCHIVE, "source-identity")
    change = read(PATCH, 32 * 1024)
    require(sha(change) == PATCH_SHA256, "patch-identity")
    study.update(archiveSHA256=ARCHIVE, patchSHA256=PATCH_SHA256 if args.transport_patch else None,
                 stage="extract")
    with tarfile.open(fileobj=io.BytesIO(source), mode="r:xz") as archive:
        # Only the hash-pinned archive above may reach extraction.
        for item in archive:
            parts = Path(item.name).parts
            require(parts and parts[0] == "ffmpeg-7.1.6" and ".." not in parts
                    and (item.isfile() or item.isdir()), "member")
        archive.extractall(root, filter="data")
    src, build, tools = root / "ffmpeg-7.1.6", root / "build", root / "tools"
    for directory in (build, tools):
        directory.mkdir(mode=0o700)
    assembler = shutil.which("nasm")
    study["stage"] = "assembler"
    require(assembler is not None, "nasm")
    asm = read(Path(assembler).resolve(strict=True), 4 * 1024**2)
    require(sha(asm) == ASSEMBLER, "assembler-identity")
    (tools / "nasm").write_bytes(asm)
    (tools / "nasm").chmod(0o700)
    env = {"HOME": str(root), "TMPDIR": str(root), "PATH": str(tools) + os.pathsep + os.defpath, "LC_ALL": "C"}

    def command(stage, *cmd, cwd=build, data=b"", timeout=60):
        study["stage"] = stage
        return subprocess.run(cmd, cwd=cwd, input=data, env=env, stdout=subprocess.PIPE,
                              stderr=subprocess.STDOUT, check=True, timeout=timeout).stdout

    study["assemblerSHA256"] = ASSEMBLER
    if args.transport_patch:
        command("patch", "patch", "--batch", "--forward", "--fuzz=0", "-p1", cwd=src, data=change)
    study["configuration"] = OPTIONS
    command("configure", "../ffmpeg-7.1.6/configure", *OPTIONS, timeout=180)
    if args.transport_patch:
        study["policy"] = verify_policy(src, build, command)
    command("compile", "make", "-j2", "ffmpeg", timeout=900)
    binary = build / "ffmpeg"
    version = command("verify", binary, "-version")
    require(version.startswith(b"ffmpeg version 7.1.6 "), "decoder-version")
    study.update(stage="measure", version="7.1.6", versionReportSHA256=sha(version),
                 binarySHA256=sha(binary.read_bytes()))
    return baseline, binary


def compare(baseline, report, study, binary):
    """No change to the original bytes, decoder oracle, presentation or DSP is allowed."""
    study["stage"] = "compare"
    for field in ("fixture", "sources", "tools", "negativeControls", "specialPairs", "eq"):
        require(baseline[field] == report[field], "changed-control")
    require(baseline["pairs"].keys() == report["pairs"].keys(), "case-set")
    parts = 0
    for name, pair in report["pairs"].items():
        ref = baseline["pairs"][name]
        for key in ("sourceSHA256", "decodedSHA256", "render"):
            require(ref[key] == pair[key], "changed-pair")
        if pair["container"] == "flac":
            require(ref["losslessSeek"]["smallBlockSHA256"] == pair["losslessSeek"]["smallBlockSHA256"],
                    "changed-small-block")
        for expected, observed in zip(ref["parts"], pair["parts"], strict=True):
            for key in ("encodedSHA256", "encodedBytes", "duration", "skip", "discard", "sampleSeek"):
                require(expected[key] == observed[key], "changed-part")
            for key in ("sequential", "suffix"):
                require(expected["parity"][key] == observed["parity"][key], "changed-oracle")
            parts += 1
    require(parts == 114 and sha(binary.read_bytes()) == study["binarySHA256"], "study-identity")
    study.update(stage="compared", identicalParts=parts, stockReplays=parts)


def broken_caf(data):
    """Damage one structural property of the generated ALAC/CAF at a time."""
    def integer(offset):
        return int.from_bytes(data[offset:offset + 8], "big")

    cursor = 8
    while cursor + 12 <= len(data) and data[cursor:cursor + 4] != b"data":
        cursor += 12 + integer(cursor + 4)
    table = cursor + 12 + integer(cursor + 4)
    size, count = integer(table + 4), integer(table + 12)
    require(data[cursor:cursor + 4] == b"data" and data[table:table + 4] == b"pakt"
            and table + 12 + size == len(data) and count >= 2, "caf-layout")

    def replace(offset, value, width=8):
        return data[:offset] + value.to_bytes(width, "big", signed=True) + data[offset + width:]

    yield data[:table]
    yield data[:table + 9]
    yield data[:table] + b"free" + data[table + 4:]
    yield data[:-1]
    yield data[:-2]
    yield data[:table - 1] + data[table:]
    yield data[:table] + b"x" + data[table:]
    for bad_size in (-1, 4, 1024 * 1024 + 5):
        yield replace(cursor + 4, bad_size)
    for bad_size in (size + 1, size - 1, 65537):
        yield replace(table + 4, bad_size)
    for bad_count in (0, count - 1, count + 1, 1 << 20):
        yield replace(table + 12, bad_count)
    yield data[:-1] + bytes([data[-1] ^ 1])
    yield data[:-1] + bytes([data[-1] | 128])
    yield data[:table + 36] + b"\0" + data[table + 37:]
    slots = int.from_bytes(data[40:44], "big")
    require(data[8:12] == b"desc" and slots > 0 and integer(table + 20) == count * slots, "caf-frames")
    for valid in (-1, 0, count * slots + 1):
        yield replace(table + 20, valid)
    yield replace(table + 28, 1, 4)  # undeclared priming
    yield replace(table + 32, 1, 4)  # undeclared remainder
    yield replace(40, slots - 1, 4)
    yield data + b"x"
    longer = replace(table + 4, size + 1)
    yield longer + b"x"
    first = table + 36
    require(all(b & 128 for b in data[first:first + 2]) and data[first + 2] < 128, "caf-packet")
    yield longer[:first] + b"\x80" + longer[first:first + 2] + bytes([data[first + 2] | 128]) + data[first + 3:]
    yield data[:first + 3] + b"\0" + data[first + 4:]


def shifted_caf(data):
    """Move one byte between the first two packets without changing total size."""
    cursor = 8
    while cursor + 12 <= len(data) and data[cursor:cursor + 4] != b"data":
        cursor += 12 + int.from_bytes(data[cursor + 4:cursor + 12], "big")
    table = cursor + 12 + int.from_bytes(data[cursor + 4:cursor + 12], "big")
    require(data[table:table + 4] == b"pakt", "caf-index")
    ends = [i for i in range(table + 36, len(data)) if data[i] < 128]
    require(len(ends) >= 2 and data[ends[0]] < 127 and data[ends[1]] > 0, "caf-lengths")
    changed = bytearray(data)
    changed[ends[0]] += 1
    changed[ends[1]] -= 1
    return bytes(changed)


def exercise(root, decoder, baseline, cases, signal, encode, decode, env, lengths, study, inspect, check_timing):
    """Require exact suffixes through the last raw frame, even after a block change."""
    counts = dict(parts=0, seeks=0, pipes=0, rejectedCAF=0, partialCAF=0, mp3WithoutTiming=0)
    evidence = hashlib.sha256()
    output = ("-map", "0:a:0", "-threads", "1", "-c:a", "pcm_s32le", "-f", "s32le",
              "-protocol_whitelist", "pipe", "pipe:1")
    path = root / "repeat.bin"

    def probe(*args, data=b"", refused=False):
        child = subprocess.run([*decoder, "-v", "warning", *args, *output], input=data, capture_output=True,
                               env=env, timeout=30)
        if refused:
            require(child.returncode > 0 and not child.stdout, "accepted-invalid-caf")
        else:
            require(child.returncode == 0 and b"could not seek" not in child.stderr.lower(), "transport-error")
        return child.stdout

    for case in cases:
        if case.container not in ("caf", "flac") and case.codec not in ("mp3", "aac", "vorbis"):
            continue
        source, canonical = signal(case.depth, case.channels)
        stride, width = 4 * case.channels, case.channels * case.depth // 8
        for index, frames in enumerate((*lengths, 90_017)):
            probe_info = study["probe"] = dict(case=case.name, frames=frames)
            start = sum(lengths[:index]) if index < len(lengths) else 0
            repeats = frames // sum(lengths) + 1
            pcm = (source * repeats)[start * width:(start + frames) * width]
            encode(case, path, pcm)
            original = read(path, 1024 * 1024)
            raw = decode(path)  # Independent system decoder, no study options.
            require(len(raw) % stride == 0, "reference-alignment")
            check_timing(case, frames, inspect(case, path), len(raw) // stride)
            if case.lossless:
                require(raw == (canonical * repeats)[start * stride:(start + frames) * stride], "lossless")
            if index < len(lengths):
                part = baseline["pairs"][case.name]["parts"][index]
                require(sha(original) == part["encodedSHA256"]
                        and sha(raw) == part["parity"]["sequential"]["sha256"], "fixture")
            require(probe("-i", path) == raw, "sequential")
            require(probe("-i", "pipe:0", data=original) == raw, "pipe")
            counts["parts"] += 1
            counts["pipes"] += 1
            mark = case.rate // 25
            targets = {0, 1, 7, mark - 1, mark, mark + 1, 4095, 4096, 4097, 4607, 4608, 4609,
                       frames // 3, frames // 2, 3 * frames // 4, frames - 7, frames - 1, frames}
            if index == len(lengths):
                targets.update((case.rate // 2, case.rate // 3, frames - 15000, frames - 8000,
                                frames - 2000, frames - 1197, frames - 917))
            for target in sorted(targets):
                probe_info["targetFrame"] = target
                actual = probe("-ss", f"{target / case.rate:.6f}", "-i", path)
                require(actual == raw[target * stride:], "seek")
                counts["seeks"] += 1
            del probe_info["targetFrame"]
            if case.codec == "mp3":
                # No duration tag means no authority to guess an end trim.
                no_tag = subprocess.run(
                    ["ffmpeg", "-v", "error", "-nostdin", "-threads", "1", "-filter_threads", "1",
                     "-protocol_whitelist", "pipe", "-f", "s24le", "-ar", str(case.rate), "-ac", "2",
                     "-i", "pipe:0", "-threads", "1", "-c:a", "libmp3lame", "-b:a", "192k",
                     "-write_xing", "0", "-f", "mp3", "-protocol_whitelist", "pipe", "pipe:1"],
                    input=pcm, capture_output=True, check=True, env=env, timeout=30).stdout
                untrimmed = decode(data=no_tag)
                require(len(untrimmed) > len(raw) and probe("-i", "pipe:0", data=no_tag) == untrimmed,
                        "guessed-trim")
                counts["mp3WithoutTiming"] += 1
            if case.container == "caf":
                for ordinal, broken in enumerate(broken_caf(original), 1):
                    probe_info["invalidTable"] = ordinal
                    probe("-i", "pipe:0", data=broken, refused=True)
                    counts["rejectedCAF"] += 1
                del probe_info["invalidTable"]
                # A valid aggregate byte count cannot authenticate packet
                # boundaries. Even with -xerror a decoder may write a prefix.
                # Capture it as a failed transfer. Never feed it to playback.
                child = subprocess.run([*decoder, "-xerror", "-i", "pipe:0", *output],
                                       input=shifted_caf(original), capture_output=True, env=env, timeout=30)
                require(child.returncode > 0 and len(child.stdout) == 4096 * stride
                        and raw.startswith(child.stdout), "caf-partial-output")
                counts["partialCAF"] += 1
            require(path.read_bytes() == original, "changed-source")
            evidence.update(json.dumps([case.name, frames, sha(original), sha(raw), sorted(targets)]).encode())
            path.unlink()
    del study["probe"]
    require(counts == dict(parts=54, seeks=1080, pipes=54, rejectedCAF=90, partialCAF=3, mp3WithoutTiming=6),
            "coverage")
    return dict(counts, extendedFrames=90_017, evidenceSHA256=evidence.hexdigest())
