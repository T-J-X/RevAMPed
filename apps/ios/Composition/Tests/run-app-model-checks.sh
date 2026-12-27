#!/bin/zsh
set -eu

# Default: build isolated actual-model fixtures, without executing any model/audio code.
# --run is reserved for the explicitly assigned native driver after its runtime lease permits it.
composition_checks_dir="${0:A:h}"
python3 - "$composition_checks_dir" "$@" <<'PY'
import argparse
import hashlib
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

parser = argparse.ArgumentParser(description='Compile actual iOS AppModel negative fixtures against explicit frozen inputs.')
parser.add_argument('checks', type=Path)
parser.add_argument('--dependency-snapshot', required=True, type=Path, help='Frozen directory containing the six shared packages.')
parser.add_argument('--native-snapshot', required=True, type=Path, help='Frozen directory containing the native helpers, including DeviceCollectionModel.swift and MusicIntentCatalog.swift.')
parser.add_argument('--sdk', type=Path)
parser.add_argument('--run', action='store_true', help='Only the assigned native runtime driver may request execution.')
parser.add_argument('--simulator', help='Exact simulator UUID; required with --run. No simulator is booted or selected by this runner.')
parser.add_argument('--pause-media-fixture', action='store_true', help='Only with --run: opt in to actual native controller/item Pause checks using generated temporary silence.')
args = parser.parse_args()
if args.run and not args.simulator:
    parser.error('--run requires the sole driver\'s exact --simulator UUID')
if args.simulator and not args.run:
    parser.error('--simulator is only consumed with an explicitly requested --run')
if args.pause_media_fixture and not args.run:
    parser.error('--pause-media-fixture requires explicit sole-driver --run')

packages = ['RevAMPedDomain', 'PlexKit', 'PlaybackKit', 'LibraryStore', 'ArtworkKit', 'DesignSystem']
helpers = ['LocalCollectionModel.swift', 'DeviceCollectionModel.swift', 'SystemPlaybackAdapter.swift', 'IntegrationBridge.swift', 'MusicIntentCatalog.swift', 'DesignStudy.swift', 'StudyArtwork.swift']
dependencies = args.dependency_snapshot.resolve(strict=True)
native = args.native_snapshot.resolve(strict=True)
for name in packages:
    if not (dependencies / name / 'Package.swift').is_file():
        parser.error(f'missing frozen package: {name}')
for name in helpers:
    if not (native / name).is_file():
        parser.error(f'missing frozen native helper: {name}')

work = Path(tempfile.mkdtemp(prefix='revamped-ios-model-checks-'))
source = work / 'Sources/AppModelChecks'
source.mkdir(parents=True)
shutil.copy2(args.checks.parent / 'AppModel.swift', source / 'AppModel.swift')
shutil.copy2(args.checks / 'AppModelChecks.swift.fixture', source / 'AppModelChecks.swift')
for name in helpers:
    shutil.copy2(native / name, source / name)
manifest = {
    'scope': 'Actual iOS model negative fixtures; compile only unless sole native driver explicitly requests --run.',
    'nativeSources': {item.name: hashlib.sha256(item.read_bytes()).hexdigest() for item in sorted(source.glob('*.swift'))},
    'dependencySources': {
        str(item.relative_to(dependencies)): hashlib.sha256(item.read_bytes()).hexdigest()
        for name in packages for item in sorted((dependencies / name).rglob('*'))
        if item.is_file() and item.suffix in ('.swift', '.c', '.h')
        and not any(part in ('.build', '.swiftpm') for part in item.relative_to(dependencies).parts)
    }
}
(work / 'source-manifest.json').write_text(json.dumps(manifest, indent=2, sort_keys=True) + '\n')
package_dependencies = ', '.join('.package(path: ' + json.dumps(str(dependencies / name)) + ')' for name in packages)
target_dependencies = ', '.join('.product(name: ' + json.dumps(name) + ', package: ' + json.dumps(name) + ')' for name in packages)
(work / 'Package.swift').write_text(
    '// swift-tools-version: 6.2\nimport PackageDescription\n'
    'let package = Package(name: "AppModelChecks", platforms: [.iOS("27.0")], '
    'products: [.executable(name: "AppModelChecks", targets: ["AppModelChecks"])], '
    f'dependencies: [{package_dependencies}], '
    f'targets: [.executableTarget(name: "AppModelChecks", dependencies: [{target_dependencies}])], '
    'swiftLanguageModes: [.v6])\n'
)
sdk = args.sdk or Path(subprocess.check_output(['xcrun', '--sdk', 'iphonesimulator', '--show-sdk-path'], text=True).strip())
command = ['swift', 'build', '--package-path', str(work), '--sdk', str(sdk), '--triple', 'arm64-apple-ios27.0-simulator', '--jobs', '4']
with (work / 'compile.log').open('w') as log:
    result = subprocess.run(command, stdout=log, stderr=subprocess.STDOUT)
print(f'Fixture inputs/logs retained: {work}')
if result.returncode:
    print('FAILED: isolated fixture compile; inspect compile.log')
    sys.exit(result.returncode)
if not args.run:
    print('PASS: isolated fixture compiler. Actual negative behavior: NOT RUN.')
    sys.exit(0)

bin_command = ['swift', 'build', '--package-path', str(work), '--sdk', str(sdk), '--triple', 'arm64-apple-ios27.0-simulator', '--show-bin-path']
binary = Path(subprocess.check_output(bin_command, text=True).strip()) / 'AppModelChecks'
environment = os.environ.copy()
environment['SIMCTL_CHILD_REVAMPED_APP_MODEL_FIXTURE_EXECUTION'] = '1'
if args.pause_media_fixture:
    environment['SIMCTL_CHILD_REVAMPED_APP_MODEL_PAUSE_MEDIA_FIXTURE_EXECUTION'] = '1'
with (work / 'execution.log').open('w') as log:
    execution = subprocess.run(['xcrun', 'simctl', 'spawn', args.simulator, str(binary)], env=environment, stdout=log, stderr=subprocess.STDOUT)
print(f'Native fixture process exit: {execution.returncode}; inspect execution.log. UI is never requested; temporary native silent-item Pause checks: {args.pause_media_fixture}.')
sys.exit(execution.returncode)
PY
