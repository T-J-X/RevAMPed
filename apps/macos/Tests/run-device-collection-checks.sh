#!/bin/bash
set -euo pipefail
TASK_ROOT="$(cd "$(dirname "$0")/../../.." && pwd)"
TASK_OUTPUT="$(python3 - "$TASK_ROOT" <<'PY'
from pathlib import Path
import hashlib, json, shutil, sys, uuid
root = Path(sys.argv[1])
output = root / 'artifacts/polish/launch-wave/mac-device-curation-checks' / ('run-' + str(uuid.uuid4()))
inputs = output / 'inputs'
package = output / 'AdapterPackage'
paths = []
for name in ['RevAMPedDomain', 'LibraryStore']:
    source = root / 'packages' / name
    paths += [source / 'Package.swift'] + sorted((source / 'Sources').rglob('*.swift'))
paths += [root / 'apps/macos/Sources/App/MacDeviceCollectionModel.swift', root / 'apps/macos/Tests/MacDeviceCollectionChecks.swift.fixture']
before = {str(p.relative_to(root)): hashlib.sha256(p.read_bytes()).hexdigest() for p in paths}
for name in ['RevAMPedDomain', 'LibraryStore']:
    shutil.copytree(root / 'packages' / name, inputs / 'packages' / name,
                    ignore=shutil.ignore_patterns('.build', '.swiftpm', '.DS_Store'))
(package / 'Sources/MacDeviceAdapter').mkdir(parents=True)
(package / 'Tests/MacDeviceAdapterTests').mkdir(parents=True)
shutil.copy2(root / 'apps/macos/Sources/App/MacDeviceCollectionModel.swift', package / 'Sources/MacDeviceAdapter/MacDeviceCollectionModel.swift')
shutil.copy2(root / 'apps/macos/Tests/MacDeviceCollectionChecks.swift.fixture', package / 'Tests/MacDeviceAdapterTests/MacDeviceCollectionChecks.swift')
after = {str(p.relative_to(root)): hashlib.sha256(p.read_bytes()).hexdigest() for p in paths}
if before != after:
    raise SystemExit('Source changed during fixture capture; this snapshot is not qualified.')
(output / 'source-manifest.json').write_text(json.dumps(before, indent=2) + '\n')
(package / 'Package.swift').write_text('''// swift-tools-version: 6.2
import PackageDescription
let package = Package(name: "MacDeviceAdapterChecks", platforms: [.macOS("27.0")], dependencies: [.package(path: "../inputs/packages/LibraryStore"), .package(path: "../inputs/packages/RevAMPedDomain")], targets: [.target(name: "MacDeviceAdapter", dependencies: ["LibraryStore", "RevAMPedDomain"]), .testTarget(name: "MacDeviceAdapterTests", dependencies: ["MacDeviceAdapter", "LibraryStore", "RevAMPedDomain"])], swiftLanguageModes: [.v6])
''')
print(output)
PY
)"
printf 'Host-only device collection fixtures: %s\n' "$TASK_OUTPUT"
swift test --package-path "$TASK_OUTPUT/AdapterPackage" --scratch-path "$TASK_OUTPUT/build" --filter MacDeviceCollectionChecks 2>&1 | tee "$TASK_OUTPUT/host-tests.log"
