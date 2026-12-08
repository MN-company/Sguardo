# Mathematical and implementation review II — 2026-12-08

Audited source: c5cd9e41b2548af9cbf17dba8b691b1ce5b5b313. This is a targeted research and mathematical audit, not a new validated candidate. Literature consulted via publisher pages, accessible abstracts and selected full-text HTML; not every full paper was accessible. Numerical examples below are deterministic calculations, not measurements on a human. No runtime source changes on this review branch.

## Findings and proposed acceptance tests

| ID | Priority | Source evidence and risk | Required remedy / test |
|---|---|---|---|
| M01 | P1 | StreamingKeyDecoder.swift:124-132: fixed likelihood exponent .75 per frame but time-scaled transition; confidence depends on sampling frequency. Scores are geometric masses, not measured intent likelihoods. | Compare time-weighted posterior accumulation (BayesGaze) and temporal likelihood with exponent scaled by effective observation time, not FPS. Identical irregularly sampled trajectories at 15/30/60 Hz and dropout; similar decision latency and calibrated risk. Do not equate accumulated score with intent probability. |
| M02 | P0 for neural promotion | CalibrationQuality.swift:75-85,138-151; StreamingKeyDecoder.swift:41-45. Centered Gaussian rectangle mass cannot reach .75 for compact sigma > .07314 or spacious > .11266. | Layout feasibility gate and calibrated intent model. Test exact center for a sigma grid and disabled keys; do not lower safety thresholds to force activations. |
| M03 | P1 | CalibrationQuality.swift:103-140 uses RMSE of fixation centroids and isotropic, capped heuristic sigma (max .14), not a predictive distribution. At .139 error and .03 jitter sigma ~.0939; compact maximum mass ~.589. Cannot infer 75% correctness from .75 score. | Fit per-axis residual bias and regularized 2x2 covariance, report residual ellipse empirical coverage on separate sessions; reliability diagrams/Brier score for actual key intent, risk-coverage. Keep coordinate units explicit. |
| M04 | P1 | CalibrationQuality.swift:55,73; CalibrationFlow.swift:397-415: 30 successive video frames are not 30 independent observations. Comments assume 1/sqrt(N) improvement. AR(1) rho=.8 gives N_eff=3.91 for N=30. | Estimate autocorrelation from stationary residuals, confidence on fixation centroids, bootstrap at fixation/session level. Allow more points when information gain warrants; cap time and preserve dropout counts. |
| M05 | P1 | StreamingKeyDecoder.swift:51-85 and Model.swift:1571-1600: two tracker families share RGB camera, ground-truth labels, pose and lighting disturbances. Both quality weights hard-coded 1; reliability is worst frame hit rate, not regional probability. | Measure paired signed residual cross-covariance and disagreement; compare conservative covariance intersection only with calibrated covariances. No precision gain from duplicated experts. Dynamic gating on independent quality features; shared-bias adversarial test with explicit anchors. |
| M06 | P0 for validation | GuidedFlow.swift:46-80,135-168; Model.swift:1192-1196 returns before dwell whenever guidedActive. Reading inspects dwell.lastActivated that is not updated by this path; writing sets page=root but does not advance phase, action counting is not wired. Report counts full preexisting text; reading duration extends through writing. | Isolated test board, no external insertion; run live or shadow decision engine during reading, writing with explicit phrase and timer, count every activation and actual character delta, use edit distance and corrected errors, reset state. Test no-frame timeout, repeated same key, preexisting composition and cancellation. |
| M07 | P1 | MotionCheck.swift:265-325 compresses dropped time intervals and correlates integer index shifts using median dt; usableFraction is still-speed share, not actual coverage. PursuitFlow.swift:67-86,106-119 uses ideal schedule rather than actual visual onset. | Log actual target update and capture timestamps, align by time, reject broad/boundary peaks, report coverage separately; observed stimulus-response lag includes eye physiology and display. 30 Hz is not adequate for precise physiological saccade measurement. |
| M08 | P1 | PairedTrackerCalibration.swift:14-29,75-89: records only valid alternate observations, requires 12 but not a denominator. Secondary is validated using raw coordinates while runtime uses filtered predictions and same sigma heuristic; training uses medians with no within-fixation weight. | Count expected/valid paired observations and report coverage; align filtering policy, validate independent session and regional residuals; simulate 12 good of 100 frames. Compare both trackers with same denominator. |
| M09 | P1 | Model.swift:1511-1528,1532 and StreamingKeyDecoder.swift:120-140: layout transition anchors prior observed point, but first frame after long gap can relatch and immediately accept stale released witness. Geometric release must be fresh. Shadow operates on baseline-driven pages, not counterfactual pages. | Treat gaps and layout epochs as explicit invalidation; rearm via neutral or verified fresh displacement. Evaluate event matching only within same page and label interval; do not infer alternate typing speed from aggregate counts. |
| M10 | P1 | CalibrationFlow.swift:540-575, experimental solver still separate. QR standardized ridge solves a different objective than production absolute penalties. Geometry-only maximin ordering cannot identify pose vs gaze when calibration posture is fixed. | Weighted QR with original penalty matrix, compare predictions and singular values under identical objective, then staged 9/13/25/50 with independent model-selection and final targets. Add separate head-pose perturbation blocks if tolerated. |
| M11 | P2 | Filter.swift:85-130 uses 5-frame median, 15/30-frame residual windows, .2 per-frame residual smoother and derivative relative to previous output, not previous raw/median input. | Time-window robust median, time-constant residual smoothing and compare conventional One Euro derivative on timestamped replay. Measure jitter and step response at varying FPS. |
| M12 | P1 | GuidedTest.swift:213-224 validFractions is per nonempty fixation rather than sample coverage. Normalized x/y are not physical angles; same 0.1 error horizontally and vertically is not same physical error on non-square display. | Report per-axis normalized/pixel errors; physical angular error only if monitor dimensions/distance known. Follow reporting guideline 2023 and report capture FPS, valid rate, latency components, lighting and software version. |

