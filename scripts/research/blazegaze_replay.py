"""Opt-in WebEyeTrack replay, using its pinned upstream Python implementation.
No network, no fine-tuning, no raw images written. Separate Python 3.10 env.
"""
import argparse
import hashlib
import json
import os
from pathlib import Path
import subprocess
import sys
import time
import numpy as np

UPSTREAM = '75fbd2f5f784f2eb3a39675a8dcbf1b01c697f1c'
EYE_BLOB = 'bacba73f78adc058a3f40d2dd8d45ce1f18389c1'
FACE_BLOB = 'c50c845d113e02ac6e3627b8121db7fb9a35bb4b'

def verify_git_blob(path, expected):
    data = path.read_bytes()
    if hashlib.sha1(f'blob {len(data)}\0'.encode()+data).hexdigest() != expected:
        raise ValueError(f'Pinned upstream blob mismatch: {path.name}')



def verify_asset(path, expected):
    if len(expected) != 64 or hashlib.sha256(path.read_bytes()).hexdigest() != expected.lower():
        raise ValueError(f'Asset hash mismatch: {path.name}')


def extract_result(status, result, detection):
    if getattr(status, 'value', None) != 1 or result is None or getattr(result, 'gaze_state', None) != 'open':
        return None
    if detection is None or len(detection.face_landmarks) != 1:
        return None
    p = np.asarray(result.norm_pog, dtype=float)
    if p.shape != (2,) or not np.isfinite(p).all():
        return None
    # Center-origin to top-left. Do NOT clip; later mapping learns board geometry.
    return (p + .5).tolist()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('video', type=Path); parser.add_argument('manifest', type=Path)
    parser.add_argument('--upstream', required=True, type=Path)
    parser.add_argument('--eye-model', type=Path); parser.add_argument('--eye-sha256')
    parser.add_argument('--face-model', type=Path); parser.add_argument('--face-sha256')
    parser.add_argument('--out', required=True, type=Path)
    a = parser.parse_args()
    root = a.upstream.resolve()
    if subprocess.check_output(['git','-C',str(root),'rev-parse','HEAD'],text=True).strip() != UPSTREAM:
        raise SystemExit('Upstream commit mismatch')
    if subprocess.check_output(['git','-C',str(root),'status','--porcelain','--untracked-files=no'],text=True).strip():
        raise SystemExit('Tracked upstream sources modified')
    assets = root/'python/webeyetrack/model_weights'
    a.eye_model = a.eye_model or assets/'blazegaze_mpiifacegaze.keras'
    a.face_model = a.face_model or assets/'face_landmarker_v2_with_blendshapes.task'
    verify_git_blob(a.eye_model,EYE_BLOB); verify_git_blob(a.face_model,FACE_BLOB)
    if a.eye_sha256: verify_asset(a.eye_model,a.eye_sha256)
    if a.face_sha256: verify_asset(a.face_model,a.face_sha256)
    sys.path.insert(0,str(root/'python'))
    import av
    import mediapipe as mp
    from mediapipe.tasks.python import vision
    from webeyetrack.webeyetrack import WebEyeTrack, WebEyeTrackConfig
    from saccade_replay import read_manifest
    config = WebEyeTrackConfig(blazegaze_mlp_fp=a.eye_model.resolve(),mediapipe_flm_model_fp=str(a.face_model.resolve()))
    config.kalman_config.enabled = False
    tracker = WebEyeTrack(config)
    # Upstream defaults to one face, hiding multi-face ambiguity. Require one detected face.
    tracker.face_landmarker.close()
    opts = vision.FaceLandmarkerOptions(base_options=mp.tasks.BaseOptions(model_asset_path=str(a.face_model.resolve())),
        output_face_blendshapes=True,output_facial_transformation_matrixes=True,num_faces=2)
    tracker.face_landmarker = vision.FaceLandmarker.create_from_options(opts)
    intervals = read_manifest(a.manifest)
    origin, last, i = None, None, 0
    try:
        with os.fdopen(os.open(a.out,os.O_CREAT|os.O_EXCL|os.O_WRONLY,0o600),'w') as f, av.open(str(a.video)) as video:
            for frame_id, frame in enumerate(video.decode(video=0)):
                if frame.pts is None or frame.time_base is None: raise ValueError('Missing PTS')
                pts = float(frame.pts*frame.time_base)
                if last is not None and pts < last: raise ValueError('Nonmonotonic PTS')
                last = pts
                if origin is None: origin = pts
                t = pts-origin
                while i < len(intervals) and t >= intervals[i]['end']: i += 1
                if i == len(intervals): break
                row = intervals[i]
                start = time.perf_counter()
                # Match upstream mp.Image SRGB and documented RGB eye patch.
                rgb = frame.to_ndarray(format='rgb24')
                status,result,detection = tracker.process_frame(rgb)
                features = extract_result(status,result,detection)
                elapsed = (time.perf_counter()-start)*1000
                if t < row['start']: continue
                f.write(json.dumps(dict(frame=frame_id,time=t,fixation=i,phase=row['phase'],x=row['x'],y=row['y'],
                    processingMS=elapsed,features=features,quality=None),allow_nan=False)+'\n')
    finally:
        tracker.face_landmarker.close()


if __name__ == '__main__': main()
