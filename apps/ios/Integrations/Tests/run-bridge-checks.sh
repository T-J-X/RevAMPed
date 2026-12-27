#!/bin/zsh
set -eu

# Explicit immutable package inputs avoid mixing a concurrent shared-core writer's generations.
integration_dir="${0:A:h:h}"
python3 - "$integration_dir" "$0" "$@" <<'PY'
import argparse
import datetime
import hashlib
import json
import pathlib
import platform
import shutil
import subprocess
import sys
import time
import uuid

integration = pathlib.Path(sys.argv[1]).resolve()
runner = pathlib.Path(sys.argv[2]).resolve()
parser = argparse.ArgumentParser(description="CPU-only real Bridge/catalog/fence/temporary Store checks")
parser.add_argument("--package-root", required=True, type=pathlib.Path, help="Frozen Candidate05 source/packages")
parser.add_argument("--source-manifest", required=True, type=pathlib.Path, help="Matching Candidate05 source-manifest.json")
parser.add_argument("--output-dir", required=True, type=pathlib.Path, help="Owned artifact directory; each run is retained")
args = parser.parse_args(sys.argv[3:])
package_root = args.package_root.resolve()
source_manifest = args.source_manifest.resolve()
output = args.output_dir.resolve() / ("run-" + str(uuid.uuid4()))
output.mkdir(parents=True)

