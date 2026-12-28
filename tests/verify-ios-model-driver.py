#!/usr/bin/env python3
"""Check the real iOS model launcher without executing Apple or audio code."""
from contextlib import redirect_stderr
from hashlib import sha256
import io
import json
import os
from pathlib import Path
import re
import runpy
import shutil
import subprocess
import tempfile
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[1]
IOS = ROOT / "apps/ios"
CHECKS = IOS / "Composition/Tests"
DRIVER = runpy.run_path(str(CHECKS / "model_driver.py"))
SIMULATOR = "00000000-0000-4000-8000-000000000001"
HOME = ["--home-case", "pageRetry"]
ACTIVE = ["--run", "--simulator", SIMULATOR]
BASE = ["--dependency-snapshot", str(ROOT / "packages"), "--native-snapshot", str(IOS)]

# Independent expectations for the two Swift entry points. Changing a printed
# total must not hide a skipped invocation or widen a selected Home run.
HOME_CASES = (
    "initial401 initial498 savedAtUnlock refresh server library more pageRetry playlist download "
    "artwork palette resolver timeout pms staleLibrary staleTimeout newProfile device commitCancel commitRetry"
).split()
MODEL_CALLS = [
    "pendingRemoval(fails: true)", "pendingRemoval(fails: false)", "pendingRemovalBlocksBootstrapReuse()",
    "connectFromDeviceLibrary(cancel: false)", "connectFromDeviceLibrary(cancel: true)",
    "rejectedSystemPlayback(missingOriginal: true)", "rejectedSystemPlayback(missingOriginal: false)",
    "cancelledSystemPlayback()", "deniedResume(missingOriginal: false)", "deniedResume(missingOriginal: true)",
    "reviewIdenticalFiles()",
]


def require(ok, reason):
    if not ok:
        raise ValueError(reason)


def check_entry(source, name):
    # Both small @main bodies have a single guard and straight-line calls.
    # Compare the active statements in order, ignoring blank lines and comments.
    match = re.search(r"^@main\s+struct (\w+) \{\s+@MainActor static func main\(\) async throws \{\n(.*?)^    \}$",
                      source, re.M | re.S)
    require(match and match[1] == name, "Wrong Swift entry point")
    rows = [s.strip() for s in match[2].splitlines() if s.strip() and not s.lstrip().startswith("//")]
    require(len(rows) >= 4 and rows[0] == 'guard ProcessInfo.processInfo.environment["REVAMPED_APP_MODEL_FIXTURE_EXECUTION"] == "1" else {'
            and rows[1].startswith('print("NOT RUN:') and rows[2:4] == ["return", "}"], "Wrong activation guard")
    if name == "HomeProfileLockChecks":
        expected = [
            "let cases = " + json.dumps(HOME_CASES),
            'let requested = ProcessInfo.processInfo.environment["REVAMPED_HOME_LOCK_CASE"]',
            "check(requested == nil || cases.contains(requested!))",
            "for name in cases where requested == nil || requested == name {",
            "try await run(name)", r'print("PASS: actual Home profile lock case \(name)")', "}",
            f'print("{DRIVER["HOME_DONE"]}")',
        ]
    else:
        expected = [
            *("try await " + call for call in MODEL_CALLS), f'print("{DRIVER["MODEL_DONE"]}")',
            'if ProcessInfo.processInfo.environment["REVAMPED_APP_MODEL_PAUSE_MEDIA_FIXTURE_EXECUTION"] == "1" {',
            "try await pauseAttachedSilentOriginal(removesRecording: false)",
            "try await pauseAttachedSilentOriginal(removesRecording: true)",
            f'print("{DRIVER["PAUSE_DONE"]}")', "} else {", f'print("{DRIVER["PAUSE_SKIPPED"]}")', "}",
        ]
    require(rows[4:] == expected, "Changed Swift fixture calls or selection")


def entry_controls():
    mutations = 0
    for name in ("AppModelChecks", "HomeProfileLockChecks"):
        source = (CHECKS / (name + ".swift.fixture")).read_text()
        check_entry(source, name)
        changes = [("REVAMPED_APP_MODEL_FIXTURE_EXECUTION", "WRONG_KEY"), ("return\n        }", "\n        }")]
        if name == "HomeProfileLockChecks":
            changes += [("REVAMPED_HOME_LOCK_CASE", "WRONG_KEY"), ('"pageRetry", ', ""),
                        ("where requested == nil || requested == name", ""), ("try await run(name)", "")]
        else:
            changes += [("try await " + call, "") for call in MODEL_CALLS]
            changes += [("REVAMPED_APP_MODEL_PAUSE_MEDIA_FIXTURE_EXECUTION", "WRONG_KEY"),
                        ("try await pauseAttachedSilentOriginal(removesRecording: true)", "")]
        for old, new in changes:
            try:
                check_entry(source.replace(old, new, 1), name)
            except ValueError:
                mutations += 1
            else:
                raise ValueError("Accepted a changed Swift fixture")
    return mutations


