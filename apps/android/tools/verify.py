#!/usr/bin/env python3
"""Linux verification for the isolated Android packet. Never signs, deploys or opens an account."""
from pathlib import Path
import argparse
import base64
import hashlib
import json
import os
import re
import struct
import shutil
import subprocess
import tempfile
import time
import zipfile
import xml.etree.ElementTree as ET

APP = Path(__file__).resolve().parents[1]
ROOT = APP.parents[1]
CORE = ROOT / "packages/RevAMPedDomain/Sources/PrismCore"
REPOS = {"aosp": "https://android.googlesource.com/platform/",
         "central": "https://repo.maven.apache.org/maven2/",
         "google": "https://dl.google.com/dl/android/maven2/"}
JAVA = ["java", "-XX:ActiveProcessorCount=1", "-Xmx1024m"]
JAVAC = JAVA + ["-m", "jdk.compiler/com.sun.tools.javac.Main", "-source", "17", "-target", "17",
                "-Xlint:deprecation,-options", "-encoding", "UTF-8", "-proc:none"]


def cache_directory(fetch):
    configured = os.environ.get("REVAMPED_ANDROID_TOOLS")
    if configured:
        directory = Path(configured).expanduser()
    else:
        base = Path(os.environ.get("XDG_CACHE_HOME", ""))
        if not base.is_absolute():
            base = Path.home() / ".cache"
        directory = base / "revamped/android"
    directory = directory.resolve()
    if directory.is_relative_to(ROOT):
        raise SystemExit("Set REVAMPED_ANDROID_TOOLS to a private directory outside the checkout.")
    if fetch:
        directory.mkdir(mode=0o700, parents=True, exist_ok=True)
    if not directory.is_dir():
        raise SystemExit(f"Missing Android cache at {directory}. Set REVAMPED_ANDROID_TOOLS to the "
                         "populated directory for tools/cloud.lock. Offline verification never downloads tools.")
    if not fetch and not (directory / "android.jar").is_file():
        raise SystemExit(f"Missing pinned API 35 SDK input android.jar in {directory}. "
                         "Check REVAMPED_ANDROID_TOOLS and tools/cloud.lock.")
    return directory


def check_tools():
    compiler = shutil.which(os.environ.get("CLANG") or "clang")
    if not compiler:
        raise SystemExit("Missing Clang. Set CLANG to an executable or make clang available on PATH.")
    if not shutil.which("readelf"):
        raise SystemExit("Missing readelf on PATH. The native library alignment check requires binutils.")
    if not shutil.which("java"):
        raise SystemExit("Missing java on PATH. Use a JDK with the jdk.compiler module.")
    modules = subprocess.run(["java", "--list-modules"], capture_output=True, text=True)
    if modules.returncode or not any(line.startswith("jdk.compiler@") for line in modules.stdout.splitlines()):
        raise SystemExit("The java on PATH needs the jdk.compiler module. Use OpenJDK 21.")
    linker = subprocess.run([compiler, "--print-prog-name=ld.lld"], capture_output=True, text=True)
    if linker.returncode or not shutil.which(linker.stdout.strip()):
        raise SystemExit("Clang could not find ld.lld. Check the selected toolchain and PATH.")
    return compiler


def run(*args, **kwargs):
    return subprocess.run(list(map(str, args)), check=True, **kwargs)


def sha(path):
    with path.open("rb") as file:
        return hashlib.file_digest(file, "sha256").hexdigest()


