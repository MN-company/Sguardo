"""Deterministic synthetic stress cases; NOT camera or human measurements."""
import argparse
import json
from pathlib import Path
import numpy as np
from neural_decisions import run


def synthetic(case, seed, tracker):
    rng=np.random.default_rng(seed+tracker)
    train=[(.15+.7*c/6,.20+.64*r/6) for r in range(7) for c in range(7)]+[(.5,.18)]
    test=[(.175,.47),(.825,.47),(.175,.87),(.825,.87),(.50,.23),(.25,.55),(.75,.55),(.25,.75),(.75,.75),(.5,.50),(.5,.66),(.2,.25),(.8,.25)]
    rows={}; frame=0
    for j,(x,y) in enumerate(train+test):
        for k in range(24):
            v=np.array([x,y])
            if case=='nonlinear': v += [.14*np.sin(5*y),.12*np.sin(5*x)]
            if case=='shared_bias' and j>=len(train): v += [.43,0]
            v += rng.normal(0,.009 if tracker==0 else .015,2)
            if tracker==1: v=np.array([[.9,.15],[-.12,1.05]])@v
            features=None if case=='dropout' and j>=len(train) and k%4==0 else v.tolist()
            rows[frame]=dict(frame=frame,time=j*2+k/30,fixation=j,phase='calibration' if j<len(train) else 'validation',x=x,y=y,processingMS=0.,features=features,quality=1.)
            frame+=1
    return rows


def main():
    p=argparse.ArgumentParser(description=__doc__);p.add_argument('--out',type=Path,required=True);a=p.parse_args()
    result={}
    for case in ('clean','nonlinear','dropout','shared_bias'):
        report=run({'synthetic_a':synthetic(case,42,0),'synthetic_b':synthetic(case,42,1)})
        result[case]=report
    with a.out.open('x') as f:json.dump(result,f,indent=2,allow_nan=False)

if __name__=='__main__':main()