def sha(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()

def save(name, value):
    (output / name).write_text(json.dumps(value, indent=2, sort_keys=True) + "\n")

commands = []
result = {"status": "BLOCKED", "scope": "CPU helper/fence/Bridge/injected temporary actual Store only",
          "native_model_app_audio_voice": "NOT RUN", "started_utc": datetime.datetime.now(datetime.timezone.utc).isoformat()}
save("result.json", result)

def run(label, argv, timeout=300):
    started = time.monotonic()
    entry = {"label": label, "argv": list(map(str, argv)), "cwd": str(output)}
    commands.append(entry)
    save("commands.json", commands)
    with (output / (label + ".log")).open("w") as log:
        process = subprocess.run(entry["argv"], cwd=output, stdout=log, stderr=subprocess.STDOUT, timeout=timeout)
    entry.update(exit_code=process.returncode, elapsed_seconds=round(time.monotonic() - started, 3))
    save("commands.json", commands)
    if process.returncode:
        raise RuntimeError(label + " failed; inspect " + str(output / (label + ".log")))

try:
    manifest = json.loads(source_manifest.read_text())
    files = {name: digest for name, digest in manifest["files"].items() if name.startswith("packages/")}
    if not files:
        raise RuntimeError("Source manifest contains no package inputs")
    origins = []
    for name, digest in sorted(files.items()):
        source = package_root / pathlib.Path(name).relative_to("packages")
        if not source.is_file() or sha(source) != digest:
            raise RuntimeError("Frozen package identity mismatch: " + name)
        origins.append({"path": name, "origin": str(source), "sha256": digest})
    save("package-origins.json", {"manifest_origin": str(source_manifest), "manifest_sha256": sha(source_manifest),
                                  "count": len(origins), "files": origins})
    free_bytes = shutil.disk_usage(output).free
    save("environment.json", {"platform": platform.platform(), "architecture": platform.machine(),
                              "free_bytes_before_build": free_bytes})
    if free_bytes < 2 * 1024**3:
        raise RuntimeError("Host package build requires 2 GiB free; current free bytes: " + str(free_bytes))
    inputs = output / "inputs"
    for item in origins:
        destination = inputs / item["path"]
        destination.parent.mkdir(parents=True, exist_ok=True)
        shutil.copy2(item["origin"], destination)
        if sha(destination) != item["sha256"]:
            raise RuntimeError("Copied package identity mismatch: " + item["path"])
    actual_sources = [(integration / "IntegrationBridge.swift", "IntegrationBridge.swift"),
                      (integration / "AppIntents/MusicIntentCatalog.swift", "MusicIntentCatalog.swift"),
                      (integration / "Tests/IntegrationBridgeChecks.swift.fixture", "IntegrationBridgeChecks.swift")]
    source_origins = []
    for source, name in actual_sources:
        before = sha(source)
        destination = inputs / name
        shutil.copy2(source, destination)
        if before != sha(source) or before != sha(destination):
            raise RuntimeError("Owned header changed during capture: " + str(source))
        source_origins.append({"origin": str(source), "compiled": str(destination), "sha256": before})
    shutil.copy2(runner, inputs / "run-bridge-checks.sh")
    save("source-origins.json", {"sources": source_origins, "runner_sha256": sha(runner)})
    swift = subprocess.check_output(["xcrun", "--find", "swift"], text=True).strip()
    compiler = subprocess.check_output(["xcrun", "--find", "swiftc"], text=True).strip()
    sdk = subprocess.check_output(["xcrun", "--sdk", "macosx", "--show-sdk-path"], text=True).strip()
    save("toolchain.json", {"swift": swift, "swiftc": compiler, "sdk": sdk,
                            "version": subprocess.check_output([compiler, "--version"], text=True).strip(),
                            "actor_default": "ordinary nonisolated compiler default; no override"})
    for package in ["LibraryStore", "PlaybackKit"]:
        run("build-" + package.lower(), [swift, "build", "--build-system", "native", "--package-path", inputs / "packages" / package,
            "--scratch-path", output / ("host-" + package), "--jobs", "2", "-Xswiftc", "-strict-concurrency=complete"], timeout=600)
    builds = {}
    for package in ["LibraryStore", "PlaybackKit"]:
        directories = list((output / ("host-" + package)).glob("*-apple-macosx/debug"))
        if len(directories) != 1:
            raise RuntimeError("Cannot identify host build product directory for " + package)
        builds[package] = directories[0]
    objects = []
    for package, target in [("LibraryStore", "RevAMPedDomain"), ("LibraryStore", "PrismCore"),
                            ("LibraryStore", "PlexKit"), ("LibraryStore", "LibraryStore"),
                            ("PlaybackKit", "PlaybackKit"), ("PlaybackKit", "AudioDSP")]:
        objects.extend(sorted((builds[package] / (target + ".build")).glob("*.o")))
    if not objects:
        raise RuntimeError("No genuine target object files available")
    modulemap = builds["PlaybackKit"] / "AudioDSP.build/module.modulemap"
    prism_map = builds["LibraryStore"] / "PrismCore.build/module.modulemap"
    module_origins = []
    for path in objects + [modulemap, prism_map] + sorted((builds["LibraryStore"] / "Modules").glob("*.swiftmodule")) + sorted((builds["PlaybackKit"] / "Modules").glob("*.swiftmodule")):
        module_origins.append({"path": str(path), "sha256": sha(path)})
    save("module-origins.json", module_origins)
    executable = output / "IntegrationBridgeChecks"
    target = platform.machine() + "-apple-macos27.0"
    argv = [compiler, "-sdk", sdk, "-target", target, "-swift-version", "6", "-strict-concurrency=complete",
            "-warnings-as-errors", "-parse-as-library", "-I", builds["LibraryStore"] / "Modules",
            "-I", builds["PlaybackKit"] / "Modules", "-Xcc", "-fmodule-map-file=" + str(modulemap),
            "-Xcc", "-fmodule-map-file=" + str(prism_map),
            "-module-cache-path", output / "module-cache", *[inputs / name for _, name in actual_sources],
            *objects, "-framework", "MediaToolbox", "-framework", "CoreMedia", "-framework", "AudioToolbox",
            "-o", executable]
    run("compile", argv)
    run("checks", [executable], timeout=180)
    lines = (output / "checks.log").read_text().splitlines()
    summary = json.loads(lines[-1])
    result.update(status="PASS", count=summary["count"], cases=summary["cases"], executable_sha256=sha(executable))
except Exception as error:
    result.update(status="FAILED" if commands else "BLOCKED", reason=str(error))
finally:
    result["finished_utc"] = datetime.datetime.now(datetime.timezone.utc).isoformat()
    save("result.json", result)
    print(json.dumps({"status": result["status"], "artifacts": str(output), "reason": result.get("reason"),
                      "count": result.get("count")}, sort_keys=True))
if result["status"] != "PASS":
    sys.exit(1)
PY
