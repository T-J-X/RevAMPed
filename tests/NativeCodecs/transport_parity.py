"""Independent byte comparisons against the decoder's own sequential output.

An acceptable signal relative to the source does not imply that jumping into a
lossy file reproduced the same samples. Keep the signal and transport tests.
"""
import hashlib
import json


def digest(data):
    return hashlib.sha256(data).hexdigest()


def measure(raw, direct, pipe, start, frames, stride, require):
    """Compare whole outputs, including tail length. Never search for an offset."""
    def evidence(data):
        if data is None:
            return None  # Refusal is distinct from a successful empty decode.
        require(len(data) % stride == 0, "partial-transport-frame")
        return {"frames": len(data) // stride, "sha256": digest(data)}

    require(stride > 0 and 0 <= start < frames and frames * stride <= len(raw), "parity-window")
    n = (frames - start) * stride
    suffix = raw[start * stride:]
    return {
        "sequential": evidence(raw), "suffix": evidence(suffix),
        "inputSeek": evidence(direct), "forwardOnly": evidence(pipe),
        "pipePrefixSHA256": digest(pipe[:len(raw)]) if pipe is not None and len(pipe) >= len(raw) else None,
        # Also compare just the known presentation interval, so differences
        # confined to decoder padding remain distinguishable from a bad seek.
        "presentedSHA256": digest(direct[:n]) if direct is not None and len(direct) >= n else None,
    }


def check(case, index, part, reference, row, support):
    require, valid_hash = support["require"], support["valid_hash"]
    value = part["parity"]
    require(isinstance(value, dict) and set(value) == {
        "sequential", "suffix", "inputSeek", "forwardOnly", "presentedSHA256", "pipePrefixSHA256"
    }, "parity-fields")
    for key in ("sequential", "suffix", "inputSeek", "forwardOnly"):
        item = value[key]
        if item is None and key in ("inputSeek", "forwardOnly"):
            continue
        require(isinstance(item, dict) and set(item) == {"frames", "sha256"}
                and type(item["frames"]) is int and item["frames"] >= 0
                and valid_hash(item["sha256"])
                and (item["sha256"] == digest(b"")) == (item["frames"] == 0), "parity-buffer")
    raw, suffix = value["sequential"], value["suffix"]
    direct, pipe = value["inputSeek"], value["forwardOnly"]
    sample = part["sampleSeek"]
    require(raw["frames"] == part["raw"] and suffix["frames"] == part["raw"] - sample["startFrame"],
            "parity-extent")
    if case.lossless:
        require(raw["sha256"] == digest(reference), "parity-source")
    else:
        origin = sample["origin"]
        require(raw["sha256"] == origin["rawSHA256"] and suffix["sha256"] == origin["suffixSHA256"],
                "parity-lossy-origin")
        require((raw["sha256"] == origin["presentationSHA256"]) == (part["tail"] == 0),
                "parity-lossy-tail")
    require((suffix["sha256"] == sample["suffixSHA256"]) == (part["tail"] == 0), "parity-origin")
    count = None if direct is None else direct["frames"]
    presented = value["presentedSHA256"]
    if count is None or count < sample["frames"]:
        require(presented is None, "parity-short")
    else:
        require(valid_hash(presented), "parity-presentation")
        if count == sample["frames"]:
            require(presented == direct["sha256"], "parity-exact-extent")
        if direct == suffix:
            require(presented == sample["suffixSHA256"], "parity-exact-window")

    prefix = value["pipePrefixSHA256"]
    if pipe is None or pipe["frames"] < raw["frames"]:
        require(prefix is None, "parity-pipe-short")
    else:
        require(valid_hash(prefix), "parity-pipe-prefix")
        if pipe["frames"] == raw["frames"]:
            require(prefix == pipe["sha256"], "parity-pipe-extent")

    # The original tests use the first part. Bind them to the same command
    # outputs, including a missing file, a zero-length decode and a shifted tail.
    if index != 0:
        return
    transport = row["transport"]
    require((pipe == raw) == (transport["pipe"] == "PASS"), "parity-pipe")
    if pipe != raw:
        if case.codec == "mp3":
            require(pipe is not None and prefix == raw["sha256"] and part["discard"] > 0
                    and pipe["frames"] == raw["frames"] + part["discard"], "parity-padding")
        else:
            require(case.container == "caf" and pipe is None, "parity-pipe-refusal")
    if case.lossless:
        seek = row["losslessSeek"]
        require((direct == suffix) == (seek["seek40ms"] == "PASS")
                and seek.get("returnedFrames", suffix["frames"]) == count, "parity-lossless")
    else:
        seek = row["lossySeek"]
        require(count == seek.get("returnedFrames")
                and (direct == suffix) == (seek.get("exactSuffixOffset") == 0), "parity-lossy")


def report(rows):
    """Count failing parts separately from affected pairs and overlapping paths."""
    direct = pipes = missed = presentation = empty = 0
    discarded = refused = 0
    direct_pairs, pipe_pairs = set(), set()
    evidence = {}
    for name, row in rows.items():
        evidence[name] = []
        for index, part in enumerate(row["parts"]):
            p = part["parity"]
            if p["inputSeek"] != p["suffix"]:
                direct_pairs.add(name)
                direct += 1
                if p["inputSeek"] is not None and p["inputSeek"]["frames"] == 0:
                    empty += 1
                if p["presentedSHA256"] != part["sampleSeek"]["suffixSHA256"]:
                    presentation += 1
                if index == 0 and row.get("lossySeek", {}).get("status") == "PASS":
                    missed += 1
            if p["forwardOnly"] != p["sequential"]:
                pipe_pairs.add(name)
                pipes += 1
                if p["forwardOnly"] is None:
                    refused += 1
                elif (row["codec"] == "mp3" and part["discard"] > 0
                      and p["pipePrefixSHA256"] == p["sequential"]["sha256"]
                      and p["forwardOnly"]["frames"] == p["sequential"]["frames"] + part["discard"]):
                    discarded += 1
            evidence[name].append([part["encodedSHA256"], part["sampleSeek"]["suffixSHA256"], p])
    extra_direct = sum(rows[key]["losslessSeek"]["seek40ms"] == "PASS" if rows[key]["lossless"]
                       else rows[key]["lossySeek"]["status"] == "PASS" for key in direct_pairs)
    extra_pipe = sum(rows[key]["transport"]["pipe"] == "PASS" for key in pipe_pairs)
    return {
        "additionalPaths": extra_direct + extra_pipe,
        "method": "sequential-s32le-both-parts-v1", "status": "FAILED" if direct or pipes else "PASS",
        "parts": sum(map(len, evidence.values())), "directFailedParts": direct, "pipeFailedParts": pipes,
        "presentationFailures": presentation, "emptyInputSeeks": empty,
        "pipeRefusals": refused, "mp3UntrimmedParts": discarded,
        "directFailedPairs": len(direct_pairs), "pipeFailedPairs": len(pipe_pairs),
        "affectedPairs": len(direct_pairs | pipe_pairs), "signalPassButDifferent": missed,
        "evidenceSHA256": digest(json.dumps(evidence, sort_keys=True, separators=(",", ":")).encode()),
    }
