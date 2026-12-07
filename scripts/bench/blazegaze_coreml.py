"""Convert the pretrained network and measure Python-to-Core ML inference."""
import argparse
import time

import coremltools as ct
import numpy as np
import tensorflow as tf

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("weights")
parser.add_argument("output")
args = parser.parse_args()
model = tf.keras.models.load_model(args.weights, compile=False)
specs = [tf.TensorSpec([1, *tensor.shape[1:]], tf.float32, name=tensor.name)
         for tensor in model.inputs]
print([(spec.name, spec.shape) for spec in specs], flush=True)

@tf.function(input_signature=specs)
def predict(*inputs):
    return model(list(inputs), training=False)

core = ct.convert(
    [predict.get_concrete_function()], source="tensorflow",
    inputs=[ct.TensorType(name=spec.name, shape=tuple(spec.shape)) for spec in specs],
    convert_to="mlprogram", compute_precision=ct.precision.FLOAT32,
    minimum_deployment_target=ct.target.macOS14,
)
core.save(args.output)
rng = np.random.default_rng(42)
inputs = {spec.name: rng.random(spec.shape, dtype=np.float32) for spec in specs}
inputs["head_vector"][:] = [0.1, -0.2, 0.9]
inputs["face_origin_3d"][:] = [-50, 30, 400]
expected = np.asarray(predict(*(inputs[spec.name] for spec in specs)))
actual = np.asarray(next(iter(core.predict(inputs).values())))
difference = float(np.max(np.abs(expected - actual)))
if expected.shape != actual.shape or difference > 0.001:
    raise RuntimeError(f"Parity gate failed: {expected.shape} vs {actual.shape}, delta {difference}")
print(f"Maximum absolute prediction difference: {difference:.8f}", flush=True)

def time_calls(callback):
    for _ in range(10):
        callback()
    samples = []
    for _ in range(100):
        start = time.perf_counter_ns()
        callback()
        samples.append((time.perf_counter_ns() - start) / 1e6)
    return np.percentile(samples, [50, 95])

tensors = [tf.convert_to_tensor(inputs[spec.name]) for spec in specs]
for name, fn in (
    ("TensorFlow", lambda: predict(*tensors).numpy()),
    ("Core ML", lambda: core.predict(inputs))
):
    median, p95 = time_calls(fn)
    print(f"{name}: median {median:.2f} ms, p95 {p95:.2f} ms", flush=True)
