"""Research-only direct gaze-to-key classifier and causal temporal gate.

Fixed hyperparameters; no validation-target fitting. Scores are not calibrated
posterior probabilities. Missing/invalid observations abstain immediately.
No dwell activation, typing, production profile or camera changes.
"""
from collections import defaultdict
import math
import numpy as np

CLASSES = ("neutral", "0", "1", "2", "3")
RIDGE = 1.0
TEMPERATURE = .25
MIN_SCORE = .65
MIN_MARGIN = .20
TIME_CONSTANT = .08
MAX_GAP = .15


def fit_direct(x, y, geometric, basis, region):
    """Fit on one row per training fixation, class-balanced, never on frames."""
    labels = [region(p) for p in y]
    keep = [i for i, label in enumerate(labels) if label in CLASSES]
    counts = {c: labels.count(c) for c in CLASSES}
    if any(n == 0 for n in counts.values()):
        return None, counts
    z = np.asarray(basis(np.asarray(x)[keep], geometric), dtype=float)
    if z.ndim != 2 or not np.isfinite(z).all():
        return None, counts
    target = np.eye(len(CLASSES))[[CLASSES.index(labels[i]) for i in keep]]
    weights = np.array([1.0 / counts[labels[i]] for i in keep])
    weights *= len(keep) / weights.sum()
    mean = np.average(z, axis=0, weights=weights)
    scale = np.sqrt(np.average((z - mean) ** 2, axis=0, weights=weights))
    scale = np.where(scale > 1e-6, scale, 1.0)
    prior = np.average(target, axis=0, weights=weights)
    root = np.sqrt(weights)[:, None]
    a = (z - mean) / scale * root
    b = (target - prior) * root
    u, s, vt = np.linalg.svd(a, full_matrices=False)
    coef = vt.T @ ((s / (s*s + RIDGE))[:, None] * (u.T @ b))

    def scores(features):
        q = np.asarray(basis(np.asarray(features, dtype=float), geometric))
        if q.shape != mean.shape or not np.isfinite(q).all():
            return None
        logits = (((q - mean) / scale) @ coef + prior) / TEMPERATURE
        if not np.isfinite(logits).all():
            return None
        e = np.exp(logits - logits.max())
        return e / e.sum()

    return scores, counts


def select(scores):
    if scores is None:
        return None
    order = np.argsort(scores)
    first, second = int(order[-1]), int(order[-2])
    if scores[first] >= MIN_SCORE and scores[first] - scores[second] >= MIN_MARGIN:
        return CLASSES[first]
    return None


class TemporalGate:
    """Causal exponential smoothing; cannot revive missing or ambiguous frames.

    No reset using true target labels. The current frame and smoothed winner
    must independently pass the fixed gate and agree. This conservative
    baseline is not a Bayesian decoder or a simulated dwell activation.
    """
    def __init__(self):
        self.previous = None
        self.last_time = None

    def step(self, scores, now):
        if scores is None or not math.isfinite(now):
            self.previous = None
            self.last_time = None
            return None
        dt = now - self.last_time if self.last_time is not None else None
        if self.previous is None or dt is None or dt <= 0 or dt > MAX_GAP:
            self.previous = scores.copy()
        else:
            alpha = -math.expm1(-dt / TIME_CONSTANT)
            self.previous = (1-alpha) * self.previous + alpha * scores
        self.last_time = now
        current = select(scores)
        return current if current is not None and current == select(self.previous) else None


def direct_metrics(model, validation, dim, region, common=None):
    rows = sorted((r for g in validation for r in g), key=lambda r: r["frame"])
    modes = {name: defaultdict(lambda: [0, 0, 0]) for name in ("instant", "temporal")}
    gate = TemporalGate()
    total = available = 0
    for r in rows:
        if common is not None and r["frame"] not in common:
            gate.step(None, float(r["time"]))
            continue
        total += 1
        features = r.get("features")
        score = model(features) if features is not None and len(features) == dim else None
        available += int(score is not None)
        outputs = (select(score), gate.step(score, float(r["time"])))
        label = region((r["x"], r["y"]))
        if label not in CLASSES:
            continue
        for name, predicted in zip(modes, outputs):
            row = modes[name][label]
            row[0] += 1
            if predicted == label:
                row[1] += 1
            elif predicted is not None:
                row[2] += 1
    result = {"total_frames": total, "valid_frames": available,
              "feature_coverage": available / total if total else None}
    for name, entries in modes.items():
        by_region = {k: {"total": t, "correct": c, "wrong": w,
                         "abstain": t-c-w, "hit_rate": c/t}
                     for k, (t,c,w) in sorted(entries.items())}
        n = sum(v[0] for v in entries.values())
        correct = sum(v[1] for v in entries.values())
        wrong = sum(v[2] for v in entries.values())
        result[name] = {"regions": by_region,
                        "worst_region_hit_rate": min((v["hit_rate"] for v in by_region.values()), default=None),
                        "decision_coverage": (correct+wrong)/n if n else None,
                        "wrong_rate": wrong/n if n else None,
                        "accuracy_when_decided": correct/(correct+wrong) if correct+wrong else None,
                        "labelled_frames": n}
    return result


