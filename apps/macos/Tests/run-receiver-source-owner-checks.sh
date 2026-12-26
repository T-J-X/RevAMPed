#!/bin/bash
set -euo pipefail
# Source preparation is inert. Every compiler/test mode requires Root's explicit dispatch.
TASK_REPO="$(cd "$(dirname "$0")/../../.." && pwd)"
python3 - "$TASK_REPO" "${1:-prepare}" <<'PY'
from pathlib import Path
import hashlib, json, os, shutil, signal, subprocess, sys, time

repo, mode = Path(sys.argv[1]).resolve(), sys.argv[2]
base = repo / 'artifacts/polish/mac-device-receiver-source-owner-return3-2026-10-03'
cap, floor = 1610612736, 2147483648
packages = ['RevAMPedDomain', 'LibraryStore', 'PlexKit', 'PlaybackKit', 'ArtworkKit', 'DesignSystem']
helper = 'apps/macos/Sources/Integrations/MacReceiverDeliverySourceOwner.swift'
fixture = 'apps/macos/Tests/MacReceiverDeliverySourceOwnerChecks.swift.fixture'
runner = 'apps/macos/Tests/run-receiver-source-owner-checks.sh'
capsule = base / 'capsule'
output = Path('/Volumes/1 Tussy/RevAMPed-Codex/active-checks-2026-10-03/mac-device-source-owner-03')
volume = Path('/Volumes/1 Tussy')
expected_volume_uuid = '12CB68E2-35DA-48D7-93E4-A172DE7CD424'
expected_device = 16777243

