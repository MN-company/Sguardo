#!/usr/bin/env python3
"""Compare geometric/neural trackers on identical annotated video frames.

No tuning on the held-out targets. Candidate ridge strength is chosen using only
whole training fixations. Missing frames count as abstentions, not discarded data.
An output report contains summary statistics, not biometric feature vectors.
"""
import argparse
import json
import math
import os
from collections import defaultdict
from pathlib import Path

import numpy as np

GRID_SIZES = (9,13,25,50)
LAMBDAS = (0.001,0.01,0.1,1,3,10,100)
REGIONS = ((.025,.38,.45,.28),(.525,.38,.45,.28),(.025,.69,.45,.28),(.525,.69,.45,.28))


def load(path):
    rows = {}
    with open(path, encoding="utf-8") as handle:
        for line in handle:
            r = json.loads(line); key = int(r["frame"])
            if key in rows: raise ValueError("Duplicate frame identifier")
            if not all(math.isfinite(float(r[k])) for k in ("time","x","y","processingMS")):
                raise ValueError("Non-finite metadata")
            if r.get("features") is not None:
                a = np.asarray(r["features"],dtype=float)
                if a.ndim != 1 or len(a) < 2 or not np.isfinite(a).all(): r["features"] = None
            rows[key] = r
    if not rows: raise ValueError(f"No frame data: {path}")
    return rows


def verify_pairing(reference, other, tolerance=0.002):
    if set(reference) != set(other):
        raise ValueError("Frame sets differ; do not compare unmatched decoded video")
    for key, a in reference.items():
        b = other[key]
        if abs(a["time"]-b["time"]) > tolerance or any(a[k]!=b[k] for k in ("fixation","phase","x","y")):
            raise ValueError(f"Frame {key}: timestamp/label mismatch")


def groups(rows):
    buckets = defaultdict(list)
    for key in sorted(rows): buckets[rows[key]["fixation"]].append(rows[key])
    return [buckets[k] for k in sorted(buckets)]


def nested_order(points):
    points = np.asarray(points, dtype=float)
    remaining, chosen = list(range(len(points))), []
    for p in ((.15,.20),(.85,.84),(.85,.20),(.15,.84),(.50,.52),(.50,.18)):
        if not remaining: break
        i = min(remaining,key=lambda j:(np.linalg.norm(points[j]-p),j))
        chosen.append(i); remaining.remove(i)
    while remaining:
        i = max(remaining,key=lambda j:(min(np.linalg.norm(points[j]-points[k]) for k in chosen),-j))
        chosen.append(i); remaining.remove(i)
    return chosen


def valid_matrix(group, dim=None, use_quality=False):
    rows = [r for r in group if r.get("features") is not None and (dim is None or len(r["features"])==dim)]
    if len(rows) < 12: return None
    a = np.asarray([r["features"] for r in rows], dtype=float)
    if a.ndim!=2: return None
    weights = np.array([r.get("quality") if isinstance(r.get("quality"),(int,float)) else 1 for r in rows]) if use_quality else np.ones(len(rows))
    weights = np.clip(weights,0,1)
    if not np.isfinite(weights).all() or weights.sum()<=0: return None
    return a, weights


def basis(x, geometric):
    a=np.asarray(x,dtype=float).copy()
    if geometric:
        left,right=a[...,1:3].copy(),a[...,3:5].copy()
        a[...,1:3]=(left+right)/2; a[...,3:5]=(left-right)/2
        a=a[...,1:]
    return a


def ridge_fit(x,y,lam,geometric):
    x=basis(x,geometric); y=np.asarray(y,dtype=float)
    mean=x.mean(axis=0); scale=x.std(axis=0) if geometric else np.ones(x.shape[1])
    scale=np.where(scale>1e-6,scale,1)
    centered=(x-mean)/scale; target_mean=y.mean(axis=0)
    u,s,vt=np.linalg.svd(centered, full_matrices=False)
    coef=vt.T @ ((s/(s*s+lam))[:,None]*(u.T@(y-target_mean)))
    return lambda v: ((basis(v,geometric)-mean)/scale)@coef+target_mean


