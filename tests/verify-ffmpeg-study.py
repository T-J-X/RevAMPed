#!/usr/bin/env python3
"""Cross-check four local synthetic reports. The system result remains independent."""
import argparse
from copy import deepcopy
import json
from pathlib import Path
import runpy
from tempfile import TemporaryDirectory
from types import SimpleNamespace
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[1]
MODULE = ROOT / "tests/NativeCodecs/ffmpeg_reference.py"
study = runpy.run_path(str(MODULE))
proof = runpy.run_path(str(ROOT / "scripts/verify-codecs.py"))
require, sha = study["require"], study["sha"]
# Independently retained C93 sequence of generated part identities, exact
# sequential output digests and targets. Re-qualify on a new encoder build.
EXTENSION_SHA256 = "7a661d2ee9f555df577e99e60f4a9629e64e2de29128189a9bea7bc5a7b69d52"
# Synthetic low-rate, static cover and movie-index measurements. Keep the
# expected raw AAC frames visible even when an edit rounds presentation time.
LIBRARY_SHA256 = "5420b88be50df4bdb23c95959d15be8b50dbf29cd92126144cd3c0a113a9a00c"
HELPERS_SHA256 = "b34dfeda12c79d2fe22f39513e2bfc7d5cd5bfd90b1d681cfbc466218edfc791"
LIBRARY = MODULE.with_name("library_transport.py")
POLICY = MODULE.with_name("TransportPolicyProbe.c")


def aac_raw():
    rows = {}
    for rate, frames, duration, raw in ((44100, 220637, 220632, 221184), (48000, 240137, 240144, 240640)):
        name = f"m4a-aac-{rate}-24-2"
        rows["cover-" + name] = dict(sampleRate=rate, sourceFrames=19218, durationFrames=19218,
                                    rawFrames=19456, skip=1024, discard=0)
        for placement in ("early", "late"):
            rows[name + "-" + placement] = dict(sampleRate=rate, sourceFrames=frames,
                                                durationFrames=duration, rawFrames=raw, skip=1024, discard=0)
    return rows


def library_controls():
    return dict(mp3=30, covers=6, movies=8, seeks=320, pipes=40, emptyPipes=4, reopened=4, invalidTags=2,
                invalidTagRawSeeks=20, invalidTagRawPipes=2, evidenceSHA256=LIBRARY_SHA256,
                sourceSHA256=sha(LIBRARY.read_bytes()), aacRawParity=aac_raw())


def policy_controls():
    return dict(streamLayouts=13, inputModes=5, history=20, timestamps=10, helpersSHA256=HELPERS_SHA256,
                sourceSHA256=sha(POLICY.read_bytes()))


def equal(left, right):
    """Distinguish booleans, integer counts and floats, including nested values."""
    def canonical(value):
        return json.dumps(value, allow_nan=False, sort_keys=True, separators=(",", ":"))
    require(canonical(left) == canonical(right), "different records")


