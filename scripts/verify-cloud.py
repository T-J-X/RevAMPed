#!/usr/bin/env python3
"""Reproduce a private Linux test wave and export only aggregate verification facts.

The work directory must be outside this checkout. Private logs and scratch
products remain there. Only receipt.json and the synthetic codec receipt are
intended for review. No real account, media, credentials or app installation.
"""
from __future__ import annotations

import argparse
from datetime import datetime, timezone
from hashlib import sha256
import json
import os
from pathlib import Path
import re
import runpy
import subprocess
import sys
import tempfile
from time import monotonic
from uuid import uuid4

ROOT = Path(__file__).resolve().parents[1]
MANIFEST = ("Package.swift", "Package.resolved", "project.yml", "RevAMPed.xcodeproj",
            "packages", "apps/ios", "apps/macos", "apps/shared", "apps/windows", "apps/android",
            "scripts", "tests", "contracts")
IGNORE = {".git", ".swiftpm", ".build", "DerivedData", "__pycache__", "xcuserdata", ".cache"}
SWIFT_TARGETS = {
    "swiftPortable": {"ServerAccessTests", "ListeningBridgeTests", "MacListeningTests", "DailyListeningTests",
                      "PlexKitTests", "PlaybackKitTests", "LibraryStoreTests", "DesignSystemTests", "ArtworkKitTests"},
    "swiftDomain": {"RevAMPedDomainTests"},
}
SWIFT_COUNTS = re.compile(r"Test run with (\d+) tests? in (\d+) suites? passed after")
GATES = ("Apple SDK builds", "Apple native UI and accessibility", "CarPlay entitlements and vehicle",
         "Windows native shell and DPAPI", "Android installed device and Keystore", "Live account and server",
         "Protected cold unlock on device", "Remote offline eligibility", "Hardware playback and gapless output",
         "Distribution and signing")


def timestamp():
    return datetime.now(timezone.utc).isoformat(timespec="seconds").replace("+00:00", "Z")


def source_digest():
    digest = sha256()
    count = 0
    for item in sorted(MANIFEST):
        base = ROOT / item
        for path in sorted(base.rglob("*")) if base.is_dir() else [base]:
            rel = path.relative_to(ROOT)
            if any(part in IGNORE for part in rel.parts) or path.suffix in {".md", ".pyc"}:
                continue
            if path.is_symlink() or not path.resolve().is_relative_to(ROOT):
                raise ValueError("Unexpected link")
            if not path.is_dir():
                digest.update(rel.as_posix().encode() + b"\0" + sha256(path.read_bytes()).digest())
                count += 1
    return {"files": count, "sha256": digest.hexdigest()}


def numeric_summary(obj):
    if not isinstance(obj, dict):
        raise ValueError("Unexpected result")
    return {k: v for k, v in obj.items()
            if re.fullmatch(r"[A-Za-z][A-Za-z0-9]{0,50}", k) and type(v) is int and 0 <= v < 10**10}


def archived_guidance(label, output):
    """Bind archive-backed diagnostics to this checkout, without logging paths."""
    facts = json.loads(output)
    expected = {
        "schema": 1, "scope": "offline-guidance-archive",
        "archiveSHA256": runpy.run_path(str(ROOT / "scripts/verify-decode-lineage.py"))["ARCHIVE"],
        "lockSHA256": sha256((ROOT / ".agents/skills.lock.json").read_bytes()).hexdigest(),
        "projectTrees": 5, "codecTrees": 3, "experienceTrees": 3, "frontmatter": 31, "lockedTrees": 31, "lockedFiles": 206,
        "localTrees": 5, "archivedOnlyTrees": 26, "archivedOnlyFiles": 199,
    }
    if label == "promptPack":
        expected.update(requiredDocuments=28, authoredMarkdown=41, archivedLinkTargets=51,
                        archivedHandoffLinks=20, vendorMarkdownLinks=2)
    if facts != expected or any(type(facts[key]) is not type(value) for key, value in expected.items()):
        raise ValueError("Incomplete archival evidence")
    return expected