def choose_ridge(x,y,geometric):
    x,y=np.asarray(x),np.asarray(y)
    scores=[]
    for lam in LAMBDAS:
        err=[]
        for i in range(len(x)):
            keep=np.arange(len(x))!=i
            m=ridge_fit(x[keep],y[keep],lam,geometric)
            err.append(float(np.linalg.norm(m(x[i])-y[i])))
        scores.append((float(np.sqrt(np.mean(np.square(err)))),lam))
    error,lam=min(scores)
    return ridge_fit(x,y,lam,geometric),lam,error


def region(p):
    if 0<=p[0]<=1 and 0<=p[1]<.36: return "neutral"
    for i,(x,y,w,h) in enumerate(REGIONS):
        if x<=p[0]<=x+w and y<=p[1]<=y+h: return str(i)
    return None


def normal_cdf(x): return .5*(1+math.erf(x/math.sqrt(2)))


def decision(p,sigma):
    if not (0<=p[0]<=1 and 0<=p[1]<=1): return None
    if p[1]<.36: return "neutral"
    masses=[]
    for x,y,w,h in REGIONS:
        masses.append((normal_cdf((x+w-p[0])/sigma)-normal_cdf((x-p[0])/sigma)) *
                      (normal_cdf((y+h-p[1])/sigma)-normal_cdf((y-p[1])/sigma)))
    order=sorted(range(4),key=lambda j:masses[j],reverse=True)
    a,b=order[:2]
    return str(a) if masses[a]>.38 and sum(masses)>.42 and masses[a]-masses[b]>.18 else None


def metrics(model, validation, dim, sigma, common=None):
    errors,jitter,all_errors=[],[],[]; totals=defaultdict(lambda:[0,0,0]); total=valid=0
    for g in validation:
        target=np.array([g[0]["x"],g[0]["y"]]); label=region(target); pred=[]
        for r in g:
            if common is not None and r["frame"] not in common: continue
            total+=1
            p=None
            if r.get("features") is not None and len(r["features"])==dim:
                p=np.asarray(model(np.array(r["features"])))
                if not np.isfinite(p).all(): p=None
            if p is not None:
                valid+=1; pred.append(p); all_errors.append(float(np.linalg.norm(p-target)))
            if label is not None:
                dest=decision(p,sigma) if p is not None else None
                totals[label][0]+=1
                if dest==label: totals[label][1]+=1
                elif dest is not None: totals[label][2]+=1
        if len(pred)>=12:
            a=np.asarray(pred); mean=a.mean(axis=0)
            errors.append(float(np.linalg.norm(mean-target)))
            jitter.append(float(np.sqrt(np.mean(np.sum((a-mean)**2,axis=1)))))
    return {"fixation_rmse": float(np.sqrt(np.mean(np.square(errors)))) if len(errors)==len(validation) else None,
            "worst_fixation_error":max(errors) if errors else None,
            "worst_jitter":max(jitter) if jitter else None,
            "frame_error_p95":float(np.percentile(all_errors,95)) if all_errors else None,
            "valid_fixations":len(errors),"total_fixations":len(validation),"valid_frames":valid,"total_frames":total,
            "coverage":valid/total if total else None,
            "region_frame_decisions":{k:{"total":v[0],"correct":v[1],"wrong":v[2],"abstain":v[0]-v[1]-v[2],"hit_rate":v[1]/v[0]} for k,v in sorted(totals.items())},
            "worst_region_hit_rate":min((v[1]/v[0] for v in totals.values()),default=None)}


def train_mlp(x,y,geometric):
    # Fixed small architecture, deterministic seed; no validation-target tuning.
    from sklearn.decomposition import PCA
    from sklearn.neural_network import MLPRegressor
    x=basis(x,geometric); mean=x.mean(axis=0); scale=x.std(axis=0)
    scale=np.where(scale>1e-6,scale,1); z=(x-mean)/scale
    pca=PCA(n_components=min(8,z.shape[1],len(x)-1),svd_solver="full").fit(z)
    m=MLPRegressor(hidden_layer_sizes=(8,),activation="tanh",solver="lbfgs",alpha=1.0,
                   random_state=42,max_iter=500).fit(pca.transform(z),y)
    def predict(v):
        a=basis(v,geometric); out=m.predict(pca.transform(np.atleast_2d((a-mean)/scale)))
        return out[0] if a.ndim==1 else out
    return predict


