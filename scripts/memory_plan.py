#!/usr/bin/env python3
"""Estimate and plan VRAM use for openset-llm's memory modes.

Modes: ram (CPU only), shared (offload as many trailing layers as fit, KV and
recurrent state of those layers included) and vram (all layers + output layer;
fail if they do not fit). The script reads the GGUF header directly, so it has
no dependency on gguf-py and works with every installed model.

    python scripts/memory_plan.py --model MODEL --mode shared --ctx 4096 \
        --server /path/to/llama-server --format json
"""
import argparse
import json
import math
import os
import re
import struct
import subprocess
import sys

# ggml quantization type -> (elements per block, bytes per block)
QUANT_SIZES = {
    0: (1, 4), 1: (1, 2), 2: (32, 18), 3: (32, 20), 6: (32, 22), 7: (32, 24),
    8: (32, 34), 9: (32, 40), 10: (256, 84), 11: (256, 110), 12: (256, 144),
    13: (256, 176), 14: (256, 210), 15: (256, 292), 16: (256, 66),
    17: (256, 74), 18: (256, 98), 19: (256, 50), 20: (32, 18), 21: (256, 110),
    22: (256, 82), 23: (256, 136), 24: (1, 1), 25: (1, 2), 26: (1, 4),
    27: (1, 8), 28: (1, 8), 29: (256, 56), 30: (1, 2), 34: (256, 54),
    35: (256, 66), 39: (32, 17), 40: (64, 36), 41: (128, 18), 42: (64, 18),
    142: (128, 34), 143: (128, 28),
}
KV_FACTORS = {1.0: "f16", 0.575: "kv8", 0.38: "kv6", 0.32: "kv5"}

_SCALAR = {0: "<B", 1: "<b", 2: "<H", 3: "<h", 4: "<I", 5: "<i", 6: "<f",
           7: "<?", 10: "<Q", 11: "<q", 12: "<d"}


class GGUF:
    def __init__(self, path):
        self.path = path
        with open(path, "rb") as f:
            if f.read(4) != b"GGUF":
                raise ValueError(f"not a GGUF file: {path}")
            self.version = self._u32(f)
            if self.version not in (1, 2, 3):
                raise ValueError(f"unsupported GGUF version {self.version}")
            read_count = self._u32 if self.version == 1 else self._u64
            self.tensors = []
            self.fields = {}
            kw = {}

            def u32():
                return self._u32(f)

            def u64():
                return self._u64(f)

            def rstr():
                n = read_count(f)
                return f.read(n).decode("utf-8", "replace")

            def value(vtype):
                if vtype == 8:
                    return rstr()
                if vtype == 9:
                    sub = u32()
                    n = read_count(f)
                    return [value(sub) for _ in range(n)]
                fmt = _SCALAR.get(vtype)
                if fmt is None:
                    raise ValueError(f"unknown GGUF value type {vtype}")
                size = struct.calcsize(fmt)
                return struct.unpack(fmt, f.read(size))[0]

            n_tensors = read_count(f)
            n_kv = read_count(f)
            for _ in range(n_kv):
                key = rstr()
                vtype = u32()
                val = value(vtype)
                if key in ("general.architecture", "general.alignment") or any(
                    key.startswith(p) for p in ("qwen35.", "llama.", "qwen3", "prism.")
                ) or key.endswith(".block_count") or key.endswith(".embedding_length"):
                    kw[key] = val
            for _ in range(n_tensors):
                name = rstr()
                nd = u32()
                dims = [read_count(f) for _ in range(nd)]
                ttype = u32()
                offset = u64()
                self.tensors.append((name, dims, ttype, offset))
        self.kv = kw

    @staticmethod
    def _u32(f):
        return struct.unpack("<I", f.read(4))[0]

    @staticmethod
    def _u64(f):
        return struct.unpack("<Q", f.read(8))[0]


