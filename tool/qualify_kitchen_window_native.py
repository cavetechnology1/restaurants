#!/usr/bin/env python3
"""Opt-in same-PC two-engine QA; never builds, installs or deletes fixtures."""
import argparse
import hashlib
import importlib.util
import json
import os
from pathlib import Path
import shutil
import signal
import subprocess
import tempfile
import time
import uuid

REPO = Path(__file__).resolve().parents[1]
spec = importlib.util.spec_from_file_location('native_helpers', Path(__file__).with_name('qualify_ingredient_native_restart.py'))
helpers = importlib.util.module_from_spec(spec)
spec.loader.exec_module(helpers)

def source_sha():
    names = sorted([p.relative_to(REPO).as_posix() for p in (REPO/'lib').rglob('*.dart')] + ['integration_test/kitchen_window_native_qa.dart'])
    digest = hashlib.sha256()
    for name in names:
        digest.update(name.encode()+b'\0'+(REPO/name).read_bytes()+b'\0')
    return digest.hexdigest()

def validate_done(done, token, source, executable, pid, main_board=False):
    if any(done.get(k) != v for k,v in {'status':'passed','token':token,'sourceSha':source,'executable':str(executable),'pid':pid,'childClosed':True,'statusEvents':3 if main_board else 2,'economicUnchanged':True,'networkCalls':0,'printerCalls':0,'productPathCalls':0}.items()):
        raise RuntimeError('Incomplete main-engine evidence')
    if not isinstance(done.get('mainWindowId'), str) or not done.get('childWindowId') or done['childWindowId'] == done['mainWindowId']:
        raise RuntimeError('Distinct native engine IDs required')
    if main_board and any(done.get(k)!=v for k,v in {'mainBoard':True,'printCancel':True,'screenOnly':True,'printAttempts':0,'hardwareRequests':0}.items()):
        raise RuntimeError('Incomplete main board acceptance evidence')
    child = done.get('child', {})
    expected={'status':'passed','token':token,'sourceSha':source,'executable':str(executable),'pid':pid,'windowId':done['childWindowId'],'networkCalls':0,'printerCalls':0,'productPathCalls':0,'databaseOpened':False,'renderedLock':True}
    if any(child.get(k) != v for k,v in expected.items()):
        raise RuntimeError('Incomplete child-engine evidence')

def validate_preview_done(done, token, source, executable, pid, mode):
    expected={'status':'passed','token':token,'sourceSha':source,'executable':str(executable),
              'pid':pid,'mode':mode,'childClosed':True,'parentRendered':True,
              'databaseOpened':False,'networkCalls':0,'printerCalls':0,'productPathCalls':0}
    if any(done.get(k)!=v for k,v in expected.items()):
        raise RuntimeError('Incomplete preview closure evidence')
    if not done.get('mainWindowId') or not done.get('childWindowId') or done['mainWindowId']==done['childWindowId']:
        raise RuntimeError('Distinct preview engine required')
    child=done.get('child',{})
    expected={'token':token,'sourceSha':source,'executable':str(executable),'pid':pid,
              'windowId':done['childWindowId'],'renderedPreview':True,'pairedControl':True,'databaseOpened':False,
              'networkCalls':0,'printerCalls':0,'productPathCalls':0}
    if any(child.get(k)!=v for k,v in expected.items()):
        raise RuntimeError('Incomplete preview child evidence')

def await_exact_process(process, executable, timeout=3):
    """Wait for posix_spawn/exec identity; never authorize a mismatched PID."""
    deadline = time.monotonic() + timeout
    last_error = None
    observations = []
    while True:
        if process.poll() is not None:
            raise RuntimeError('QA process exited before exact executable identity')
        try:
            helpers.verify_process(process, executable)
            return
        except (RuntimeError, subprocess.CalledProcessError) as error:
            last_error = error
            try:
                observed = subprocess.check_output(['ps','-p',str(process.pid),'-o','comm='],text=True).strip()
            except (subprocess.CalledProcessError, OSError) as diagnostic_error:
                observed = type(diagnostic_error).__name__
            if not observations or observations[-1] != observed:
                observations.append(observed)
                print(f'Waiting for exact owned QA identity; observed comm={observed!r}',flush=True)
        if time.monotonic() >= deadline:
            raise RuntimeError(f'Exact QA executable identity was not established; no signal authorized; observed={observations!r}') from last_error
        time.sleep(.05)

