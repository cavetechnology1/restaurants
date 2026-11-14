#!/usr/bin/env python3
"""Opt-in fake-data SIGKILL/reopen QA. Not a packaged-app lifecycle test."""
import json
import argparse
import os
from pathlib import Path
import shutil
import signal
import subprocess
import tempfile
import time
import uuid
from qualify_ingredient_native_restart import validate_foreign_ui_marker

REPO = Path(__file__).resolve().parents[1]
parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument('--activation-ui', action='store_true', help='Real manager mode providers in guarded QA build')
parser.add_argument('--foreign-ui', action='store_true', help='Two actual foreign cashier UI restart cases')
parser.add_argument('--foreign-journal', action='store_true', help='Two frozen foreign payment backend boundaries')
parser.add_argument('--noncash-journal', action='store_true', help='Six fake card/due journal process boundaries; retain evidence')
parser.add_argument('--recovery-off', action='store_true', help='UI seed ON, verify/remount OFF')
parser.add_argument('--journal', action='store_true', help='Qualify dormant durable payment-journal boundaries')
parser.add_argument('--table-ui', action='store_true', help='Actual table and split cashier restart cases')
parser.add_argument('--cashier-ui', action='store_true', help='Three isolated actual cashier UI restart cases')
args = parser.parse_args()
if args.activation_ui and any([args.foreign_ui,args.foreign_journal,args.noncash_journal,args.journal,args.cashier_ui,args.table_ui,args.recovery_off]):
    parser.error('Activation UI requires exclusive mode')
if args.foreign_ui and (args.foreign_journal or args.noncash_journal or args.journal or args.cashier_ui or args.table_ui):
    parser.error('Foreign UI requires exclusive UI mode')
if args.recovery_off and not (args.cashier_ui or args.table_ui or args.foreign_ui):
    parser.error('Recovery OFF requires UI mode')
if args.noncash_journal and (args.cashier_ui or args.table_ui or args.recovery_off):
    parser.error('Noncash journal cannot be combined with UI modes')
if args.foreign_journal and (args.noncash_journal or args.cashier_ui or args.table_ui or args.recovery_off):
    parser.error('Foreign journal requires exclusive mode')
args.journal = args.journal or args.noncash_journal or args.foreign_journal
args.cashier_ui = args.cashier_ui or args.table_ui or args.foreign_ui or args.activation_ui
WORKER = ('test/support/ingredient_cashier_restart_worker.dart' if args.cashier_ui else
          'test/support/ingredient_journal_restart_worker.dart' if args.journal
          else 'test/support/ingredient_process_restart_worker.dart')
BOUNDARIES = (['table_unpaid', 'table_recorded', 'table_receipt', 'table_full_receipt'] if args.table_ui else ['ui_unpaid', 'ui_recorded', 'ui_receipt'] if args.cashier_ui else ['begun', 'recorded', 'sale', 'ack', 'no_cash', 'reviewed'] if args.journal
              else ['prepared', 'sale', 'ack', 'abandoned'])
if args.noncash_journal:
    BOUNDARIES = [f'{method}_{stage}' for method in ('card', 'due') for stage in ('begun', 'recorded', 'ack')]
if args.foreign_journal:
    BOUNDARIES = ['foreign_card_recorded', 'foreign_whish_begun']
if args.foreign_ui:
    BOUNDARIES = ['foreign_table_card_recorded', 'foreign_ui_whish_unpaid']
if args.activation_ui:
    BOUNDARIES = ['mode_unpaid','mode_receipt']
DEFINES = ['--dart-define=CAVE_NATIVE_INGREDIENT_RESTART_QA=true','--dart-define=CAVE_QA_INGREDIENT_ACTIVATION=true'] if args.activation_ui else []
FLUTTER = shutil.which('flutter')
if not FLUTTER:
    raise SystemExit('Flutter already installed is required; nothing will be installed.')
if shutil.disk_usage(REPO).free < 2 * 1024**3:
    raise SystemExit('Refusing QA below the 2 GiB reserve.')

def descendant_of(pid, parent):
    for _ in range(20):
        if pid == parent:
            return True
        raw = subprocess.check_output(['ps', '-p', str(pid), '-o', 'ppid='], text=True).strip()
        if not raw or int(raw) <= 1:
            return False
        pid = int(raw)
    return False

