# Sguardo | agent context (compressed)

## Goal
macOS 14+ arm64, Swift/SwiftUI eye-only typing, integrated RGB webcam. Local/offline; no paid API. User runs physical Mac tests; agent owns research/code/Git/CI/build. Not clinically validated. Prioritize accuracy, safe abstention, stability, typing throughput.

## Start here
Baseline development `f47f6e8a85358868f427d3dd17912123f0a20c22` (Science 1.1.0, 2026-12-08). main `6a12f0b` older; docs branch `23e645a`; math review `d373e1a`. Verify refs/ancestry; preserve valid changes. CI same HEAD: #19 failure https://github.com/MN-company/Sguardo/actions/runs/48144293116 ; #11 success https://github.com/MN-company/Sguardo/actions/runs/48144293139 . Inspect failed jobs; don't infer all green.
Read THIS file first. Do not bulk-read repo/docs/logs. Use `git diff --stat`, `git ls-files`, `git grep -n`, `rg -n`, `sed -n 'START,ENDp' file`. Optional `python3 scripts/context-slice.py QUERY` (bounded source snippets). Read relevant complete function/context before edits. Treat summaries as pointers, not code authority. Keep outputs terse; persist compact experiment/decision notes. Never publish personal logs/images/secrets.

## Evidence / unresolved
Real user calibration ~12m36s; worst_hit_rate .37 vs .60; RMSE ~.139; crash ~5min; unexpected recalibration; preferences lost. EXP-004: SIGABRT DiagnosticLog.write/JSONSerialization; original bad value unknown. Nonfinite normalization, clock/fence and persistence fixes candidate; live confirmation pending. No automatic full-calibration on health alarm.
EOTT P01 native MediaPipe RMSE .2326; two-subject tracker results mixed; not usable accuracy proof. Synthetic 13 points 2.42% vs 25 1.63%; RBF no gain at 13; 21x12 candidate, not real validation. Binocular X correlation .99; simple averaging little gain. Kalman/OpenCV alternatives failed to justify replacing current filter under tested real noise.
EXP-007: same-frame controlled three-decoder A/B, fixed .85s dwell; exponential score integration tau .12s, .75/.25 gates; NOT calibrated posterior. Shadow variants cannot select. Eligibility >=80% total valid time, >=75% per stage, >=12 settled observations/target. Paired tracker >=75% unique usable frames relative to accepted primary per fixation. Core ML real-tensor parity only, not complete live pipeline. Adaptive calibration, covariance predictive uncertainty, full actor separation remain gates. Real typing speed/stability unverified.
Do not lower gates, leak validation data, infer intent from successful selections, or equate synthetic/replay/CI with human performance.

## Code map (names at baseline; inspect only relevant)
- Sources/Sguardo/Camera.swift: live capture/tracker; GazeVision/{VisionLandmarks,RefinedLandmarks,IrisLandmarks,BlazeGazeCoreML}.swift: extraction/inference; CMediaPipe: native bridge.
- Sources/Sguardo/Model.swift: app orchestration; split carefully. CalibrationFlow/CalibrationOverlay/CalibrationStore: calibration UI + storage. MotionFlow/PursuitFlow/HealthFlow/GuidedFlow: session phases; Settings: preferences; DiagnosticLog/DiagnosticExport/StatsLogger: logs. ScreenContext: context gate; TextInsertion: explicit AX output.
- Sources/GazeCore/Core.swift, Mapping.swift, CalibrationQuality.swift, CalibrationStability.swift, ExperimentalCalibration.swift, CalibrationComparison.swift, OnlineCalibration.swift: mathematical calibration/map. FrameFence, LatestValueMailbox, Activity: lifecycle/ordering. Filter, Snap, SystemOne, InteractionPreferences: temporal selection. ExperimentalKeyDecoder, StreamingKeyDecoder, ScienceTrial: alternative decoders/A-B. PairedTrackerCalibration: pairing. Drift/DriftTransform/DriftSchedule, HealthMonitor, PersonalModel, SessionQuality: adaptation/recovery. SafeDiagnosticJSON/DiagnosticSummary/TrackingDiagnostics: diagnostics.
- Sources/Sguardo/KeyboardFlow.swift, GazeTile.swift, App.swift, SelectionEcho.swift, ReplyFlow.swift, ContextCompletion.swift; GazeCore/SentenceAssist.swift, RecoveryStack.swift: UI/typing/recovery. Keep explicit confirmation, neutral/abstention, no secure-field insertion, stable geometry.
- Sources/GazeBench/main.swift: synthetic benchmark; GazeReplay/Replay.swift: offline replay; GazeRecord/GazeRecordApp.swift: local capture; GazeCoreMLCheck/main.swift: parity.
- Checks/main.swift (large), Checks/{Composition,Neural,activity}/main.swift, Tests/GazeCoreTests/CoreTests.swift: tests; search symbol before reading.
- scripts/research/{direct_key_eval,paired_eval,neural_decisions,blazegaze_replay,saccade_replay}.py: experiment harnesses; scripts/bench/: older replay; .github/workflows/ci-cd.yml: build/test.

