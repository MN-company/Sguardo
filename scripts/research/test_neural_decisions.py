import unittest
import numpy as np
from neural_decisions import (Prototypes, TemporalDecoder, choose, fuse, adaptive_order, run, LABELS, spatial_evidence, choose_kernel, BoundedBayesianDecoder, adaptive_fuse)


def evidence(label):
    p = np.full(len(LABELS), .002)
    p[LABELS.index(label)] = .99
    return p


class DecisionsTests(unittest.TestCase):
    def test_support(self):
        x = np.array([[a+dx,b+dy] for a,b in [( .15,.45),(.8,.45),(.15,.8),(.8,.8),(.5,.2)] for dx,dy in [(0,0),(.025,.025),(-.025,-.025)]])
        m = Prototypes(x,x,False)
        self.assertEqual(choose(m.predict([.16,.46])), '0')
        self.assertIsNone(m.predict([100,100]))

    def test_spatial_and_kernel(self):
        self.assertEqual(choose(spatial_evidence([.25,.5],.025)), '0')
        self.assertEqual(choose(spatial_evidence([.5,.18],.025)), 'neutral')
        self.assertEqual(choose(spatial_evidence([2,2],.025)), 'outside')
        x = np.array([[a,b] for a in np.linspace(.1,.9,5) for b in np.linspace(.2,.8,5)])
        m,err,_,_ = choose_kernel(x,x,False)
        self.assertTrue(np.isfinite(err))
        self.assertLess(np.linalg.norm(m([.5,.5])-[.5,.5]),.1)
        self.assertIsNone(m([10,10]))

    def test_conflict(self):
        self.assertIsNone(fuse([(evidence('0'),1),(evidence('1'),1)]))
        self.assertIsNone(fuse([(evidence('0'),1),(None,1)]))
        self.assertEqual(choose(fuse([(evidence('0'),1),(evidence('0'),.5)])), '0')

    def test_dwell_and_latch(self):
        d = TemporalDecoder(); events = []
        for i in range(60):
            v = d.update(i/30,evidence('0'))
            if v is not None: events.append(v)
        self.assertEqual(events,['0'])
        for i in range(60,75): d.update(i/30,evidence('neutral'))
        for i in range(75,105):
            v = d.update(i/30,evidence('1'))
            if v is not None: events.append(v)
        self.assertEqual(events,['0','1'])

    def test_dropout_and_conflict(self):
        d = TemporalDecoder()
        for i in range(60):
            self.assertIsNone(d.update(i/30,evidence('0') if i%10 else None))
        for i in range(60,120):
            self.assertIsNone(d.update(i/30,evidence(str(i%2))))
        self.assertIsNone(d.update(1,evidence('0')))
        self.assertIsNone(d.update(10,np.array([np.nan]*6)))

    def test_bounded_bayesian_short_dropout(self):
        d = BoundedBayesianDecoder()
        events = []
        for i in range(60):
            out = d.update(i/30, None if i%4==0 else evidence('0'))
            if out is not None: events.append(out)
            if i < 30: self.assertEqual(events, [])
        self.assertEqual(events, ['0'])

    def test_bounded_bayesian_long_gap_and_anchor(self):
        d = BoundedBayesianDecoder()
        for i in range(15): self.assertIsNone(d.update(i/30, evidence('0')))
        for i in range(15,24): self.assertIsNone(d.update(i/30, None))
        for i in range(24,38): self.assertIsNone(d.update(i/30, evidence('0')))
        self.assertIsNone(d.update(38/30, evidence('0'), anchor_valid=False))
        for i in range(39,100): self.assertIsNone(d.update(i/30, evidence('0')))
        for i in range(100,115): self.assertIsNone(d.update(i/30, evidence('neutral')))
        events = [d.update(i/30, evidence('1')) for i in range(115,150)]
        self.assertEqual([e for e in events if e is not None], ['1'])

    def test_adaptive_mixture_weak_expert_and_veto(self):
        weak = np.ones(6)/6
        self.assertEqual(choose(adaptive_fuse([(evidence('0'), .8), (evidence('0'), .6), (weak, .9)])), '0')
        self.assertIsNone(adaptive_fuse([(evidence('0'), .8), (evidence('0'), .6), (evidence('1'), .1)]))
        self.assertIsNone(adaptive_fuse([(evidence('0'), .8), (weak, .9)]))
        self.assertIsNone(adaptive_fuse([(evidence('0'), .8), (evidence('0'), np.nan)]))

    def test_adaptive_unique(self):
        p = np.array([[.15+.7*c/6,.20+.64*r/6] for r in range(7) for c in range(7)]+[[.5,.18]])
        o = adaptive_order(p,p,False)
        self.assertEqual(sorted(o),list(range(50)))
        self.assertEqual(len(set(o[:9])),9)

    def test_full_replay_no_validation_leak(self):
        targets = [[.15+.7*c/6,.20+.64*r/6] for r in range(7) for c in range(7)]+[[.5,.18],[.175,.47],[.825,.47],[.175,.87],[.825,.87],[.5,.23]]
        rows = {}; i = 0
        for j,(x,y) in enumerate(targets):
            for k in range(25):
                rows[i] = dict(frame=i,time=i/30,fixation=j,phase='calibration' if j<50 else 'validation',x=x,y=y,processingMS=1.,features=[x,y],quality=1.)
                i += 1
        r = run({'a':rows,'b':rows})
        self.assertEqual(len(r['trackers']['a']),8)
        self.assertEqual(len(r['agreement_mixtures']),4)
        changed = {k:({**v,'features':[100,100]} if v['phase']=='validation' else v) for k,v in rows.items()}
        r2 = run({'a':changed})
        self.assertEqual([x['training_cv_accuracy'] for x in r['trackers']['a']], [x['training_cv_accuracy'] for x in r2['trackers']['a']])
        self.assertTrue(all(x['isolated_fixation_simulation']['wrong_key']==0 for x in r2['trackers']['a']))
        self.assertTrue(all(x['isolated_fixation_simulation']['no_activation']==5 for x in r2['trackers']['a']))


if __name__ == '__main__': unittest.main()
