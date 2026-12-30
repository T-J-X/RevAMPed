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
    exact = original["parity"]["status"]
    expected = "PASS" if original["directSeek"] == original["forwardOnly"] == exact == "PASS" else "PARTIAL"
    failed = dict(original, status="FAILED", requireAllPaths=True)
    blocked = {k: original[k] for k in ("schema", "scope", "host", "fixture", "nativeApp",
                                        "physicalOutput", "plex", "requireAllPaths")}
    blocked.update(status="BLOCKED", missing=["ffmpeg", "ffprobe"])
    no_swift = dict(blocked, missing=["swiftc"])
    no_recovery = dict(original)
    del no_recovery["recovery"]
    no_parity = dict(original)
    del no_parity["parity"]
    cases = [
        (0, original, expected), (1, original, "FAILED"), (2, original, "FAILED"), (-9, original, "FAILED"),
        (1, failed, "FAILED"), (0, failed, "FAILED"), (2, blocked, "BLOCKED"), (0, blocked, "FAILED"),
        (2, dict(blocked, missing=[]), "FAILED"), (2, dict(blocked, missing=["unknown"]), "FAILED"),
        (2, dict(blocked, sampleSeek=original["sampleSeek"]), "FAILED"),
        (0, None, "FAILED"), (1, None, "FAILED"), (0, {}, "FAILED"),
        (0, dict(original, sampleSeek={}), "FAILED"),
        (2, no_swift, "BLOCKED"), (2, dict(no_swift, missing=["swiftc", "swiftc"]), "FAILED"),
        (2, dict(no_swift, recovery=original["recovery"]), "FAILED"),
        (2, dict(blocked, parity=original["parity"]), "FAILED"),
        (0, dict(original, scope="synthetic-ffmpeg-transport-study"), "FAILED"),
        (0, dict(original, decoderStudy={"variant": "patched"}), "FAILED"),
        (0, no_parity, "FAILED"), (0, dict(original, parity={}), "FAILED"),
        (0, no_recovery, "FAILED"), (0, dict(original, recovery={}), "FAILED"),
        (0, dict(original, recovery=dict(original["recovery"], requires="forward-only")), "FAILED"),
    ]
    marker = f"PASS codec receipt, {rejected} inconsistent results rejected, {len(cases)} exit checks passed"
    args = SimpleNamespace(mode="codecs", archive=None)
    for index, (code, data, status) in enumerate(cases):
        def child(command, *, stdout, **kwargs):
            if command[0] == "swiftc":
                if data and "swiftc" in data.get("missing", []):
                    raise FileNotFoundError("swiftc")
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
        facts = stage.get("facts", {})
        if (result != {"PASS": 0, "PARTIAL": 2}.get(status, 1) or wave["status"] != status
                or stage.get("exit") != code or stage["status"] != status
                or (facts.get("referenceHarness") == "PASS") != usable
                or ("parity" in facts) != usable or (usable and facts["parity"] != original["parity"])
                or ("recovery" in facts) != usable or (usable and facts["recovery"] != original["recovery"])
                or (status == "BLOCKED" and facts.get("missing") != data["missing"])
                or controls["status"] != ("PASS" if usable else "BLOCKED")
                or ("exit" in controls) != usable):
            raise RuntimeError(f"Incorrect codec exit handling in case {index}")
    return marker