def check(reports, baseline_digest):
    stock, strict, upstream, patched = reports
    proof["validate_receipt"](stock)
    require(stock["requireAllPaths"] is False, "baseline flag")
    complete = stock["directSeek"] == stock["forwardOnly"] == stock["parity"]["status"] == "PASS"
    equal(strict, dict(stock, requireAllPaths=True, status="PASS" if complete else "FAILED"))

    # Check every unchanged byte oracle and every recorded tool input. Never
    # accept the study scope as a system receipt or a claim of native playback.
    scope = "synthetic-ffmpeg-transport-study"
    for result, variant in ((upstream, "upstream"), (patched, "patched")):
        require(result["scope"] == scope and result["requireAllPaths"] is True, "study scope")
        detail = result["decoderStudy"]
        for key in ("binarySHA256", "versionReportSHA256"):
            require(proof["valid_hash"](detail[key]), "build fingerprint")
        common = dict(stage="measured", variant=variant, archiveSHA256=study["ARCHIVE"],
                      assemblerSHA256=study["ASSEMBLER"], harnessSHA256=sha(MODULE.read_bytes()),
                      configuration=study["OPTIONS"], baselineSHA256=baseline_digest,
                      stockParity=stock["parity"], identicalParts=114, stockReplays=114, version="7.1.6",
                      binarySHA256=detail["binarySHA256"], versionReportSHA256=detail["versionReportSHA256"])
        if variant == "upstream":
            equal(detail, dict(common, patchSHA256=None))
            equal(upstream, dict(strict, scope=scope, decoderStudy=detail))
        else:
            require(detail["binarySHA256"] != upstream["decoderStudy"]["binarySHA256"], "same binary")
            equal(detail["versionReportSHA256"], upstream["decoderStudy"]["versionReportSHA256"])
            equal(detail, dict(common, patchSHA256=study["PATCH_SHA256"],
                  policy=policy_controls(), library=library_controls(),
                  controls=dict(parts=54, seeks=1080, pipes=54, rejectedCAF=90, partialCAF=3,
                                mp3WithoutTiming=6, extendedFrames=90017, evidenceSHA256=EXTENSION_SHA256)))

    require(sha(study["PATCH"].read_bytes()) == study["PATCH_SHA256"], "patch")
    pairs = patched["pairs"]
    for case in proof["matrix"]():
        name = case.name
        before, after = stock["pairs"][name], pairs[name]
        proof["check_pair"](case, after)
        expected_row = dict(before, parts=after["parts"], transport=dict(pipe="PASS",
                            truncated=before["transport"]["truncated"]))
        if case.lossless:
            seek = {k: v for k, v in before["losslessSeek"].items()
                    if k not in ("returnedFrames", "decodeFromStart40ms")}
            expected_row["losslessSeek"] = dict(seek, seek40ms="PASS")
        else:
            target = proof["LENGTHS"][0] - case.rate // 25
            expected_row["lossySeek"] = dict(status="PASS", exactSuffixOffset=0, targetFrames=target,
                returnedFrames=target + before["parts"][0]["tail"], minimumSNRdB=after["lossySeek"]["minimumSNRdB"])
        equal(after, expected_row)
        for a, b in zip(before["parts"], after["parts"], strict=True):
            parity = a["parity"]
            expected = dict(parity, inputSeek=parity["suffix"], forwardOnly=parity["sequential"],
                            pipePrefixSHA256=parity["sequential"]["sha256"],
                            presentedSHA256=a["sampleSeek"]["suffixSHA256"])
            unchanged = {k: v for k, v in a.items() if k not in ("recovery", "sequentialWindowsSHA256")}
            equal(b, dict(unchanged, parity=expected))

    summary = proof["summarize"](pairs, stock["specialPairs"])
    parity = proof["PARITY"]["report"](pairs)
    require(parity["status"] == "PASS" and summary["pipePassed"] == 57
            and not summary["losslessInputSeekFailed"] and not summary["lossyInputSeekFailed"], "coverage")
    equal(patched, dict(strict, scope=scope, decoderStudy=patched["decoderStudy"], pairs=pairs,
                        directSeek="PASS", forwardOnly="PASS", status="PASS", summary=summary,
                        sampleSeek=proof["sample_report"](pairs, summary), parity=parity,
                        recovery=proof["recovery_report"](pairs)))


def reject_mutations(reports, digest):
    """Confirm status-only, shifted and relabelled reports cannot clear this gate."""
    def expect_failure(index, path, change):
        modified = deepcopy(reports)
        group = modified[index]
        for key in path[:-1]:
            group = group[key]
        key = path[-1]
        group[key] = change(group[key])
        try:
            check(modified, digest)
        except (ValueError, proof["Failure"]):
            return
        raise ValueError("accepted mutation")

    def flip(value):
        return ("0" if value[0] != "0" else "1") + value[1:]

    expect_failure(1, ["requireAllPaths"], lambda _: False)
    expect_failure(2, ["decoderStudy", "variant"], lambda _: "patched")
    expect_failure(3, ["scope"], lambda _: reports[0]["scope"])
    expect_failure(3, ["decoderStudy", "binarySHA256"], lambda _: reports[2]["decoderStudy"]["binarySHA256"])
    for key in ("patchSHA256", "baselineSHA256", "versionReportSHA256"):
        expect_failure(3, ["decoderStudy", key], flip)
    expect_failure(3, ["decoderStudy", "controls", "seeks"], lambda n: n - 1)
    expect_failure(3, ["decoderStudy", "controls", "evidenceSHA256"], flip)
    expect_failure(3, ["decoderStudy", "controls", "partialCAF"], lambda _: 0)
    expect_failure(3, ["decoderStudy", "stockReplays"], lambda _: True)
    for group, controls in (("policy", policy_controls()), ("library", library_controls())):
        for key, observed in controls.items():
            if key == "aacRawParity":
                for name, row in observed.items():
                    for field in row:
                        expect_failure(3, ["decoderStudy", group, key, name, field], lambda n: n + 1)
            else:
                expect_failure(3, ["decoderStudy", group, key], flip if key.endswith("SHA256") else lambda n: n - 1)
    expect_failure(3, ["pairs", "flac-flac-44100-16-2", "losslessSeek", "smallBlockSHA256"], flip)
    for name, field in (("m4a-aac-44100-24-2", "inputSeek"), ("mp3-mp3-48000-24-2", "forwardOnly"),
                        ("ogg-vorbis-48000-24-2", "inputSeek"), ("caf-alac-48000-24-2", "forwardOnly")):
        part = ["pairs", name, "parts", 1]
        expect_failure(3, [*part, "encodedSHA256"], flip)
        expect_failure(3, [*part, "parity", field, "sha256"], flip)
        expect_failure(3, [*part, "parity", field, "frames"], lambda n: n - 1)