def evaluate(rows,common,mlp=False,direct=False):
    g=groups(rows); train=[a for a in g if a[0]["phase"]=="calibration"]; val=[a for a in g if a[0]["phase"]=="validation"]
    if len(train)<9 or len(val)<5: raise ValueError("Insufficient training/validation targets")
    feature=next((r["features"] for r in rows.values() if r.get("features") is not None),None)
    if feature is None: return {"error":"No valid frames"}
    dim=len(feature); geometric=dim==12
    if geometric:
        modes={r.get("poseMeasured") for r in rows.values() if r.get("features") is not None}
        if len(modes)>1: return {"error":"Mixed pose availability; refuse incompatible fit", "pose_modes":[str(x) for x in modes]}
    quality=not geometric # only the neural cal_weight is interpreted as a training weight
    order=nested_order([(a[0]["x"],a[0]["y"]) for a in train]); result=[]
    for n in GRID_SIZES:
        if n>len(train): continue
        selected=[train[i] for i in order[:n]]
        matrices=[valid_matrix(a,dim,quality) for a in selected]
        if any(m is None for m in matrices):
            result.append({"n":n,"error":"Training fixation with fewer than 12 usable frames or zero confidence"});continue
        x=np.array([np.average(m[0],weights=m[1],axis=0) for m in matrices]); y=np.array([[a[0]["x"],a[0]["y"]] for a in selected])
        model,lam,cv=choose_ridge(x,y,geometric)
        jitter=np.median([np.sqrt(np.mean(np.sum((model(m[0])-model(x[i]))**2,axis=1))) for i,m in enumerate(matrices)])
        sigma=min(.14,max(.025,cv/math.sqrt(2)*.65+float(jitter)))
        result.append({"n":n,"model":"ridge","lambda":lam,"training_group_cv_rmse":cv,"sigma":sigma,
                       "all_frames":metrics(model,val,dim,sigma),"paired_valid_frames":metrics(model,val,dim,sigma,common)})
        if direct:
            from direct_key_eval import compare_direct
            result[-1]["direct_classifier"] = compare_direct(x,y,geometric,basis,region,val,dim,common)
        if mlp and n>=25:
            m=train_mlp(x,y,geometric)
            # Keep ridge-derived sigma fixed for the exploratory comparison; no promotion decision.
            result.append({"n":n,"model":"tiny_mlp_exploratory","sigma_from_ridge":sigma,
                           "all_frames":metrics(m,val,dim,sigma),"paired_valid_frames":metrics(m,val,dim,sigma,common)})
    delays=[r["processingMS"] for r in rows.values()]
    return {"feature_dim":dim,"annotated_frames":len(rows),"valid_features":sum(r.get("features") is not None for r in rows.values()),
            "processing_median_ms":float(np.median(delays)),"processing_p95_ms":float(np.percentile(delays,95)),"experiments":result}


def main():
    p=argparse.ArgumentParser(description=__doc__);p.add_argument("inputs",nargs="+",help="name=path.jsonl")
    p.add_argument("--out",required=True,type=Path);p.add_argument("--mlp",action="store_true");p.add_argument("--direct",action="store_true");a=p.parse_args()
    datasets={}
    for entry in a.inputs:
        name,path=entry.split("=",1)
        if name in datasets: raise ValueError("Duplicate tracker")
        datasets[name]=load(path)
    ref=next(iter(datasets.values()))
    for data in datasets.values(): verify_pairing(ref,data)
    common=set.intersection(*(set(k for k,r in d.items() if r.get("features") is not None) for d in datasets.values()))
    report={"schema":1,"note":"Held-out targets within one recording; compare again on an independent session before promotion. Frame decisions are not dwell activations.",
            "paired_valid_frames":len(common),"trackers":{name:evaluate(d,common,a.mlp,a.direct) for name,d in datasets.items()}}
    fd=os.open(a.out,os.O_WRONLY|os.O_CREAT|os.O_EXCL,0o600)
    with os.fdopen(fd,"w",encoding="utf-8") as f: json.dump(report,f,indent=2,allow_nan=False)
    print(f"Compared {len(datasets)} tracker(s); {len(ref)} annotated frames; {len(common)} common valid frames. {a.out}")

if __name__=="__main__": main()
