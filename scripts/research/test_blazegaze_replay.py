import hashlib
import tempfile
import unittest
from pathlib import Path
from types import SimpleNamespace as NS
from blazegaze_replay import extract_result, verify_asset, verify_git_blob

class BlazeAdapterTests(unittest.TestCase):
    def test_pog_conversion(self):
        self.assertEqual(extract_result(NS(value=1),NS(gaze_state='open',norm_pog=[-.25,.25]),NS(face_landmarks=[[]])),[.25,.75])
    def test_closed_multi_missing(self):
        for status,state,faces in [(0,'open',1),(1,'closed',1),(1,'open',2),(1,'open',0)]:
            self.assertIsNone(extract_result(NS(value=status),NS(gaze_state=state,norm_pog=[0,0]),NS(face_landmarks=[[]]*faces)))
        self.assertIsNone(extract_result(NS(value=1),NS(gaze_state='open',norm_pog=[float('nan'),0]),NS(face_landmarks=[[]])))
    def test_hash(self):
        with tempfile.TemporaryDirectory() as d:
            p=Path(d)/'asset';p.write_bytes(b'example')
            verify_asset(p,hashlib.sha256(b'example').hexdigest())
            verify_git_blob(p,hashlib.sha1(b'blob 7\0example').hexdigest())
            with self.assertRaises(ValueError): verify_git_blob(p,'0'*40)
            with self.assertRaises(ValueError): verify_asset(p,'0'*64)

if __name__ == '__main__': unittest.main()