def digest(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()

def allocated(path):
    # Account every allocated regular file, including all retained old attempts in this tree.
    return sum(p.lstat().st_blocks * 512 for p in path.rglob('*') if p.is_file() and not p.is_symlink())

def guard():
    if not base.is_dir() or base.is_symlink():
        raise SystemExit('Owned resume artifact root is absent or unsafe.')
    size = allocated(base) + (allocated(output) if mode != 'prepare' else 0)
    internal_free = shutil.disk_usage(base).free
    free = shutil.disk_usage(output).free if mode != 'prepare' else internal_free
    if size >= cap or free < floor or internal_free < floor:
        raise SystemExit('Owned artifact cap/free floor does not permit this operation.')
    return size, free

def manifest(native=False):
    dependencies = ', '.join('.package(path: "../inputs/packages/' + name + '")' for name in packages)
    if native:
        targets = '.target(name: "MacNativeCompilerInputs", dependencies: [' + ', '.join('"' + p + '"' for p in packages) + '])'
        name = 'MacNativeCompilerInputs'
    else:
        targets = '''.target(name: "MacReceiverOwner", dependencies: ["LibraryStore", "PlaybackKit", "RevAMPedDomain"]),
        .testTarget(name: "MacReceiverOwnerChecks", dependencies: ["MacReceiverOwner", "LibraryStore", "PlaybackKit", "RevAMPedDomain"])'''
        name = 'MacReceiverOwnerChecks'
    return '// swift-tools-version: 6.2\nimport PackageDescription\nlet package = Package(name: "' + name + '", platforms: [.macOS("27.0")], dependencies: [' + dependencies + '], targets: [' + targets + '], swiftLanguageModes: [.v6])\n'

if mode == 'prepare':
    guard()
    if capsule.exists():
        raise SystemExit('Capsule already exists; preserve it and use its frozen manifest.')
    paths = []
    for name in packages:
        paths += [repo / 'packages' / name / 'Package.swift']
        paths += [p for p in (repo / 'packages' / name / 'Sources').rglob('*') if p.is_file()]
    paths += [p for p in (repo / 'apps/macos/Sources').rglob('*') if p.is_file()]
    paths += [repo / fixture, repo / runner, repo / 'RevAMPed.xcodeproj/project.pbxproj']
    if any(p.is_symlink() for p in paths):
        raise SystemExit('Refuse symlinked compile origins.')
    paths = sorted(set(paths))
    before = {str(p.relative_to(repo)): {'sha256': digest(p), 'bytes': p.stat().st_size} for p in paths}
    required = sum(row['bytes'] for row in before.values()) * 5 + 1048576
    size, free = guard()
    if size + required >= cap or free - required < floor:
        raise SystemExit('Complete capture and derived controls exceed the owned reservation.')
    capsule.mkdir()
    for p in paths:
        target = capsule / 'inputs' / p.relative_to(repo)
        target.parent.mkdir(parents=True, exist_ok=True)
        shutil.copy2(p, target)
    after = {str(p.relative_to(repo)): {'sha256': digest(p), 'bytes': p.stat().st_size} for p in paths}
    if before != after or any(digest(capsule / 'inputs' / name) != row['sha256'] for name, row in before.items()):
        raise SystemExit('Capture changed: retained partial capsule is NOT qualified.')
    for variant in ['Positive', 'NoIntentFence', 'PrematureRelease']:
        package = capsule / variant
        (package / 'Sources/MacReceiverOwner').mkdir(parents=True)
        (package / 'Tests/MacReceiverOwnerChecks').mkdir(parents=True)
        source = (capsule / 'inputs' / helper).read_text()
        if variant == 'NoIntentFence':
            old = 'guard let expectedIntent = intent, expectedIntent.owner == identity,\n              metadata.ownerLifetimeID == operation else { return false }'
            replacement = 'let expectedIntent = intent\n        guard metadata.ownerLifetimeID == operation else { return false }'
            if source.count(old) != 1: raise SystemExit('Intent omission origin mismatch.')
            source = source.replace(old, replacement)
        elif variant == 'PrematureRelease':
            old = 'return .init(acquisition: acquisition, content: content)'
            replacement = '_ = try await store.releaseReceiverDeliveryLease(receipt)\n            ' + old
            if source.count(old) != 1: raise SystemExit('Release omission origin mismatch.')
            source = source.replace(old, replacement)
        (package / 'Sources/MacReceiverOwner/MacReceiverDeliverySourceOwner.swift').write_text(source)
        shutil.copy2(capsule / 'inputs' / fixture, package / 'Tests/MacReceiverOwnerChecks/MacReceiverDeliverySourceOwnerChecks.swift')
        (package / 'Package.swift').write_text(manifest())
    model = capsule / 'ModelGraph'
    native_sources = model / 'Sources/MacNativeCompilerInputs'
    shutil.copytree(capsule / 'inputs/apps/macos/Sources', native_sources)
    (model / 'Package.swift').write_text(manifest(native=True))
    swift_sources = sorted(str(p.relative_to(capsule / 'inputs')) for p in (capsule / 'inputs/apps/macos/Sources').rglob('*.swift'))
    (capsule / 'native-swift-source-list.txt').write_text('\n'.join(swift_sources) + '\n')
    frozen = {str(p.relative_to(capsule)): digest(p) for p in capsule.rglob('*') if p.is_file()}
    (capsule / 'freeze.json').write_text(json.dumps({'origins': before, 'files': frozen,
        'completePackageSources': packages, 'nativeSwiftSources': swift_sources,
        'helperProductionOrigin': helper, 'fixtureUnchangedAcrossAllThreeVariants': before[fixture],
        'runtime': 'NOT RUN', 'compiler': 'NOT RUN', 'targetMembership': 'Root owns actual Xcode integration; graph records pre-integration project.'}, indent=2) + '\n')
    guard()
    print(json.dumps({'mode': mode, 'capsule': str(capsule), 'frozenFiles': len(frozen), 'originFiles': len(before), 'compiler': 'NOT RUN'}))
    raise SystemExit(0)

allowed = {'helper-build', 'helper-test', 'model-build', 'intent-negative-build', 'intent-negative-test',
           'release-negative-build', 'release-negative-test'}
if mode not in allowed:
    raise SystemExit('Unknown mode; prepare is the only inert mode.')
if os.environ.get('REVAMPED_RECEIVER_OWNER_ROOT_DISPATCH') != 'root-exact-run':
    raise SystemExit('Compiler/tests require Root exact RUN; preparation grants do not authorize execution.')
if not output.is_dir() or output.is_symlink() or any(p.is_symlink() for p in output.parents):
    raise SystemExit('Root must stage the exact external output directory before RUN.')
if output.stat().st_dev != expected_device or volume.stat().st_dev != expected_device:
    raise SystemExit('External output device identity changed.')
# Root owns this bounded read-only identity check; prepare never visits the volume.
import plistlib
volume_info = plistlib.loads(subprocess.run(['diskutil', 'info', '-plist', str(volume)],
    check=True, capture_output=True, timeout=10).stdout)
if volume_info.get('VolumeUUID', '').upper() != expected_volume_uuid:
    raise SystemExit('External output APFS volume identity changed.')
guard()
seal = json.loads((capsule / 'freeze.json').read_text())
seal_digest = digest(capsule / 'freeze.json')
def seal_current():
    try:
        inventory = {str(p.relative_to(capsule)) for p in capsule.rglob('*') if p.is_file() or p.is_symlink()}
        expected = set(seal['files']) | {'freeze.json'}
        return inventory == expected and not any(p.is_symlink() for p in capsule.rglob('*')) \
            and digest(capsule / 'freeze.json') == seal_digest \
            and all(digest(capsule / name) == sha for name, sha in seal['files'].items())
    except OSError:
        return False
if not seal_current():
    raise SystemExit('Frozen compiler/test inputs changed.')
variant = 'ModelGraph' if mode == 'model-build' else 'NoIntentFence' if mode.startswith('intent-') else 'PrematureRelease' if mode.startswith('release-') else 'Positive'
is_test = mode.endswith('-test')
scratch = output / 'build' / variant
cache = output / 'cache'
for name in ['clang', 'swift', 'swiftpm', 'config', 'security']:
    (cache / name).mkdir(parents=True, exist_ok=True)
fixture_root = output / 'temporary-fixtures' / variant
fixture_root.mkdir(parents=True, exist_ok=True)
argv = ['swift', 'test' if is_test else 'build', '--package-path', str(capsule / variant),
        '--scratch-path', str(scratch), '--cache-path', str(cache / 'swiftpm'),
        '--config-path', str(cache / 'config'), '--security-path', str(cache / 'security'), '--jobs', '2']
if is_test:
    argv += ['--skip-build', '--filter', 'MacReceiverDeliverySourceOwnerChecks']
elif mode != 'model-build':
    argv += ['--build-tests']
argv += ['--disable-index-store']
argv += ['-Xswiftc', '-strict-concurrency=complete', '-Xswiftc', '-module-cache-path', '-Xswiftc', str(cache / 'swift'),
         '-Xcc', '-fmodules-cache-path=' + str(cache / 'clang')]
env = os.environ.copy()
env.update({'CLANG_MODULE_CACHE_PATH': str(cache / 'clang'), 'SWIFTPM_MODULECACHE_OVERRIDE': str(cache / 'swift'),
            'REVAMPED_RECEIVER_OWNER_FIXTURE_ROOT': str(fixture_root)})
evidence = output / 'runs' / mode
if evidence.exists(): raise SystemExit('Run evidence already exists; preserve failures and request a fresh proposal.')
evidence.mkdir(parents=True)
(evidence / 'argv.json').write_text(json.dumps(argv, indent=2) + '\n')
interrupted = [None]
def mark_signal(number, frame): interrupted[0] = number
for sig in [signal.SIGINT, signal.SIGTERM]: signal.signal(sig, mark_signal)
timeout = 30 if is_test else 180
started = time.monotonic()
reason, child = None, None
size_before, free_before = guard()
internal_free_before = shutil.disk_usage(base).free
try:
    with (evidence / 'output.log').open('wb') as log:
        # The signal handler only records intent: it cannot raise in the Popen publication gap.
        child = subprocess.Popen(argv, cwd=repo, env=env, stdout=log, stderr=subprocess.STDOUT, start_new_session=True)
        (evidence / 'pid.json').write_text(json.dumps({'pid': child.pid, 'pgid': child.pid}) + '\n')
        while child.poll() is None:
            if interrupted[0]: reason = 'signal'
            elif time.monotonic() - started > timeout: reason = 'deadline'
            elif allocated(base) + allocated(output) >= cap: reason = 'artifact-cap'
            elif shutil.disk_usage(base).free < floor or shutil.disk_usage(output).free < floor: reason = 'free-floor'
            elif output.stat().st_dev != expected_device: reason = 'external-device-changed'
            if reason: break
            time.sleep(0.2)
finally:
    if child is not None:
        try: os.killpg(child.pid, signal.SIGTERM)
        except ProcessLookupError: pass
        try: child.wait(timeout=3)
        except subprocess.TimeoutExpired:
            try: os.killpg(child.pid, signal.SIGKILL)
            except ProcessLookupError: pass
            child.wait(timeout=3)
        # Reap the direct child, then reject any still-live owned process group.
        try:
            os.killpg(child.pid, 0)
            os.killpg(child.pid, signal.SIGKILL)
            group_absent = False
        except ProcessLookupError: group_absent = True
        final_bytes = allocated(base) + allocated(output)
        final_free, final_internal_free = shutil.disk_usage(output).free, shutil.disk_usage(base).free
        final_seal = seal_current()
        final_budget = final_bytes + 65536 < cap and final_free - 65536 >= floor and final_internal_free >= floor
        receipt = {'mode': mode, 'argv': argv, 'exitCode': child.returncode, 'reason': reason,
            'elapsedSeconds': time.monotonic() - started, 'groupAbsent': group_absent,
            'bytesBefore': size_before, 'freeBefore': free_before, 'bytesAfter': final_bytes,
            'freeAfter': final_free, 'capBytes': cap, 'floorBytes': floor,
            'internalFreeBefore': internal_free_before, 'internalFreeAfter': final_internal_free,
            'outputRoot': str(output), 'volumeUUID': expected_volume_uuid, 'deviceID': expected_device,
            'sourceSealUnchanged': final_seal, 'budgetPassedWithReceiptReserve': final_budget,
            'physicalNativeGUIAudioHTTP': 'NOT RUN'}
        (evidence / 'receipt.json').write_text(json.dumps(receipt, indent=2) + '\n')
if reason or child is None or child.returncode != 0 or not group_absent or not final_seal or not final_budget:
    raise SystemExit(1)
print(json.dumps({'mode': mode, 'result': 'PASS', 'receipt': str(evidence / 'receipt.json')}))
PY
