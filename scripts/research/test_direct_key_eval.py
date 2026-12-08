"""Synthetic unit tests for research-only direct classifier."""
import unittest
import numpy as np
from direct_key_eval import CLASSES, fit_direct, fit_kernel, select, TemporalGate, direct_metrics

def identity(x, geometric):
    return np.asarray(x)

def label(p):
    return CLASSES[int(p[0])]

class DirectTests(unittest.TestCase):
    def test_learn_separable_classes(self):
        x = np.repeat(np.eye(5), 3, axis=0)
        y = [[i, 0] for i in range(5) for _ in range(3)]
        model, counts = fit_direct(x, y, False, identity, label)
        self.assertEqual(list(counts.values()), [3]*5)
        for i, c in enumerate(CLASSES):
            self.assertEqual(select(model(np.eye(5)[i])), c)
        self.assertIsNone(model([float("nan")]*5))

    def test_missing_region(self):
        model, counts = fit_direct(np.eye(4), [[i,0] for i in range(4)], False, identity, label)
        self.assertIsNone(model)
        self.assertEqual(counts["3"], 0)

    def test_ambiguity_and_missing_reset(self):
        a, b = np.eye(5)[:2]
        gate = TemporalGate()
        self.assertEqual(gate.step(a, 0), "neutral")
        self.assertIsNone(gate.step(b, .033))
        self.assertIsNone(gate.step(None, .066))
        self.assertEqual(gate.step(b, .099), "0")
        self.assertIsNone(gate.step(np.ones(5)/5, .132))
        self.assertEqual(gate.step(a, .5), "neutral")

    def test_missing_and_wrong_in_denominator(self):
        frames = [{"frame": i, "time": i/30, "x": 1, "y": 0,
                   "features": f} for i,f in enumerate([np.eye(5)[1], None, np.eye(5)[2]])]
        m = direct_metrics(lambda x: x, [frames], 5, label)
        self.assertEqual(m["instant"]["regions"]["0"],
                         {"total":3,"correct":1,"wrong":1,"abstain":1,"hit_rate":1/3})
        self.assertAlmostEqual(m["feature_coverage"], 2/3)
        self.assertAlmostEqual(m["instant"]["wrong_rate"], 1/3)

    def test_kernel_support_and_degenerate_fit(self):
        x = np.repeat(np.eye(5), 3, axis=0)
        y = [[i, 0] for i in range(5) for _ in range(3)]
        model, counts, width = fit_kernel(x, y, False, identity, label)
        self.assertGreater(width, 0)
        self.assertEqual(list(counts.values()), [3]*5)
        for i, c in enumerate(CLASSES):
            self.assertEqual(select(model(np.eye(5)[i])), c)
        self.assertIsNone(model(np.ones(5)*1e6))
        self.assertIsNone(model(np.ones(5)*np.nan))
        self.assertIsNone(fit_kernel(np.ones((15,5)), y, False, identity, label)[0])

if __name__ == "__main__":
    unittest.main()