def prepare(fetch, work):
    classpath = []
    for line in (APP / "tools/cloud.lock").read_text().splitlines():
        expected, target, repo, uri = line.split()
        path = CACHE / target
        if not path.is_file():
            if not fetch:
                raise SystemExit(f"Missing pinned input {target} in {CACHE}. "
                                 "Check REVAMPED_ANDROID_TOOLS and tools/cloud.lock.")
            destination = path.resolve()
            if destination.is_relative_to(ROOT) or not destination.is_relative_to(CACHE):
                raise SystemExit(f"Refusing to write {target} outside the private cache or inside the checkout.")
            if not shutil.which("curl"):
                raise SystemExit("Missing curl on PATH for --fetch. Offline runs use an already populated cache.")
            print(f"Preparing {target}", flush=True)
            path.parent.mkdir(parents=True, exist_ok=True)
            with tempfile.NamedTemporaryFile(dir=path.parent, delete=False) as tmp:
                run("curl", "-fsS", "--retry", "2", "--max-time", "180", REPOS[repo] + uri, stdout=tmp)
            if repo == "aosp":
                Path(tmp.name).write_bytes(base64.b64decode(Path(tmp.name).read_bytes()))
            if sha(Path(tmp.name)) != expected:
                raise SystemExit(f"Hash mismatch for {target}")
            Path(tmp.name).replace(path)
        if sha(path) != expected:
            raise SystemExit(f"Hash mismatch for {target}")
        if path.suffix == ".aar":
            with zipfile.ZipFile(path) as aar:
                path = work / path.with_suffix(".jar").name
                path.write_bytes(aar.read("classes.jar"))
        if target.startswith("tests/"):
            classpath.append(path)
        if target == "aapt2.jar":
            with zipfile.ZipFile(path) as archive:
                (work / "aapt2").write_bytes(archive.read("aapt2"))
                (work / "aapt2").chmod(0o700)
    return sorted(classpath, key=lambda path: path.name)


def native(out, compiler):
    for abi, target in [("arm64-v8a", "aarch64-linux-android30"), ("x86_64", "x86_64-linux-android30"),
                        ("host", "x86_64-linux-gnu")]:
        lib = out / abi / "libprismcore.so"
        lib.parent.mkdir()
        run(compiler, "--target=" + target, "-fuse-ld=lld", "-Wall", "-Werror", "-O2", "-std=c99",
            "-shared", "-nostdlib", "-ffreestanding", "-fPIC", "-fvisibility=hidden",
            "-Wl,-soname,libprismcore.so,-z,max-page-size=16384,-z,defs", "-I", CACHE, "-I", CORE / "include",
            CORE / "PrismCore.c", APP / "src/main/cpp/prism_jni.c", "-o", lib)
        table = run("readelf", "-Wl", lib, capture_output=True, text=True).stdout
        alignments = [int(line.split()[-1], 16) for line in table.splitlines() if line.lstrip().startswith("LOAD ")]
        assert alignments and min(alignments) >= 16384