def validate_entry(root, name, native):
    tmp = root / name
    tmp.mkdir()
    runner = CHECKS / "run-app-model-checks.sh"
    home = name == "HomeProfileLockChecks"
    argv = [runner, *BASE[:-1], native, "--prepare-only"]
    # On macOS /var/folders may resolve through /private/var. Exercise the
    # actual launcher's workspace selection through an equivalent alias.
    alias = root / (name + " temporary alias")
    alias.symlink_to(tmp.resolve(), target_is_directory=True)
    completed = subprocess.run(argv + (HOME if home else []), env=dict(os.environ, TMPDIR=str(alias)),
                               capture_output=True, check=True, text=True, timeout=20)
    require("Native compilation and execution NOT RUN" in completed.stdout, "Missing prepare-only result")
    work, = tmp.glob("revamped-ios-model-checks-*")
    require(f"Fixture inputs/logs retained: {work.resolve()}" in completed.stdout.splitlines(),
            "Fixture workspace has an unresolved temporary path")
    manifest = json.loads((work / "source-manifest.json").read_text())
    sources = sorted((work / "Sources/AppModelChecks").glob("*.swift"))
    expected = {name + ".swift", "AppModel.swift", "MusicWindow.swift", "PersonalPlaylists.swift",
                "LocalCollectionModel.swift", "DeviceCollectionModel.swift", "SystemPlaybackAdapter.swift",
                "IntegrationBridge.swift", "MusicIntentCatalog.swift", "DesignStudy.swift", "StudyArtwork.swift"}
    pins = {p.name: sha256(p.read_bytes()).hexdigest() for p in sources}
    require(set(pins) == expected and pins == manifest["nativeSources"], "Wrong native inputs")
    originals = [CHECKS.parent / "AppModel.swift", CHECKS.parent / "MusicWindow.swift",
                 ROOT / "apps/shared/PersonalPlaylists.swift", *(IOS / p for p in DRIVER["HELPERS"])]
    require(all(pins[p.name] == sha256(p.read_bytes()).hexdigest() for p in originals), "Wrong helper content")
    require(pins[name + ".swift"] == sha256((CHECKS / (name + ".swift.fixture")).read_bytes()).hexdigest()
            and sum(p.read_text().count("@main") for p in sources) == 1, "Wrong fixture entry")
    require(manifest["mode"] == "prepare" and manifest["homeCase"] == ("pageRetry" if home else None)
            and not manifest["pauseRequested"], "Unrequested execution or case")
    dependencies = manifest["dependencySources"]
    for suffix in ("DesignSystem/Resources/Prism.xcassets/Contents.json", "PlaybackKit/Package.swift",
                   "ArtworkKit/Package.swift", "PlexKit/Package.swift", "LibraryStore/Package.swift"):
        require(any(p.endswith(suffix) for p in dependencies), "Missing dependency")
    require(all(any(part in p and p.endswith(".c") for p in dependencies)
                for part in ("/PrismCore/", "/AudioDSP/")), "Missing native support source")
    require(all(sha256((ROOT / "packages" / p).read_bytes()).hexdigest() == h for p, h in dependencies.items()),
            "Dependency fingerprint mismatch")
    require(not any((work / f).exists() for f in ("compile.log", "execution.log", ".build")), "Unexpected build")
    command = ["swift", "package", "--package-path", work, "--disable-netrc",
               "--scratch-path", tmp / "scratch", "--config-path", tmp / "config",
               "--security-path", tmp / "security", "dump-package"]
    package = json.loads(subprocess.check_output(command, timeout=45))
    require({Path(d["fileSystem"][0]["path"]) for d in package["dependencies"]}
            == {ROOT / "packages" / p for p in DRIVER["PACKAGES"]}, "Unexpected package resolution")
    target, = package["targets"]
    require(target["type"] == "executable" and target["name"] == "AppModelChecks"
            and sorted(d["product"][:2] for d in target["dependencies"]) == sorted([p, p] for p in DRIVER["PACKAGES"])
            and package["platforms"][0]["platformName"] == "ios" and package["platforms"][0]["version"] == "27.0",
            "Wrong fixture target")
    subprocess.run(["swiftc", "-frontend", "-parse", "-swift-version", "6", "-warnings-as-errors",
                    "-D", "DEBUG", *sources], check=True, timeout=45)
    return len(dependencies)


