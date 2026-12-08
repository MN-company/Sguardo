import math
from types import SimpleNamespace
import unittest
import numpy as np
import cv2
from saccade_replay import crop_eye
from paired_eval import nested_order, choose_ridge, verify_pairing, evaluate, metrics, decision, load

class ResearchTests(unittest.TestCase):
    def test_crop_shape_and_contract(self):
        image=np.arange(80*160*3,dtype=np.uint8).reshape(80,160,3)
        pts=[SimpleNamespace(x=.5,y=.5) for _ in range(478)]
        pts[226].x=.2;pts[446].x=.8
        for i in [27,257]:pts[i].y=.3
        for i in [23,253]:pts[i].y=.6
        a=crop_eye(image,pts)
        self.assertEqual(a.shape,(1,36,144,1)); self.assertEqual(a.dtype,np.float32)
        # Independent direct OpenCV reference for the documented transform.
        expected=cv2.createCLAHE(clipLimit=2.0,tileGridSize=(8,8)).apply(cv2.resize(cv2.cvtColor(image[23:48,30:129],cv2.COLOR_BGR2GRAY),(144,36),interpolation=cv2.INTER_LINEAR))
        self.assertTrue(np.array_equal(a[0,:,:,0],expected))
    def test_invalid_crop(self):
        self.assertIsNone(crop_eye(np.zeros((10,10,3),np.uint8),[]))
        pts=[SimpleNamespace(x=.5,y=.5) for _ in range(478)];pts[226].x=1;pts[446].x=0
        self.assertIsNone(crop_eye(np.zeros((10,10,3),np.uint8),pts))
    def test_nested_order(self):
        p=[(.15+.7*c/6,.20+.64*r/6) for r in range(7) for c in range(7)]+[(.5,.18)]
        order=nested_order(p); self.assertEqual(len(set(order)),50);self.assertEqual(order[0],0);self.assertEqual(order[5],49)
    def test_ridge_grouped(self):
        x=np.array([[a,b] for a in range(5) for b in range(5)],float); y=x*.2
        m,lam,err=choose_ridge(x,y,False);self.assertLess(err,.001);self.assertLess(np.linalg.norm(m([1.5,2.5])-[.3,.5]),.001)
    def test_pair_mismatch(self):
        r={'time':1.,'fixation':0,'phase':'calibration','x':.5,'y':.5}
        with self.assertRaises(ValueError):verify_pairing({1:r},{2:r})
        with self.assertRaises(ValueError):verify_pairing({1:r},{1:{**r,'time':1.2}})
    def test_missing_counted(self):
        g=[{'frame':i,'x':.2,'y':.5,'features':[.2,.5] if i<12 else None} for i in range(20)]
        m=metrics(lambda x:x,[g],2,.025)
        self.assertEqual(m['region_frame_decisions']['0']['abstain'],8);self.assertAlmostEqual(m['coverage'],.6)
        self.assertAlmostEqual(m['worst_region_hit_rate'],.6)
    def test_severe_wrong_not_hidden(self):
        g=[{'frame':i,'x':.2,'y':.5,'features':[.75,.5]} for i in range(20)]
        m=metrics(lambda x:x,[g],2,.025);self.assertEqual(m['region_frame_decisions']['0']['wrong'],20)
    def test_end_to_end(self):
        rows={}; frame=0
        targets=[(.15+.7*c/6,.20+.64*r/6) for r in range(7) for c in range(7)]+[(.5,.18)]+[(.175,.47),(.825,.47),(.175,.87),(.825,.87),(.5,.23)]
        for j,(x,y) in enumerate(targets):
            for k in range(12):
                rows[frame]={'frame':frame,'time':frame/30,'fixation':j,'phase':'calibration' if j<50 else 'validation','x':x,'y':y,'processingMS':2.,'features':[x,y], 'quality':1.};frame+=1
        report=evaluate(rows,set(rows)); self.assertEqual([x['n'] for x in report['experiments']],[9,13,25,50]);self.assertLess(report['experiments'][-1]['all_frames']['fixation_rmse'],.01)

if __name__=='__main__':unittest.main()
