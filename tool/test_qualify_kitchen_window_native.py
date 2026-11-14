"""Pure validation tests. Never launches native apps or writes user records."""
import copy
import importlib.util
from pathlib import Path
import unittest
from unittest.mock import Mock, patch
spec=importlib.util.spec_from_file_location('kitchen_qa',Path(__file__).with_name('qualify_kitchen_window_native.py'))
qa=importlib.util.module_from_spec(spec);spec.loader.exec_module(qa)
class EvidenceTests(unittest.TestCase):
    def evidence(self):
        child={'status':'passed','token':'token','sourceSha':'sha','executable':'/fake','pid':123,'windowId':'child','networkCalls':0,'printerCalls':0,'productPathCalls':0,'databaseOpened':False,'renderedLock':True}
        return {'status':'passed','token':'token','sourceSha':'sha','executable':'/fake','pid':123,'childClosed':True,'statusEvents':2,'economicUnchanged':True,'networkCalls':0,'printerCalls':0,'productPathCalls':0,'mainWindowId':'main','childWindowId':'child','child':child}
    def validate(self,d):qa.validate_done(d,'token','sha',Path('/fake'),123)
    def test_complete_evidence(self):self.validate(self.evidence())
    def test_missing_or_duplicate_engine_denied(self):
        for key in self.evidence():
            d=self.evidence();del d[key]
            with self.assertRaises(RuntimeError):self.validate(d)
        d=self.evidence();d['childWindowId']='main'
        with self.assertRaises(RuntimeError):self.validate(d)
    def test_child_effects_identity_and_uncleared_data_denied(self):
        for key,value in {'token':'other','pid':999,'networkCalls':1,'printerCalls':1,'productPathCalls':1,'databaseOpened':True,'renderedLock':False}.items():
            d=self.evidence();d['child'][key]=value
            with self.assertRaises(RuntimeError):self.validate(d)
    def test_startup_wait_requires_eventual_exact_match(self):
        process=Mock();process.poll.return_value=None
        with patch.object(qa.helpers,'verify_process',side_effect=[RuntimeError('mismatch'),None]) as check, patch.object(qa.time,'sleep'), patch.object(qa.subprocess,'check_output',return_value='/transient'):
            qa.await_exact_process(process,Path('/fake'))
            self.assertEqual(check.call_count,2)
        process.terminate.assert_not_called();process.kill.assert_not_called()
    def test_permanent_mismatch_never_authorizes_signal(self):
        process=Mock();process.poll.return_value=None
        with patch.object(qa.helpers,'verify_process',side_effect=RuntimeError('mismatch')), patch.object(qa.subprocess,'check_output',return_value='/wrong'):
            with self.assertRaises(RuntimeError):qa.await_exact_process(process,Path('/fake'),timeout=0)
        process.terminate.assert_not_called();process.kill.assert_not_called()
    def test_exited_process_never_authorizes_signal(self):
        process=Mock();process.poll.return_value=0
        with self.assertRaises(RuntimeError):qa.await_exact_process(process,Path('/fake'))
        process.terminate.assert_not_called();process.kill.assert_not_called()
    def test_preview_requires_matching_mode_and_live_parent(self):
        child={'token':'t','sourceSha':'s','executable':'/fake','pid':1,'windowId':'child',
               'renderedPreview':True,'pairedControl':True,'databaseOpened':False,'networkCalls':0,'printerCalls':0,'productPathCalls':0}
        done={'status':'passed','token':'t','sourceSha':'s','executable':'/fake','pid':1,
              'mode':'ipc','childClosed':True,'parentRendered':True,'databaseOpened':False,
              'networkCalls':0,'printerCalls':0,'productPathCalls':0,'mainWindowId':'main',
              'childWindowId':'child','child':child}
        qa.validate_preview_done(done,'t','s',Path('/fake'),1,'ipc')
        for key,value in {'mode':'native','parentRendered':False,'childClosed':False,
                          'mainWindowId':'child','databaseOpened':True}.items():
            changed=copy.deepcopy(done);changed[key]=value
            with self.assertRaises(RuntimeError):qa.validate_preview_done(changed,'t','s',Path('/fake'),1,'ipc')
        for key in child:
            changed=copy.deepcopy(done);del changed['child'][key]
            with self.assertRaises(RuntimeError):qa.validate_preview_done(changed,'t','s',Path('/fake'),1,'ipc')
    def test_main_board_requires_cancel_screen_only_and_zero_printing(self):
        d=self.evidence();d.update(statusEvents=3,mainBoard=True,printCancel=True,screenOnly=True,printAttempts=0,hardwareRequests=0)
        qa.validate_done(d,'token','sha',Path('/fake'),123,main_board=True)
        for key in ['mainBoard','printCancel','screenOnly','printAttempts','hardwareRequests']:
            changed=copy.deepcopy(d);del changed[key]
            with self.assertRaises(RuntimeError):qa.validate_done(changed,'token','sha',Path('/fake'),123,main_board=True)
        d['printAttempts']=1
        with self.assertRaises(RuntimeError):qa.validate_done(d,'token','sha',Path('/fake'),123,main_board=True)
    def test_source_fingerprint_is_full_dart_digest(self):
        self.assertRegex(qa.source_sha(),r'^[a-f0-9]{64}$')
if __name__=='__main__':unittest.main()