def package(out, flavor, aapt):
    icon = ROOT / "apps/ios/Resources/Assets.xcassets/AppIcon.appiconset/AppIcon.png"
    dest = out / "res/drawable-nodpi"
    dest.mkdir(parents=True)
    shutil.copyfile(icon, dest / "prism.png")
    for name in ("assets", "gen", "dex", "classes", "unit"):
        (out / name).mkdir()
    for name in ("study-v1.json", "prism-v1.json"):
        shutil.copy(ROOT / "contracts" / name, out / "assets")
    manifest = ET.parse(APP / "src/main/AndroidManifest.xml")
    manifest.getroot().set("package", "dev.revamped")
    overlay = APP / f"src/{flavor}/AndroidManifest.xml"
    if overlay.exists():
        for node in ET.parse(overlay).getroot():
            assert node.tag in {"uses-permission", "queries"}
            manifest.getroot().insert(0, node)
    ET.register_namespace("android", "http://schemas.android.com/apk/res/android")
    manifest.write(out / "AndroidManifest.xml", encoding="utf-8")
    run(aapt, "compile", "--no-crunch", "--dir", out / "res", "-o", out / "res.zip")
    apk = out / "RevAMPed-unsigned.apk"
    run(aapt, "link", "-I", SDK, "--manifest", out / "AndroidManifest.xml", "--java", out / "gen",
        "--min-sdk-version", "30", "--target-sdk-version", "35", "--version-code", "1",
        "--version-name", "0.1-study", "-A", out / "assets", "-o", apk, out / "res.zip")
    source = sorted((APP / "src/main/java").rglob("*.java")) + sorted((out / "gen").rglob("*.java"))
    source += sorted((APP / f"src/{flavor}/java").rglob("*.java"))
    run(*JAVAC, "-cp", SDK, "-d", out / "classes", *source)
    with zipfile.ZipFile(out / "app.jar", "w") as jar:
        for f in sorted((out / "classes").rglob("*.class")):
            jar.write(f, f.relative_to(out / "classes"))
    run(*JAVA, "-cp", CACHE / "r8.jar", "com.android.tools.r8.D8", "--min-api", "30", "--lib", SDK,
        "--output", out / "dex", out / "app.jar")
    with zipfile.ZipFile(apk, "a", compression=zipfile.ZIP_DEFLATED) as archive:
        def add(path, name):
            archive.writestr(zipfile.ZipInfo(name), path.read_bytes(), compress_type=zipfile.ZIP_DEFLATED)
        add(out / "dex/classes.dex", "classes.dex")
        for abi in ("arm64-v8a", "x86_64"):
            add(out / abi / "libprismcore.so", f"lib/{abi}/libprismcore.so")
    with zipfile.ZipFile(apk) as archive:
        assert archive.testzip() is None
        assert not any(p.startswith("META-INF/") for p in archive.namelist())
        table = archive.getinfo("resources.arsc")
        assert table.compress_type == zipfile.ZIP_STORED
        with apk.open("rb") as source:
            source.seek(table.header_offset + 26)
            name_len, extra_len = struct.unpack("<HH", source.read(4))
            assert (table.header_offset + 30 + name_len + extra_len) % 4 == 0
        for filename in ("study-v1.json", "prism-v1.json"):
            assert archive.read("assets/" + filename) == (ROOT / "contracts" / filename).read_bytes()
        has_internet = b"INTERNET" in archive.read("AndroidManifest.xml").replace(b"\x00", b"")
        assert has_internet == (flavor == "connected")
        if flavor == "offline":
            assert b"clients.plex.tv" not in archive.read("classes.dex")
        assert archive.read(next(p for p in archive.namelist() if p.endswith("/prism.png"))) == icon.read_bytes()
    facts = run(aapt, "dump", "badging", apk, text=True, capture_output=True).stdout
    assert "launchable-activity: name='dev.revamped.MainActivity'" in facts
    permissions = set(re.findall(r"uses-permission: name='([^']+)'", facts))
    expected = {"android.permission.FOREGROUND_SERVICE",
                           "android.permission.FOREGROUND_SERVICE_MEDIA_PLAYBACK",
                           "android.permission.WAKE_LOCK"}
    if flavor == "connected":
        expected.add("android.permission.INTERNET")
    assert permissions == expected
    (out / "badging.txt").write_text(facts)
    return apk, sorted(permissions)