def check_probe_context():
    """A failed secondary jump must identify its generated part without logging paths."""
    case = next(c for c in proof["matrix"]() if c.container == "flac")
    width = case.channels * 4
    frames = 8191
    raw = bytes(width * frames)
    progress = {}
    # Exercise the same failure path as the CLI with a deterministic one-byte
    # corruption at the second jump. No processes, real recordings or URLs.
    outcomes = [SimpleNamespace(returncode=0, stdout=b, stderr=b"")
                for b in (raw, raw, raw, b"x" + raw[width + 1:])]
    part = {"encodedSHA256": sha(b"fixture"), "parity": {"sequential": {"sha256": sha(raw)}}}
    stock = {"pairs": {case.name: {"parts": [part]}}}
    with TemporaryDirectory() as tmp, patch.object(study["subprocess"], "run", side_effect=outcomes):
        try:
            study["exercise"](Path(tmp), (), stock, [case], lambda *_: (b"", raw),
                              lambda _, path, __: path.write_bytes(b"fixture"), lambda _: raw,
                              {}, (frames,), progress, lambda *_: {"duration": frames}, proof["check_timing"])
        except study["StudyFailure"] as error:
            require(str(error) == "seek", "bad failure reason")
            equal(progress, {"probe": dict(case=case.name, frames=frames, targetFrame=1)})
            return
    raise ValueError("accepted probe mismatch")


def check_library_failures():
    library = runpy.run_path(str(LIBRARY))
    # The helper has its own loaded exception class. Even a nested process
    # refusal must go through the caller's safe, fixed-code exception channel.
    def refuse(_root, _decoder, progress, _require, inner):
        progress["probe"] = dict(case="synthetic", frames=8191, targetFrame=1)
        raise inner["Failure"]("deliberately private diagnostics")

    progress = {}
    with patch.dict(library["exercise"].__globals__, measure=refuse):
        try:
            library["exercise"](None, (), {}, progress, proof["require"])
        except proof["Failure"] as error:
            equal(str(error), "library-proof-refused")
            equal(progress, {"probe": dict(case="synthetic", frames=8191, targetFrame=1)})
        else:
            raise ValueError("accepted failed library control")

    tag = bytearray(256)
    tag[:4] = b"Info"
    tag[4:8] = (15).to_bytes(4, "big")
    tag[8:12] = (149).to_bytes(4, "big")
    tag[141:144] = ((576 << 12) + 1105).to_bytes(3, "big")
    durations = [576] * 147 + [570, 0]

    def validate(data, sizes):
        log = b"".join(f"encoder -> duration:{n}\n".encode() for n in sizes)
        library["verify_short_padding"](data, log, 84137, require)
    validate(tag, durations)
    for broken, values in ((tag[:141], durations), (tag, durations[:-1]), (tag, durations[:-2] + [569, 1]),
                           (tag[:141] + b"\0" * 115, durations), (tag, [575] + durations[1:])):
        try:
            validate(broken, values)
        except study["StudyFailure"]:
            continue
        raise ValueError("accepted wrong packet evidence")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    for field in ("baseline", "strict", "upstream", "patched"):
        parser.add_argument(field, type=Path)
    args = parser.parse_args()
    raw = [study["read"](p, 4 * 1024**2) for p in vars(args).values()]
    reports = [json.loads(data, object_pairs_hook=study["unique"]) for data in raw]
    check(reports, sha(raw[0]))
    reject_mutations(reports, sha(raw[0]))
    check_probe_context()
    check_library_failures()
    print("PASS matching stock, strict and isolated builds with 114 exact seek and pipe comparisons")


if __name__ == "__main__":
    try:
        main()
    except (OSError, KeyError, ValueError, IndexError, TypeError, AttributeError,
            OverflowError, RecursionError, proof["Failure"]):
        raise SystemExit("FAILED inconsistent decoder study") from None