def tensor_bytes(dims, ttype):
    if ttype not in QUANT_SIZES:
        raise ValueError(f"unknown ggml tensor type {ttype}")
    block, size = QUANT_SIZES[ttype]
    ne = 1
    for d in dims:
        ne *= int(d)
    return (ne // block) * size


def read_model(path):
    g = GGUF(path)
    fields = g.kv
    arch = fields.get("general.architecture", "qwen35")
    if isinstance(arch, bytes):
        arch = arch.decode()

    def get(suffix, default=None):
        return fields.get(f"{arch}.{suffix}", fields.get(suffix, default))

    n_layer = int(get("block_count", 0))
    if n_layer <= 0:
        raise ValueError("model has no block_count metadata")
    nextn_layers = int(get("nextn_predict_layers", 0) or 0)
    n_trunk = n_layer - nextn_layers
    if n_trunk <= 0:
        raise ValueError(f"invalid nextn_predict_layers {nextn_layers} for {n_layer} blocks")
    n_head = int(get("attention.head_count", 0))
    n_head_kv = int(get("attention.head_count_kv", n_head))
    key_len = int(get("attention.key_length", 0)) or (
        int(get("embedding_length", 0)) // n_head if n_head else 0)
    val_len = int(get("attention.value_length", 0)) or key_len
    n_ctx_train = int(get("context_length", 0))
    embedding = int(get("embedding_length", 0))
    state_size = int(get("ssm.state_size", 0))
    inner_size = int(get("ssm.inner_size", 0))
    tied = bool(fields.get("prism.hadamard.tied_output", False))

    layer_bytes = {}
    layer_tensors = {}
    top = {}
    for name, dims, ttype, _off in g.tensors:
        try:
            nb = tensor_bytes(dims, ttype)
        except ValueError:
            nb = 0
        if name.startswith("blk."):
            parts = name.split(".", 2)
            try:
                il = int(parts[1])
            except (ValueError, IndexError):
                continue
            layer_bytes[il] = layer_bytes.get(il, 0) + nb
            layer_tensors.setdefault(il, []).append(name)
        else:
            top[name] = top.get(name, 0) + nb

    full_layers = set()
    recurrent_layers = set()
    for il in range(n_layer):
        names = layer_tensors.get(il, [])
        if any(".ssm_" in n for n in names):
            recurrent_layers.add(il)
        elif names:
            full_layers.add(il)

    token_bytes = top.get("token_embd.weight", 0)
    output_bytes = top.get("output.weight", 0)
    if output_bytes == 0 and (tied or "output.weight" not in top):
        # tied output uses the token embedding matrix when the output layer is offloaded
        output_bytes = token_bytes
    output_bytes += top.get("output_norm.weight", 0)

    return {
        "arch": arch, "n_layer": n_layer, "n_trunk": n_trunk,
        "nextn_layers": nextn_layers, "n_head": n_head, "n_head_kv": n_head_kv,
        "key_len": key_len, "val_len": val_len, "n_ctx_train": n_ctx_train,
        "embedding": embedding, "state_size": state_size, "inner_size": inner_size,
        "layer_bytes": layer_bytes, "full_layers": full_layers,
        "recurrent_layers": recurrent_layers, "token_bytes": token_bytes,
        "output_bytes": output_bytes, "top": top,
        "total_bytes": sum(layer_bytes.values()) + sum(top.values()),
    }


def kv_type_factor(kv):
    if not kv:
        return 1.0, "f16"
    kv = str(kv).lower()
    if kv in ("kv8", "q8", "8"):
        return 0.575, "kv8"
    if kv in ("kv6", "6"):
        return 0.38, "kv6"
    if kv in ("kv5", "5"):
        return 0.32, "kv5"
    return 1.0, "f16"


def find_devices(server):
    if not server or not os.path.isfile(server):
        raise RuntimeError(f"llama-server not found: {server}")
    try:
        r = subprocess.run([server, "--list-devices"], capture_output=True, text=True,
                           timeout=30, env=os.environ.copy())
    except (OSError, subprocess.SubprocessError) as exc:
        raise RuntimeError(f"could not list devices: {exc}")
    text = (r.stdout or "") + "\n" + (r.stderr or "")
    devs = []
    for line in text.splitlines():
        m = re.match(r"\s*([A-Za-z][\w.-]*\d+):\s*(.*?)\s*\(\s*(\d+)\s*MiB,\s*(\d+)\s*MiB free\)", line)
        if not m:
            continue
        token, desc, total, free = m.group(1), m.group(2), int(m.group(3)), int(m.group(4))
        devs.append({"id": token, "name": desc, "total_mib": total, "free_mib": free})
    if not devs:
        raise RuntimeError("no GPU device found in llama-server --list-devices output")
    devs.sort(key=lambda d: (-d["free_mib"], d["id"]))
    return devs


def build_plan(model, mode, ctx, multi=1, ngl=None, vram_mb=None, server=None,
               reserve_mib=256.0, compute_override=None, kv=None, device=None,
               spec_depth=0):
    m = read_model(model)
    n_layer = m["n_layer"]
    n_trunk = m["n_trunk"]
    full_ngl = n_layer + 1
    spec_depth = max(0, int(spec_depth or 0))
    spec_note = None
    if spec_depth > 0 and m["nextn_layers"] <= 0:
        spec_note = "model has no MTP layer: speculation stays off"
        spec_depth = 0
    kv_factor, kv_name = kv_type_factor(kv)
    kv_total = 0.0
    rs_total = 0.0
    r_per_layer = 0.0
    if m["state_size"] and m["inner_size"]:
        r_per_layer = (m["state_size"] * m["inner_size"] * 4 + m["inner_size"] * 24 + 32768) / (1024.0 * 1024.0)
    for il in m["full_layers"]:
        kv_total += ctx * m["n_head_kv"] * (m["key_len"] + m["val_len"]) * 2.0 * kv_factor / (1024.0 * 1024.0)
    for _il in m["recurrent_layers"]:
        rs_total += r_per_layer
    model_mib = m["total_bytes"] / (1024.0 * 1024.0)
    compute_mib = float(compute_override) if compute_override is not None else max(64.0, 0.04 * model_mib)

    base = {
        "mode": mode, "model": os.path.abspath(model), "model_name": os.path.basename(model),
        "ctx": ctx, "multi": multi, "n_layer": n_layer, "n_trunk": n_trunk,
        "nextn_layers": m["nextn_layers"], "full_ngl": full_ngl,
        "spec_depth": spec_depth,
        "model_mib": round(model_mib, 1), "kv_type": kv_name, "compute_mib": round(compute_mib, 1),
        "weights_total_mib": round(model_mib, 1),
        "output_layer_mib": round(m["output_bytes"] / (1024.0 * 1024.0), 1),
        "warnings": ([spec_note] if spec_note else []), "device": None, "devices": [],
    }

    if mode == "ram":
        base.update({"ok": True, "ngl": 0, "device": "none",
                     "layers_offloaded": 0, "total_gpu_mib": 0.0,
                     "weights_gpu_mib": 0.0, "kv_gpu_mib": 0.0, "rs_gpu_mib": 0.0})
        return base

    if multi and multi > 1:
        return {**base, "ok": False, "ngl": 0,
                "error": "--multi is supported only with --memory ram (GPU modes run a single stream)"}
    if ctx <= 0:
        return {**base, "ok": False, "ngl": 0, "error": "--ctx must be positive for GPU memory modes"}

    try:
        devices = find_devices(server)
    except RuntimeError as exc:
        return {**base, "ok": False, "ngl": 0, "error": str(exc)}
    if device:
        chosen = next((d for d in devices if d["id"] == device), None)
        if chosen is None:
            return {**base, "ok": False, "ngl": 0,
                    "error": f"device {device!r} not found (available: {', '.join(d['id'] for d in devices)})"}
    else:
        chosen = devices[0]
    base["devices"] = devices
    base["device"] = chosen["id"]
    base["device_name"] = chosen["name"]
    base["device_total_mib"] = chosen["total_mib"]
    base["device_free_mib"] = chosen["free_mib"]
    base["reserve_mib"] = 0.0 if vram_mb is not None else float(reserve_mib)
    budget = float(vram_mb) if vram_mb is not None else chosen["free_mib"] - float(reserve_mib)
    base["budget_mib"] = round(budget, 1)
    if budget <= 0:
        return {**base, "ok": False, "ngl": 0,
                "error": f"no usable VRAM budget (free {chosen['free_mib']} MiB, reserve {reserve_mib} MiB)"}

    def cost(n):
        if n <= 0:
            return {"ngl": 0, "blocks": [], "weights": 0.0, "kv": 0.0, "rs": 0.0,
                    "compute": 0.0, "total": 0.0, "full_layers": 0, "recurrent_layers": 0,
                    "start": n_layer, "count": 0}
        nrep = min(max(n - 1, 0), n_layer)
        start = n_layer - nrep
        # A grafted MTP block is only loaded when speculative decoding uses it.
        limit = n_layer if spec_depth > 0 else n_trunk
        blocks = [i for i in range(start, n_layer) if i < limit]
        weights = sum(m["layer_bytes"].get(i, 0) for i in blocks) + m["output_bytes"]
        kv_layers = [i for i in blocks if i in m["full_layers"]]
        rec_layers = [i for i in blocks if i in m["recurrent_layers"]]
        kv_mib = len(kv_layers) * (kv_total / max(1, len(m["full_layers"])))
        rs_mib = len(rec_layers) * r_per_layer * (1 + spec_depth)
        w_mib = weights / (1024.0 * 1024.0)
        total = w_mib + kv_mib + rs_mib + compute_mib
        return {"ngl": n, "blocks": blocks, "weights": w_mib, "kv": kv_mib, "rs": rs_mib,
                "compute": compute_mib, "total": total, "full_layers": len(kv_layers),
                "recurrent_layers": len(rec_layers), "start": start, "count": len(blocks)}

    def pick(c):
        return {
            "ngl": c["ngl"], "layers_offloaded": c["ngl"],
            "repeating_layers_on_gpu": c.get("count", 0),
            "first_gpu_layer": c.get("start", n_layer),
            "output_layer_on_gpu": c["ngl"] >= 1,
            "weights_gpu_mib": round(c["weights"], 1),
            "kv_gpu_mib": round(c["kv"], 1),
            "rs_gpu_mib": round(c["rs"], 1),
            "compute_mib": round(c["compute"], 1),
            "total_gpu_mib": round(c["total"], 1),
            "headroom_mib": round(budget - c["total"], 1),
            "kv_layers_on_gpu": c["full_layers"],
            "recurrent_layers_on_gpu": c["recurrent_layers"],
        }

    full_c = cost(full_ngl)
    base["full_gpu_mib"] = round(full_c["total"], 1)
    base["full_fits"] = full_c["total"] <= budget

    if ngl is not None:
        if ngl < 0 or ngl > full_ngl:
            return {**base, "ok": False, "ngl": 0,
                    "error": f"--ngl must be between 0 and {full_ngl} (got {ngl})"}
        c = cost(ngl)
        if ngl == 0:
            base["warnings"].append("ngl=0: running on CPU/RAM only")
            return {**base, "ok": True, **pick(c)}
        if c["total"] > budget:
            return {**base, "ok": False, **pick(c),
                    "error": (f"ngl={ngl} needs {c['total']:.0f} MiB on {chosen['id']} "
                              f"but budget is {budget:.0f} MiB (weights {c['weights']:.0f} + "
                              f"KV {c['kv']:.0f} + recurrent {c['rs']:.0f} + compute {c['compute']:.0f})")}
        if mode == "vram" and ngl != full_ngl:
            return {**base, "ok": False, **pick(c),
                    "error": (f"vram mode requires all {full_ngl} layers on the GPU (got --ngl {ngl}); "
                              "use shared mode for partial offload")}
        return {**base, "ok": True, **pick(c)}

    if mode == "vram":
        if not base["full_fits"]:
            return {**base, "ok": False, **pick(full_c),
                    "error": (f"vram mode needs {full_c['total']:.0f} MiB on {chosen['id']} "
                              f"but only {budget:.0f} MiB is available (weights {full_c['weights']:.0f} + "
                              f"KV {full_c['kv']:.0f} + recurrent {full_c['rs']:.0f} + "
                              f"compute {full_c['compute']:.0f}); use --memory shared, a smaller --ctx, "
                              "or a smaller model")}
        return {**base, "ok": True, **pick(full_c)}

    # shared: largest ngl that fits
    best = None
    for n in range(1, full_ngl + 1):
        c = cost(n)
        if c["total"] <= budget:
            best = c
    if best is None:
        base["warnings"].append("no layer fits in the VRAM budget: running on CPU/RAM only")
        return {**base, "ok": True, **pick(cost(0))}
    return {**base, "ok": True, **pick(best)}


def format_text(p):
    if not p.get("ok"):
        return (f"error: {p.get('error', 'memory plan failed')}\n"
                f"  model: {p.get('model')} | mode: {p.get('mode')} | ctx: {p.get('ctx')}")
    lines = []
    if p["mode"] == "ram":
        return (f"memory: ram (CPU only) | model {p['model_name']} | ctx {p['ctx']} | "
                f"weights ~{p['weights_total_mib']:.0f} MiB in RAM")
    lines.append(f"memory: {p['mode']} on {p['device']} | budget {p['budget_mib']:.0f} MiB "
                 f"(free {p['device_free_mib']} MiB, reserve {p['reserve_mib']:.0f} MiB)")
    lines.append(f"  layers on GPU: {p['ngl']}/{p['full_ngl']} "
                 f"(weights {p['weights_gpu_mib']:.0f} + KV {p['kv_gpu_mib']:.0f} + "
                 f"recurrent {p['rs_gpu_mib']:.0f} + compute {p['compute_mib']:.0f} = "
                 f"{p['total_gpu_mib']:.0f} MiB, headroom {p['headroom_mib']:.0f} MiB)")
    for w in p.get("warnings", []):
        lines.append(f"  note: {w}")
    return "\n".join(lines)


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--model", required=True)
    ap.add_argument("--mode", choices=("ram", "shared", "vram"), default="ram")
    ap.add_argument("--ctx", type=int, default=4096)
    ap.add_argument("--multi", type=int, default=1)
    ap.add_argument("--ngl", type=int, default=None)
    ap.add_argument("--vram-mb", type=int, default=None)
    ap.add_argument("--reserve-mb", type=float, default=256.0)
    ap.add_argument("--server", default=None)
    ap.add_argument("--device", default=None)
    ap.add_argument("--kv", default="f16")
    ap.add_argument("--spec-depth", type=int, default=0)
    ap.add_argument("--compute-mib", type=float, default=None)
    ap.add_argument("--format", choices=("text", "json", "env"), default="text")
    a = ap.parse_args()
    try:
        plan = build_plan(a.model, a.mode, a.ctx, a.multi, a.ngl, a.vram_mb, a.server,
                          a.reserve_mb, a.compute_mib, a.kv, a.device, a.spec_depth)
    except Exception as exc:  # noqa: BLE001 - CLI boundary
        plan = {"ok": False, "error": str(exc), "mode": a.mode, "model": a.model, "ctx": a.ctx}

    if a.format == "json":
        print(json.dumps(plan, indent=2))
    elif a.format == "env":
        if plan.get("ok"):
            print(f"OPENSET_PLAN_NGL={int(plan.get('ngl', 0))}")
            print(f"OPENSET_PLAN_DEVICE={plan.get('device', 'none')}")
            print(f"OPENSET_PLAN_TOTAL_MIB={plan.get('total_gpu_mib', 0)}")
            print(f"OPENSET_PLAN_FULL_NGL={int(plan.get('full_ngl', 0))}")
            print(f"OPENSET_PLAN_NEXTN_LAYERS={int(plan.get('nextn_layers', 0))}")
            print(f"OPENSET_PLAN_SPEC_DEPTH={int(plan.get('spec_depth', 0))}")
            print(f"OPENSET_PLAN_LAYERS_OFFLOADED={int(plan.get('layers_offloaded', 0))}")
            if plan.get("mode") != "ram":
                print("OPENSET_PLAN_DETAIL=" + format_text(plan).replace("\n", " | "))
            for w in plan.get("warnings", []):
                print(f"warning: {w}", file=sys.stderr)
        else:
            print(f"error: {plan.get('error', 'memory plan failed')}", file=sys.stderr)
    else:
        out = format_text(plan)
        print(out, file=sys.stdout if plan.get("ok") else sys.stderr)
    return 0 if plan.get("ok") else 2


if __name__ == "__main__":
    sys.exit(main())
