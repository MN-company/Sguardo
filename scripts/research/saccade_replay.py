#!/usr/bin/env python3
"""Local appearance-based gaze features from the same labelled video as gaze-replay.

Preprocessing contract 1 of eye-embedding 1.0.0. Crop indices follow upstream
jspsych/saccadejs, commit 69ad2c4, packages/core/src/crop.ts (MIT). No network.
The output contains personal biometric measurements; store outside the repository.
"""
import argparse
import hashlib
import json
import math
import os
from pathlib import Path
import time

import cv2
import numpy as np

MODEL_SHA = "5a1a111e37f97bd50fcffccbf6498bf377700d27cd4e3ea5bc5d237541a3c73a"


def crop_eye(bgr, landmarks):
    """Upstream bounding box, OpenCV BT.601 gray, INTER_LINEAR, CLAHE(2, 8x8)."""
    if len(landmarks) < 447 or bgr.ndim != 3 or bgr.shape[2] != 3:
        return None
    h, w = bgr.shape[:2]
    try:
        left = int((landmarks[226].x - .01) * w)
        right = int((landmarks[446].x + .01) * w)
        top = int((min(landmarks[27].y, landmarks[257].y) - .01) * h)
        bottom = int((max(landmarks[23].y, landmarks[253].y) + .01) * h)
    except (ValueError, OverflowError, TypeError):
        return None
    left, top, right, bottom = max(0, left), max(0, top), min(w, right), min(h, bottom)
    if right <= left or bottom <= top:
        return None
    cropped = bgr[top:bottom, left:right].astype(np.int32)
    # Exact upstream BT.601 integer coefficients; BGR channel order from decoder.
    gray = ((cropped[:,:,2] * 9798 + cropped[:,:,1] * 19235 + cropped[:,:,0] * 3735 + 16384) >> 15).astype(np.uint8)
    resized = cv2.resize(gray, (144, 36), interpolation=cv2.INTER_LINEAR)
    out = cv2.createCLAHE(clipLimit=2.0, tileGridSize=(8, 8)).apply(resized)
    return out.astype(np.float32)[None, :, :, None]


def read_manifest(path):
    with open(path, encoding="utf-8") as f:
        manifest = json.load(f)
    if manifest.get("orientation", 1) != 1:
        raise ValueError("An upright unmirrored recording is required")
    rows = sorted(manifest["fixations"], key=lambda r: r["start"])
    if not rows or any(not all(math.isfinite(r[k]) for k in ("start", "end", "x", "y"))
                       or r["start"] < 0 or r["end"] - r["start"] < .5
                       or not (0 <= r["x"] <= 1 and 0 <= r["y"] <= 1)
                       or r["phase"] not in ("calibration", "validation") for r in rows):
        raise ValueError("Invalid target intervals")
    if any(a["end"] > b["start"] for a, b in zip(rows, rows[1:])):
        raise ValueError("Overlapping intervals")
    phases = [r["phase"] for r in rows]
    if phases.count("calibration") < 9 or phases.count("validation") < 5 or phases != sorted(phases):
        raise ValueError("Record training first, then independent validation")
    return rows


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("video", type=Path)
    parser.add_argument("manifest", type=Path)
    parser.add_argument("--face-model", required=True, type=Path)
    parser.add_argument("--eye-model", required=True, type=Path)
    parser.add_argument("--out", required=True, type=Path)
    args = parser.parse_args()
    import av
    import mediapipe as mp
    import onnxruntime as ort
    if hashlib.sha256(args.eye_model.read_bytes()).hexdigest() != MODEL_SHA:
        raise SystemExit("Eye embedding hash mismatch; refusing to run")
    session_opts = ort.SessionOptions()
    session_opts.intra_op_num_threads = 2
    session_opts.inter_op_num_threads = 1
    net = ort.InferenceSession(str(args.eye_model), sess_options=session_opts,
                               providers=["CPUExecutionProvider"])
    inp = net.get_inputs()
    out = {x.name: x for x in net.get_outputs()}
    if len(inp) != 1 or inp[0].name != "eye_image" or inp[0].shape != [1,36,144,1] or inp[0].type != "tensor(float)" or set(out) != {"embedding", "cal_weight"}:
        raise SystemExit("ONNX signature mismatch")
    probe, weight = net.run(["embedding", "cal_weight"], {"eye_image": np.zeros((1,36,144,1), dtype=np.float32)})
    if probe.shape != (1,128) or weight.shape != (1,1) or not np.isfinite(probe).all() or not (0 <= weight.item() <= 1):
        raise SystemExit("ONNX output contract mismatch")
    intervals = read_manifest(args.manifest)
    options = mp.tasks.vision.FaceLandmarkerOptions(
        base_options=mp.tasks.BaseOptions(model_asset_path=str(args.face_model)),
        running_mode=mp.tasks.vision.RunningMode.VIDEO, num_faces=2,
        output_facial_transformation_matrixes=False)
    descriptor = os.open(args.out, os.O_CREAT | os.O_EXCL | os.O_WRONLY, 0o600)
    origin, last_pts, last_ms, i = None, None, -1, 0
    total, valid = 0, 0
    with os.fdopen(descriptor,"w",encoding="utf-8") as output, av.open(str(args.video)) as container, mp.tasks.vision.FaceLandmarker.create_from_options(options) as landmark:
        for frame_id, frame in enumerate(container.decode(video=0)):
            if frame.pts is None or frame.time_base is None:
                raise RuntimeError("Frame has no timestamp; cannot pair with native replay")
            pts = float(frame.pts * frame.time_base)
            if last_pts is not None and pts < last_pts:
                raise RuntimeError("Nonmonotonic frame PTS")
            last_pts = pts
            if origin is None: origin = pts
            t = pts - origin
            while i < len(intervals) and t >= intervals[i]["end"]: i += 1
            if i == len(intervals): break
            row = intervals[i]
            bgr = frame.to_ndarray(format="bgr24")
            ms = max(last_ms+1, round(t*1000)); last_ms = ms
            start = time.perf_counter()
            result = landmark.detect_for_video(mp.Image(image_format=mp.ImageFormat.SRGB,
                                          data=cv2.cvtColor(bgr,cv2.COLOR_BGR2RGB)), ms)
            features, quality = None, None
            if len(result.face_landmarks) == 1:
                crop = crop_eye(bgr, result.face_landmarks[0])
                if crop is not None:
                    emb, q = net.run(["embedding","cal_weight"], {"eye_image": crop})
                    if emb.shape == (1,128) and np.isfinite(emb).all() and q.shape == (1,1) and 0 <= q.item() <= 1:
                        features, quality = emb[0].astype(float).tolist(), float(q.item())
            elapsed = (time.perf_counter()-start)*1000
            if t < row["start"]: continue
            total += 1; valid += features is not None
            output.write(json.dumps({"frame":frame_id,"time":t,"fixation":i,"phase":row["phase"],
                        "x":row["x"],"y":row["y"],"processingMS":elapsed,"features":features,
                        "quality":quality}, allow_nan=False)+"\n")
    print(f"Saccade eye-embedding 1.0.0: {valid}/{total} annotated frames, CPU; local numeric output")
    print(f"OpenCV {cv2.__version__}; MediaPipe {mp.__version__}; ONNX Runtime {ort.__version__}")

if __name__ == "__main__":
    main()
