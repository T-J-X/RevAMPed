#!/usr/bin/env python3
"""Reject inconsistent measurements in a current synthetic codec receipt.

Run after scripts/verify-codecs.py --json FILE. No media inputs or decoder calls.
"""
import argparse
from contextlib import redirect_stdout
from copy import deepcopy
import io
import json
from pathlib import Path
import runpy
import subprocess
import tempfile
from types import SimpleNamespace
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[1]


def check_cloud_exits(original, rejected):
    """Exercise the real wave gate with isolated child completions, never another encode."""
    run = runpy.run_path(str(ROOT / "scripts/verify-cloud.py"))["run_wave"]
    expected = "PASS" if original["directSeek"] == original["forwardOnly"] == "PASS" else "PARTIAL"
    failed = dict(original, status="FAILED", requireAllPaths=True)
    blocked = {k: original[k] for k in ("schema", "scope", "host", "fixture", "nativeApp",
                                        "physicalOutput", "plex", "requireAllPaths")}
    blocked.update(status="BLOCKED", missing=["ffmpeg", "ffprobe"])
    cases = [
        (0, original, expected), (1, original, "FAILED"), (2, original, "FAILED"), (-9, original, "FAILED"),
        (1, failed, "FAILED"), (0, failed, "FAILED"), (2, blocked, "BLOCKED"), (0, blocked, "FAILED"),
        (2, dict(blocked, missing=[]), "FAILED"), (2, dict(blocked, missing=["unknown"]), "FAILED"),
        (2, dict(blocked, sampleSeek=original["sampleSeek"]), "FAILED"),
        (0, None, "FAILED"), (1, None, "FAILED"), (0, {}, "FAILED"),
        (0, dict(original, sampleSeek={}), "FAILED"),
    ]
    marker = f"PASS codec receipt, {rejected} inconsistent results rejected, {len(cases)} exit checks passed"
    args = SimpleNamespace(mode="codecs", archive=None)
    for index, (code, data, status) in enumerate(cases):
        def child(command, *, stdout, **kwargs):
            if command[0] == "swiftc":
                stdout.write(b"Swift version 6.4.4\n")
            elif command[1] == "scripts/verify-codecs.py":
                if data is not None:
                    Path(command[-1]).write_text(json.dumps(data))
                return subprocess.CompletedProcess(command, code)
            elif command[1] == "tests/verify-codec-receipt.py":
                stdout.write(marker.encode())
            else:
                raise RuntimeError("Unexpected test process")
            return subprocess.CompletedProcess(command, 0)

        with tempfile.TemporaryDirectory() as tmp, patch.object(subprocess, "run", child), \
                patch.dict(run.__globals__, MANIFEST=()), redirect_stdout(io.StringIO()):
            result = run(args, Path(tmp))
            wave = json.loads((Path(tmp) / "receipt.json").read_bytes())
        _, stage, controls = wave["stages"]
        usable = status in {"PASS", "PARTIAL"}
        if (result != {"PASS": 0, "PARTIAL": 2}.get(status, 1) or wave["status"] != status
                or stage.get("exit") != code or stage["status"] != status
                or (stage.get("facts", {}).get("referenceHarness") == "PASS") != usable
                or controls["status"] != ("PASS" if usable else "BLOCKED")
                or ("exit" in controls) != usable):
            raise RuntimeError(f"Incorrect codec exit handling in case {index}")
    return marker


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("receipt", type=Path, help="JSON from the unmodified baseline run")
    path = parser.parse_args().receipt
    proof = runpy.run_path(str(ROOT / "scripts/verify-codecs.py"))
    validate = proof["validate_receipt"]
    original = json.loads(path.read_bytes())
    validate(original)

    rejected = 0

    def reject(label, changed):
        nonlocal rejected
        try:
            validate(changed)
        except ValueError:
            rejected += 1
            return
        raise RuntimeError(f"Accepted invalid codec evidence ({label})")

    reject("statuses without measurements", {
        "status": "PASS", "directSeek": "PASS", "forwardOnly": "PASS", "summary": {},
    })
    # Include every formerly unmeasured 40 ms seek. All of these formats
    # also have independent checks at start, near EOF, EOF and beyond EOF.
    omit = ["pairs.wav-pcm_s16le-44100-16-2", "pairs.ogg-opus-48000-24-2.lossySeek",
            "pairs.flac-flac-48000-24-2.losslessSeek.seek512Block",
            "pairs.m4a-aac-44100-24-2.transport", "specialPairs.tiny", "eq.48000",
            "tools.ffmpeg.versionReportSHA256", "sources", "summary", "negativeControls"]
    for case in ("ogg-flac-96000-24-2", "caf-alac-48000-24-2", "wv-wavpack-48000-24-2", "tta-tta-48000-24-2"):
        omit.extend((f"pairs.{case}.losslessSeek", f"pairs.{case}.losslessSeek.edgeSeeks"))
    pairs = original["pairs"]
    mp3 = "mp3-mp3-44100-24-2"
    aac = "m4a-aac-48000-24-2"
    padding = pairs[mp3]["parts"][0]["discard"]
    wrong = {
        "pairs": {}, "summary": {}, "summary.pipePassed": original["summary"]["pipePassed"] + 1,
        "summary.edgeSeeks": 20, "summary.lossyPairs": 7.0, "negativeControls": 10,
        "eq.44100.maxErrorDB": float("nan"), "eq.48000.bands": 9,
        "nativeApp": "PASS", "physicalOutput": "PASS", "plex": "PASS",
        "failures": {"case": "seek"}, "specialPairs.tiny.frames": 2,
        "pairs.m4a-aac-44100-24-2.lossySeek.targetFrames": 0,
        "pairs.wav-pcm_s16le-44100-16-2.transport.pipe": "NOT RUN",
        "pairs.flac-flac-44100-16-2.transport.truncated": "PASS",
        "pairs.ogg-flac-96000-24-2.losslessSeek.seek40ms": "NOT RUN",
        "pairs.tta-tta-48000-24-2.decodedSHA256": "0" * 64,
        "pairs.ogg-opus-48000-24-2.codec": "mp3",
        "pairs.caf-alac-48000-24-2.parts": [],
        "pairs.flac-flac-44100-24-2.losslessSeek.returnedFrames": -1,
        "pairs.flac-flac-48000-16-2.losslessSeek.returnedFrames": False,
        "pairs.flac-flac-48000-24-2.losslessSeek.edgeSeeks": 5.0,
        "pairs.mp3-mp3-48000-24-2.transport.reason": "rejected",
        "pairs.caf-alac-48000-24-2.transport.untrimmedFrames": padding,
        f"pairs.{mp3}.transport.untrimmedFrames": float(padding),
        f"pairs.{aac}.lossySeek.targetFrames": float(pairs[aac]["lossySeek"]["targetFrames"]),
        "pairs.ogg-opus-48000-24-2.lossySeek.exactSuffixOffset": False,
    }
    for key in ("directSeek", "forwardOnly"):
        wrong[key] = "FAILED" if original[key] == "PASS" else "PASS"
    if "FAILED" in (original["directSeek"], original["forwardOnly"]):
        wrong["requireAllPaths"] = True
    else:
        wrong["requireAllPaths"] = 1
    for field in [*omit, *wrong]:
        row = deepcopy(original)
        *keys, key = field.split(".")
        target = row
        for parent in keys:
            target = target[parent]
        if field in wrong:
            target[key] = wrong[field]
        else:
            del target[key]
        reject(field, row)

    # The partial baseline deliberately records failed seeks. A failure still
    # needs a possible count, reason and offset, even if totals do not change.
    def reject_seek(name, reason, **evidence):
        row = deepcopy(original)
        target = pairs[name]["lossySeek"]["targetFrames"]
        row["pairs"][name]["lossySeek"] = {
            "status": "FAILED", "targetFrames": target, "reason": reason, **evidence,
        }
        reject(f"{name} {reason} {evidence}", row)

    target = pairs[mp3]["lossySeek"]["targetFrames"]
    reject_seek(mp3, "rejected", returnedFrames=0)
    reject_seek(mp3, "rejected", exactSuffixOffset=0)
    reject_seek(mp3, "lossy-snr")
    reject_seek(mp3, "short", returnedFrames=-1)
    reject_seek(mp3, "short", returnedFrames=target)
    reject_seek(mp3, "lossy-snr", returnedFrames=target - 1)
    reject_seek(mp3, "lossy-snr", returnedFrames=float(target))
    reject_seek(mp3, "unexpected-presentation-length", returnedFrames=target)
    vorbis = "ogg-vorbis-48000-24-2"
    raw = pairs[vorbis]["lossySeek"]["targetFrames"] + pairs[vorbis]["parts"][0]["tail"]
    for offset in (-1, 127, 129, 128.0):
        reject_seek(vorbis, "unexpected-presentation-length", returnedFrames=raw + 128,
                    exactSuffixOffset=offset)

    for key, value in (("raw", 8190), ("encodedSHA256", ""), ("tail", 0.5), ("minimumSNRdB", 0)):
        row = deepcopy(original)
        row["pairs"]["m4a-aac-48000-24-2"]["parts"][0][key] = value
        reject("AAC " + key, row)
    row = deepcopy(original)
    row["sources"]["scripts/verify-codecs.py"] = "0" * 64
    reject("different source", row)

    # Preserve the original controls. Then exercise the new proof separately,
    # including malformed totals and attempts to turn a conditional replay
    # into a working forward-only path.
    row = deepcopy(original)
    del row["sampleSeek"]
    reject("missing sample replay", row)
    sample = original["sampleSeek"]
    for key, value in {
        "status": "FAILED", "method": "input-side", "requires": "forward-only",
        "parts": float(sample["parts"]), "edgeSeeks": 89, "negativeControls": 6,
        "directFailuresCovered": sample["directFailuresCovered"] + 1,
        "pipeFailuresConditional": sample["pipeFailuresConditional"] + 1,
        "evidenceSHA256": "0" * 64, "unconditional": True,
    }.items():
        row = deepcopy(original)
        row["sampleSeek"][key] = value
        reject("sample summary " + key, row)

    flac = "flac-flac-48000-24-2"
    for name, index in ((mp3, 0), (flac, 1)):
        row = deepcopy(original)
        del row["pairs"][name]["parts"][index]["sampleSeek"]
        reject("missing part replay", row)

    # Recompute the aggregate deliberately so a stale digest cannot be the
    # only reason a shifted position, swapped part or bad edge is rejected.
    first = pairs[flac]["parts"][0]["sampleSeek"]
    edges = pairs[vorbis]["parts"][0]["sampleSeek"]["edgeSHA256"]
    for name, index, changed in (
        (flac, 1, {"startFrame": first["startFrame"] - 1}),
        (flac, 1, {"startFrame": float(first["startFrame"])}),
        (flac, 1, {"frames": first["frames"]}),
        (flac, 0, {"frames": float(first["frames"])}),
        (flac, 1, {"suffixSHA256": first["suffixSHA256"]}),
        (mp3, 1, {"suffixSHA256": "short"}),
        (mp3, 1, {"suffixSHA256": edges[-2]}),
        (flac, 0, {"edgeSHA256": list(reversed(first["edgeSHA256"]))}),
        (vorbis, 0, {"edgeSHA256": edges[:-1]}),
        (vorbis, 0, {"edgeSHA256": [*edges[:-1], edges[0]]}),
        (vorbis, 0, {"edgeSHA256": [*edges[:-2], edges[1], edges[-1]]}),
        (flac, 0, {"controlSHA256": {}}),
        (flac, 0, {"controlSHA256": dict(first["controlSHA256"], early=first["suffixSHA256"])}),
        (flac, 1, {"controlSHA256": first["controlSHA256"]}),
        (aac, 1, {"authorization": "assumed"}),
    ):
        row = deepcopy(original)
        row["pairs"][name]["parts"][index]["sampleSeek"].update(changed)
        row["sampleSeek"] = proof["sample_report"](row["pairs"], row["summary"])
        reject(f"sample {name} {index} {next(iter(changed))}", row)

    for name, key in ((mp3, "decodedSHA256"), (aac, "encodedSHA256"), (vorbis, "suffixSHA256")):
        row = deepcopy(original)
        pair = row["pairs"][name]
        second = pair["parts"][1]
        target = pair if key == "decodedSHA256" else second if key == "encodedSHA256" else second["sampleSeek"]
        target[key] = "a" * 64
        reject("unbound replay " + key, row)

    validate(original)
    print(check_cloud_exits(original, rejected))


if __name__ == "__main__":
    main()
