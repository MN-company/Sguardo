# EXP-008 | Non-writing pursuit lab

Base e53beaa. CI 48144293116 failure reproduced on arm64. Ideal ScienceTrial at
30 Hz, fixed 850 ms dwell, 8 targets: baseline/previous/science 8/0/0.
Unstable observed motion was passed as missing, rearming the neutral lock
after 150 ms. In ScienceTrial only, observed in-bounds motion now supplies
outside mass and no neutral credit. Missing and out-of-bounds remain missing.
After: 8/8/8, median ms 1450/1450/1583. No production policy change.

Run Sguardo with --pursuit-lab. Separate window path, explicit webcam consent,
no typing. Follow one numbered row, or fixate + as negative control.
Horizontal mean pupil offsets, no fitted screen coordinates. For each
2.5 s window after 450 ms settling, remove constant and linear trends from
eye and sine/cosine bases. Explained residual energy is invariant to affine
offset/drift and nonzero gain above numerical floor. Reverse 1..4 cycles per
window on second pass. Reject disagreement and matching face-X code.
5.9 s per proposal excluding UI and confirmation, at most 2 bits per proposal.
Motivation: micro-pursuit https://pubmed.ncbi.nlm.nih.gov/33444434/
No evidence of integrated-webcam sensitivity from that citation.

    swiftc -O Sources/GazeCore/PursuitCode.swift Checks/pursuit/main.swift -o /tmp/probe && /tmp/probe

200 deterministic synthetic windows per condition, 30 Hz, lag 90–330 ms,
AR(1) noise. Single vs paired+face accepted: clean 200/200, linear drift
200/200, strong noise 39/7, fixed tone 200/0, idle 1/0, gap 0/0, exact
face copy 200/0 (paired without veto 200). No paired off-row outputs.
Exact face copy is a plumbing control. Rotations, correlated tracking errors,
user fatigue, and incidental following remain unresolved. No human accuracy
or throughput inference. Different stimuli from ScienceTrial, no paired
superiority claim. Keep disabled. No consented video used.

Next: randomized instructed rows plus idle controls, record counts only,
compare against same-user ScienceTrial. Stop on discomfort. No promotion.