def main():
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--print-source-sha',action='store_true')
    parser.add_argument('--main-board',action='store_true')
    parser.add_argument('--customer-preview',choices=['ipc','native'])
    parser.add_argument('--executable')
    parser.add_argument('--qa-temp')
    args=parser.parse_args()
    if args.main_board and args.customer_preview:
        parser.error('QA modes are exclusive')
    sha=source_sha()
    if args.print_source_sha:
        print(sha);return
    if not args.executable or not args.qa_temp:
        parser.error('Exact QA executable and dedicated QA temp required')
    exe=helpers.validate_executable(args.executable)
    base=helpers.validate_temp(args.qa_temp)
    if shutil.disk_usage(REPO).free < 2*1024**3:
        raise RuntimeError('Two GiB reserve required')
    subprocess.run(['/usr/bin/codesign','--verify','--deep','--strict',str(exe.parents[2])],check=True)
    manifest,digest=helpers.bundle_manifest(exe.parents[2])
    root=Path(tempfile.mkdtemp(prefix='restaurants-kitchen-window-qa-',dir=base)).resolve()
    token=uuid.uuid4().hex
    (root/'qa-only').write_text(token)
    (root/'runner.json').write_text(json.dumps({'sourceSha':sha,'bundleSha256':digest,'bundleManifest':manifest,'executable':str(exe),'token':token},indent=2))
    env=dict(os.environ,CAVE_QA_SOURCE_SHA=sha,CAVE_NATIVE_QA_EXECUTABLE=str(exe),CAVE_KITCHEN_QA_ROOT=str(root),CAVE_KITCHEN_QA_TOKEN=token)
    env.pop('CAVE_MAIN_BOARD_QA',None)
    if args.main_board: env['CAVE_MAIN_BOARD_QA']='1'
    env.pop('CAVE_CUSTOMER_PREVIEW_QA',None)
    env.pop('CAVE_DISPLAY_DEMO_SHOTS',None)
    if args.customer_preview:
        env['CAVE_CUSTOMER_PREVIEW_QA']=args.customer_preview
    process=None
    try:
        if helpers.bundle_manifest(exe.parents[2])[1]!=digest or source_sha()!=sha:
            raise RuntimeError('QA source or bundle changed before launch')
        with (root/'native.log').open('w') as log:
            process=subprocess.Popen([str(exe)],stdout=log,stderr=subprocess.STDOUT,env=env)
            await_exact_process(process,exe)
            end=time.monotonic()+120
            while time.monotonic()<end:
                helpers.verify_process(process,exe)
                if (root/'failed.json').exists():
                    raise RuntimeError('QA failure marker; inspect retained fixture')
                if (root/'done.json').exists():
                    done=helpers.read_marker(root/'done.json')
                    if args.customer_preview:
                        validate_preview_done(done,token,sha,exe,process.pid,args.customer_preview)
                    else:
                        validate_done(done,token,sha,exe,process.pid,main_board=args.main_board)
                    if source_sha()!=sha or helpers.bundle_manifest(exe.parents[2])[1]!=digest:
                        raise RuntimeError('QA source or bundle changed during run')
                    print(f"PASS actual paired engines {args.customer_preview or 'kitchen'}; retained {root}",flush=True)
                    return
                time.sleep(.1)
            raise TimeoutError('Owned QA application did not complete in120s')
    finally:
        if process is not None and process.poll() is None:
            await_exact_process(process,exe)
            process.terminate()
            try: process.wait(timeout=10)
            except subprocess.TimeoutExpired:
                helpers.verify_process(process,exe)
                process.kill();process.wait(timeout=10)
        if process is not None:
            (root/'cleanup.json').write_text(json.dumps({'pid':process.pid,'exit':process.returncode,'token':token}))
        print(f'Fixtures retained: {root}',flush=True)

if __name__=='__main__':
    main()
