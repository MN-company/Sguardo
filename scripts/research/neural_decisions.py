"""EXP-005: fixation-held-out decision research. Never drives the keyboard.
All training choices use calibration fixations only. Outputs contain aggregates.
"""
import argparse
import json
import math
import os
from collections import Counter
from pathlib import Path
import numpy as np
from paired_eval import (load, verify_pairing, groups, basis, region, nested_order,
                         valid_matrix, ridge_fit, choose_ridge, GRID_SIZES, REGIONS, normal_cdf)

LABELS = ('0', '1', '2', '3', 'neutral', 'outside')
KEYS = set(LABELS[:4])


def label(point):
    return region(point) or 'outside'


def softmax(x):
    v = np.exp(x - np.max(x))
    return v / v.sum()


class Prototypes:
    """Class-balanced nearest-fixation distances, trained on fixation means."""
    def __init__(self, x, y, geometric):
        x = basis(x, geometric)
        self.geometric = geometric
        self.center = x.mean(axis=0)
        # Shared scale for embeddings; per-feature scale for physical features.
        s = x.std(axis=0) if geometric else np.full(x.shape[1], np.sqrt(np.mean(x.var(axis=0))))
        self.scale = np.where(s > 1e-6, s, 1.)
        self.z = (x - self.center) / self.scale
        self.labels = np.array([label(p) for p in y])
        dist = np.mean((self.z[:, None] - self.z[None, :]) ** 2, axis=2)
        np.fill_diagonal(dist, np.inf)
        near = np.min(dist, axis=1)
        self.temperature = max(.01, float(np.median(near)))
        self.support = max(.03, 3 * float(np.quantile(near, .9)))

    def predict(self, x):
        z = (basis(x, self.geometric) - self.center) / self.scale
        if not np.isfinite(z).all():
            return None
        d = np.mean((self.z - z) ** 2, axis=1)
        if d.min() > self.support:
            return None
        scores = np.array([-np.min(d[self.labels == k]) / self.temperature
                           if k in self.labels else -1e9 for k in LABELS])
        return softmax(scores)


def direct_cv(x, y, geometric):
    """Leave entire fixation out, not individual autocorrelated frames."""
    probabilities, truth = [], []
    for i in range(len(x)):
        keep = np.arange(len(x)) != i
        p = Prototypes(x[keep], y[keep], geometric).predict(x[i])
        probabilities.append(p)
        truth.append(LABELS.index(label(y[i])))
    correct = sum(choose(p) == LABELS[t] for p, t in zip(probabilities, truth))
    return correct / len(truth)


def spatial_evidence(point, sigma):
    """Probability mass in actual key rectangles, with outside as an explicit class."""
    if np.shape(point) != (2,) or not np.isfinite(point).all() or sigma <= 0:
        return None
    def mass(x,y,w,h):
        return (normal_cdf((x+w-point[0])/sigma)-normal_cdf((x-point[0])/sigma)) * (normal_cdf((y+h-point[1])/sigma)-normal_cdf((y-point[1])/sigma))
    values = [mass(*r) for r in REGIONS] + [mass(0,0,1,.36)]
    return np.array(values+[max(0.,1-sum(values))])


def kernel_fit(x, y, geometric, length, penalty):
    """Gaussian kernel ridge on fixation means, not highly correlated frames."""
    z = basis(x, geometric)
    center = z.mean(axis=0)
    s = z.std(axis=0) if geometric else np.full(z.shape[1], np.sqrt(np.mean(z.var(axis=0))))
    scale = np.where(s > 1e-6,s,1.)
    z = (z-center)/scale
    target = y.mean(axis=0)
    k = np.exp(-np.mean((z[:,None]-z[None,:])**2,axis=2)/(2*length**2))
    w = np.linalg.solve(k+penalty*np.eye(len(z)), y-target)
    def predict(v):
        q = (basis(v, geometric)-center)/scale
        d = np.mean((q-z)**2,axis=1)
        return target+np.exp(-d/(2*length**2))@w if d.min() <= 4*length**2 else None
    return predict


def choose_kernel(x,y,geometric):
    candidates = []
    for length in (.3,.7,1.5):
        for penalty in (.01,.1):
            errors = []
            for i in range(len(x)):
                keep = np.arange(len(x)) != i
                p = kernel_fit(x[keep],y[keep],geometric,length,penalty)(x[i])
                errors.append(1.0 if p is None else float(np.linalg.norm(p-y[i])))
            candidates.append((float(np.sqrt(np.mean(np.square(errors)))),length,penalty))
    error,length,penalty = min(candidates)
    return kernel_fit(x,y,geometric,length,penalty),error,length,penalty


