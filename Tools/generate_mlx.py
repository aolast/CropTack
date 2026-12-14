"""Lower only the two pinned PP-OCRv6 small graphs to native MLX operations.

Convolutions stay NHWC. Fold static batch normalization into the preceding
filters, pack FP16 weights once and specialize transformer shape bookkeeping.
The exact hash guard is important: graph indices below are export-specific.
"""
import hashlib
from pathlib import Path

import numpy as np
import onnx
from onnx import helper, numpy_helper

root = Path(".build/ocr")
hashes = dict(reversed(line.split()) for line in Path("Tools/models.sha256").read_text().splitlines())
packed = bytearray()
weights = []


def dims(values):
    return "{" + ",".join(map(str, values)) + "}"


def pack(data):
    start = len(packed) // 2
    assert np.isfinite(data).all()
    packed.extend(data.astype("<f2").tobytes())
    weights.append(f"    w.emplace_back(ptr + {start}, Shape{dims(data.shape)}, float16);")
    return f"w[{len(weights)-1}]"


def lower(name):
    data = (root / f"{name}.onnx").read_bytes()
    if hashlib.sha256(data).hexdigest() != hashes[name + ".onnx"]:
        raise ValueError(f"Unsupported {name} graph. Review all specializations first.")
    graph = onnx.load_model_from_string(data).graph
    constants = {t.name: numpy_helper.to_array(t) for t in graph.initializer}
    values = {graph.input[0].name: "image"}
    body = [f"array {name}(const array& image, const Weights& w) {{"]
    rec = name == "rec"

    aliases = {n.output[0]: n.input[0] for n in graph.node if n.op_type == "Identity"}

    def value(key):
        while key in aliases:
            key = aliases[key]
        if key not in values:
            a = constants[key]
            if a.ndim == 4:
                a = a.transpose(0, 2, 3, 1)
            values[key] = pack(a)
        return values[key]

    skip = set()
    for i, node in enumerate(graph.node):
        if i in skip:
            continue
        op, inputs, out = node.op_type, node.input, node.output[0]
        a = {attr.name: helper.get_attribute_value(attr) for attr in node.attribute}
        # Eliminate the ONNX NCHW flatten/restore and QKV slice subgraphs.
        if op == "Div" and graph.node[i+1].op_type == "Erf":
            # GELU appears 26 times. Fuse only the pointwise chain, avoiding
            # specialized graph compilation for every new screenshot size.
            assert [n.op_type for n in graph.node[i:i+5]] == ["Div","Erf","Add","Mul","Mul"]
            assert np.allclose([constants[graph.node[i+j].input[1]].item() for j in (0,2,4)],
                               [np.sqrt(2), 1, 0.5])
            skip.update(range(i+1, i+5))
            out = graph.node[i+4].output[0]
            expr = f"gelu({value(inputs[0])})"
        elif rec and i == 327:
            expr = "squeeze(v317, 1)"
        elif rec and i == 472:
            expr = "expand_dims(v463, 1)"
        elif rec and i == 476:
            expr = "squeeze(v473, 1)"
        elif rec and i in (361, 424):
            expr = f"attention(v{i-21})"
        elif rec and i in (337, 377, 400, 440, 463):
            source = value(graph.node[i-8].input[0])
            scale = value(graph.node[i-1].input[1])
            eps = float(constants[graph.node[i-4].input[1]].item())
            expr = f"fast::layer_norm({source}, {scale}, {value(inputs[1])}, {eps}f)"
        elif rec and any(lo <= i < hi for lo, hi in (
            (318, 327), (328, 337), (341, 361), (367, 377), (390, 400),
            (404, 424), (430, 440), (453, 463), (464, 472), (474, 476)
        )):
            continue
        elif op in ("Identity", "BatchNormalization"):
            values[out] = value(inputs[0])
            continue
        elif op in ("Conv", "ConvTranspose"):
            x, filt = value(inputs[0]), constants[inputs[1]]
            bias = constants[inputs[2]] if len(inputs) > 2 else None
            nxt = graph.node[i+1]
            if nxt.op_type == "BatchNormalization":
                assert nxt.input[0] == out
                scale, offset, mean, var = [constants[t] for t in nxt.input[1:]]
                eps = next(attr.f for attr in nxt.attribute if attr.name == "epsilon")
                factor = scale / np.sqrt(var + eps)
                filt = filt * factor[:, None, None, None]
                bias = ((0 if bias is None else bias) - mean) * factor + offset
            if a.get("auto_pad") == b"SAME_UPPER":
                x = f"padEnd({x}, 0)"
            pads = dims(a.get("pads", [0, 0])[:2])
            trans = op == "ConvTranspose"
            if not trans and a["group"] == 1 and filt.shape[2:] == (1, 1) and a["strides"] == [1, 1]:
                # Pointwise convolution is a single affine projection in NHWC.
                if bias is None and nxt.op_type == "Add" and nxt.input[1] in constants:
                    bias = constants[nxt.input[1]].reshape(-1)
                    out = nxt.output[0]
                    skip.add(i+1)
                kernel = pack(filt[:, :, 0, 0].T)
                expr = f"addmm({pack(bias)}, {x}, {kernel})" if bias is not None else f"matmul({x}, {kernel})"
            else:
                kernel = pack(filt.transpose((1, 2, 3, 0) if trans else (0, 2, 3, 1)))
                fn = "conv_transpose2d" if trans else "conv2d"
                groups = "" if trans else ", " + str(a["group"])
                expr = f"{fn}({x}, {kernel}, {dims(a['strides'])}, {pads}, {dims(a['dilations'])}{groups})"
                if bias is not None:
                    expr += " + " + pack(bias)
        else:
            x = value(inputs[0])
            if op in ("Mul", "Add", "Div", "Sub"):
                symbol = {"Mul": "*", "Add": "+", "Div": "/", "Sub": "-"}[op]
                expr = f"{x} {symbol} {value(inputs[1])}"
            elif op == "Relu":
                expr = f"maximum({x}, array(0.f, float16))"
            elif op == "HardSigmoid":
                expr = f"clip({x} * {a['alpha']}f + 0.5f, array(0.f, float16), array(1.f, float16))"
            elif op in ("GlobalAveragePool", "ReduceMean"):
                assert a.get("axes", [2, 3]) == [2, 3]
                expr = f"astype(mean(astype({x}, float32), std::vector<int>{{1,2}}, true), float16)"
            elif op in ("Erf", "Sigmoid"):
                expr = f"{op.lower()}({x})"
            elif op == "Resize":
                k = int(constants[inputs[2]][2])
                expr = f"repeat(repeat({x}, {k}, 1), {k}, 2)"
            elif op == "Concat":
                expr = "concatenate({" + ",".join(map(value, inputs)) + "}, 3)"
            elif op in ("MaxPool", "AveragePool"):
                expr = f"{op}({x})"
            elif op == "MatMul":
                expr = f"matmul({x}, {value(inputs[1])})"
            elif op == "Softmax":
                expr = f"softmax({x}, -1, true)"
            else:
                raise ValueError((name, i, op))
        values[out] = f"v{i}"
        body.append(f"    auto v{i} = {expr};")
    body.append(f"    return {value(graph.output[0].name)};\n}}")
    return "\n".join(body)


graphs = [lower("det"), lower("rec")]
(root / "pp-mlx.bin").write_bytes(packed)
Path(".build/PPMLX.inc").write_text("\n".join([
    f"constexpr size_t weightBytes = {len(packed)};",
    "Weights unpack(const float16_t* ptr) {", "    Weights w;",
    f"    w.reserve({len(weights)});", *weights, "    return w;", "}", *graphs, ""
]))
