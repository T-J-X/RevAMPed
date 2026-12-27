#!/bin/zsh
set -eu

# Pure host adapter checks only. No AppModel, UI, simulator, native decode or output.
device_checks_dir="${0:A:h}"
python3 - "$device_checks_dir" "$@" <<'PY'
import argparse
import hashlib
import json
import os
from pathlib import Path
import subprocess
import shutil
import sys
import tempfile

parser = argparse.ArgumentParser(description='Compile or run pure actual DeviceCollectionModel fixtures against frozen package source.')
parser.add_argument('checks', type=Path)
parser.add_argument('--dependency-snapshot', required=True, type=Path)
parser.add_argument('--run', action='store_true', help='Explicitly execute only the pure host fixtures.')
args = parser.parse_args()
dependencies = args.dependency_snapshot.resolve(strict=True)
names = ['RevAMPedDomain', 'PlexKit', 'LibraryStore']
for name in names:
    if not (dependencies / name / 'Package.swift').is_file():
        parser.error(f'missing frozen package {name}')
work = Path(tempfile.mkdtemp(prefix='revamped-device-collection-checks-'))
source = work / 'Sources/DeviceCollectionChecks'
source.mkdir(parents=True)
shutil.copy2(args.checks.parent / 'DeviceCollectionModel.swift', source / 'DeviceCollectionModel.swift')
shutil.copy2(args.checks / 'DeviceCollectionChecks.swift.fixture', source / 'DeviceCollectionChecks.swift')
manifest = {
    'scope': 'Pure host DeviceCollectionModel + actual temporary Store/mock-inspector; no AppModel/UI/network/native decode/output.',
    'sources': {p.name: hashlib.sha256(p.read_bytes()).hexdigest() for p in sorted(source.glob('*.swift'))},
    'dependencies': {str(p.relative_to(dependencies)): hashlib.sha256(p.read_bytes()).hexdigest()
                     for name in names for p in sorted((dependencies / name).rglob('*'))
                     if p.is_file() and not any(part in ('.build', '.swiftpm') for part in p.relative_to(dependencies).parts)}
}
(work / 'source-manifest.json').write_text(json.dumps(manifest, indent=2, sort_keys=True) + '\n')
package_dependencies = ', '.join('.package(path:' + json.dumps(str(dependencies / name)) + ')' for name in names)
target_dependencies = ', '.join('.product(name:' + json.dumps(name) + ',package:' + json.dumps(name) + ')' for name in names)
(work / 'Package.swift').write_text(
    '// swift-tools-version: 6.2\nimport PackageDescription\n'
    'let package = Package(name:"DeviceCollectionChecks",platforms:[.macOS("27.0")],'
    'products:[.executable(name:"DeviceCollectionChecks",targets:["DeviceCollectionChecks"])],'
    f'dependencies:[{package_dependencies}],targets:[.executableTarget(name:"DeviceCollectionChecks",dependencies:[{target_dependencies}])],'
    'swiftLanguageModes:[.v6])\n'
)
command = ['swift', 'build', '--package-path', str(work), '--jobs', '4']
with (work / 'compile.log').open('w') as log:
    result = subprocess.run(command, stdout=log, stderr=subprocess.STDOUT)
print(f'Exact fixture inputs/logs retained: {work}', flush=True)
if result.returncode:
    print('FAILED: fixture compiler; inspect compile.log')
    sys.exit(result.returncode)
if not args.run:
    print('PASS fixture compiler. Actual adapter behavior: NOT RUN.')
    sys.exit(0)
binary = Path(subprocess.check_output(['swift', 'build', '--package-path', str(work), '--show-bin-path'], text=True).strip()) / 'DeviceCollectionChecks'
environment = os.environ.copy()
environment['REVAMPED_DEVICE_ADAPTER_FIXTURE_EXECUTION'] = '1'
with (work / 'execution.log').open('w') as log:
    try:
        execution = subprocess.run([str(binary)], env=environment, stdout=log, stderr=subprocess.STDOUT, timeout=30)
    except subprocess.TimeoutExpired:
        print('FAILED: pure adapter fixtures exceeded the bounded 30-second execution window; inspect execution.log.')
        sys.exit(1)
print(f'Pure host fixture exit {execution.returncode}; inspect execution.log. No native UI/audio/network requested.')
sys.exit(execution.returncode)
PY