## Reproduce the arithmetic (Python 3, no dependencies)

```python
import math
for sigma in (.025,.05,.07,.08,.094,.1,.14):
    def mass(w,h): return math.erf(w/(2*math.sqrt(2)*sigma))*math.erf(h/(2*math.sqrt(2)*sigma))
    print(sigma, mass(.30,.18), mass(.45,.28))
for fps in (15,30,60):
    p=1/11
    for i in range(fps):
        a=.7 if i==0 else math.exp(-1/fps/.12)
        u=(a*p+(1-a)/11)*.62**.75
        v=10*(a*(1-p)/10+(1-a)/11)*(.38/10)**.75
        p=u/(u+v)
    print(fps,p)
for rho in (.5,.8,.9):
    n=30
    print(rho,n*n/(n+2*sum((n-k)*rho**k for k in range(1,n))))
```

Expected posterior after one second: .912505, .960473, .981266. Instantaneous .62 never satisfies .75 gate. Effective sample sizes 10.465, 3.912, 2.263 (illustrative AR(1), not measured user values).

## Reading list and design implications

- Krafka et al., CVPR 2016, Eye Tracking for Everyone: https://gazecapture.csail.mit.edu/ — large-scale learned RGB representation; do not extrapolate phone error to Mac webcam.
- Feit et al., CHI 2017: https://doi.org/10.1145/3025453.3025599 — adapt target geometry to measured accuracy and precision.
- Park et al., ICCV 2019, FAZE: https://doi.org/10.1109/ICCV.2019.00946 — pretrained transferable representation is needed for few-shot adaptation; 9 points alone are not a guarantee.
- Kellnhofer et al., ICCV 2019, Gaze360: https://doi.org/10.1109/ICCV.2019.00701 — temporal modeling and uncertainty estimates.
- Dynamic Bayesian Adjustment of Dwell Time, 2020: https://pubmed.ncbi.nlm.nih.gov/32795970/ — adaptive dwell experiment, not evidence for Sguardo's speed.
- Li et al., GI 2021, BayesGaze: https://doi.org/10.20380/GI2021.35 — accumulates posterior weighted by sampling interval; distinct from current Markov product rule.
- Minimal reporting guideline (2023): https://doi.org/10.3758/s13428-023-02187-1 — accuracy, uncertainty, data loss, sampling, display geometry, synchronization.
- Personal calibration review (2024): https://doi.org/10.3389/fpsyg.2024.1309047 — posture, geometry and calibration burden.
- Zhu et al., GazeFollower (2025): https://doi.org/10.1145/3729410 — additional offline comparison candidate; model rights and access still to check.
- Davalos et al., WebEyeTrack (2025 preprint): https://arxiv.org/abs/2508.19544 — head pose and on-device personalization; exact native preprocessing parity still needed.
- Zheng et al., probability calibration (2025 preprint): https://arxiv.org/abs/2501.14894 — calibrate uncertainty against held-out data.
- WebGazer evaluation (2026): https://doi.org/10.3390/jemr19050099 — spatial and angular performance measures.
- Casiez, Roussel, Vogel, CHI 2012, One Euro: https://gery.casiez.net/1euro/ — jitter versus latency.
- Julier & Uhlmann, covariance intersection: https://www.sciencedirect.com/science/article/pii/S0921889006001436 — fusion with unknown correlation.
- Saunders & Woods, system latency: https://pmc.ncbi.nlm.nih.gov/articles/PMC4077667/ — physical end-to-end timing is different from visual response lag.
- Soukoreff & MacKenzie, text entry errors: https://www.yorku.ca/mack/chi2004.html — corrected versus uncorrected errors.

## Implementation order

1. Repair the continuous guided evaluation (M06) and benchmark contract before interpreting shadow results.
2. Layout feasibility, actual intent evidence, time-invariance, fresh release (M01/M02/M03/M09); keep all candidates shadow-only.
3. Independent calibration and coverage with real paired residuals, drift validation (M04/M05/M08).
4. Time-based motion and filtering (M07/M11), QR same-objective parity and adaptive calibration (M10).
5. Only then native BlazeGaze preprocessing, real tensor parity, runtime latency and comparison on unseen sessions.
6. Promote only with explicit release and external insertion confirmations unchanged; compare wrong-key/minute, no activation, character error rate and speed with confidence intervals.

CI #17 at time of review: Python, Swift build, core/activity, composition, neural checks and XCTest completed successfully; native benchmarks/package were not yet complete. Source changes are deliberately deferred to keep that candidate build uninterrupted. No claims of human accuracy, throughput, or calibrated probabilities.
