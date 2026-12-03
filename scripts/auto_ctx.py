#!/usr/bin/env python3
"""Pick the largest context length that keeps the server within a share of this machine's RAM.

Prints one integer (a multiple of 256). Used by ./serve when no --ctx is given.

    auto_ctx.py model.gguf --gguf-py <llama.cpp>/gguf-py --mem-kb 7837000 --pct 80

The estimate: budget = pct * RAM - model file size - overhead; context = budget / KV bytes per token.
KV bytes per token come from the GGUF header: only the full-attention layers keep a KV cache, so a
hybrid model (linear attention in most layers) costs much less per token than its size suggests.
The overhead (default 1536 MiB) is calibrated on a 9B run where 4k context used 48 % of 7.8 GiB.
"""
import argparse
import sys
from pathlib import Path

MIB = 1024 * 1024


def main() -> None:
    p = argparse.ArgumentParser()
    p.add_argument("model")
    p.add_argument("--gguf-py", required=True, help="a gguf-py directory from the pinned fork")
    p.add_argument("--mem-kb", type=int, required=True, help="RAM in kB (MemTotal or the cgroup limit)")
    p.add_argument("--pct", type=float, required=True, help="share of RAM to use, e.g. 80")
    p.add_argument("--kv-factor", type=float, default=1.0, help="cache size vs f16: 1.0, 0.57 (kv8), 0.38 (kv6), 0.32 (kv5)")
    p.add_argument("--overhead-mib", type=float, default=1536, help="RAM besides weights and KV cache, MiB")
    p.add_argument("--floor", type=int, default=4096, help="never go below this (the default context)")
    p.add_argument("--cap", type=int, default=32768, help="never go above this without an explicit --ctx")
    a = p.parse_args()

    sys.path.insert(0, a.gguf_py)
    from gguf import GGUFReader

    reader = GGUFReader(a.model)

    def field(key):
        f = reader.fields.get(key)
        return None if f is None else f.contents()

    arch = field("general.architecture")
    if not arch:
        raise SystemExit("no general.architecture in the model file")

    layers = field(f"{arch}.block_count")
    kv_heads = field(f"{arch}.attention.head_count_kv")
    key_len = field(f"{arch}.attention.key_length")
    val_len = field(f"{arch}.attention.value_length")
    max_ctx = field(f"{arch}.context_length") or a.floor
    interval = field(f"{arch}.full_attention_interval")
    if not (layers and kv_heads and key_len and val_len):
        raise SystemExit("model header lacks the attention fields needed for the estimate")

    # per-layer kv heads (llama.cpp writes an array for hybrid models: 0 on recurrent layers)
    if isinstance(kv_heads, list):
        heads_per_layer = list(kv_heads)
    else:
        full = layers // interval if interval else layers
        heads_per_layer = [kv_heads] * full + [0] * (layers - full)
    bytes_per_token = sum(h * (key_len + val_len) * 2 for h in heads_per_layer)  # 2 bytes: f16
    bytes_per_token *= a.kv_factor

    model_bytes = Path(a.model).stat().st_size
    budget = a.mem_kb * 1024 * a.pct / 100 - model_bytes - a.overhead_mib * MIB
    if bytes_per_token <= 0 or budget <= 0:
        print(a.floor)
        return
    ctx = int(budget // bytes_per_token)
    ctx = min(ctx, int(max_ctx), a.cap)
    ctx = max(a.floor, ctx // 256 * 256)
    print(ctx)


if __name__ == "__main__":
    main()