def check_parity(original, proof, reject):
    """A signal tolerance must never stand in for sample equality."""
    parity, pairs = proof["PARITY"], original["pairs"]
    case = next(c for c in proof["matrix"]() if c.codec == "aac" and c.rate == 48000)
    length, mark, stride = proof["LENGTHS"][0], case.rate // 25, 8
    source = proof["signal"](24, 2)[1][:length * stride]
    # Simulate a decoder with a tiny residual in both channels. The new
    # position differs from its own sequential presentation by a single bit.
    raw = bytearray(source)
    raw[::4] = b"\x01" * (len(raw) // 4)
    direct = raw[mark * stride:]
    direct[len(direct) // 2] ^= 1
    signal = proof["lossy_seek"](case, direct, source, raw)

    def measure(seek, pipe, start=mark):
        return parity["measure"](raw, seek, pipe, start, length, stride, proof["require"])

    data = measure(direct, raw)
    if (signal["status"] != "PASS" or data["inputSeek"] == data["suffix"]
            or data["presentedSHA256"] == data["suffix"]["sha256"]
            or data["forwardOnly"] != data["sequential"]):
        raise RuntimeError("Missed a one-bit seek error")
    empty = measure(b"", None)
    if empty["inputSeek"]["frames"] != 0 or empty["forwardOnly"] is not None:
        raise RuntimeError("Confused an empty success with refusal")
    tail = measure(raw[mark * stride:] + bytes(stride), raw + bytes(stride))
    if (tail["inputSeek"] == tail["suffix"] or tail["forwardOnly"] == tail["sequential"]
            or tail["presentedSHA256"] != tail["suffix"]["sha256"]
            or tail["pipePrefixSHA256"] != tail["sequential"]["sha256"]):
        raise RuntimeError("Missed a trailing frame")
    for args in ((b"x", None), (None, b"x"), (None, None, length), (None, None, -1)):
        try:
            measure(*args)
        except proof["Failure"]:
            continue
        raise RuntimeError("Accepted an invalid transport buffer or position")

    summary = original["parity"]
    for key, value in summary.items():
        bad = float(value) if type(value) is int else "invalid"
        reject("parity summary " + key, dict(original, parity={**summary, key: bad}))
    reject("parity claim", dict(original, parity=dict(summary, unconditional=True)))

    # Recalculate the digest so validation has to check independent evidence.
    def tamper(name, index, field, value):
        row = deepcopy(original)
        part = row["pairs"][name]["parts"][index]
        part["parity"][field] = value
        row["parity"] = parity["report"](row["pairs"])
        reject(f"parity {name} {index} {field}", row)

    wav = "wav-pcm_s16le-44100-16-2"
    for index, part in enumerate(pairs[wav]["parts"]):
        p = part["parity"]
        for field in ("sequential", "inputSeek", "forwardOnly", "suffix"):
            for item in (dict(p[field], frames=True), dict(p[field], sha256="invalid"),
                         dict(p[field], frames=float(p[field]["frames"]))):
                tamper(wav, index, field, item)
        for field in ("presentedSHA256", "pipePrefixSHA256"):
            for value in (None, "f" * 64):
                tamper(wav, index, field, value)
        tamper(wav, index, "suffix", p["sequential"])
        tamper(wav, index, "sequential", dict(p["sequential"], sha256="a" * 64))
        tamper(wav, index, "extra", True)
        tamper(wav, index, "inputSeek", None)
        tamper(wav, index, "forwardOnly", None)
    for name, row in pairs.items():
        p = row["parts"][0]["parity"]
        if row["codec"] == "mp3" and row["transport"]["pipe"] == "FAILED":
            tamper(name, 0, "pipePrefixSHA256", "e" * 64)
            tamper(name, 0, "forwardOnly", dict(p["forwardOnly"], frames=p["forwardOnly"]["frames"] + 1))
        if row["container"] == "caf" and p["forwardOnly"] is None:
            tamper(name, 0, "forwardOnly", empty["inputSeek"])
        if row["container"] == "flac" and p["inputSeek"] == empty["inputSeek"]:
            tamper(name, 0, "inputSeek", None)
        if row["codec"] == "aac" and p["inputSeek"] != p["suffix"]:
            tamper(name, 0, "inputSeek", p["suffix"])


def check_origin(original, proof, reject):
    """Alter agreeing transport hashes together and recompute all three summaries."""
    def changed(row, label):
        row["sampleSeek"] = proof["sample_report"](row["pairs"], row["summary"])
        row["parity"] = proof["PARITY"]["report"](row["pairs"])
        row["recovery"] = proof["recovery_report"](row["pairs"])
        reject(label, row)

    def corrupt_sequential(p, digest):
        if p["forwardOnly"] == p["sequential"]:
            p["forwardOnly"]["sha256"] = digest
        if p["pipePrefixSHA256"] == p["sequential"]["sha256"]:
            p["pipePrefixSHA256"] = digest
        p["sequential"]["sha256"] = digest

    for name, pair in original["pairs"].items():
        if pair["lossless"]:
            continue
        for index, part in enumerate(pair["parts"]):
            row = deepcopy(original)
            p = row["pairs"][name]["parts"][index]["parity"]
            corrupt_sequential(p, "b" * 64)
            changed(row, f"raw and pipe changed together {name} {index}")

            for field in ("rawSHA256", "suffixSHA256", "presentationSHA256"):
                row = deepcopy(original)
                sample = row["pairs"][name]["parts"][index]["sampleSeek"]
                sample["origin"][field] = "invalid"
                changed(row, f"invalid whole decode {name} {index} {field}")
            if part["tail"]:
                row = deepcopy(original)
                sample = row["pairs"][name]["parts"][index]["sampleSeek"]
                sample["origin"]["presentationSHA256"] = sample["origin"]["rawSHA256"]
                changed(row, f"decoder tail counted as presentation {name} {index}")
            if "recovery" in part or "edgeSHA256" in part["sampleSeek"]:
                # Both transport and origin agree on a wrong hash. A separate
                # actual origin read or the Swift whole window must reject it.
                row = deepcopy(original)
                target = row["pairs"][name]["parts"][index]
                target["sampleSeek"]["origin"]["presentationSHA256"] = "a" * 64
                if not part["tail"]:
                    target["sampleSeek"]["origin"]["rawSHA256"] = "a" * 64
                    corrupt_sequential(target["parity"], "a" * 64)
                changed(row, f"contradictory origin window {name} {index}")


def check_recovery(original, proof, reject):
    """Independently count raw failures. Recovery never changes either raw verdict."""
    pairs, summary = original["pairs"], original["recovery"]
    affected = {}
    for name, pair in pairs.items():
        direct = pair["losslessSeek"]["seek40ms"] if pair["lossless"] else pair["lossySeek"]["status"]
        paths = [part["parity"] for part in pair["parts"]]
        kinds = ["directSeek"] if direct == "FAILED" or any(p["inputSeek"] != p["suffix"] for p in paths) else []
        if pair["transport"]["pipe"] == "FAILED" or any(p["forwardOnly"] != p["sequential"] for p in paths):
            kinds.append("forwardOnly")
        if kinds:
            affected[name] = kinds
    expected = {"failedPaths": sum(map(len, affected.values())), "pairs": len(affected),
                "parts": 2 * len(affected), "reads": 30 * len(affected), "byteLimit": 96 * 1024}
    if any(summary[key] != value for key, value in expected.items()):
        raise RuntimeError("Recovery does not cover exactly the measured failures")
    for key in ("SWIFT_READER", "WINDOW_PROBE", "RECOVERY_SOURCE", "PARITY_SOURCE"):
        row = deepcopy(original)
        del row["sources"][str(proof[key].relative_to(ROOT))]
        reject("missing recovery input " + key, row)
    for key, value in {
        "status": "FAILED", "method": "input-side", "requires": "forward-only",
        "evidenceSHA256": "0" * 64, "unconditional": True,
        **{key: value + 1 for key, value in expected.items()},
    }.items():
        reject("recovery summary " + key, dict(original, recovery={**summary, key: value}))
    for key, value in expected.items():
        reject("recovery summary type " + key, dict(original, recovery={**summary, key: float(value)}))

    def recompute(label, row):
        row["recovery"] = proof["recovery_report"](row["pairs"])
        reject("recovery " + label, row)

    # A toolchain can pass all raw paths. In that case no recovery is permitted.
    clean = next(name for name in pairs if name not in affected)
    example = next(iter(affected), None)
    for index in (0, 1):
        row = deepcopy(original)
        extra = pairs[example]["parts"][index]["recovery"] if example else {}
        row["pairs"][clean]["parts"][index]["recovery"] = extra
        recompute(f"unexpected part {index}", row)
    if not affected:
        return

    for index in (0, 1):
        row = deepcopy(original)
        del row["pairs"][example]["parts"][index]["recovery"]
        reject(f"missing recovery part {index}", row)
    for kinds in (["directSeek"], ["forwardOnly"], ["directSeek", "forwardOnly"]):
        name = next((name for name in affected if affected[name] == kinds), None)
        if name:
            row = deepcopy(original)
            wrong = ["forwardOnly"] if kinds == ["directSeek"] else ["directSeek"]
            row["pairs"][name]["parts"][1]["recovery"]["kinds"] = wrong
            recompute(f"wrong raw paths {name}", row)

    part = pairs[example]["parts"][1]["recovery"]
    cap = expected["byteLimit"]
    for key, values in {
        "kinds": ([], part["kinds"] * 2),
        "encodedBytes": (0, 1, part["encodedBytes"] - 1, cap + 1, True, float(part["encodedBytes"])),
        "rawBytes": (0, cap + 1, part["rawBytes"] - 4, float(part["rawBytes"])),
        "windowSHA256": ([], part["windowSHA256"][:-1], part["windowSHA256"] * 2),
        "unconditional": (True,),
    }.items():
        for i, value in enumerate(values):
            row = deepcopy(original)
            row["pairs"][example]["parts"][1]["recovery"][key] = value
            recompute(f"{key} variant {i}", row)
    row = deepcopy(original)
    for name in affected:
        for item in row["pairs"][name]["parts"]:
            item["recovery"]["windowSHA256"] = []
    recompute("zero total reads", row)

    for key, value in (("encodedBytes", 1), ("encodedBytes", True), ("sequentialWindowsSHA256", "f" * 64)):
        row = deepcopy(original)
        row["pairs"][example]["parts"][0][key] = value
        recompute("independent measurement " + key, row)
    row = deepcopy(original)
    del row["pairs"][example]["parts"][0]["sequentialWindowsSHA256"]
    reject("missing sequential windows", row)

    # Recalculate the sample aggregate alone. Recovery must independently
    # bind the encoded original even when its replacement is a valid digest.
    row = deepcopy(original)
    row["pairs"][example]["parts"][0]["encodedSHA256"] = "a" * 64
    row["sampleSeek"] = proof["sample_report"](row["pairs"], row["summary"])
    reject("recovery original changed", row)

    # Use real measured hashes from the wrong positions. Check lossy edges
    # separately from lossless canonical bytes, with a fresh aggregate each time.
    for lossless in (True, False):
        name = next((name for name in affected if pairs[name]["lossless"] == lossless), None)
        if name is None:
            continue
        windows = pairs[name]["parts"][0]["recovery"]["windowSHA256"]
        for label, replacements in (
            ("invalid digest", {5: "short"}), ("empty data", {5: windows[8]}),
            ("nonempty EOF", {8: windows[0]}), ("suffix", {4: windows[0], 14: windows[0]}),
            ("repeat", {14: windows[0]}), ("unexpected suffix", {5: windows[4]}),
            ("wrong length", {5: windows[3]}), ("different three-frame window", {5: windows[7]}),
            ("wrong last frame", {0: windows[1]}),
        ):
            row = deepcopy(original)
            target = row["pairs"][name]["parts"][0]["recovery"]["windowSHA256"]
            for index, digest in replacements.items():
                target[index] = digest
            recompute(f"{name} {label}", row)


def check_process_edges(proof):
    """A nonzero exit after PCM is not a rejection before decoding."""
    for code, stdout, stderr, expected in (
        (1, b"partial", b"", "rejected-after-partial-output"),
        (1, b"\0", b"", "rejected-after-partial-output"),
        (1, b"{\n\n}\n", b"", "rejected-after-partial-output"),
        (-9, b"", b"", "terminated-by-signal"),
        (0, b"correct", b"Could not seek to position", "input-seek-refused"),
    ):
        with patch.object(subprocess, "run", return_value=subprocess.CompletedProcess([], code, stdout, stderr)):
            try:
                proof["decode"]("synthetic", seek=0.04, allow_rejection=True, require_seek=True)
            except proof["Failure"] as failure:
                if str(failure) == expected:
                    continue
                raise
        raise RuntimeError("Accepted partial or recovered decoder output")


def check_metadata_edges():
    controls = runpy.run_path(str(ROOT / "tests/NativeCodecs/transport_controls.py"))
    for code, stdout, expected in (
            (1, b"{\n\n}\n", None), (1, b"", None),
            (1, b'{"packets":[{}]}', "rejected-after-partial-metadata"),
            (0, b"{}", "missing-metadata"), (2, b"{}", "probe-process"),
            (-9, b"{}", "terminated-by-signal")):
        with patch.object(subprocess, "run", return_value=subprocess.CompletedProcess([], code, stdout, b"")):
            try:
                result = controls["probe"](Path("synthetic"), "-show_packets")
            except controls["proof"]["Failure"] as failure:
                if str(failure) != expected:
                    raise
            else:
                if expected is not None or result is not None:
                    raise RuntimeError("Unexpected metadata result")
    with patch.object(subprocess, "run", side_effect=subprocess.TimeoutExpired("ffprobe", 30)):
        try:
            controls["probe"](Path("synthetic"), "-show_packets")
        except controls["proof"]["Failure"] as failure:
            if str(failure) == "timeout":
                return
            raise
    raise RuntimeError("A timed-out probe is not a format refusal")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("receipt", type=Path, help="JSON from the unmodified baseline run")
    path = parser.parse_args().receipt
    proof = runpy.run_path(str(ROOT / "scripts/verify-codecs.py"))
    validate = proof["validate_receipt"]
    check_process_edges(proof)
    check_metadata_edges()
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

    reject("study passed to stock gate", dict(original, scope="synthetic-ffmpeg-transport-study"))
    reject("study marker on stock receipt", dict(original, decoderStudy={"variant": "patched"}))
    reject("statuses without measurements", {
        "status": "PASS", "directSeek": "PASS", "forwardOnly": "PASS", "summary": {},
    })
    # Include every formerly unmeasured 40 ms seek. All of these formats
    # also have independent checks at start, near EOF, EOF and beyond EOF.
    omit = ["pairs.wav-pcm_s16le-44100-16-2", "pairs.ogg-opus-48000-24-2.lossySeek",
            "pairs.flac-flac-48000-24-2.losslessSeek.seek512Block",
            "pairs.m4a-aac-44100-24-2.transport", "specialPairs.tiny", "eq.48000",
            "tools.ffmpeg.versionReportSHA256", "tools.swiftc.versionReportSHA256",
            "sources", "summary", "negativeControls", "recovery"]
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

    check_parity(original, proof, reject)
    check_origin(original, proof, reject)
    check_recovery(original, proof, reject)
    validate(original)
    print(check_cloud_exits(original, rejected))


if __name__ == "__main__":
    main()