def choose(p):
    if p is None:
        return None
    a, b = np.argsort(p)[-2:][::-1]
    return LABELS[a] if p[a] >= .75 and p[a] - p[b] >= .25 else None


class TemporalDecoder:
    """Conservative evidence accumulator; no clock credit during missing evidence."""
    def __init__(self, dwell=.58, max_gap=.15):
        self.dwell, self.max_gap = dwell, max_gap
        self.last = None
        self.evidence = np.full(len(LABELS), 1 / len(LABELS))
        self.candidate, self.elapsed, self.latched = None, 0., False
        self.neutral_elapsed = 0.
        self.was_neutral = False

    def update(self, time, p):
        if not math.isfinite(time) or (self.last is not None and time <= self.last):
            return None
        dt = 0. if self.last is None else time - self.last
        self.last = time
        if dt > self.max_gap or p is None or np.shape(p) != (len(LABELS),) or not np.isfinite(p).all() or np.min(p) < 0 or np.sum(p) <= 0:
            self.evidence[:] = 1 / len(LABELS)
            self.candidate, self.elapsed, self.neutral_elapsed = None, 0., 0.
            self.was_neutral = False
            return None
        p = np.asarray(p) / np.sum(p)
        # Power-prior update: tempered likelihood reduces overcounting of correlated frames.
        prior = .7 * self.evidence + .3 / len(LABELS)
        self.evidence = softmax(np.log(prior) + np.log(np.maximum(p, 1e-8)))
        current = choose(p)
        if current == 'neutral' and choose(self.evidence) == 'neutral':
            self.neutral_elapsed += dt if self.was_neutral else 0.
            self.was_neutral = True
            if self.neutral_elapsed >= .14:
                self.latched = False
        else:
            self.neutral_elapsed = 0.
            self.was_neutral = False
        key = current if current in KEYS and choose(self.evidence) == current else None
        self.elapsed = self.elapsed + dt if key is not None and key == self.candidate else 0.
        self.candidate = key
        if key is not None and not self.latched and self.elapsed >= self.dwell:
            self.latched = True
            return key
        return None


class BoundedBayesianDecoder:
    """Experimental time-aware Markov filter with bounded missing-frame pause.
    No clock credit on either side of a missing frame; ambiguity resets the
    candidate. Outside/neutral never activate a key. Drift invalidation locks
    the decoder until a new explicit neutral release.
    """
    def __init__(self, dwell=.58, max_gap=.15, require_release=False):
        self.dwell = dwell
        self.max_gap = max_gap
        self.reset(require_release)

    def reset(self, require_release=True):
        self.posterior = np.full(len(LABELS), 1 / len(LABELS))
        self.last = self.last_valid = None
        self.candidate, self.elapsed = None, 0.
        self.neutral_elapsed = 0.
        self.was_neutral = False
        self.latched = require_release
        self.previous_valid = False

    def update(self, time, p, anchor_valid=True):
        if not anchor_valid:
            self.reset(True)
            return None
        if not math.isfinite(time) or (self.last is not None and time <= self.last):
            return None
        dt = 0. if self.last is None else time - self.last
        self.last = time
        if dt > self.max_gap:
            self.reset(self.latched)
            self.last = time
            dt = 0.
        p = normalized_evidence(p)
        if p is None:
            self.previous_valid = False
            self.neutral_elapsed = 0.
            self.was_neutral = False
            if self.last_valid is None or time - self.last_valid > self.max_gap:
                self.candidate, self.elapsed = None, 0.
                self.posterior[:] = 1 / len(LABELS)
            return None
        if self.last_valid is not None and time - self.last_valid > self.max_gap:
            self.candidate, self.elapsed = None, 0.
            self.posterior[:] = 1 / len(LABELS)
        # Uniform-transition Markov model, with tempered likelihood for
        # correlated frame scores. Scores are not calibrated emissions.
        persistence = math.exp(-dt / .12) if dt > 0 else .7
        prior = persistence * self.posterior + (1-persistence) / len(LABELS)
        self.posterior = softmax(np.log(prior) + .75 * np.log(np.maximum(p, 1e-8)))
        current, posterior = choose(p), choose(self.posterior)
        credit = dt if self.previous_valid else 0.
        self.previous_valid = True
        self.last_valid = time
        if current == posterior == 'neutral':
            self.neutral_elapsed += credit if self.was_neutral else 0.
            self.was_neutral = True
            if self.neutral_elapsed >= .14:
                self.latched = False
        else:
            self.neutral_elapsed, self.was_neutral = 0., False
        key = current if current in KEYS and current == posterior else None
        self.elapsed = self.elapsed + credit if key is not None and key == self.candidate else 0.
        self.candidate = key
        if key is not None and not self.latched and self.elapsed >= self.dwell:
            self.latched = True
            return key
        return None


