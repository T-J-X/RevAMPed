#!/bin/bash
set -euo pipefail
TASK_ROOT="$(cd "$(dirname "$0")/../../.." && pwd)"
TASK_INPUT="${1:-$TASK_ROOT}"
TASK_OUTPUT="$(python3 - "$TASK_ROOT" "$TASK_INPUT" <<'PY'
from pathlib import Path
import hashlib, json, shutil, sys, uuid
root, source = Path(sys.argv[1]), Path(sys.argv[2]).resolve()
output = root / 'artifacts/polish/launch-wave/mac-siri-checks' / ('run-' + str(uuid.uuid4()))
inputs, package = output / 'inputs', output / 'HelperPackage'
excluded = {'packages/RevAMPedDomain/Sources/RevAMPedDomain/ListeningSourceIdentity.swift'}
paths = []
for name in ['RevAMPedDomain', 'LibraryStore', 'PlaybackKit', 'PlexKit', 'ArtworkKit', 'DesignSystem']:
    base = source / 'packages' / name
    paths += [base / 'Package.swift'] + [p for p in (base / 'Sources').rglob('*') if p.is_file() and str(p.relative_to(source)) not in excluded]
paths += [p for p in (source / 'apps/macos/Sources').rglob('*.swift') if p.name != 'RevAMPedMacApp.swift']
before = {str(p.relative_to(source)): hashlib.sha256(p.read_bytes()).hexdigest() for p in paths}
for p in paths:
    target = inputs / p.relative_to(source); target.parent.mkdir(parents=True, exist_ok=True); shutil.copy2(p, target)
if before != {str(p.relative_to(source)): hashlib.sha256(p.read_bytes()).hexdigest() for p in paths}:
    raise SystemExit('Inputs changed during capture; snapshot not qualified.')
(package / 'Sources/MacNative').mkdir(parents=True)
(package / 'Tests/MacMusicIntentHelperTests').mkdir(parents=True)
for p in (inputs / 'apps/macos/Sources').rglob('*.swift'):
    target = package / 'Sources/MacNative' / p.relative_to(inputs / 'apps/macos/Sources')
    target.parent.mkdir(parents=True, exist_ok=True); shutil.copy2(p, target)
fixture = root / 'apps/macos/Tests/MacMusicIntentChecks.swift.fixture'
shutil.copy2(fixture, package / 'Tests/MacMusicIntentHelperTests/MacMusicIntentChecks.swift')
(output / 'source-manifest.json').write_text(json.dumps({'inputs': before, 'fixture': hashlib.sha256(fixture.read_bytes()).hexdigest(), 'excluded_active_unrelated': sorted(excluded), 'excluded_native_entrypoint': 'apps/macos/Sources/App/RevAMPedMacApp.swift'}, indent=2) + '\n')
(package / 'Package.swift').write_text('''// swift-tools-version: 6.2
import PackageDescription
let package = Package(name: "MacMusicIntentChecks", platforms: [.macOS("27.0")], dependencies: [.package(path: "../inputs/packages/LibraryStore"), .package(path: "../inputs/packages/RevAMPedDomain"), .package(path: "../inputs/packages/PlaybackKit"), .package(path: "../inputs/packages/PlexKit"), .package(path: "../inputs/packages/ArtworkKit"), .package(path: "../inputs/packages/DesignSystem")], targets: [.target(name: "MacNative", dependencies: ["LibraryStore", "RevAMPedDomain", "PlaybackKit", "PlexKit", "ArtworkKit", "DesignSystem"]), .testTarget(name: "MacMusicIntentHelperTests", dependencies: ["MacNative", "LibraryStore", "RevAMPedDomain", "PlaybackKit"])], swiftLanguageModes: [.v6])
''')
print(output)
PY
)"
printf 'CPU-only actual model fence / intent helpers / temporary Store; model and native entrypoint never initialized: %s\n' "$TASK_OUTPUT"
swift test --package-path "$TASK_OUTPUT/HelperPackage" --scratch-path "$TASK_OUTPUT/build" --filter MacMusicIntentChecks -Xswiftc -strict-concurrency=complete 2>&1 | tee "$TASK_OUTPUT/helper-tests.log"
