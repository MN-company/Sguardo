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


class NativeParity:
    """Optional real tensors to a native Swift subprocess via a private binary pipe."""
    def __init__(self, binary, model):
        self.process = subprocess.Popen([str(binary.resolve()), str(model.resolve())],
                                        stdin=subprocess.PIPE, stdout=subprocess.PIPE)
        self.calls = self.sent = 0

    def offer(self, sample, reference):
        self.calls += 1
        if self.sent >= 24 or (self.calls - 1) % 120:
            return
        arrays = [sample['image'], sample['head_vector'], sample['face_origin_3d'], reference]
        payload = b''.join(np.asarray(a, dtype='<f4').reshape(-1).tobytes() for a in arrays)
        if len(payload) != (128*512*3+8)*4:
            raise ValueError('Native parity tensor length mismatch')
        self.process.stdin.write(payload)
        self.process.stdin.flush()
        self.sent += 1

    def finish(self):
        self.process.stdin.close()
        self.process.stdin = None
        output, _ = self.process.communicate(timeout=120)
        if self.process.returncode != 0:
            raise RuntimeError('Native Swift Core ML parity failed')
        report = json.loads(output)
        if report['samples'] != self.sent or self.sent < 2:
            raise ValueError('Incomplete native parity')
        return report

    def close(self):
        if self.process.poll() is None:
            self.process.kill()
            self.process.wait()
        if self.process.stdin is not None:
            self.process.stdin.close()
        if self.process.stdout is not None:
            self.process.stdout.close()


class CoreMLInference:
    """Replace only the pinned upstream infer_fn, retaining exact preprocessing.
    Compare every real tensor against the original Keras inference. The replay's
    processingMS excludes reference inference time; parity cost is separate.
    No silent fallback: reject mismatch, malformed output or missing runtime.
    """
    def __init__(self, path, reference, compute='all', native=None):
        if sys.platform != 'darwin':
            raise RuntimeError('Core ML requires macOS')
        import coremltools as ct
        import tensorflow as tf
        self.tf, self.reference = tf, reference
        units = ct.ComputeUnit.ALL if compute == 'all' else ct.ComputeUnit.CPU_ONLY
        self.model = ct.models.MLModel(str(path), compute_units=units)
        spec = self.model.get_spec().description
        expected = {'image': (1,128,512,3), 'head_vector': (1,3), 'face_origin_3d': (1,3)}
        actual = {v.name: tuple(v.type.multiArrayType.shape) for v in spec.input}
        if actual != expected or len(spec.output) != 1:
            raise ValueError('Core ML input/output contract mismatch')
        self.output = spec.output[0].name
        self.errors, self.core_ms, self.reference_ms = [], [], []
        self.last_reference_ms = 0.
        self.last_native_ms = 0.
        self.native = native

    def __call__(self, **kwargs):
        sample = {k: np.asarray(v, dtype=np.float32) for k,v in kwargs.items()}
        start = time.perf_counter()
        ref = np.asarray(self.reference(**kwargs), dtype=float)
        self.last_reference_ms = (time.perf_counter()-start)*1000
        start = time.perf_counter()
        pred = np.asarray(self.model.predict(sample)[self.output], dtype=float)
        ms = (time.perf_counter()-start)*1000
        if ref.size != 2 or pred.size != 2 or not np.isfinite(ref).all() or not np.isfinite(pred).all():
            raise ValueError('Invalid Core ML parity output')
        error = float(np.max(np.abs(ref.reshape(2)-pred.reshape(2))))
        if error > .001:
            raise ValueError(f'Real-frame Core ML parity FAILED: {error} > .001')
        self.errors.append(error); self.core_ms.append(ms); self.reference_ms.append(self.last_reference_ms)
        self.last_native_ms = 0.
        if self.native is not None:
            start = time.perf_counter()
            self.native.offer(sample, ref)
            self.last_native_ms = (time.perf_counter()-start)*1000
        return self.tf.convert_to_tensor(pred.reshape(1,2), dtype=self.tf.float32)

    def report(self):
        if not self.errors:
            raise ValueError('No valid Core ML inference to compare')
        def timing(values):
            a = values[1:] or values
            return {'median_ms': float(np.median(a)), 'p95_ms': float(np.percentile(a,95))}
        return {'real_tensor_samples':len(self.errors), 'max_abs_error':max(self.errors),
                'coreml_inference': timing(self.core_ms), 'keras_reference':timing(self.reference_ms),
                'note':'Parity on identical local tensors, excludes preprocessing; compute placement not measured.'}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('video', type=Path); parser.add_argument('manifest', type=Path)
    parser.add_argument('--upstream', required=True, type=Path)
    parser.add_argument('--eye-model', type=Path); parser.add_argument('--eye-sha256')
    parser.add_argument('--face-model', type=Path); parser.add_argument('--face-sha256')
    parser.add_argument('--out', required=True, type=Path)
    parser.add_argument('--coreml-model', type=Path)
    parser.add_argument('--coreml-compute', choices=('all','cpu'), default='all')
    parser.add_argument('--parity-out', type=Path)
    parser.add_argument('--native-parity-bin', type=Path)
    parser.add_argument('--native-parity-out', type=Path)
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
    core = native = None
    if bool(a.native_parity_bin) != bool(a.native_parity_out) or (a.native_parity_bin and not a.coreml_model):
        raise ValueError('Native parity requires Core ML and both native arguments')
    if a.native_parity_out and a.native_parity_out.exists():
        raise ValueError('Native parity output already exists')
    if a.coreml_model:
        if a.parity_out is None or a.parity_out.exists():
            raise ValueError('Core ML requires a new --parity-out path')
        core = CoreMLInference(a.coreml_model, tracker.infer_fn, a.coreml_compute)
        if a.native_parity_bin:
            native = NativeParity(a.native_parity_bin, a.coreml_model)
            core.native = native
        tracker.infer_fn = core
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
                if core is not None: core.last_reference_ms = core.last_native_ms = 0.
                status,result,detection = tracker.process_frame(rgb)
                features = extract_result(status,result,detection)
                elapsed = (time.perf_counter()-start)*1000
                if core is not None: elapsed = max(0.,elapsed-core.last_reference_ms-core.last_native_ms)
                if t < row['start']: continue
                f.write(json.dumps(dict(frame=frame_id,time=t,fixation=i,phase=row['phase'],x=row['x'],y=row['y'],
                    processingMS=elapsed,features=features,quality=None),allow_nan=False)+'\n')
        if core is not None:
            with os.fdopen(os.open(a.parity_out,os.O_CREAT|os.O_EXCL|os.O_WRONLY,0o600),'w') as f:
                json.dump(core.report(),f,indent=2,allow_nan=False)
        if native is not None:
            result = native.finish()
            with os.fdopen(os.open(a.native_parity_out,os.O_CREAT|os.O_EXCL|os.O_WRONLY,0o600),'w') as f:
                json.dump(result,f,indent=2,allow_nan=False)
    finally:
        if native is not None: native.close()
        tracker.face_landmarker.close()


if __name__ == '__main__': main()
