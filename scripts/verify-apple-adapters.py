#!/usr/bin/env python3
"""Run original, UI-independent iOS fixture entry points on Swift's Linux build.

Use after 'swift test' on the root manifest. Native launchers stay separate.
Original fixture entry points run alongside two host-independent journeys.
The iOS command replay links selected production methods into a fixture host
to test suspension and persistence without making native SDK claims.
"""
from pathlib import Path
import argparse
import json
import os
import re
import sys
import shutil
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[1]
IOS = ROOT / "apps/ios"
FIXTURES = {
    "LocalCollectionChecks": ("Collection", ["LocalCollectionModel.swift"]),
    "DeviceCollectionChecks": ("Collection", ["DeviceCollectionModel.swift"]),
    "IntegrationBridgeChecks": ("Integrations", ["IntegrationBridge.swift", "AppIntents/MusicIntentCatalog.swift"]),
    "LongCatalogue": ("Integrations", ["IntegrationBridge.swift", "AppIntents/MusicIntentCatalog.swift"]),
    "LongSearch": ("", []),
    "PreparedBoundaryJourney": ("", []),
    "FiniteRenderJourney": ("", []),
    "LongDeviceDiscovery": ("", []),
    "PersonalPlaylistJourney": ("", []),
    "QueueLifetime": ("Integrations", ["AppIntents/MusicIntentCatalog.swift"]),
    "TransportOrdering": ("Integrations", ["AppIntents/MusicIntentCatalog.swift"]),
    "MacRouteOrdering": ("Integrations", ["AppIntents/MusicIntentCatalog.swift"]),
    "MacPersonalJourney": ("", []),
    "MacHostControls": ("", []),
}


