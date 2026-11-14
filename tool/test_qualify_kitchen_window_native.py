"""Pure validation tests. Never launches native apps or writes user records."""
import copy
import importlib.util
from pathlib import Path
import unittest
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
    def test_source_fingerprint_is_full_dart_digest(self):
        self.assertRegex(qa.source_sha(),r'^[a-f0-9]{64}$')
if __name__=='__main__':unittest.main()
