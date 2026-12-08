"""Optimistic synthetic sanity check; not a webcam or independent holdout benchmark."""
import numpy as np
from direct_key_eval import compare_direct
from paired_eval import region, nested_order

def main():
    train = np.array([(.15+.7*c/6,.20+.64*r/6) for r in range(7) for c in range(7)]+[(.5,.18)])
    held = [(.175,.47),(.825,.47),(.175,.87),(.825,.87),(.5,.23)]
    order = nested_order(train)
    rng = np.random.default_rng(42)
    groups = []
    frame = 0
    for j,(x,y) in enumerate(held):
        group = []
        for _ in range(60):
            group.append(dict(frame=frame,time=frame/30+j*.3,x=x,y=y,
                              features=np.array([x,y])+rng.normal(0,.015,2)))
            frame += 1
        groups.append(group)
    print("SYNTHETIC DEVELOPMENT FIXTURE ONLY")
    print("points,candidate,mode,worst_hit,decision_coverage,wrong_rate")
    for n in (9,13,25,50):
        sub = train[order[:n]]
        result = compare_direct(sub,sub,False,lambda x,g:x,region,groups,2,None)
        for name, candidate in (("linear",result),("rbf",result["kernel_rbf"])):
            for mode in ("instant","temporal"):
                m = candidate["all_frames"][mode]
                print(f"{n},{name},{mode},{m['worst_region_hit_rate']:.4f},{m['decision_coverage']:.4f},{m['wrong_rate']:.4f}")

if __name__ == "__main__":
    main()