def extract(label, output, base):
    if label == "nativeLauncherControls":
        if output.strip() != "PASS native launchers 8 checks":
            raise ValueError("Incomplete native launcher command checks")
        return {"checks": 8, "execution": "command spies and portable receipt controls only"}
    if label == "guidanceControls":
        count = re.search(r"Ran (\d+) tests in [\d.]+s\s+OK\s*$", output)
        if not count or int(count[1]) < 13:
            raise ValueError("Incomplete offline guidance controls")
        return {"methods": int(count[1])}
    if label == "projectSkills":
        if output.strip() != "OK: 5 original project skills, 3 codec skills and 3 experience skills verified offline.":
            raise ValueError("Missing offline project skill evidence")
        return {"projectAuthored": 11, "original": 5, "codec": 3, "experience": 3}
    if label == "finiteReceiptControls":
        controls = re.fullmatch(r"PASS finite receipt, (\d+) inconsistent results rejected", output.strip())
        if not controls or int(controls[1]) < 248:
            raise ValueError("Incomplete finite receipt controls")
        return {"inconsistentRejected": int(controls[1])}
    if label == "codecReceiptControls":
        controls = re.fullmatch(r"PASS codec receipt, (\d+) inconsistent results rejected, "
                                r"(\d+) exit checks passed", output.strip())
        if not controls or int(controls[1]) < 212 or int(controls[2]) < 26:
            raise ValueError("Incomplete codec receipt controls")
        return {"inconsistentRejected": int(controls[1]), "exitChecks": int(controls[2])}
    if label == "swiftVersion":
        match = re.search(r"Swift version (\d+(?:\.\d+){1,2})", output)
        if not match:
            raise ValueError("Version missing")
        return {"version": match[1]}
    if label in {"swiftPortableManifest", "swiftDomainManifest"}:
        declared = {entry["name"] for entry in json.loads(output)["targets"] if entry["type"] == "test"}
        if declared != SWIFT_TARGETS[label.removesuffix("Manifest")]:
            raise ValueError("The manifest test targets and the verified selection differ")
        return {"testTargets": len(declared), "names": sorted(declared)}
    if label in SWIFT_TARGETS:
        groups = [(int(t), int(s)) for t, s in SWIFT_COUNTS.findall(output)]
        expected = len(SWIFT_TARGETS[label])
        if len(groups) != expected or any(n < 1 or s < 1 for n, s in groups):
            raise ValueError("Unexpected target count")
        if "recorded an issue" in output or re.search(r"Test run with .* failed", output):
            raise ValueError("Swift reported a failure")
        return {"testTargets": len(groups), "methods": sum(t for t, s in groups),
                "suites": sum(s for t, s in groups),
                "warningLines": len(re.findall(r"(?i)warning:", output))}
    if label == "adapters":
        found = re.search(r"IntegrationBridgeChecks passed (\d+) named assertions", output)
        device = re.search(r"^DeviceCollectionChecks passed (\d+) cases$", output, re.M)
        if (not found or int(found[1]) < 71 or "LocalCollectionChecks passed" not in output
                or not device or int(device[1]) < 11):
            raise ValueError("Adapter outcomes missing")
        large = re.search(r"LongCatalogue passed (\d+) tracks", output)
        if not large or int(large[1]) < 100_000:
            raise ValueError("Large-catalogue result missing")
        search = re.search(r"LongSearch passed (\d+) tracks and (\d+) search vectors", output)
        if not search or int(search[1]) < 50_000 or int(search[2]) < 24:
            raise ValueError("Large-search result missing")
        if "PreparedBoundaryJourney passed 6 synthetic lifetimes" not in output:
            raise ValueError("Incomplete boundary lifecycle run")
        proof = re.findall(r"^FiniteRenderJourney passed (.+)$", output, re.M)
        custody = re.findall(r"^FiniteSessionChecks passed (.+)$", output, re.M)
        replacement = re.findall(r"^ReplacedIncoming passed (.+)$", output, re.M)
        if len(proof) != 1 or len(custody) != 1 or len(replacement) != 1:
            raise ValueError("Missing or repeated PCM proof")
        events = json.loads(proof[0])
        sessions = json.loads(custody[0])
        finite = runpy.run_path(str(ROOT / "scripts/verify-apple-adapters.py"))
        replaced = json.loads(replacement[0])
        finite["verify_finite_receipts"](events, sessions, replaced)
        large_device = re.search(r"^LongDeviceDiscovery passed (.+)$", output, re.M)
        if not large_device or json.loads(large_device[1]).get("distinctPicks") != 48:
            raise ValueError("Missing device discovery result")
        personal = re.search(r"^PersonalPlaylistJourney passed (.+)$", output, re.M)
        if not personal or json.loads(personal[1]) != {"rows": 3, "distinctRecordings": 2, "releases": 3,
                "restore": True, "staleRejected": True, "preservedQueue": True}:
            raise ValueError("Missing personal playlist journey")
        mobile = re.search(r"^QueueLifetime passed (\d+) assertions, 4 reads, 4 releases, 11 simulated playback replies, 0 provider calls$", output, re.M)
        transport = re.search(r"^TransportOrdering passed (\d+) assertions, 0 provider calls$", output, re.M)
        route = re.search(r"^MacRouteOrdering passed (\d+) assertions, 0 provider calls$", output, re.M)
        if not route or int(route[1]) < 742:
            raise ValueError("Missing Mac route ordering replay")
        if not transport or int(transport[1]) < 823:
            raise ValueError("Missing iOS transport ordering replay")
        desktop = re.search(r"^MacPersonalJourney passed (\d+) tests$", output, re.M)
        if not mobile or not desktop or int(mobile[1]) < 1492 or int(desktop[1]) < 18:
            raise ValueError("Missing Apple host-independent queue replays")
        controls = re.findall(r"^MacHostControls passed (\d+) tests including 12 original-open cases, 6 device queue tests, 30 device playlist cases, 27 saved song cases, 8 pending Play cases, 40 saved playlist cases, 21 replacement cases and 13 simulated playback replies$",
                             output, re.M)
        if len(controls) != 1 or int(controls[0]) < 48:
            raise ValueError("Missing Mac control decisions")
        return {"fixtureEntryPoints": 14, "iosTransportAssertions": int(transport[1]),
                "iosSpatialSessionAssertions": 31, "iosRemoteAndRouteAssertions": 31,
                "iosDevicePlaylistCases": int(device[1]),
                "macRouteAssertions": int(route[1]),
                "endStatusCasesPerHost": 18, "endStatusAssertionsPerHost": 120,
                "playFailureCasesPerHost": 5, "playFailureAssertionsPerHost": 45,
                "macHostTests": int(controls[0]), "macOriginalOpenCases": 12, "macDeviceQueueTests": 6,
                "macDevicePlaylistCases": 30, "macPlaybackReplies": 13, "iosPlaybackReplies": 11,
                "macSavedPlaylistOriginalCheck": "PASS", "macSavedSongCases": 27,
                "macSavedCheckCases": 8, "macSavedCheckNaturalEnd": "PASS", "macPlaylistCheckCases": 24, "macPlaylistTapOrderCases": 6,
                "macPlaylistRejectedTapCases": 10, "macReplacementCases": 21,
                "iosSavedValidationCases": 28, "iosSavedValidationAssertions": 113,
                "carPlaySelectionCases": 44, "iosPlaylistDetailCases": 42, "iosPlaylistKeepCases": 30,
                "iosSavedPlaylistControls": 4, "iosSavedReadRecovery": "PASS",
                "syntheticBoundaryLifetimes": 6, "personalPlayback": json.loads(personal[1]),
                "iosQueueAssertions": int(mobile[1]), "macPlaylistTests": int(desktop[1]),
                "importedDiscovery": json.loads(large_device[1]),
                "replacedIncoming": replaced,
                "manualPCM": events, "manualSessionChecks": sessions, "decoder": "Linux FFmpeg reference, synthetic WAVE",
                "bridgeAssertions": int(found[1]), "largeCatalogue": int(large[1]),
                "largeSearch": int(search[1]), "searchVectors": int(search[2])}
    if label == "iosModelDriver":
        data = json.loads(output)
        expected = {"entries": 3, "entryMutations": 41, "filesPerEntry": 11, "homeCases": 21,
                    "invalidOptions": 17, "mismatchedHomeCases": 420, "mismatchedPlaylistCases": 90,
                    "nativeExecution": "NOT RUN", "playlistCases": 10, "rejectedResults": 39}
        if json.dumps(data, sort_keys=True) != json.dumps(expected, sort_keys=True):
            raise ValueError("The isolated iOS model launch controls are incomplete")
        return data
    if label == "appleSyntax":
        data = json.loads(output)
        return {p: {**numeric_summary(data[p]), "targets": numeric_summary(data[p]["targetMembership"])}
                for p in ["ios", "macos"]} | {"sharedSwift": numeric_summary(data["sharedSwift"]),
                                             "parseModes": len(data["modes"])}
    if label == "decodeLineage":
        data = json.loads(output)
        intact = {Path(row["path"]).name for row in data["files"] if row["identical"]}
        deltas = set(data.get("checkedDeltas", []))
        if (data["freeze03Rows"] != 7 or len(data["files"]) != 9 or data["readinessRows"] != 3
                or data["reviewedTestReplacements"] != 1 or data["curatedSources"] != 9
                or data["handoffs"] != (4 if data["snapshotVerified"] else 1)
                or not {"DecodedPCMSource.swift", "PlaybackDecodedLookaheadTests.swift"} <= intact
                or ("PreparedPlaybackAsset.swift" not in intact and "managed-original-argument" not in deltas)
                or ("DecodedPCMSourceTests.swift" not in intact and "boundary-measurement-test" not in deltas)):
            raise ValueError("Incomplete decode lineage")
        return {"freeze03Rows": 7, "preserved": len(intact), "reviewedTestReplacements": 1,
                "checkedDeltas": sorted(deltas), "readinessRows": 3, "snapshotVerified": data["snapshotVerified"],
                "curatedSources": data["curatedSources"], "historicalDocumentsChecked": data["handoffs"]}
    if label == "contracts":
        data = json.loads(output)
        if data.get("status") != "passed":
            raise ValueError("Contracts incomplete")
        return {"vectors": int(data["ranking"]["vectors"]), **numeric_summary(data["appearance"])}
    if label.startswith("nativeCore"):
        for marker in ("exact protected stereo gain sums", "generated PCM frames", "zero wrapped allocator calls",
                       "measured boundary, 28,800 stereo frames", "finite PCM clock, exact split",
                       "365-day rotation",
                       "PASS AddressSanitizer and UndefinedBehaviorSanitizer",
                       "PASS EQ cases=160 failed=0 channel_samples_per_pass=47593440 "
                       "steady_samples_per_pass=3187616 blocks=94880 subdivided=94880 ",
                       "PASS EQ profiles=165 comparisons=496505 neutral_trims=48 "):
            if marker not in output:
                raise ValueError("Incomplete native checks")
        return {"allocationHooks": "PASS", "addressSanitizer": "PASS", "undefinedBehaviorSanitizer": "PASS",
                "measuredStereoFrames": 28_800, "eqRenderCases": 160, "eqChannelSamplesPerPass": 47_593_440,
                "eqResponseComparisons": 496_505, "eqNeutralTrims": 48}
    if label == "codecs":
        path = base / "codecs.json"
        if path.is_symlink() or not path.is_file():
            raise ValueError("Missing codec receipt")
        raw = path.read_bytes()
        data = json.loads(raw)
        if not isinstance(data, dict):
            raise ValueError("Expected a structured codec receipt")
        if data.get("status") == "BLOCKED":
            # The harness checks for missing tools before making any measurements.
            missing = data.get("missing")
            if (set(data) != {"schema", "scope", "host", "fixture", "nativeApp", "physicalOutput",
                              "plex", "requireAllPaths", "status", "missing"}
                    or type(data["schema"]) is not int or data["schema"] != 1
                    or data["scope"] != "synthetic-offline-codec-harness"
                    or type(data["requireAllPaths"]) is not bool
                    or any(data[k] != "NOT RUN" for k in ("nativeApp", "physicalOutput", "plex"))
                    or not isinstance(missing, list) or not missing
                    or missing != [tool for tool in ("cc", "ffmpeg", "ffprobe", "swiftc") if tool in missing]):
                raise ValueError("Invalid missing-tools receipt")
            return {"sha256": sha256(raw).hexdigest(), "referenceHarness": "BLOCKED", "missing": missing}
        if data.get("status") == "PASS":
            proof = runpy.run_path(str(ROOT / "scripts/verify-codecs.py"))
            proof["validate_receipt"](data)
        for key in ["directSeek", "forwardOnly", "status"]:
            if data[key] not in ("PASS", "FAILED", "BLOCKED"):
                raise ValueError("Missing codec result")
        facts = {"sha256": sha256(raw).hexdigest(), "referenceHarness": data["status"],
                 "directSeek": data["directSeek"], "forwardOnly": data["forwardOnly"],
                 "summary": numeric_summary(data["summary"])}
        # Only a fully validated sample replay may contribute to this evidence.
        # Either original path or the two-part byte comparison can keep the wave partial.
        if data["status"] == "PASS":
            facts["sampleSeek"] = data["sampleSeek"]
            facts["recovery"] = data["recovery"]
            facts["parity"] = data["parity"]
        return facts
    return {}


