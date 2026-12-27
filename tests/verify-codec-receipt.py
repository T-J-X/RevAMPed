#!/usr/bin/env python3
"""Reject inconsistent measurements in a current synthetic codec receipt.

Run after scripts/verify-codecs.py --json FILE. No media inputs or decoder calls.
"""
import argparse
from copy import deepcopy
import json
from pathlib import Path
import runpy


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("receipt", type=Path, help="JSON from the unmodified baseline run")
    path = parser.parse_args().receipt
    validate = runpy.run_path(str(Path(__file__).resolve().parents[1] / "scripts/verify-codecs.py"))["validate_receipt"]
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
    validate(original)
    print(f"PASS codec receipt, {rejected} inconsistent results rejected")


if __name__ == "__main__":
    main()