def stop_owned_group(process):
    if process is None or process.poll() is not None:
        return
    # Every runner child starts a new session; only its owned process group is touched.
    os.killpg(process.pid, signal.SIGTERM)
    try:
        process.wait(timeout=10)
    except subprocess.TimeoutExpired:
        os.killpg(process.pid, signal.SIGKILL)
        process.wait(timeout=10)

for boundary in BOUNDARIES:
    if shutil.disk_usage(REPO).free < 2 * 1024**3:
        raise SystemExit('Stopping QA to preserve the 2 GiB reserve.')
    root = Path(tempfile.mkdtemp(prefix='restaurants-checkout-crash-')).resolve()
    token = uuid.uuid4().hex
    (root / 'qa-only').write_text(token)
    env = dict(os.environ, CAVE_QA_RECOVERY_OFF='1' if args.recovery_off else '0', CAVE_QA_CRASH_ROOT=str(root), CAVE_QA_CRASH_TOKEN=token,
               CAVE_QA_CRASH_CASE=boundary, CAVE_QA_CRASH_MODE='seed')
    process = None
    verifier = None
    try:
        with (root / 'seed.log').open('w') as log:
            process = subprocess.Popen([FLUTTER, 'test', '--no-pub', *DEFINES, WORKER], cwd=REPO, env=env, stdout=log, stderr=subprocess.STDOUT, start_new_session=True)
            deadline = time.monotonic() + 75
            marker = root / 'ready.json'
            while not marker.exists():
                if process.poll() is not None or time.monotonic() > deadline:
                    raise RuntimeError(f'{boundary}: boundary not reached; inspect {root}/seed.log')
                time.sleep(0.05)
            ready = json.loads(marker.read_text())
            pid = ready['pid']
            command = subprocess.check_output(['ps', '-p', str(pid), '-o', 'comm='], text=True).strip()
            if ready['token'] != token or ready['boundary'] != boundary or Path(command).name != 'flutter_tester' or not descendant_of(pid, process.pid):
                raise RuntimeError('Refusing to signal an unverified process')
            os.kill(pid, signal.SIGKILL)
            if process.wait(timeout=25) == 0:
                raise RuntimeError('Killed worker unexpectedly reported success')
        env['CAVE_QA_CRASH_MODE'] = 'verify'
        verifier = subprocess.Popen([FLUTTER, 'test', '--no-pub', *DEFINES, WORKER], cwd=REPO, env=env, text=True, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, start_new_session=True)
        output, _ = verifier.communicate(timeout=90)
        (root / 'verify.log').write_text(output)
        if verifier.returncode or f'QA_RESTART_VERIFIED:{boundary}' not in output:
            raise RuntimeError(f'{boundary}: verification failed; inspect {root}/verify.log')
        print(f'PASS {boundary}: SIGKILL + separate-process SQLite reopen', flush=True)
        # Delete only this runner-created successful fake fixture.
        if args.activation_ui or args.foreign_ui or args.noncash_journal or args.foreign_journal or args.recovery_off:
            evidence = json.loads((root / 'verified.json').read_text())
            if evidence.get('status') != 'passed' or evidence.get('token') != token or evidence.get('boundary') != boundary:
                raise RuntimeError('Invalid durable verification evidence')
            if args.recovery_off and (evidence.get('recoveryModeOff') is not True or evidence.get('newSaleEnabled') is not False):
                raise RuntimeError('Missing OFF-mode recovery evidence')
            if args.activation_ui and (evidence.get('normalModeWiringVerified') is not True or evidence.get('modeDisabledAfterResolution') is not True or evidence.get('newSaleEnabled') is not False):
                raise RuntimeError('Missing actual manager/provider lifecycle evidence')
            if args.foreign_ui:
                validate_foreign_ui_marker(evidence, boundary)
            print(f'Evidence retained: {root}', flush=True)
        else:
            shutil.rmtree(root)
    finally:
        stop_owned_group(process)
        stop_owned_group(verifier)
print(f'{len(BOUNDARIES)} fake-data boundaries verified; native product UI remains unqualified.')
