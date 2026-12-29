"""Sample windows on the codec harness's own bounded, seekable fixtures."""

CAP = 96 * 1024  # Separate limits for the original and its decoded PCM.
FAILED_PATHS = (["directSeek"], ["forwardOnly"], ["directSeek", "forwardOnly"])


def kinds(row):
    """Count a pair once even when both original paths failed."""
    seek = (row["losslessSeek"]["seek40ms"] if "losslessSeek" in row
            else row["lossySeek"]["status"])
    parts = [part["parity"] for part in row["parts"]]
    direct = seek == "FAILED" or any(p["inputSeek"] != p["suffix"] for p in parts)
    pipe = row["transport"]["pipe"] == "FAILED" or any(p["forwardOnly"] != p["sequential"] for p in parts)
    return [key for key, failed in (("directSeek", direct), ("forwardOnly", pipe)) if failed]


def requests(rate, frames):
    """Nonmonotonic (first frame, count) reads, including an exact EOF and a repeated suffix."""
    mark = rate // 25
    return (
        (frames - 1, 1), (1, frames - 1), (frames // 2, frames - frames // 2),
        (0, frames), (mark, frames - mark), (4095, 3), (frames - 7, 7),
        (256, 3), (frames, 0), (1023, 3), (257, 767), (4096, 4095),
        # Include both edges of the authored zero run in each part of signal().
        (2730, 131), (4065, 131), (mark, frames - mark),
    )


def window_digest(reads, hashes, sha):
    """Bind each measured window to its position, count and order, including repeat and EOF."""
    return sha(b"".join(start.to_bytes(4, "big") + count.to_bytes(4, "big") + bytes.fromhex(digest)
                        for (start, count), digest in zip(reads, hashes)))


def reference_digest(case, frames, presented, sha):
    """Take a separate fingerprint from the first sequential decode before any replay."""
    stride = case.channels * 4
    reads = requests(case.rate, frames)
    return window_digest(reads, [sha(presented[a * stride:(a + n) * stride]) for a, n in reads], sha)


def run_case(case, index, path, reference, presented, facts, raw_paths, probe, support):
    """Reopen the generated file once for sequential decode. Never use a pipe result."""
    require, sha = support["require"], support["sha"]
    frames, stride = support["LENGTHS"][index], case.channels * 4
    require(raw_paths in FAILED_PATHS and "suffixSHA256" in facts["sampleSeek"], "recovery-prerequisite")
    require(type(facts["raw"]) is int and 0 < frames <= facts["raw"] <= CAP // stride,
            "recovery-pcm-budget")

    def verified_size():
        try:
            require(path.name == f"generated-{index}.bin" and not path.is_symlink()
                    and path.is_file(), "recovery-source")
            with path.open("rb") as source:
                data = source.read(CAP + 1)
        except OSError:
            raise support["Failure"]("recovery-source") from None
        require(0 < len(data) <= CAP and len(data) == facts["encodedBytes"]
                and sha(data) == facts["encodedSHA256"], "recovery-original")
        return len(data)

    encoded = verified_size()
    raw = support["decode"](path)
    require(verified_size() == encoded and len(raw) == facts["raw"] * stride, "recovery-extent")
    fresh = support["presentation"](case, frames, facts.copy(), raw)
    require(len(fresh) == frames * stride and fresh == presented, "recovery-presentation")
    support["fidelity"](case, reference, fresh)
    hashes = []
    for start, count in requests(case.rate, frames):
        actual = support["run"](probe, str(case.rate), str(case.channels), str(frames),
                                str(start), str(count), data=fresh)
        require(actual == presented[start * stride:(start + count) * stride], "recovery-window")
        hashes.append(sha(actual))
    result = {"kinds": raw_paths.copy(), "encodedBytes": encoded, "rawBytes": len(raw),
              "windowSHA256": hashes}
    check_case(case, index, {**facts, "recovery": result}, reference, raw_paths, support)
    return result


def check_case(case, index, facts, reference, raw_paths, support):
    """Validate replay separately from the unchanged direct-seek and pipe gates."""
    require, sha = support["require"], support["sha"]
    if raw_paths == []:
        require("recovery" not in facts and "sequentialWindowsSHA256" not in facts, "unexpected-recovery")
        return
    measured = facts.get("recovery")
    require(raw_paths in FAILED_PATHS and isinstance(measured, dict) and set(measured) == {
        "kinds", "encodedBytes", "rawBytes", "windowSHA256"
    } and measured["kinds"] == raw_paths, "recovery-paths")
    frames, stride = support["LENGTHS"][index], case.channels * 4
    require(type(measured["encodedBytes"]) is int and 0 < measured["encodedBytes"] <= CAP
            and measured["encodedBytes"] == facts["encodedBytes"]
            and type(measured["rawBytes"]) is int and type(facts["raw"]) is int
            and frames <= facts["raw"] <= CAP // stride
            and measured["rawBytes"] == facts["raw"] * stride, "recovery-bytes")
    reads, hashes = requests(case.rate, frames), measured["windowSHA256"]
    require(isinstance(hashes, list) and len(hashes) == len(reads), "recovery-count")
    sample, suffixes = facts["sampleSeek"], {}
    target = (case.rate // 25, frames - case.rate // 25)
    for (start, count), digest in zip(reads, hashes):
        require(support["valid_hash"](digest) and (digest == sha(b"")) == (count == 0), "recovery-hash")
        require((digest == sample["suffixSHA256"]) == ((start, count) == target), "recovery-suffix")
        if case.lossless:
            require(digest == sha(reference[start * stride:(start + count) * stride]), "recovery-canonical")
        if start + count == frames:
            require(suffixes.setdefault(start, digest) == digest, "recovery-repeat")
    if not case.lossless:
        require(suffixes[0] == sample["origin"]["presentationSHA256"], "recovery-origin")
    if edges := support["sample_edges"](case, index):
        require([suffixes[min(start, frames)] for start in edges] == sample["edgeSHA256"], "recovery-edges")
    require(window_digest(reads, hashes, sha) == facts["sequentialWindowsSHA256"], "recovery-sequential")
