#!/usr/bin/env python3
"""Explicit separate-QA.app fake-data SIGKILL/relaunch. Retains ALL fixtures."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import plistlib
import shutil
import signal
import subprocess
import tempfile
import time
import uuid

REPO = Path(__file__).resolve().parents[1]
BOUNDARIES = ('begun', 'recorded', 'sale', 'ack', 'no_cash', 'reviewed')
SOURCES = ('test/support/ingredient_journal_restart_worker.dart',
           'integration_test/ingredient_journal_native_restart_test.dart',
           'test/support/ingredient_cashier_restart_worker.dart',
           'lib/core/models/restaurant_ingredient.dart', 'lib/main.dart',
           'lib/features/restaurant/ingredient_checkout_settings_screen.dart',
           'test/ingredient_activation_guard_test.dart')

def source_sha():
    digest = hashlib.sha256()
    for name in SOURCES:
        digest.update(name.encode() + b'\0' + (REPO / name).read_bytes() + b'\0')
    return digest.hexdigest()

def canonical(value):
    path = Path(value)
    if not path.is_absolute() or '..' in path.parts or path.resolve(strict=True) != path:
        raise ValueError('Canonical absolute non-aliased path required')
    return path

def validate_executable(value):
    exe = canonical(value)
    if (not exe.is_file() or exe.parent.name != 'MacOS' or
            exe.parent.parent.name != 'Contents' or not exe.parents[2].name.endswith('QA.app')):
        raise ValueError('Separate QA.app executable required')
    with (exe.parents[1] / 'Info.plist').open('rb') as handle:
        info = plistlib.load(handle)
    if info.get('CFBundleIdentifier') != 'technology.cave.restaurants.qa' or info.get('CFBundleExecutable') != exe.name:
        raise ValueError('Wrong QA bundle identity')
    return exe

def validate_temp(value):
    path = canonical(value)
    expected = Path.home() / 'Library/Containers/technology.cave.restaurants.qa/Data/tmp'
    if path != expected or not path.is_dir():
        raise ValueError('Only existing dedicated QA sandbox tmp is allowed')
    return path

def bundle_manifest(bundle):
    """Hash relative names and bytes, including debug kernel and safe symlinks."""
    bundle = canonical(str(bundle))
    records = []
    for parent, dirs, files in os.walk(bundle, followlinks=False):
        for name in sorted(dirs + files):
            path = Path(parent) / name
            relative = path.relative_to(bundle).as_posix()
            if path.is_symlink():
                resolved = path.resolve(strict=True)
                if not resolved.is_relative_to(bundle):
                    raise ValueError('Bundle symlink escapes QA bundle')
                records.append({'path': relative, 'type': 'symlink', 'target': os.readlink(path)})
            elif path.is_file():
                digest = hashlib.sha256()
                with path.open('rb') as handle:
                    for block in iter(lambda: handle.read(1024 * 1024), b''):
                        digest.update(block)
                records.append({'path': relative, 'type': 'file', 'sha256': digest.hexdigest()})
            elif path.is_dir():
                records.append({'path': relative, 'type': 'directory'})
            else:
                raise ValueError('Unsupported bundle file type')
    records.sort(key=lambda row: row['path'])
    digest = hashlib.sha256(json.dumps(records, sort_keys=True, separators=(',', ':')).encode()).hexdigest()
    return records, digest

def verify_process(process, exe):
    if process.poll() is not None:
        raise RuntimeError('QA process exited prematurely')
    command = subprocess.check_output(['ps', '-p', str(process.pid), '-o', 'comm='], text=True).strip()
    if command != str(exe):
        raise RuntimeError('Refusing to signal mismatched executable')

def read_marker(path):
    if path.is_symlink() or not path.is_file():
        raise RuntimeError('Invalid marker')
    return json.loads(path.read_text())

def wait_marker(process, exe, root, name, timeout):
    deadline = time.monotonic() + timeout
    while not (root / name).exists():
        if (root / 'failed.json').exists():
            raise RuntimeError(f'QA reported failure: {root}/failed.json')
        verify_process(process, exe)
        if time.monotonic() >= deadline:
            raise TimeoutError(f'Missing {name}; inspect {root}')
        time.sleep(.1)
    if (root / 'failed.json').exists():
        raise RuntimeError('Failure marker prevents success')
    verify_process(process, exe)
    return read_marker(root / name)

def select_boundaries(*, activation_ui=False, foreign_ui=False, foreign=False, noncash=False, whish=False, cashier=False, table=False, recovery_off=False):
    if activation_ui:
        if foreign_ui or foreign or noncash or whish or cashier or table or recovery_off:
            raise ValueError('Activation UI requires exclusive mode')
        return ('mode_unpaid','mode_receipt')
    if foreign_ui:
        if foreign or noncash or whish or cashier or table:
            raise ValueError('Foreign UI requires exclusive mode')
        return ('foreign_table_card_recorded', 'foreign_ui_whish_unpaid')
    if foreign:
        if noncash or whish or cashier or table or recovery_off:
            raise ValueError('Foreign backend requires exclusive mode')
        return ('foreign_card_recorded', 'foreign_whish_begun')
    if whish and (noncash or cashier or table or recovery_off):
        raise ValueError('Whish backend requires its own explicit mode')
    if whish:
        return ('whish_begun', 'whish_recorded', 'whish_ack')
    if noncash and (cashier or table or recovery_off):
        raise ValueError('Noncash backend cannot combine with UI recovery modes')
    if recovery_off and not (cashier or table):
        raise ValueError('Recovery OFF requires an actual UI mode')
    if noncash:
        return tuple(f'{method}_{stage}' for method in ('card', 'due') for stage in ('begun', 'recorded', 'ack'))
    if table:
        return ('table_unpaid', 'table_recorded', 'table_receipt', 'table_full_receipt')
    return ('ui_unpaid', 'ui_recorded', 'ui_receipt') if cashier else BOUNDARIES

def validate_foreign_ui_marker(marker, boundary):
    card = boundary == 'foreign_table_card_recorded'
    if boundary not in ('foreign_table_card_recorded', 'foreign_ui_whish_unpaid'):
        raise ValueError('Unknown foreign UI boundary')
    if (marker.get('foreignSnapshotVerified') is not True or
            marker.get('actualCashierUiVerified') is not True or
            marker.get('frozenRate') != 3 or marker.get('liveRate') != 9 or
            marker.get('paymentMethod') != ('card' if card else 'whish') or
            marker.get('observedAmount') != (2 if card else 4) or
            marker.get('orders') != 1 or marker.get('journalTerminal') != 'reviewed' or
            (card and (marker.get('tableRemainingQuantity') != 1 or
                       marker.get('logicalKitchenUnchanged') is not True))):
        raise RuntimeError('Wrong actual foreign UI evidence')

def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--print-source-sha', action='store_true')
    parser.add_argument('--whish-journal', action='store_true', help='Three fake full-total manual Whish backend boundaries')
    parser.add_argument('--activation-ui', action='store_true', help='Real manager mode providers in guarded QA build')
    parser.add_argument('--foreign-ui', action='store_true', help='Two actual foreign cashier UI restart cases')
    parser.add_argument('--foreign-journal', action='store_true', help='Two frozen foreign payment backend boundaries')
    parser.add_argument('--noncash-journal', action='store_true', help='Six card/due backend boundaries, not fresh UI')
    parser.add_argument('--recovery-off', action='store_true', help='UI seed ON, verify/remount OFF')
    parser.add_argument('--table-ui', action='store_true', help='Actual table and split cashier restart cases')
    parser.add_argument('--cashier-ui', action='store_true', help='Three actual cashier UI kill/relaunch cases')
    parser.add_argument('--executable')
    parser.add_argument('--qa-temp')
    args = parser.parse_args()
    try:
        boundaries = select_boundaries(activation_ui=args.activation_ui, foreign_ui=args.foreign_ui, foreign=args.foreign_journal, noncash=args.noncash_journal, whish=args.whish_journal, cashier=args.cashier_ui, table=args.table_ui, recovery_off=args.recovery_off)
    except ValueError as error:
        parser.error(str(error))
    args.cashier_ui = args.cashier_ui or args.table_ui or args.foreign_ui or args.activation_ui
    sha = source_sha()
    if args.print_source_sha:
        print(sha)
        return
    if not args.executable or not args.qa_temp:
        parser.error('--executable and --qa-temp required; no build/install is performed')
    exe = validate_executable(args.executable)
    base = validate_temp(args.qa_temp)
    binary_sha = hashlib.sha256(exe.read_bytes()).hexdigest()
    manifest, bundle_sha = bundle_manifest(exe.parents[2])
    git_head = subprocess.check_output(['git', 'rev-parse', 'HEAD'], cwd=REPO, text=True).strip()
    diff_sha = hashlib.sha256(subprocess.check_output(['git', 'diff', 'HEAD', '--binary'], cwd=REPO)).hexdigest()
    for boundary in boundaries:
        if shutil.disk_usage(base).free < 2 * 1024**3:
            raise RuntimeError('2GiB reserve required')
        root = Path(tempfile.mkdtemp(prefix='restaurants-checkout-crash-', dir=base))
        canonical(str(root))
        token = uuid.uuid4().hex
        with (root / 'qa-only').open('x') as handle:
            handle.write(token)
            handle.flush()
            os.fsync(handle.fileno())
        (root / 'runner.json').write_text(json.dumps({'sourceSha': sha, 'binarySha': binary_sha,
            'boundary': boundary, 'recoveryOffRequested': args.recovery_off, 'executable': str(exe), 'token': token,
            'gitHeadAtRun': git_head, 'trackedDiffShaAtRun': diff_sha,
            'sourceFingerprintScope': list(SOURCES), 'bundleSha256': bundle_sha,
            'bundleManifest': manifest}))
        env = dict(os.environ, CAVE_NATIVE_QA_EXECUTABLE=str(exe), CAVE_QA_SOURCE_SHA=sha,
                   CAVE_QA_CRASH_ROOT=str(root), CAVE_QA_CRASH_TOKEN=token,
                   CAVE_QA_RECOVERY_OFF='1' if args.recovery_off else '0',
                   CAVE_QA_CRASH_CASE=boundary, CAVE_QA_CASHIER_UI='1' if args.cashier_ui else '0')
        ready = None
        for mode in ('seed', 'verify'):
            if bundle_manifest(exe.parents[2]) != (manifest, bundle_sha):
                raise RuntimeError('QA bundle changed during qualification')
            env['CAVE_QA_CRASH_MODE'] = mode
            process = None
            with (root / f'{mode}.log').open('x') as log:
                try:
                    process = subprocess.Popen([str(exe)], env=env, cwd=REPO, stdout=log,
                                               stderr=subprocess.STDOUT, start_new_session=True)
                    name = 'ready.json' if mode == 'seed' else 'done.json'
                    marker = wait_marker(process, exe, root, name, 120)
                    if (marker.get('token') != token or marker.get('boundary') != boundary or
                            marker.get('pid') != process.pid or marker.get('executable') != str(exe) or
                            marker.get('sourceSha') != sha):
                        raise RuntimeError('Marker does not identify exact launched process/source')
                    if mode == 'seed':
                        if args.cashier_ui and marker.get('uiSeedVerified') is not True:
                            raise RuntimeError('Missing actual cashier UI seed evidence')
                        if not marker.get('requestKey') or not marker.get('basis'):
                            raise RuntimeError('Missing frozen request evidence')
                        ready = marker
                        verify_process(process, exe)
                        os.kill(process.pid, signal.SIGKILL)
                        if process.wait(timeout=20) != -signal.SIGKILL:
                            raise RuntimeError('Worker did not terminate by requested SIGKILL')
                    else:
                        unpaid = boundary in ('begun', 'no_cash', 'ui_unpaid', 'table_unpaid', 'card_begun', 'due_begun', 'whish_begun', 'foreign_whish_begun', 'mode_unpaid')
                        if args.activation_ui and (marker.get('normalModeWiringVerified') is not True or marker.get('modeDisabledAfterResolution') is not True or marker.get('newSaleEnabled') is not False):
                            raise RuntimeError('Missing actual manager/provider lifecycle evidence')
                        if args.foreign_ui:
                            validate_foreign_ui_marker(marker, boundary)
                        if args.foreign_journal and (marker.get('foreignSnapshotVerified') is not True or marker.get('frozenRate') != 3 or marker.get('liveRate') != 9 or marker.get('paymentMethod') != boundary.split('_')[1] or marker.get('observedAmount') != (4 if unpaid else 2)):
                            raise RuntimeError('Wrong frozen foreign evidence')
                        if args.recovery_off and (marker.get('recoveryModeOff') is not True or marker.get('newSaleEnabled') is not False):
                            raise RuntimeError('Missing actual OFF-mode recovery evidence')
                        if (args.noncash_journal or args.whish_journal) and (marker.get('paymentMethod') != boundary.split('_')[0] or marker.get('observedAmount') != (0 if boundary.startswith('due_') else 4 if args.whish_journal else 2)):
                            raise RuntimeError('Wrong frozen noncash method/amount')
                        if args.table_ui and marker.get('tableRemainingQuantity') != (2 if unpaid else 0 if boundary == 'table_full_receipt' else 1):
                            raise RuntimeError('Incorrect authoritative table remainder')
                        if (args.cashier_ui and marker.get('actualCashierUiVerified') is not True):
                            raise RuntimeError('Missing actual cashier UI evidence')
                        if (marker.get('status') != 'passed' or marker.get('requestKey') != ready['requestKey'] or
                                marker.get('orders') != (0 if unpaid else 1) or
                                marker.get('ingredientBalanceMicro') != (1000000000 if unpaid else 900000000 if boundary == 'table_full_receipt' else 950000000) or
                                marker.get('journalTerminal') != (('no_payment' if (args.noncash_journal or args.whish_journal or args.foreign_journal) else 'no_cash') if unpaid else 'reviewed')):
                            raise RuntimeError('Incomplete or incorrect reopened invariants')
                        print(f'PASS {boundary}; retained evidence {root}', flush=True)
                finally:
                    # Only our exact still-running child. No process groups or broad kills.
                    if process is not None and process.poll() is None:
                        verify_process(process, exe)
                        process.terminate()
                        try:
                            process.wait(timeout=15)
                        except subprocess.TimeoutExpired:
                            verify_process(process, exe)
                            process.kill()
                            process.wait(timeout=15)
    print(f'{len(boundaries)} packaged {"cashier UI" if args.cashier_ui else "backend"} boundaries passed. No gate activation implied.')

if __name__ == '__main__':
    main()