def controls():
    arguments = DRIVER["arguments"]
    rejected = [
        ["--run"], ["--run", "--simulator", "booted"], ["--simulator", SIMULATOR],
        ["--pause-media-fixture"], ["--home-case", "unlisted"], ["--home-case", ""],
        [*ACTIVE, *HOME, "--pause-media-fixture"], [*ACTIVE, "--prepare-only"],
        ["--prepare-only", "--sdk", "unused"], ["--ru", "--simulator", SIMULATOR],
        [*ACTIVE, "--simulator", SIMULATOR], [*HOME, "--home-case", "more"],
    ]
    for selection in rejected:
        try:
            with redirect_stderr(io.StringIO()):
                arguments(BASE + selection)
        except SystemExit as exc:
            require(exc.code == 2, "Unexpected option failure")
        else:
            raise ValueError("Accepted an invalid invocation")
    default = arguments(BASE)
    require(not default.run and not default.prepare_only and not default.home_case, "Default must only compile")
    base = arguments(BASE + ACTIVE)
    pause = arguments(BASE + ACTIVE + ["--pause-media-fixture"])
    home = arguments(BASE + ACTIVE + HOME)
    prefix = "SIMCTL_CHILD_REVAMPED_"
    with patch.dict(os.environ, {prefix + "APP_MODEL_PAUSE_MEDIA_FIXTURE_EXECUTION": "1",
                                 prefix + "HOME_LOCK_CASE": "commitCancel",
                                 "REVAMPED_DOWNLOADED_PLAYLIST_FIXTURE_EXECUTION": "1"}):
        def selected(args):
            return {k.removeprefix(prefix): v for k, v in DRIVER["child_environment"](args).items()
                    if k.startswith((prefix, "REVAMPED_"))}
        regular = {"APP_MODEL_FIXTURE_EXECUTION": "1"}
        require(selected(default) == {} and selected(base) == regular, "Inherited execution opt-in")
        require(selected(pause) == dict(regular, APP_MODEL_PAUSE_MEDIA_FIXTURE_EXECUTION="1"), "Pause scope")
        mismatches = 0
        require(DRIVER["home_cases"]() == HOME_CASES, "Home case list changed")
        for name in HOME_CASES:
            choice = arguments(BASE + ACTIVE + ["--home-case", name])
            require(selected(choice) == dict(regular, HOME_LOCK_CASE=name), "Home scope")
            for claimed in HOME_CASES:
                text = f'PASS: actual Home profile lock case {claimed}\n{DRIVER["HOME_DONE"]}'
                require(DRIVER["completed"](choice, text) == (name == claimed), "Wrong Home result")
                mismatches += int(name != claimed)

    # These in-memory examples check result validation. No simulator is invoked.
    completed = DRIVER["completed"]
    home_rows = ["PASS: actual Home profile lock case pageRetry", DRIVER["HOME_DONE"]]
    standard = [*DRIVER["RESUME_ROWS"], DRIVER["MODEL_DONE"]]
    paused = [*standard, *DRIVER["PAUSE_ROWS"], DRIVER["PAUSE_DONE"]]
    regular = [*standard, DRIVER["PAUSE_SKIPPED"]]
    source = (CHECKS / DRIVER["MODEL"]).read_text()
    require(all(row in source for row in regular + paused), "Model output contract differs")
    require(DRIVER["HOME_DONE"] in (CHECKS / DRIVER["HOME"]).read_text(), "Home output contract differs")
    failures = 0
    for args, rows in ((home, home_rows), (pause, paused), (base, regular)):
        require(completed(args, "\n".join(rows)), "Correct ordered completion rejected")
        invalid = [[], ["NOT RUN"], rows + ["FAIL"], list(reversed(rows)), rows + rows]
        invalid.extend(rows[:i] + rows[i + 1:] for i in range(len(rows)))
        if args.home_case:
            invalid.append([home_rows[0].replace("pageRetry", "more"), home_rows[1]])
        else:
            invalid.append(regular if args.pause_media_fixture else paused)
        require(not any(completed(args, "\n".join(lines)) for lines in invalid), "Invalid result accepted")
        failures += len(invalid)
    require(not completed(default, "\n".join(regular)), "Compile-only accepted a runtime result")
    return len(rejected), failures + 1, mismatches


if __name__ == "__main__":
    mutations = entry_controls()
    refusals, results, mismatches = controls()
    with tempfile.TemporaryDirectory(prefix="revamped-driver-") as private:
        root = Path(private)
        flat = root / "frozen helpers"
        flat.mkdir()
        for f in DRIVER["HELPERS"]:
            shutil.copyfile(IOS / f, flat / Path(f).name)
        require(validate_entry(root, "AppModelChecks", flat) == validate_entry(root, "HomeProfileLockChecks", IOS),
                "Dependency snapshot differs")
    print(json.dumps({"entries": 2, "filesPerEntry": 11, "invalidOptions": refusals, "rejectedResults": results,
                      "entryMutations": mutations, "mismatchedHomeCases": mismatches,
                      "homeCases": len(DRIVER["home_cases"]()), "nativeExecution": "NOT RUN"}, sort_keys=True))