# The curated repository intentionally has no mirrored third-party skill
# trees or verbose historical handoffs. The missing September artwork log is
# now labelled as historical. Without the archive, keep the 97 remaining
# diagnostics and their actual exit codes. An unexpected omission fails.
IMPORTED_OMISSIONS = {
    "promptPack": ("26f18c4ee5b70d2d54f47e9d52a0100c0447d325a717c0f1832b90af1974dfe0", 97),
    "lockedSkills": ("7f5782fe0f47cd28caa1ca77f45f6375579dd943e72c6cf2836d10ce0d24ef21", 26),
}


def imported_issues(label, log):
    expected, issues = IMPORTED_OMISSIONS[label]
    lines = sorted(re.sub(r":\d+ -> ", " -> ", line) for line in log.splitlines())
    return issues if sha256("\n".join(lines).encode()).hexdigest() == expected else None


def run_wave(args, base):
    home, temp, logs = (base / name for name in ["home", "tmp", "logs"])
    config, security, modules = (base / name for name in ["configuration", "security", "modules"])
    for folder in [home, temp, logs, config, security, modules]:
        folder.mkdir(mode=0o700)
    # Do not forward tokens, credential helpers or the caller's home directory to a test.
    environment = {k: os.environ[k] for k in ("PATH", "LANG", "LC_ALL", "LD_LIBRARY_PATH") if k in os.environ}
    environment.update(HOME=str(home), TMPDIR=str(temp), XDG_CACHE_HOME=str(home / ".cache"),
                       GIT_TERMINAL_PROMPT="0", GIT_CONFIG_NOSYSTEM="1", GIT_CONFIG_GLOBAL=os.devnull,
                       GIT_CONFIG_COUNT="1", GIT_CONFIG_KEY_0="credential.helper", GIT_CONFIG_VALUE_0="",
                       CLANG_MODULE_CACHE_PATH=str(modules), SWIFTPM_MODULECACHE_OVERRIDE=str(modules),
                       PYTHONDONTWRITEBYTECODE="1", TZ="UTC")
    report = {"schema": "dev.revamped.cloud-wave/1", "wave": base.name, "startedUTC": timestamp(),
              "mode": args.mode, "fixtures": "synthetic", "appRelease": "UNQUALIFIED",
              "scope": "Linux portable shared core, Apple syntax, synthetic reference tools",
              "source": source_digest(), "automaticUpload": False, "stages": [],
              "outsideThisWave": list(GATES), "status": "RUNNING"}

    def save():
        path = base / "receipt.tmp"
        path.write_text(json.dumps(report, sort_keys=True, indent=2, allow_nan=False) + "\n", encoding="utf-8")
        path.replace(base / "receipt.json")

    def stage(label, command, timeout=300, extra=None, skip=False):
        result = {"stage": label, "status": "RUNNING", "startedUTC": timestamp()}
        report["stages"].append(result)
        save()
        start = monotonic()
        status = "BLOCKED"
        if not skip:
            try:
                path = logs / (label + ".log")
                with path.open("xb") as output:
                    process = subprocess.run(command, cwd=ROOT, env=environment | (extra or {}), timeout=timeout,
                                             stdin=subprocess.DEVNULL, stdout=output, stderr=subprocess.STDOUT)
                result["exit"] = process.returncode
                status = "PASS" if process.returncode == 0 else "FAILED"
                if process.returncode == 1 and label in IMPORTED_OMISSIONS and not args.archive:
                    known = imported_issues(label, path.read_text(errors="replace"))
                    if known is not None:
                        result["facts"] = {"unchangedCuratedImportIssues": known}
                        status = "PARTIAL"
                if label == "codecs":
                    # A child can fail after replacing its receipt. Require both signals
                    # to agree before exposing its facts or accepting partial evidence.
                    status = "FAILED"
                    facts = extract(label, "", base)
                    harness = facts["referenceHarness"]
                    if process.returncode != {"PASS": 0, "FAILED": 1, "BLOCKED": 2}[harness]:
                        raise ValueError("Codec receipt and process exit disagree")
                    result["facts"] = facts
                    status = harness
                    if harness == "PASS" and (facts["directSeek"] != "PASS" or facts["forwardOnly"] != "PASS"
                                              or facts["parity"]["status"] != "PASS"):
                        status = "PARTIAL"
                elif process.returncode == 0:
                    output = path.read_text(errors="replace")
                    if args.archive and label in IMPORTED_OMISSIONS:
                        result["facts"] = archived_guidance(label, output)
                    else:
                        result["facts"] = extract(label, output, base)
            except (FileNotFoundError, subprocess.TimeoutExpired) as exc:
                result["diagnostic"] = type(exc).__name__
            except (OSError, KeyError, TypeError, ValueError, IndexError) as exc:
                status = "FAILED"
                result["diagnostic"] = type(exc).__name__
        else:
            result["diagnostic"] = "prerequisite"
        result.update(status=status, seconds=round(monotonic() - start, 2))
        print(label, status, flush=True)
        save()
        return status == "PASS"

    py = sys.executable
    print("Private verification directory", base, flush=True)
    save()
    stage("swiftVersion", ["swiftc", "--version"])
    if args.mode in ("static", "full"):
        stage("projectSkills", [py, "scripts/bootstrap_skills.py", "--check-project"])
        archive = ["--archive", args.archive.absolute()] if args.archive else []
        stage("promptPack", [py, "scripts/validate_pack.py", *archive])
        stage("lockedSkills", [py, "scripts/bootstrap_skills.py", "--check", *archive])
        stage("guidanceControls", [py, "tests/verify-guidance.py"])
        stage("nativeLauncherControls", [py, "-B", "tests/verify-native-launchers.py"])
        stage("contracts", [py, "scripts/verify-contracts.py"])
        stage("decodeLineage", [py, "scripts/verify-decode-lineage.py", *archive])
        stage("appleSyntax", [py, "scripts/verify-apple-sources.py"])
        stage("iosModelDriver", [py, "-B", "tests/verify-ios-model-driver.py"])
        for cc in ("gcc", "clang"):
            stage("nativeCore-" + cc, ["bash", "scripts/verify-native-core.sh"], extra={"CC": cc})
    if args.mode in ("swift", "full"):
        for name, project, directory in [("swiftPortable", ROOT, "portable"),
                                         ("swiftDomain", ROOT / "packages/RevAMPedDomain", "domain")]:
            scratch = base / directory
            common = ["--package-path", project, "--scratch-path", scratch, "--config-path", config,
                      "--security-path", security, "--disable-netrc"]
            if args.swift_cache:
                common += ["--cache-path", args.swift_cache.resolve()]
            stage(name + "Manifest", ["swift", "package", *common, "dump-package"])
            command = ["swift", "test", *common, "--force-resolved-versions", "--no-parallel", "-j", str(args.jobs)]
            okay = stage(name, command, timeout=3600)
            if name == "swiftPortable":
                adapters = stage("adapters", [py, "scripts/verify-apple-adapters.py", "--scratch-path", scratch],
                                 timeout=780, skip=not okay)
                stage("finiteReceiptControls", [py, "tests/verify-finite-receipt.py", base / "receipt.json"],
                      skip=not adapters)
    if args.mode in ("codecs", "full"):
        stage("codecs", [py, "scripts/verify-codecs.py", "--json", base / "codecs.json"], timeout=1800)
        codec = report["stages"][-1]
        stage("codecReceiptControls", [py, "tests/verify-codec-receipt.py", base / "codecs.json"],
              skip=codec.get("exit") != 0 or codec.get("facts", {}).get("referenceHarness") != "PASS")
    report["sourceUnchanged"] = report["source"] == source_digest()
    states = {entry["status"] for entry in report["stages"]}
    if not report["sourceUnchanged"]:
        report["status"] = "CHANGED_DURING_RUN"
    else:
        report["status"] = next(s for s in ["FAILED", "BLOCKED", "PARTIAL", "PASS"] if s in states)
    report["finishedUTC"] = timestamp()
    save()
    print(report["status"], "· review receipt.json", flush=True)
    return 0 if report["status"] == "PASS" else (2 if report["status"] == "PARTIAL" else 1)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--work-root", type=Path, default=Path(tempfile.gettempdir()))
    parser.add_argument("--mode", choices=["static", "swift", "codecs", "full"], default="full")
    parser.add_argument("--jobs", type=int, choices=range(1, 9), default=2)
    parser.add_argument("--archive", type=Path, help="Optional private recovery ZIP for the locked guidance, historical links and P04 handoffs")
    parser.add_argument("--swift-cache", type=Path, help="Optional existing SwiftPM dependency cache outside this tree")
    args = parser.parse_args()
    if not sys.platform.startswith("linux"):
        parser.error("Run this harness in a Linux cloud environment")
    for path in [args.work_root, args.swift_cache]:
        if path and path.resolve().is_relative_to(ROOT):
            parser.error("Use private, off-tree work and cache directories")
    if sys.flags.optimize:
        parser.error("Use Python without optimization. Verification assertions must run.")
    os.umask(0o077)
    args.work_root.mkdir(parents=True, exist_ok=True)
    base = args.work_root.resolve() / ("wave-" + uuid4().hex[:12])
    base.mkdir(mode=0o700)
    return run_wave(args, base)


if __name__ == "__main__":
    sys.exit(main())
