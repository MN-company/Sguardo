"""Experimental offline BlazeGaze inference and affine personalization."""
import argparse
import json
from pathlib import Path
import subprocess
import time

import cv2
import numpy as np
from webeyetrack import WebEyeTrack, WebEyeTrackConfig

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("video")
parser.add_argument("manifest")
parser.add_argument("--coreml", help="Core ML .mlpackage or compiled .mlmodelc directory")
parser.add_argument("--export-fixations", help="Local output of numeric validation predictions")
parser.add_argument("--stride", type=int, default=1)
parser.add_argument("--ear", type=float, default=0.2)
args = parser.parse_args()
if args.stride < 1:
    parser.error("stride must be positive")
print(f"stride={args.stride}; EAR threshold={args.ear}", flush=True)
with open(args.manifest, encoding="utf-8") as file:
    intervals = sorted(json.load(file)["fixations"], key=lambda item: item["start"])
data = subprocess.check_output([
    "ffprobe", "-v", "error", "-select_streams", "v:0", "-show_frames",
    "-show_entries", "frame=best_effort_timestamp_time", "-of", "json", args.video
], text=True)
pts = np.array([float(i["best_effort_timestamp_time"]) for i in json.loads(data)["frames"]])
pts -= pts[0]
config = WebEyeTrackConfig()
config.kalman_config.enabled = False
config.ear_threshold = args.ear
tracker = WebEyeTrack(config)
if args.coreml:
    import coremltools as ct
    import tensorflow as tf

    if Path(args.coreml).suffix == ".mlmodelc":
        core = ct.models.CompiledMLModel(args.coreml)
    else:
        core = ct.models.MLModel(args.coreml)

    def infer(**inputs):
        values = {name: np.array(value, dtype=np.float32, copy=True, order="C") for name, value in inputs.items()}
        outputs = core.predict(values)
        if len(outputs) != 1:
            raise RuntimeError("BlazeGaze must expose exactly one Core ML output")
        return tf.convert_to_tensor(next(iter(outputs.values())))

    tracker.infer_fn = infer
    print("Core ML network enabled", flush=True)
video = cv2.VideoCapture(args.video)
rows = [[] for _ in intervals]
counts = [0 for _ in intervals]
timestamps = [[] for _ in intervals]
delays = []
index = 0
for frame_index, t in enumerate(pts):
    ok, frame = video.read()
    if not ok:
        raise RuntimeError("Decoder/timestamp frame count mismatch")
    while index < len(intervals) and t >= intervals[index]["end"]:
        index += 1
    if index == len(intervals):
        break
    if t < intervals[index]["start"] or frame_index % args.stride:
        continue
    counts[index] += 1
    rgb = cv2.cvtColor(frame, cv2.COLOR_BGR2RGB)
    now = time.perf_counter()
    _, result, _ = tracker.process_frame(rgb)
    delays.append((time.perf_counter() - now) * 1_000)
    if result is not None and result.gaze_state == "open" and np.isfinite(result.norm_pog).all():
        rows[index].append(result.norm_pog)
        timestamps[index].append(float(t))
video.release()
print("phase,frames,valid", flush=True)
for item, total, row in zip(intervals, counts, rows):
    print(item["phase"], total, len(row), sep=",", flush=True)
minimum = 12 if args.stride == 1 else 6
if not all(len(row) >= minimum for row in rows):
    raise SystemExit(f"At least {minimum} valid frames per interval required")
x = np.array([np.mean(row, axis=0) for row in rows])
targets = np.array([[item["x"], item["y"]] for item in intervals])
fit = np.array([item["phase"] == "calibration" for item in intervals])
design = np.column_stack([np.ones(len(x)), x])
affine, _, rank, _ = np.linalg.lstsq(design[fit], targets[fit], rcond=None)
if rank != 3:
    raise SystemExit("Insufficient independent prediction variation")
error = np.linalg.norm(design[~fit] @ affine - targets[~fit], axis=1)
spread = []
for r, selected in zip(rows, fit):
    if selected:
        continue
    values = np.column_stack([np.ones(len(r)), r]) @ affine
    spread.append(np.sqrt(np.mean(np.sum((values - values.mean(axis=0))**2, axis=1))))
print(f"BlazeGaze plus affine: RMSE {np.sqrt(np.mean(error**2)):.4f}, max {error.max():.4f}, worst fixation RMS jitter {max(spread):.4f}")
print(f"Processing median {np.median(delays):.1f} ms; p95 {np.percentile(delays, 95):.1f} ms")

if args.export_fixations:
    mapped = []
    for row, times, item, selected in zip(rows, timestamps, intervals, fit):
        if selected:
            continue
        estimate = np.column_stack([np.ones(len(row)), row]) @ affine
        mapped.append({"x": item["x"], "y": item["y"], "samples": [
            {"time": t, "x": float(p[0]), "y": float(p[1])} for t, p in zip(times, estimate)
        ]})
    with open(args.export_fixations, "x", encoding="utf-8") as file:
        json.dump(mapped, file, allow_nan=False)
