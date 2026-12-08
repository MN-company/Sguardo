"""Opt-in Keras-to-CoreML conversion on macOS, with mandatory numerical parity gate.
Requires a compatible, separately installed TensorFlow/coremltools environment.
No network calls. Does not install a model in Sguardo automatically.
"""
import argparse
import json
from pathlib import Path
import tempfile
import shutil
import sys
import time
import numpy as np
from blazegaze_replay import verify_git_blob, EYE_BLOB

SHAPES = {'image': (1,128,512,3), 'head_vector': (1,3), 'face_origin_3d': (1,3)}


def check_output(x):
    a = np.asarray(x)
    if a.shape not in ((1,2),(2,)) or not np.isfinite(a).all():
        raise ValueError('Unexpected gaze output shape or nonfinite result')
    return a.reshape(2)


def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument('keras',type=Path); p.add_argument('output',type=Path)
    a = p.parse_args()
    if sys.platform != 'darwin': raise SystemExit('Core ML numerical parity must run on macOS')
    if a.output.suffix != '.mlpackage' or a.output.exists(): raise SystemExit('Specify an unused .mlpackage path')
    verify_git_blob(a.keras,EYE_BLOB)
    import tensorflow as tf
    import coremltools as ct
    model = tf.keras.models.load_model(a.keras,compile=False)
    inputs = {x.name.split(':')[0]: tuple(int(v) if v is not None else 1 for v in x.shape) for x in model.inputs}
    if inputs != SHAPES or len(model.outputs) != 1: raise ValueError(f'Unexpected model signature: {inputs}')
    converted = ct.convert(model,source='tensorflow',inputs=[ct.TensorType(name=k,shape=v) for k,v in SHAPES.items()],
        convert_to='mlprogram',compute_precision=ct.precision.FLOAT32,minimum_deployment_target=ct.target.macOS15)
    spec = converted.get_spec().description
    if len(spec.output) != 1: raise ValueError('Expected exactly one output')
    output = spec.output[0].name
    rng = np.random.default_rng(42); errors = []; timings = []
    for i in range(24):
        image = np.full(SHAPES['image'],i/24,dtype=np.float32) if i<8 else rng.random(SHAPES['image'],dtype=np.float32)
        sample = dict(image=image,head_vector=np.array([[.1,-.2,.9]],np.float32),face_origin_3d=np.array([[1.,-2.,45.]],np.float32))
        reference = check_output(model(sample,training=False).numpy())
        start = time.perf_counter(); pred = check_output(converted.predict(sample)[output]);timings.append((time.perf_counter()-start)*1000)
        errors.append(float(np.max(np.abs(reference-pred))))
    if max(errors) > .001: raise SystemExit(f'Parity FAILED: {max(errors)} > .001')
    a.output.parent.mkdir(parents=True,exist_ok=True)
    with tempfile.TemporaryDirectory(dir=a.output.parent) as tmp:
        candidate=Path(tmp)/'candidate.mlpackage'
        converted.save(str(candidate));shutil.move(str(candidate),str(a.output))
    print(json.dumps({'samples':len(errors),'max_abs_diff':max(errors),'median_prediction_ms':float(np.median(timings[1:])),
        'output_name':output,'note':'Synthetic tensor parity only; real image preprocessing and accuracy are unverified.'}))

if __name__ == '__main__': main()