def normalized_evidence(p):
    if p is None:
        return None
    p = np.asarray(p, dtype=float)
    if p.shape != (len(LABELS),) or not np.isfinite(p).all() or np.min(p) < 0 or np.max(p) <= 0:
        return None
    p = p / np.max(p)
    return p / p.sum()


def adaptive_fuse(items):
    """Reliability-gated MoE: training-only CV weights times current margin.
    Two confident agreeing experts minimum; confident dissent vetoes. Weak
    experts abstain rather than dilute strong evidence. No claimed independence.
    """
    votes = []
    for p, reliability in items:
        p = normalized_evidence(p)
        if p is None or not math.isfinite(reliability) or reliability <= 0:
            continue
        winner = choose(p)
        if winner is None:
            continue
        top = np.sort(p)[-2:]
        votes.append((p, reliability * float(top[1] - top[0]), winner))
    if len(votes) < 2 or len({v[2] for v in votes}) != 1:
        return None
    return np.average([v[0] for v in votes], axis=0, weights=[v[1] for v in votes])


def adaptive_order(points, x, geometric):
    """Offline simulation: observe features only after choosing their target."""
    chosen = nested_order(points)[:9]
    remaining = set(range(len(points))) - set(chosen)
    while remaining:
        a, y = x[chosen], points[chosen]
        # Training-only leave-one-fixation residuals prioritize weak neighborhoods.
        residuals = []
        for i in range(len(chosen)):
            keep = np.arange(len(chosen)) != i
            m = ridge_fit(a[keep], y[keep], .1, geometric)
            residuals.append(float(np.linalg.norm(m(a[i]) - y[i])))
        def score(j):
            d = np.linalg.norm(y - points[j], axis=1)
            return float(d.min() * (1 + 4 * np.average(residuals, weights=1 / (.05 + d)**2)))
        j = max(remaining, key=lambda i: (score(i), -i))
        chosen.append(j); remaining.remove(j)
    return chosen


def fuse(items):
    """Conservative mixture: at least two trained experts agree (not statistical independence)."""
    usable = [(p, w) for p, w in items if p is not None and w > 0]
    if len(usable) < 2 or len({choose(p) for p, _ in usable}) != 1 or choose(usable[0][0]) is None:
        return None
    return np.average([p for p, _ in usable], axis=0, weights=[w for _, w in usable])


def score(rows, predictions, decoder_type=TemporalDecoder):
    counts = {k: Counter(total=0, correct=0, wrong_key=0, abstain=0) for k in LABELS}
    episodes = Counter(total=0, correct=0, wrong_key=0, no_activation=0, non_key_total=0, false_activation=0, correct_non_key_rejection=0)
    for group in groups(rows):
        if group[0]['phase'] != 'validation':
            continue
        truth = label((group[0]['x'], group[0]['y']))
        decoder, activations = decoder_type(), []
        for r in sorted(group, key=lambda r: r['time']):
            p = predictions.get(r['frame']); dest = choose(p)
            c = counts[truth]; c['total'] += 1
            if dest == truth: c['correct'] += 1
            elif dest in KEYS: c['wrong_key'] += 1
            else: c['abstain'] += 1
            activation = decoder.update(r['time'], p)
            if activation is not None: activations.append(activation)
        episodes['total'] += 1
        if truth not in KEYS: episodes['non_key_total'] += 1
        if any(a != truth for a in activations):
            episodes['wrong_key'] += 1
            if truth not in KEYS: episodes['false_activation'] += 1
        elif activations: episodes['correct'] += 1
        else:
            episodes['no_activation'] += 1
            if truth not in KEYS: episodes['correct_non_key_rejection'] += 1
    return {'frame_counts': {k: dict(v) for k, v in counts.items()}, 'isolated_fixation_simulation': dict(episodes)}


