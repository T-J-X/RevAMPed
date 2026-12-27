#!/bin/zsh
set -eu
# Host-only integration fixture. Let SwiftPM link the same PrismCore, PlexKit
# and Domain targets as the app, including their C header/module paths.
collection_dir="$(dirname "$0")/.."
python3 - "$collection_dir" <<'PY'
import json
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

collection = Path(sys.argv[1]).resolve()
packages = collection.parents[2] / "packages"
with tempfile.TemporaryDirectory(prefix="revamped-collection-") as tmp:
    root = Path(tmp)
    src = root / "Sources" / "CollectionChecks"
    src.mkdir(parents=True)
    shutil.copyfile(collection / "LocalCollectionModel.swift", src / "LocalCollectionModel.swift")
    shutil.copyfile(collection / "Tests/LocalCollectionChecks.swift.fixture", src / "LocalCollectionChecks.swift")
    dependencies = ", ".join(".package(path: " + json.dumps(str(packages / name)) + ")"
                             for name in ("LibraryStore", "RevAMPedDomain"))
    (root / "Package.swift").write_text(
        '// swift-tools-version: 6.2\nimport PackageDescription\n'
        'let package = Package(name: "CollectionChecks", platforms: [.macOS("27.0")], '
        'dependencies: [' + dependencies + '], targets: [.executableTarget(name:"CollectionChecks", '
        'dependencies:["LibraryStore","RevAMPedDomain"])], swiftLanguageModes: [.v6])\n')
    subprocess.run(["swift", "run", "-j", "3", "-Xswiftc", "-warnings-as-errors", "CollectionChecks"],
                   cwd=root, check=True, timeout=600)
PY
