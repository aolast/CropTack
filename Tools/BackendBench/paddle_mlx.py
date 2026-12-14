"""MLX GPU adapter for exactly the two PP-OCRv6 exports pinned in Tools/models.sha256."""
import hashlib
from pathlib import Path

import mlx.core as mx
import numpy as np
import onnx
from onnx import helper, numpy_helper


def load(name, half=False):
    path = Path(f".build/ocr/{name}.onnx")
    hashes = dict(reversed(line.split()) for line in Path("Tools/models.sha256").read_text().splitlines() if line.strip())
    with path.open("rb") as model:
        digest = hashlib.file_digest(model, "sha256").hexdigest()
    if digest != hashes[path.name]:
        raise ValueError(f"Unsupported model {path}")
    graph = onnx.load(path).graph
    nodes = [(n.op_type, tuple(n.input), n.output[0],
              {a.name: helper.get_attribute_value(a) for a in n.attribute}) for n in graph.node]
    dtype = mx.float16 if half else mx.float32
    weights = {}
    for item in graph.initializer:
        v = numpy_helper.to_array(item)
        # Integer shape arithmetic and Resize factors are static during tracing.
        weights[item.name] = v if v.dtype.kind == 'i' else mx.array(v, dtype)
    for op, names, _, _ in nodes:
        if op in ("Conv", "ConvTranspose"):
            axes = (0, 2, 3, 1) if op == "Conv" else (1, 2, 3, 0)
            weights[names[1]] = mx.contiguous(weights[names[1]].transpose(axes))
        if op == "Resize" and isinstance(weights[names[2]], mx.array):
            weights[names[2]] = tuple(map(int, weights[names[2]].tolist()))
    mx.eval(*[x for x in weights.values() if isinstance(x, mx.array)])
    input_name, output_name = graph.input[0].name, graph.output[0].name

    @mx.compile
    def predict(image):
        tensors = {**weights, input_name: image.astype(dtype)}
        for op, inputs, output, attrs in nodes:
            tensors[output] = apply(op, attrs, *(tensors[key] for key in inputs))
        return mx.contiguous(tensors[output].astype(mx.float32))
    return predict


def apply(op, a, x, *args):
    if op == "Identity": return x
    if op == "Add": return x + args[0]
    if op == "Sub": return x - args[0]
    if op == "Mul": return x * args[0]
    if op == "Div": return x / args[0]
    if op == "Pow": return x ** args[0]
    if op == "Sqrt": return mx.sqrt(x)
    if op == "Erf": return mx.erf(x)
    if op == "MatMul": return x @ args[0]
    if op == "Relu": return mx.maximum(x, 0)
    if op == "Sigmoid": return mx.sigmoid(x)
    if op == "HardSigmoid": return mx.clip(x * a["alpha"] + a["beta"], 0, 1)
    if op == "Softmax": return mx.softmax(x, axis=a["axis"], precise=True)
    # Half precision reductions produced non-finite detection maps on a padded line.
    if op in ("GlobalAveragePool", "ReduceMean"):
        axes = tuple(a.get("axes", (2, 3)))
        return mx.mean(x.astype(mx.float32), axis=axes, keepdims=True).astype(x.dtype)
    if op == "BatchNormalization":
        scale, bias, mean, var = [v.reshape(1, -1, 1, 1) for v in args]
        return (x - mean) * (scale * mx.rsqrt(var + a["epsilon"])) + bias
    if op in ("Conv", "ConvTranspose"):
        conv = mx.conv2d if op == "Conv" else mx.conv_transpose2d
        if a.get("auto_pad") == b"SAME_UPPER":
            x = mx.pad(x, [(0, 0), (0, 0), (0, 1), (0, 1)])
        y = conv(x.transpose(0, 2, 3, 1), args[0], stride=tuple(a["strides"]),
                 padding=tuple(a.get("pads", [0, 0])[:2]),
                 dilation=tuple(a["dilations"]), groups=a["group"])
        if len(args) == 2: y = y + args[1]
        return y.transpose(0, 3, 1, 2)
    if op == "MaxPool":
        p = mx.pad(x, [(0, 0), (0, 0), (0, 1), (0, 1)], constant_values=-float("inf"))
        y = mx.maximum(p[:, :, 1:], p[:, :, :-1])
        return mx.maximum(y[:, :, :, 1:], y[:, :, :, :-1])
    if op == "AveragePool":
        n, c, h, w = x.shape
        return x.reshape(n, c, h // 3, 3, w // 2, 2).mean(axis=(3, 5))
    if op == "Resize":
        return mx.repeat(mx.repeat(x, args[1][2], axis=2), args[1][3], axis=3)
    if op == "Shape": return np.array(x.shape, dtype=np.int64)
    if op == "Reshape":
        return x.reshape(tuple(int(n) if n else x.shape[i] for i, n in enumerate(args[0])))
    if op == "Slice":
        assert args[2].tolist() == [0] and (len(args) == 3 or args[3].tolist() == [1])
        return x[int(args[0][0]):int(args[1][0])]
    if op == "Squeeze": return x.squeeze(axis=a["axes"][0])
    if op == "Unsqueeze": return np.expand_dims(x, a["axes"][0])
    if op == "Transpose": return x.transpose(tuple(a["perm"]))
    if op == "Concat":
        cat = mx.concatenate if isinstance(x, mx.array) else np.concatenate
        return cat([x, *args], axis=a["axis"])
    raise ValueError(op)
