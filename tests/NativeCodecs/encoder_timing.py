#!/usr/bin/env python3
"""Optional independent timing control for the pinned Linux study. Synthetic bytes only."""
import json
import os
from pathlib import Path
import re
import runpy
import shutil
import subprocess
import tempfile
from fractions import Fraction
from hashlib import sha256

SOURCE = Path(__file__).resolve()
ROOT = SOURCE.parents[2]
VERIFIER = ROOT / "scripts/verify-codecs.py"
FIXTURES = SOURCE.with_name("library_transport.py")
# Debian stable amd64 lame 3.100-6+b3, usr/bin/lame. No fetch or installation.
LAME = "09b4b5c27915c767d9ad6591671e0d54705970ea694cfc4de0cb4df4c2133829"
VERIFIER_SHA256 = sha256(VERIFIER.read_bytes()).hexdigest()
PROOF = runpy.run_path(str(VERIFIER))


def measure():
    reference = PROOF
    require, sha = reference["require"], reference["sha"]
    sources = {VERIFIER.name: VERIFIER_SHA256, FIXTURES.name: sha(FIXTURES.read_bytes()),
               SOURCE.name: sha(SOURCE.read_bytes())}
    fixtures = runpy.run_path(str(FIXTURES))
    candidate = shutil.which("lame")
    require(candidate and 0 < Path(candidate).stat().st_size <= 1024**2, "lame-unavailable")
    with Path(candidate).open("rb") as binary:
        image = binary.read(1024**2 + 1)
    require(sha(image) == LAME, "lame-version")
    with tempfile.TemporaryDirectory(prefix="revamped-timing-") as work:
        root = Path(work)
        tool, source, output = root / "lame", root / "noise.pcm", root / "synthetic.mp3"
        tool.write_bytes(image)
        tool.chmod(0o700)
        env = dict(PATH=os.defpath, HOME=work, TMPDIR=work, LC_ALL="C")
        version = subprocess.run([tool, "--version"], env=env, cwd=root, stdout=subprocess.PIPE,
                                 stderr=subprocess.STDOUT, timeout=30, check=True).stdout
        require(re.match(rb"LAME(?: (?:32|64)bits)? version 3\.100(?:\s|$)", version.lstrip()),
                "lame-version-report")
        tools = {name: reference["tool_facts"](name) for name in ("ffmpeg", "ffprobe")}
        tools["lame"] = dict(version="3.100", versionReportSHA256=sha(version))
        rows = []
        for channels in (1, 2):
            for frames in (84137, 84144):
                pcm = fixtures["noise"](12000, frames, channels)
                source.write_bytes(pcm)
                for name, mode in (("cbr8", ["--cbr", "-b", "8"]), ("cbr32", ["--cbr", "-b", "32"]),
                                   ("abr8", ["--abr", "8"])):
                    subprocess.run([tool, "--silent", "--nohist", "--noreplaygain", "-r", "-s", "12",
                                    "--bitwidth", "24", "--signed", "--little-endian",
                                    "-m", "m" if channels == 1 else "j", *mode, "--resample", "12", source, output],
                                   env=env, cwd=root, capture_output=True, timeout=30, check=True)
                    require(0 < output.stat().st_size <= 1024**2 and source.read_bytes() == pcm, "fixture")
                    meta = json.loads(reference["run"]("ffprobe", "-v", "error", *reference["ALLOW"],
                                                      "-show_packets", "-show_streams", "-of", "json", output))
                    audio, = meta["streams"]
                    require(audio["codec_name"] == "mp3" and audio["channels"] == channels
                            and int(audio["sample_rate"]) == 12000, "audio")
                    duration = int(audio["duration_ts"]) * Fraction(audio["time_base"]) * 12000
                    sides = [x for p in meta["packets"] for x in p.get("side_data_list", [])]
                    skip = sum(x.get("skip_samples", 0) for x in sides)
                    discard = sum(x.get("discard_padding", 0) for x in sides)
                    raw = reference["decode"](output)
                    require(duration == 149 * 576 and len(meta["packets"]) == 149, "packet-count")
                    if name == "cbr8":
                        require(skip == discard == 0 and len(raw) == duration * channels * 4, "untagged-raw-only")
                    else:
                        require(skip == 1105 and duration - skip - discard == frames
                                and len(raw) == frames * channels * 4, "mp3-tag-or-decoded-count")
                    rows.append(dict(channels=channels, samples=frames, mode=name, initialSkip=skip, discard=discard,
                                     decodedSamples=len(raw) // (channels * 4),
                                     eligibility="rawOnly" if name == "cbr8" else "exactLength",
                                     sourceSHA256=sha(pcm), encodedSHA256=sha(output.read_bytes()), rawSHA256=sha(raw)))
                    output.unlink()
    require(all(sha(path.read_bytes()) == sources[path.name] for path in (VERIFIER, FIXTURES, SOURCE)),
            "changed-timing-source")
    return dict(status="MEASURED", scope="synthetic-mp3-12khz-encoder-timing", encoderSHA256=LAME,
                exactLengthScope="decoded-sample-count-per-channel-only", tools=tools,
                sourceSHA256=sources[SOURCE.name], sources=sources, controls=rows)


if __name__ == "__main__":
    try:
        print(json.dumps(measure(), sort_keys=True))
    except PROOF["Failure"] as error:
        raise SystemExit("Independent timing control stopped · " + str(error)) from None
    except (OSError, ValueError, KeyError, IndexError, TypeError, subprocess.SubprocessError) as error:
        raise SystemExit("Independent timing control failed · " + type(error).__name__) from None