def test(out, apk, jars, flavor):
    outcomes = {}
    cp = os.pathsep.join(map(str, [out / "classes", out / "unit", out / "assets", *jars, SDK]))
    tests = sorted((APP / "src/test/java").rglob("*.java"))
    tests += sorted((APP / f"src/test{flavor.capitalize()}/java").rglob("*.java"))
    run(*JAVAC, "-cp", cp, "-d", out / "unit", *tests, APP / "tools/CloudTests.java")
    for name in ("search-v1.json", "discovery-vectors-v1.json"):
        shutil.copyfile(ROOT / "contracts" / name, out / "unit" / name)
    config = out / "unit/com/android/tools/test_config.properties"
    config.parent.mkdir(parents=True)
    config.write_text(f"android_resource_apk={apk}\nandroid_merged_manifest={out / 'AndroidManifest.xml'}\n"
                      f"android_merged_assets={out / 'assets'}\nandroid_custom_package=dev.revamped\n")
    for activity in (False, True):
        suite = ["dev.revamped." + s.stem for s in tests if s.stem.endswith("Test")
                 and s.stem.startswith("Activity") == activity]
        if suite:
            tag = "robolectricActivity" if activity else "hostJvmJni"
            result = subprocess.run([*JAVA, f"-Djava.library.path={out / 'host'}", f"-Djava.io.tmpdir={out}",
                "-Drobolectric.offline=true", f"-Drobolectric.dependency.dir={CACHE / 'robo'}",
                f"-Dstudy.output={out}", "-cp", cp, "CloudTests", *suite],
                cwd=out, stdout=subprocess.PIPE, text=True)
            print(result.stdout, flush=True)
            summary = re.search(r"^OK \((\d+) tests?\)$", result.stdout, flags=re.MULTILINE)
            if result.returncode or not summary:
                raise SystemExit(f"{tag} failed")
            names = dict(re.findall(r"^CASE ([a-zA-Z0-9_.]+) ([A-Z]+)$", result.stdout, flags=re.MULTILINE))
            if len(names) != int(summary.group(1)) or set(names.values()) != {"PASS"} or "framework" in names:
                raise SystemExit(f"{tag} incomplete case receipt")
            outcomes[tag] = {"passed": len(names), "suites": suite, "cases": names}
    return outcomes


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--offline", dest="fetch", action="store_false", help="use only pinned cached inputs (default)")
    mode.add_argument("--fetch", action="store_true", help="download missing pinned public build inputs")
    parser.set_defaults(fetch=False)
    parser.add_argument("--build-only", action="store_true")
    parser.add_argument("--connected", action="store_true", help="package the Plex adapter and run mocked network tests")
    args = parser.parse_args()
    flavor = "connected" if args.connected else "offline"
    if not __debug__:
        raise SystemExit("Run Python without -O so the verification assertions are active.")
    selected = ["main", flavor, "test", f"test{flavor.capitalize()}"]
    files = [p for tree in selected for p in (APP / "src" / tree).rglob("*") if p.is_file()] + [
        CORE / "PrismCore.c", CORE / "include/PrismCore.h", ROOT / "contracts/study-v1.json",
        ROOT / "contracts/prism-v1.json", ROOT / "contracts/search-v1.json",
        ROOT / "contracts/discovery-vectors-v1.json", APP / "tools/cloud.lock", Path(__file__).resolve(),
        ROOT / "apps/ios/Resources/Assets.xcassets/AppIcon.appiconset/AppIcon.png",
        APP / "build.gradle.kts", APP / "settings.gradle.kts", APP / "tools/CloudTests.java"]
    inputs = {str(p.relative_to(ROOT)): sha(p) for p in sorted(files)}
    try:
        CACHE = cache_directory(args.fetch)
        SDK = CACHE / "android.jar"
        compiler = check_tools()
        # Derived executables and AAR classes never overwrite a shared cache entry.
        with tempfile.TemporaryDirectory(dir=CACHE, prefix="tools-") as scratch:
            work = Path(scratch)
            jars = prepare(args.fetch, work)
            out = Path(tempfile.mkdtemp(dir=CACHE, prefix="wave-"))
            print("Android evidence", out, flush=True)
            native(out, compiler)
            apk, permissions = package(out, flavor, work / "aapt2")
            outcomes = {} if args.build_only else test(out, apk, jars, flavor)
    except OSError as error:
        raise SystemExit(f"Cannot run the Android tools. Check executable permissions and the writable cache. {error}")
    if any(sha(ROOT / name) != expected for name, expected in inputs.items()):
        raise SystemExit("Inputs changed while verifying. Capture a fresh wave.")
    receipt = {"wave": "C81", "runUTC": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()),
               "build": "unsigned", "flavor": flavor, "permissions": permissions, "api": 35, "scope": "synthetic", "device": "NOT RUN",
               "classes": "PASS", "tests": "NOT RUN" if args.build_only else "PASS",
               "results": outcomes, "artifact": "unsigned API 35, min API 30, arm64-v8a and x86_64",
               "notVerified": ["installed app", "AGSL hardware", "audio route", "live providers", "Gradle and NDK",
                               "sample-accurate gapless timing", "DSP hardware, headroom and output response"],
               "inputs": inputs,
               "outputs": {p.name: sha(p) for p in [apk, out / "badging.txt", *sorted(out.glob("*.png"))]}}
    if not args.build_only:
        retired = json.loads((out / "retired-copy.json").read_text())
        assert retired == {"playEnabled": False, "seekEnabled": False, "hasLibraryRoute": True,
                           "staleMenuEnabled": False}
        focus = json.loads((out / "play-focus.json").read_text())
        assert focus == {"pauseFocused": True, "playFocused": True, "searchCaretPreserved": True}
        actions = {}
        for group, count in [("48-large-player-actions", 4), ("49-large-search-actions", 7), ("50-large-presets", 4)]:
            sizes = json.loads((out / (group + ".json")).read_text())
            assert len(sizes) == count
            assert all(48 <= s["width"] == s["visibleWidth"] and 48 <= s["height"] == s["visibleHeight"]
                       for s in sizes.values())
            actions[group] = sizes
        receipt["playerControls"] = {"retiredCopy": retired, "keyboard": focus, "visibleActions": actions,
                                     "layout": "320x640 mdpi, 1.6 font scale, high contrast and reduced motion"}
        credits = {}
        for name, adds in [("51-listen-credits", 0), ("52-listen-credits-large", 0),
                           ("53-playlist-credits", 3), ("54-playlist-credits-large", 3)]:
            row = json.loads((out / (name + ".json")).read_text())
            assert row["identifiedRows"] == 3 and row["sameTitle"] == 2 and row["singleArtistReason"] == 1
            assert row["minimumTargetDp"] >= 48 and row["addActions"] == adds
            credits[name] = row
        receipt["recommendationCredits"] = credits
        controls = json.loads((out / "equalizer-controls.json").read_text())
        assert controls["configuredBands"] == 10 and controls["preamp"] and controls["keyboardGainStepDb"] == 1
        assert controls["highContrast"] and controls["reducedMotion"] and controls["fontScale"] >= 1.59
        assert controls["minimumHitHeightPx"] * 160 >= controls["densityDpi"] * 48
        rate = json.loads((out / "equalizer-rate.json").read_text())
        assert rate == {"sourceHz": 22050, "selectedTopGainDb": 12, "requestedTopGainDb": 0,
                        "requestedInputGainDb": 0, "storedBytesEqual": True}
        boundary = json.loads((out / "transition.json").read_text())
        assert boundary == {"sameSession": True, "linkedOccurrences": 2, "queueIndexAfterLateCompletion": 1,
                            "retiredPlayerReleased": True, "qualifiedEvents": 1}
        undo = json.loads((out / "undo-boundary.json").read_text())
        assert undo == {"activeOriginalIndex": 2, "samePlaybackGeneration": True, "sameOccurrence": True,
                        "positionPreserved": True, "effects": 1, "qualifiedPlays": 1}
        resume_cases = [
            "savedPositionWaitsForSeekBeforePlaybackAndSessionProgress",
            "newestPositionWinsIncludingScrubBackToZeroDuringResume",
            "pausedSeekCannotRestartItsReplacementAndKeepsTheQueuePosition",
            "focusLossDuringResumeKeepsTheTargetAndLateSeekStaysSilent",
            "completionBeforeResumeCannotAdvanceOrOverrideDeliberateNext",
            "missingResumeConfirmationFailsClosedAndAllowsExplicitRetry",
        ]
        passed = outcomes["robolectricActivity"]["cases"]
        resume = {name: passed["dev.revamped.ActivityEditionTest." + name] for name in resume_cases}
        assert set(resume.values()) == {"PASS"}
        live_cases = [
            "ActivityEditionTest.liveSeekRejectsAnEarlierEndAndRearmsNormalCompletion",
            "ActivityEditionTest.liveSeekKeepsLatestTargetThroughEarlierReplyAndPause",
            "ActivityEditionTest.liveSeekLatestZeroOutlivesFirstTimeoutAndKeepsTheSession",
            "ActivityEditionTest.liveSeekTimeoutKeepsPositionForExplicitRetry",
            "ActivityEditionTest.liveSeekKeepsTheFocusedPositionControl",
            "ActivityEditionTest.liveSeekFocusLossAndDeliberateSkipRetireCallbacks",
            "ActivityTransitionTest.liveSeekRetiresThePendingBoundaryAndItsDecoder",
        ]
        if flavor == "connected":
            live_cases.append("ActivityConnectionTest.liveSeekCannotOutliveTheConnectedLibrary")
        live = {name: passed["dev.revamped." + name] for name in live_cases}
        assert set(live.values()) == {"PASS"}
        lifecycle_cases = [
            "ActivityEditionTest.serviceLossStopsLiveSeekAndKeepsLastPosition",
            "ActivityEditionTest.serviceLossStopsHeldResumeAndRetainsNewerTarget",
            "ActivityEditionTest.serviceStopRetiresControlsBeforeExplicitReplay",
            "ActivityEditionTest.serviceLossKeepsTheSavedEditionAndItsPlayingPosition",
        ]
        if flavor == "connected":
            lifecycle_cases += [
                "ActivityConnectionTest.revokedStreamRejectsSeekReplyAfterWorkerDenialBeforeUiDispatch",
                "ActivityConnectionTest.revokedStreamCannotStartWhileTheProfileStaysOpen",
            ]
        lifecycle = {name: passed["dev.revamped." + name] for name in lifecycle_cases}
        assert set(lifecycle.values()) == {"PASS"}
        admission_cases = [
            "queueAdmissionDamagedLibraryTapKeepsPausedQueueAndUndo",
            "queueAdmissionRechecksReplacementAtConfirmationDuringPlayback",
            "queueAdmissionRejectsWholeAlbumAndInsertionsWithoutDroppingOccurrences",
            "localRepairSameDigestSaveSupersedesHeldFailure",
            "localRepairDeviceReimportSupersedesHeldFailure",
            "localRepairCannotRestartAPausedRequestOrItsRepeatedSuccessor",
            "localRepairRechecksBytesBeforeAnyDecoderCanStart",
            "localRepairOfDifferentTrackStillReportsCurrentDamage",
        ]
        admission = {name: passed["dev.revamped.ActivityEditionTest." + name] for name in admission_cases}
        assert set(admission.values()) == {"PASS"}
        receipt["playbackStudy"] = {"scope": "Generated tones, injected callbacks and effect backend. No rendered audio.",
                                    "resumeSeek": resume, "liveSeek": live, "lifecycle": lifecycle,
                                    "queueAdmissionAndRepair": admission,
                                    "equalizerControls": controls, "sourceRate": rate, "transition": boundary,
                                    "undoAfterTransition": undo}
        vectors = json.loads((out / "search-vectors.json").read_text())
        expected = json.loads((ROOT / "contracts/search-v1.json").read_text())["vectors"]
        assert len(vectors) == 24 and vectors == [
            {"index": i + 1, "orderedMatches": len(v["matches"])} for i, v in enumerate(expected)]
        retirement = json.loads((out / "search-retirement.json").read_text())
        assert retirement == {"maxQueuedWhileBlocked": 1, "detachedTapIgnored": True, "oldMenuIgnored": True,
                              "differentLibraryIgnored": True, "termRestoredAfterSwitch": False}
        saved = json.loads((out / "saved-search.json").read_text())
        assert saved == {"retainedRows": 4, "matchedOccurrences": 2, "readonly": True, "boundAfterReload": True,
                         "temporaryCopyRejected": True}
        receipt["localSearch"] = {"scope": "Invented metadata and generated tones only.",
                                  "vectors": vectors, "retirement": retirement, "savedEdition": saved}
        submitted = json.loads((out / "prompt-corrected.json").read_text())
        cancelled = json.loads((out / "prompt-cancelled.json").read_text())
        assert submitted == {"visibleDispatch": 1, "retiredDispatch": 1, "liveDelta": 1, "reloadedDelta": 1}
        assert cancelled == {"visibleDispatch": 0, "retiredDispatch": 1, "liveDelta": 0, "reloadedDelta": 0}
        receipt["playlistPrompts"] = {"scope": "Synthetic launcher with posted actions and a fresh storage read.",
                                      "correctedThenSubmittedTwice": submitted, "cancelledBeforeDispatch": cancelled}
        contract = json.loads((out / "discovery-contract.json").read_text())
        assert contract == {"vectors": 8, "rejected": 3}
        rotation = json.loads((out / "discovery-rotation.json").read_text())
        assert rotation["candidates"] == 5000 and rotation["days"] == 365 and rotation["albums"] == 12
        assert rotation["distinctRecordings"] >= 2500 and rotation["secondHalfPicks"] > 1500
        mix = json.loads((out / "song-mix.json").read_text())
        assert mix == {"relationshipKinds": 3, "picks": 11, "unique": 11,
                       "queuedSource": False, "playsWhileBrowsing": 0}
        mix_saved = json.loads((out / "song-mix-saved.json").read_text())
        assert mix_saved == {"picks": 2, "recreated": True, "boundAfterReload": True,
                             "temporaryCopyRejected": True}
        receipt["discovery"] = {"scope": "Synthetic inputs and JNI. No service, audio or listener data.",
                                "vectors": contract, "rotation": rotation, "songMix": mix, "savedOnly": mix_saved}
        receipt["renderedContrast"] = json.loads((out / "contrast.json").read_text())
        receipt["renderedContrast"]["darkTablet"] = json.loads((out / "tablet.json").read_text())
    if flavor == "connected" and not args.build_only:
        receipt["injectedDenials"] = json.loads((out / "rejections.json").read_text())
        receipt["catalogScale"] = json.loads((out / "scale.json").read_text())
        paging_cases = [
            "PlexContinuityTest.catalogRenewalDiscardsEarlierPagesEvenWhenTheCountIsStable",
            "PlexContinuityTest.catalogRefusesAnotherDenialWithoutAThirdGrant",
            "PlexContinuityTest.catalogRejectsTheWrongSectionEvenWhenEmpty",
            "PlexContinuityTest.catalogSectionListRestartsWithOneVerifiedGrant",
            "PlexContinuityTest.catalogCancellationAndForbiddenPagesNeverRediscover",
            "ActivityConnectionTest.catalogRenewalPublishesOnlyFreshRowsAndLeavesTheDeviceLibraryIntact",
            "ActivityConnectionTest.catalogFailureRetainsDeviceAccessAndAllowsExplicitReconnect",
        ]
        confirmed = {**outcomes["hostJvmJni"]["cases"], **outcomes["robolectricActivity"]["cases"]}
        paging = {name: confirmed["dev.revamped." + name] for name in paging_cases}
        assert set(paging.values()) == {"PASS"}
        receipt["catalogPaging"] = paging
        identity_cases = [
            "PlexContinuityTest.catalogScopeChecksDirectoryPagesAndTheirMusicRows",
            "PlexContinuityTest.catalogScopeChecksEveryPageAndRowBeforeAdmission",
            "PlexContinuityTest.catalogScopeRejectsForeignEmptyProofOrEmptyLibrary",
            "PlexContinuityTest.catalogScopeChecksTheFirstRowAgainOnRenewal",
            "PlexContinuityTest.catalogScopeAllowsMatchingAndAbsentMarkersButRequiresTheCurrentChoice",
            "PlexContinuityTest.catalogScopeRejectsAForeignSelectedMediaVersionOrPart",
            "ActivityConnectionTest.catalogScopeKeepsTheDeviceLibraryUntilFreshAdmission",
        ]
        identity = {name: confirmed["dev.revamped." + name] for name in identity_cases}
        assert set(identity.values()) == {"PASS"}
        receipt["catalogIdentity"] = identity
        cases = json.loads((out / "cancel-first.json").read_text()) + json.loads((out / "cancel-final.json").read_text())
        assert len(cases) == 15
        for item in cases:
            assert set(item) == {"stage", "status", "observed", "renewalsBeforeDenial", "nextAction"}
            assert item["stage"] in {"PLAYBACK", "ARTWORK", "ITEM", "DECISION"}
            assert item["status"] in {401, 403, 498}
            assert item["observed"] == ("FORBIDDEN" if item["status"] == 403 else "DENIED")
            assert item["nextAction"] in {"RESOURCES", "GRANT_LOST"}
            assert item["renewalsBeforeDenial"] in {0, 1}
        receipt["cancelledDenials"] = cases
    (out / "receipt.json").write_text(json.dumps(receipt, indent=2) + "\n")
    print("Verified", apk, sha(apk))