def run(datasets):
    ref = next(iter(datasets.values()))
    for rows in datasets.values(): verify_pairing(ref, rows)
    results = {}; experts = {}
    for name, rows in datasets.items():
        train = [g for g in groups(rows) if g[0]['phase'] == 'calibration']
        first = next((r['features'] for r in rows.values() if r.get('features') is not None), None)
        if first is None: results[name] = {'error': 'no features'}; continue
        dim = len(first); geo = dim == 12
        if geo and len({r.get('poseMeasured') for r in rows.values() if r.get('features') is not None}) > 1:
            results[name] = {'error': 'mixed pose availability'}; continue
        mats = [valid_matrix(g, dim, not geo) for g in train]
        if len(train) < 9 or any(m is None for m in mats):
            results[name] = {'error': 'insufficient usable training fixations'}; continue
        x = np.array([np.average(m[0], axis=0, weights=m[1]) for m in mats])
        y = np.array([[g[0]['x'], g[0]['y']] for g in train])
        orders = {'geometric': nested_order(y), 'adaptive': adaptive_order(y, x, geo)}
        results[name] = []
        for mode, order in orders.items():
            for n in GRID_SIZES:
                if n > len(x): continue
                ix = order[:n]; model = Prototypes(x[ix], y[ix], geo)
                cv = direct_cv(x[ix], y[ix], geo)
                pred = {k: model.predict(r['features']) if r.get('features') is not None and len(r['features']) == dim else None
                        for k, r in rows.items() if r['phase'] == 'validation'}
                ridge,lam,err = choose_ridge(x[ix],y[ix],geo)
                kernel,kerr,length,penalty = choose_kernel(x[ix],y[ix],geo)
                def spatial_predictions(model, error):
                    sigma = min(.25,max(.025,error/np.sqrt(2)))
                    out = {}
                    for k,r in rows.items():
                        if r['phase'] != 'validation': continue
                        v = r.get('features')
                        p = model(v) if v is not None and len(v)==dim else None
                        out[k] = spatial_evidence(p,sigma) if p is not None else None
                    return score(rows,out)
                results[name].append({'n': n, 'order': mode, 'training_cv_accuracy': cv, **score(rows, pred),
                                      'bounded_bayesian': score(rows, pred, BoundedBayesianDecoder),
                                      'ridge': {'cv_rmse': err, 'lambda': lam, **spatial_predictions(ridge,err)},
                                      'kernel_ridge': {'cv_rmse': kerr, 'length': length, 'lambda': penalty, **spatial_predictions(kernel,kerr)}})
                if mode == "geometric":
                    experts.setdefault((mode, n), []).append((name, pred, cv))
    mixtures = []; adaptive_mixtures = []
    for (mode, n), members in experts.items():
        if len(members) < 2: continue
        pred = {k: fuse([(p.get(k), w) for _, p, w in members]) for k, r in ref.items() if r['phase'] == 'validation'}
        mixtures.append({'n': n, 'order': mode, 'experts': len(members), **score(ref, pred)})
        # Do not let multiple configurations of the same upstream tracker vote
        # as if independent. Pick one representative per family on training CV only.
        families = {}
        for name, p, w in sorted(members, key=lambda member: (-member[2], member[0])):
            family = 'vision' if name in ('vision','vision_pose','vision_refined') else name
            families.setdefault(family, (name,p,w))
        if len(families) < 2:
            adaptive_mixtures.append({'n':n, 'order':mode, 'error':'Fewer than two tracker families'})
            continue
        selected = list(families.values())
        adaptive = {k: adaptive_fuse([(p.get(k), w) for _, p, w in selected]) for k, r in ref.items() if r['phase'] == 'validation'}
        adaptive_mixtures.append({'n': n, 'order': mode, 'experts': len(selected),
                                  'selected_experts': [name for name,_,_ in selected],
                                  **score(ref, adaptive),
                                  'bounded_bayesian': score(ref, adaptive, BoundedBayesianDecoder)})
    return {'schema': 1, 'note': 'Experimental 4-key classifier; scores are not calibrated probabilities. Dwell is isolated-fixation simulation, not measured typing. Adaptive ordering is retrospective. No promotion without independent session.', 'trackers': results, 'agreement_mixtures': mixtures, 'adaptive_mixtures': adaptive_mixtures}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('inputs', nargs='+'); parser.add_argument('--out', required=True, type=Path)
    args = parser.parse_args(); datasets = {}
    for entry in args.inputs:
        name, path = entry.split('=', 1)
        if name in datasets: raise ValueError('duplicate tracker')
        datasets[name] = load(path)
    report = run(datasets)
    with os.fdopen(os.open(args.out, os.O_CREAT | os.O_EXCL | os.O_WRONLY, 0o600), 'w') as f:
        json.dump(report, f, indent=2, allow_nan=False)


if __name__ == '__main__': main()