def verify(scratch: Path) -> None:
    scratch = scratch.resolve()
    products = scratch / "debug"
    # SwiftBuild 6.4 emits a relocatable object for each target. Never link
    # test runners or reconstruct an Apple-only module on this host.
    names = ["DailyListening", "AudioDSP", "PrismCore", "RevAMPedDomain", "PlexKit", "LibraryStore", "PlaybackKit",
             "Crypto", "CryptoBoringWrapper", "CCryptoBoringSSL", "CCryptoBoringSSLShims", "CXKCP", "CXKCPShims"]
    objects = [products / (name + ".o") for name in names]
    if not all(path.is_file() for path in objects):
        raise SystemExit("Missing SwiftBuild objects. Run the root portable package tests with Swift 6.4 first.")
    flags = ["-swift-version", "6", "-parse-as-library", "-strict-concurrency=complete", "-warnings-as-errors", "-I", str(products)]
    for name in ["PrismCore", "AudioDSP"]:
        maps = list(scratch.glob(f"out/Intermediates.noindex/GeneratedModuleMaps-linux-*/{name}.modulemap"))
        if len(maps) != 1:
            raise SystemExit("Expected one generated module map for " + name)
        flags.extend(["-Xcc", "-fmodule-map-file=" + str(maps[0])])
    for name, (folder, source_names) in FIXTURES.items():
        with tempfile.TemporaryDirectory(prefix="revamped-adapter-") as stage:
            if name == "MacHostControls":
                replay = ROOT / "apps/macos/Tests/PersonalIntegration/replay_controls.py"
                result = subprocess.run([sys.executable, "-B", replay, "--portable", scratch, "--scratch", stage],
                                        check=True, timeout=390, text=True,
                                        stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
                counts = re.search(r"Test run with (\d+) tests in 1 suite passed", result.stdout)
                if not counts or int(counts[1]) < 16:
                    raise ValueError("Incomplete Mac host controls replay")
                print(f"MacHostControls passed {counts[1]} tests")
                continue
            base = IOS / folder
            sources = [base / source for source in source_names]
            if folder == "Collection":
                sources.append(ROOT / "tests/LinuxAdapters/LocalStrings.swift")
            if name in {"PersonalPlaylistJourney", "QueueLifetime", "TransportOrdering", "MacRouteOrdering", "MacPersonalJourney"}:
                sources.append(ROOT / "apps/shared/PersonalPlaylists.swift")
            if name in {"PreparedBoundaryJourney", "FiniteRenderJourney"}:
                # Supply internal module visibility to this unmodified coordinator.
                # The adapter substitutes only the AV asset and decoder.
                source = ROOT / "packages/PlaybackKit/Sources/PlaybackKit/PlaybackTransitionCoordinator.swift"
                coordinator = Path(stage) / source.name
                coordinator.write_bytes(b"@testable import PlaybackKit\n" + source.read_bytes())
                sources.append(coordinator)
            if name == "FiniteRenderJourney":
                source = ROOT / "packages/PlaybackKit/Sources/PlaybackKit/PCMManualSession.swift"
                session = Path(stage) / source.name
                session.write_bytes(b"@testable import PlaybackKit\n" + source.read_bytes())
                sources.extend([session, ROOT / "packages/PlaybackKit/Tests/PlaybackKitTests/PCMNativePairTests.swift"])
            entry = Path(stage) / f"{name}.swift"
            if name in {"QueueLifetime", "TransportOrdering", "MacRouteOrdering"}:
                harness = ROOT / "tests/LinuxAdapters" / ("TransportOrdering" if name == "MacRouteOrdering" else name)
                sources.append(harness / "Scenarios.swift")
                subprocess.run([sys.executable, "-B", harness / "assemble.py", entry], check=True, timeout=15)
            elif name == "MacPersonalJourney":
                sources.append(ROOT / "apps/macos/Sources/App/MacPersonalListening.swift")
                shutil.copyfile(ROOT / "apps/macos/Tests/PersonalIntegration/MacPersonalJourney.swift", entry)
            else:
                native = {"LocalCollectionChecks", "DeviceCollectionChecks", "IntegrationBridgeChecks"}
                fixture = (base / "Tests" / f"{name}.swift.fixture" if name in native
                           else ROOT / f"tests/LinuxAdapters/{name}.swift")
                shutil.copyfile(fixture, entry)
            executable = Path(stage) / name
            defines = ["-D", "REPLAY_MAC_OUTPUT"] if name == "MacRouteOrdering" else []
            subprocess.run(["swiftc", *flags, *defines, *sources, entry, *objects, "-lstdc++", "-lm", "-o", executable],
                           check=True, timeout=180, cwd=stage)
            environment = {**os.environ, "REVAMPED_DEVICE_ADAPTER_FIXTURE_EXECUTION": "1"}
            arguments = [ROOT / "contracts/search-v1.json"] if name == "LongSearch" else []
            if name == "FiniteRenderJourney":
                decoder = shutil.which("ffmpeg")
                if not decoder:
                    raise SystemExit("The synthetic two-WAV adapter needs the system ffmpeg tool.")
                arguments = [Path(decoder).resolve()]
            result = subprocess.run([executable, *arguments], cwd=stage, env=environment, check=True,
                                    timeout=120 if name.startswith("Long") else 60,
                                    text=True, stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
            if name == "QueueLifetime":
                counts = re.search(r"^RESULT passed=(\d+) failed=0 reader_checks=4 released=4 provider_requests=0$",
                                   result.stdout, re.M)
                named = re.findall(r"^PASS ([a-z0-9.-]+)$", result.stdout, re.M)
                if (not counts or len(named) != int(counts[1]) or len(set(named)) != len(named)
                        or len(named) < 249 or "FAIL " in result.stdout):
                    raise ValueError("Incomplete iOS queue lifetime run")
                print(f"QueueLifetime passed {len(named)} assertions, 4 reads, 4 releases, 0 provider calls")
            elif name in {"TransportOrdering", "MacRouteOrdering"}:
                minimum = 120 if name == "MacRouteOrdering" else 268
                counts = re.search(r"^RESULT passed=(\d+) failed=0 provider_requests=0$", result.stdout, re.M)
                named = re.findall(r"^PASS ([a-z0-9.-]+)$", result.stdout, re.M)
                if (not counts or len(named) != int(counts[1]) or len(set(named)) != len(named)
                        or len(named) < minimum or "FAIL " in result.stdout):
                    failed = re.findall(r"^FAIL ([a-z0-9.-]+)$", result.stdout, re.M)
                    raise ValueError(f"Incomplete {name} run ({len(named)} passed, failed {failed})")
                print(f"{name} passed {len(named)} assertions, 0 provider calls")
            elif name == "MacPersonalJourney":
                counts = re.search(r"Test run with (\d+) tests in 1 suite passed", result.stdout)
                if not counts or int(counts[1]) < 18:
                    raise ValueError("Incomplete Mac personal playback journey")
                print(f"MacPersonalJourney passed {counts[1]} tests")
            elif name == "IntegrationBridgeChecks":
                count = json.loads(result.stdout.splitlines()[-1])["count"]
                if count < 64:
                    raise ValueError("Missing integration bridge checks")
                print(f"{name} passed {count} named assertions")
            elif name == "PreparedBoundaryJourney":
                if result.stdout.strip() != "PreparedBoundaryJourney passed 6 synthetic lifetimes":
                    raise ValueError("Incomplete boundary lifecycle run")
                print(result.stdout.strip())
            elif name == "FiniteRenderJourney":
                finite = json.loads(result.stdout)
                events = finite["journeys"]
                if events != [
                    dict(crossed=[1, 126], frames=8202, releases=2, resolutions=2, samples=16404,
                         skipped=False, split=4093, signal="authoredSilence", heldOutgoingRelease=False,
                         alteredOutputsRejected=0, naturalSelections=1, positionBFrames=4109,
                         preservedUserSelection=False),
                    dict(crossed=[], frames=4092, releases=2, resolutions=2, samples=8184, skipped=True,
                         signal="authoredSilence", heldOutgoingRelease=False, alteredOutputsRejected=0,
                         naturalSelections=0, positionBFrames=0, preservedUserSelection=True),
                    dict(crossed=[1, 126], frames=8202, releases=2, resolutions=2, samples=16404,
                         skipped=False, split=4093, signal="splitImpulses", heldOutgoingRelease=True,
                         alteredOutputsRejected=5, naturalSelections=1, positionBFrames=4109,
                         preservedUserSelection=False),
                ]:
                    raise ValueError("Incomplete synthetic finite-render checks")
                expected = {"cancelBeforeStart": 0, "cancelBeforeSplit": 4092, "cancelAtSplit": 4093,
                            "cancelOnB": 4219, "bothInOnePull": 8202, "reentrantStop": 4092,
                            "lateDiscard": 4219, "newPreparation": 4219}
                checks = finite["custody"]
                if (len(checks) != len(expected) or
                        {row["exercise"]: row["frames"] for row in checks} != expected or
                        any(row["resolutions"] != 2 or row["releases"] != 2 or
                            row["samples"] != row["frames"] * 2 or
                            row["naturalSelections"] != int(row["frames"] >= 4093) or
                            row["positionBFrames"] != max(0, row["frames"] - 4093)
                            for row in checks)):
                    raise ValueError("Incomplete manual custody checks")
                print("FiniteRenderJourney passed " + json.dumps(events, sort_keys=True))
                print("FiniteSessionChecks passed " + json.dumps(checks, sort_keys=True))
            elif name == "PersonalPlaylistJourney":
                facts = json.loads(result.stdout)
                if facts != {"rows": 3, "distinctRecordings": 2, "releases": 3, "restore": True,
                             "staleRejected": True, "preservedQueue": True}:
                    raise ValueError("Incomplete private playlist journey")
                print("PersonalPlaylistJourney passed " + json.dumps(facts, sort_keys=True))
            elif name == "LongDeviceDiscovery":
                facts = json.loads(result.stdout)
                if (facts.get("songs") != 50000 or facts.get("queueEdits") != 3 or
                        facts.get("distinctPicks") != 48):
                    raise ValueError("Device discovery did not invalidate the queued results")
                print("LongDeviceDiscovery passed " + json.dumps(facts, sort_keys=True))
            elif name == "LongSearch":
                facts = json.loads(result.stdout.splitlines()[-1])
                expected = {"songs": 50_000, "vectors": 24, "coldMatches": 10_000, "warmMatches": 1,
                            "changed": 1, "locatorMatches": 0}
                if any(facts.get(key) != value for key, value in expected.items()):
                    raise ValueError("Unexpected indexed search result")
                print(f"{name} passed {facts['songs']} tracks and {facts['vectors']} search vectors")
            elif name == "LongCatalogue":
                facts = json.loads(result.stdout.splitlines()[-1])
                if facts != {"case": "bounded_selection", "result": "pass", "songs": 100_000,
                             "album_names": 10_000, "history_rows": 25_000, "max_browse": 100,
                             "played_callbacks": 1}:
                    raise ValueError("Unexpected large-library result")
                print(f"{name} passed {facts['songs']} tracks")
            else:
                print(f"{name} passed")


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--scratch-path", type=Path, default=ROOT / ".build")
    verify(parser.parse_args().scratch_path)
