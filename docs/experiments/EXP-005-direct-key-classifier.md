# EXP-005 — Direct key classification and temporal abstention

Baseline commit: 1772e76 (EXP-004 crash and motion candidate fixes). Experimental Python only. Swift app and production calibration/selection thresholds are unchanged.

Two class-balanced candidates use one feature centroid per calibration fixation, never individual held-out validation frames: linear ridge one-hot scores, and nonlinear RBF kernel ridge (median pairwise training distance; unsupported input abstains). Fixed score gate 0.65, margin 0.20; these are candidate-score gates, not changes to production verification. The scores are not calibrated posteriors. A causal temporal gate requires current and exponentially smoothed winners to agree, resets on missing observation or >150 ms gap, and does not consult the target label. It is not a Bayesian decoder or dwell simulator. Frame metrics are reported per key and neutral zone, including wrong decisions, abstentions, all-frame and common-frame support.

## Executed tests

Five unit tests passed on Linux with NumPy, using byte-identical copies of the repository files: direct_key_eval.py git blob 66c470cc570687c0b0ebd16fd4f93b234e552aa7; test_direct_key_eval.py 598b67d54d00f7d39a2474d27919bb9cc0ccf.

Tests: learn separable classes, missing class refusal, missing/ambiguous frame temporal reset, missing and wrong in denominator, RBF unsupported/degenerate data refusal. No Mac build or complete end-to-end video replay executed in this iteration.

## Synthetic development check (executed)

50 geometry points, nested 9/13/25/50 subsets, 5 held-out targets, 60 frames each, 300 total at 30 Hz; synthetic features are the true coordinates plus iid Gaussian noise SD 0.015, seed 42. A 300 ms gap separates fixation groups. This is intentionally optimistic and was consulted during candidate design; not an independent lockbox and not evidence of webcam accuracy. The linear baseline's low coverage prompted investigation of nonlinear RBF.

| calibration size | linear instant coverage | linear temporal coverage | linear worst hit | RBF instant coverage | RBF temporal coverage | RBF worst hit |
|---:|---:|---:|---:|---:|---:|---:|
| 9 | 0.0000 | 0.0000 | 0.0000 | 1.0000 | 1.0000 | 1.0000 |
| 13 | 0.3367 | 0.3200 | 0.0000 | 1.0000 | 1.0000 | 1.0000 |
| 25 | 0.4700 | 0.4600 | 0.0000 | 1.0000 | 1.0000 | 1.0000 |
| 50 | 0.5633 | 0.5633 | 0.0000 | 1.0000 | 1.0000 | 1.0000 |

Wrong-decision rate zero in this optimistic fixture for all variants; abstention, not correctness, explains poor linear results. Reproduce via scripts/research/bench_direct_synthetic.py (the fixture was run with the equivalent region and nested-order functions copied from paired_eval.py; the new wrapper itself has not yet been run against the full repository).

## Integration

scripts/research/run-session.sh now passes --direct to paired_eval.py. Existing ridge/MLP comparisons remain. Direct candidate results are nested under direct_classifier for each calibration size. Only the local summary is meant for sharing. No features, raw frames or text added to Git.

Next: validate the entire research pipeline on macOS and on paired recorded images; include shifted pose, correlated drift, and missing frames in stress simulations and test across separate recording sessions. Compare false activations, typing performance and latency, not merely frame accuracy. Do not promote either candidate yet. Full Bayesian decoder, adaptive live calibration, multi-tracker fusion and native Core ML integration remain open.
