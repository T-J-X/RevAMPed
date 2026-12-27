"""Verify a local build wave and assemble its unsigned private win-x64 bundle."""
from hashlib import sha256
import json
import os
from pathlib import Path
import sys
import zipfile

APP = {
    "RevAMPed.Windows.exe", "RevAMPed.Windows.dll", "RevAMPed.Listening.dll",
    "PrismCore.dll", "WinRT.Runtime.dll", "Microsoft.Windows.SDK.NET.dll",
    "RevAMPed.Windows.deps.json", "RevAMPed.Windows.runtimeconfig.json",
    "NSec.Cryptography.dll", "libsodium.dll",
}
ROOT = Path(__file__).resolve().parent
CACHE = Path(os.environ.get("NUGET_PACKAGES", Path.home()/".nuget/packages"))


def check(ok):
    if not ok:
        raise RuntimeError("Build evidence or manifest mismatch")


def hashes(file, parent):
    result = {}
    for row in file.read_text().splitlines():
        digest, name = row.split("  ", 1)
        check(name not in result and not Path(name).is_absolute())
        path = (parent/name).resolve()
        check(path.is_relative_to(ROOT.parents[1]) if parent == ROOT else path.is_relative_to(parent))
        check(sha256(path.read_bytes()).hexdigest() == digest)
        result[name] = digest
    return result


def write_archive(wave):
    desktop = wave/"bin/RevAMPed.Windows/release_win-x64"
    records = [json.loads(line) for line in (wave/"results.jsonl").read_text().splitlines()]
    summaries = {r["wave"]: r for r in records if "passes" in r}
    check(len(summaries) == 3)
    for wave_id, summary in summaries.items():
        tests = [r for r in records if r["wave"] == wave_id and "test" in r]
        check(summary["failures"] == 0 and len(tests) == summary["passes"] > 0)
        check(all(r["status"] == "PASS" and r["scope"] == "synthetic-v1" for r in tests))
    hashes(wave/"sources.sha256", ROOT)
    binaries = hashes(wave/"binaries.sha256", desktop)
    check(set(binaries) == APP)
    files = {name: desktop/name for name in APP}
    check(sha256((wave/"bin/RevAMPed.Tests/release/RevAMPed.Listening.dll").read_bytes()).hexdigest()
          == binaries["RevAMPed.Listening.dll"])
    files["README.md"] = ROOT/"README.md"
    for name in ("binaries.sha256", "sources.sha256", "results.jsonl"):
        files["evidence/"+name] = wave/name
    deps = json.loads(files["RevAMPed.Windows.runtimeconfig.json"].read_text())
    version = next(x["version"] for x in deps["runtimeOptions"]["frameworks"] if x["name"] == "Microsoft.NETCore.App")
    host = CACHE/"microsoft.netcore.app.host.win-x64"
    # Select the apphost whose version was recorded by the SDK build.
    assets = json.loads((wave/"obj/RevAMPed.Windows/project.assets.json").read_text())
    packages = next(iter(assets["project"]["frameworks"].values()))["downloadDependencies"]
    apphost = next(value for value in packages if value["name"] == "Microsoft.NETCore.App.Host.win-x64")
    host_version = apphost["version"].lstrip("[").split(",")[0]
    check(host_version.split(".")[:2] == version.split(".")[:2])
    for label, directory, extras in (
        ("dotnet-apphost", host/host_version, ["LICENSE.TXT", "THIRD-PARTY-NOTICES.TXT"]),
        ("NSec", CACHE/"nsec.cryptography/26.4.0", ["LICENSE", "NOTICE"]),
        ("libsodium", CACHE/"libsodium/1.0.22", ["LICENSE", "AUTHORS"]),
    ):
        for filename in extras:
            files[f"notices/{label}-{filename}"] = directory/filename
    output = wave/"RevAMPed-Windows-x64-study.zip"
    with zipfile.ZipFile(output, "x", zipfile.ZIP_DEFLATED, compresslevel=9) as package:
        for name, path in sorted(files.items()):
            package.write(path, name)
    with zipfile.ZipFile(output) as package:
        check(package.testzip() is None and set(package.namelist()) == set(files))
        for name, path in files.items():
            check(package.read(name) == path.read_bytes())
    print(output.name, output.stat().st_size, sha256(output.read_bytes()).hexdigest())


if __name__ == "__main__":
    os.umask(0o077)
    write_archive(Path(sys.argv[1]).resolve(strict=True))