def compare_direct(x, y, geometric, basis, region, validation, dim, common):
    model, counts = fit_direct(x, y, geometric, basis, region)
    if model is None:
        return {"error": "Missing training region or invalid design", "training_fixations_by_region": counts}
    result = {"training_fixations_by_region": counts, "ridge": RIDGE,
              "temperature": TEMPERATURE, "min_score": MIN_SCORE, "min_margin": MIN_MARGIN,
              "time_constant_seconds": TIME_CONSTANT, "max_gap_seconds": MAX_GAP,
              "all_frames": direct_metrics(model, validation, dim, region),
              "paired_valid_frames": direct_metrics(model, validation, dim, region, common)}
    nonlinear, _, width2 = fit_kernel(x, y, geometric, basis, region)
    if nonlinear is None:
        result["kernel_rbf"] = {"error": "Insufficient or degenerate training support"}
    else:
        result["kernel_rbf"] = {"ridge": KERNEL_RIDGE, "width_squared": width2,
                                "support_radius_squared_multiplier": KERNEL_SUPPORT,
                                "all_frames": direct_metrics(nonlinear, validation, dim, region),
                                "paired_valid_frames": direct_metrics(nonlinear, validation, dim, region, common)}
    return result

# The nonlinear alternative uses a training-only distance scale and the same
# score and margin gate as the linear baseline. No held-out tuning.
KERNEL_RIDGE = .05
KERNEL_SUPPORT = 9.0


def fit_kernel(x, y, geometric, basis, region):
    labels = [region(p) for p in y]
    keep = [i for i, label in enumerate(labels) if label in CLASSES]
    counts = {c: labels.count(c) for c in CLASSES}
    if any(n == 0 for n in counts.values()):
        return None, counts, None
    a = np.asarray(basis(np.asarray(x)[keep], geometric), dtype=float)
    if a.ndim != 2 or not np.isfinite(a).all():
        return None, counts, None
    mean, scale = a.mean(axis=0), a.std(axis=0)
    scale = np.where(scale > 1e-6, scale, 1.0)
    z = (a - mean) / scale
    with np.errstate(over="ignore", invalid="ignore"):
        distance = np.sum((z[:, None, :] - z[None, :, :]) ** 2, axis=-1)
    nonzero = distance[np.isfinite(distance) & (distance > 1e-12)]
    if not nonzero.size or not np.isfinite(distance).all():
        return None, counts, None
    width2 = float(np.median(nonzero))
    kernel = np.exp(-distance / (2 * width2))
    target = np.eye(len(CLASSES))[[CLASSES.index(labels[i]) for i in keep]]
    weights = np.array([1.0 / counts[labels[i]] for i in keep])
    weights *= len(keep) / weights.sum()
    try:
        coef = np.linalg.solve(kernel + np.diag(KERNEL_RIDGE / weights), target)
    except np.linalg.LinAlgError:
        return None, counts, None
    if not np.isfinite(coef).all():
        return None, counts, None

    def scores(features):
        q = np.asarray(basis(np.asarray(features, dtype=float), geometric))
        if q.shape != mean.shape or not np.isfinite(q).all():
            return None
        with np.errstate(over="ignore", invalid="ignore"):
            d = np.sum(((q - mean) / scale - z) ** 2, axis=-1)
        if not np.isfinite(d).all() or d.min() > KERNEL_SUPPORT * width2:
            return None
        logits = np.exp(-d / (2 * width2)) @ coef / TEMPERATURE
        if not np.isfinite(logits).all():
            return None
        e = np.exp(logits - logits.max())
        return e / e.sum()

    return scores, counts, width2