## Work order
P0 audit CI, state/concurrency/memory/clock/diagnostics/settings; regression + stress. P0 paired tracker + neural preprocessing parity, native inference; compare Vision/MediaPipe/BlazeGaze/Saccade.js/other licensed candidates; verify code AND weights. P0 progressive 9/13/21/25/50 calibration; held-out fixations, active learning, pose/drift, robust regression. P1 direct keys vs coordinates, temporal decoder, correlated-error MoE, anisotropic covariance + calibrated confidence, abstention. P1 replay harness/fault injection, one guided consented test; P2 local personalization, typing prediction, UI/comfort. Keep Swift app; Python research; Rust core only after measured net benefit. Feature flags, rollback, no irreversible model promotion without independent data.
Metrics: RMSE/worst hit/p95/bias, risk/coverage, false activations, CER/WER/WPM, latency/FPS/dropout/CPU/RAM, drift/comfort. Initial targets (not achieved): >=30% lower comparable RMSE, worst hit >.80, valid time >=90%, 30 FPS if sustainable, processing p95 <50ms, calibration 60–90s, 2h stress no crash, <1 false activation/10min, compact <9s/word. Report uncertainty/sample size.

## Commands
`swift build`
`./scripts/check.sh`
`./scripts/check-composition.sh`
`./scripts/check-neural.sh`
`swift run -c release gaze-bench --all`
`swift test` (requires compatible toolchain; report blocked)
`./scripts/build-app.sh` (install ~/Applications/Sguardo.app; stable identity/path; macOS only)
Use macOS CI for Apple frameworks. Check actual run/artifact/signature; no fake execution.

## Read on demand only
Current experiment: docs/experiments/EXP-007-science-candidate.md; EXP-004-crash-and-motion.md for crash; EXP-005* direct keys/neural; EXP-006* MoE/CoreML; IMPLEMENTATION-STATUS.md historical (049fd05, not HEAD).
Math: docs/MATH-REVIEW-II-2026-12-08.md on chatgpt/math-review-2026-12-08.
Architecture: Package.swift; docs/DEEP-CODE-REVIEW-2026-12-08.md; docs/AUDIT-PIPELINE-2026-12-07.md; docs/ROADMAP.md; docs/ESPLORAZIONE-2026-12-07.md. Evidence: reports/BLAZEGAZE.md, CONFRONTO-TRACKER.md, COMPARATIVA-REPOSITORY-GAZE-2026-12-08.md, FOCUS-FOVEA-vs-SGUARDO-2026-12-08.md. Older docs may conflict; code/latest commits authoritative.

## Done
Working code + tests + CI evidence + measured comparison + concise decisions + safe rollback + Git commit. Distinguish offline, CI, hardware pending, validated, rejected, blocked. Work autonomously; continue independent tasks if blocked. Final: changed files, commits, results, blockers, one Mac test protocol when ready.
