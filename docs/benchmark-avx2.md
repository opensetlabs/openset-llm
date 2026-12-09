# AVX2-only benchmark results

Measured generation throughput of openset-llm against PrismML's llama.cpp fork and ik_llama.cpp on AVX2-only hardware (no AVX-512).

## Hardware

| Item | Value |
|------|-------|
| Server | KVM VM |
| Kernel | Linux 6.8.0-151-generic x86_64 |
| CPU | Intel Xeon E5-2620 v3 @ 2.40 GHz (Haswell) |
| Cores / threads | 12 cores, 1 thread/core, 1 socket (12 logical CPUs) |
| RAM | 47 GiB total, 43 GiB available |
| ISA | AVX2 only — **no AVX-512 VNNI/VBMI** |
| Root disk | /dev/sda1, 1.5 TiB |

## Engines tested

All three engines built from source at pinned commits and served the same ternary 27B model (PrismML Bonsai-2-27B with an unsloth MTP head grafted on) at 5.8 GB.

| Engine | Commit | Binary |
|--------|--------|--------|
| openset-llm | `8732da8` (tag v0.3.5) | `llama-server` |
| PrismML llama.cpp | `6447906bf96c1a023980d3453fb59daa6af3bb23` | `llama-server` |
| ik_llama.cpp | `c260cbde5766408a4a52f882407100d0d6843ca4` | `llama-bench` only (no `llama-server` target at this commit) |

## Methodology

- All prompts: temperature=0 (greedy), max_tokens=256 (except P3, which generated 129 before stopping), non-streaming, OpenAI-compatible `/v1/chat/completions`.
- Each engine served the same grafted `model.gguf` at 12 threads, 4096 context.
- Speculative decoding was off for openset-llm (no AVX-512 VNNI on this CPU).
- Background load: other jobs were running on the machine during the runs (`nim_gen.py` and `gmail-automator` at <3% CPU combined; neo4j stopped before the final runs), so the absolute tok/s are a lower bound.

## Results

### openset-llm (AVX2 256-bit kernels, speculation off)

| Prompt | Prompt tokens | Gen tokens | Wall time | tok/s |
|--------|--------------|------------|-----------|-------|
| P1 — speculative decoding explanation | 27 | 256 | 90.98s | 2.81 |
| P2 — fibonacci code + memoization | 55 | 256 | 95.18s | 2.69 |
| P3 — 25× repeated pangram | 512 | 129 | 115.52s | 1.12 |

### PrismML llama.cpp (vanilla fork)

| Prompt | Prompt tokens | Gen tokens | Wall time | tok/s |
|--------|--------------|------------|-----------|-------|
| P1 — speculative decoding explanation | 67 | 256 | 181.01s | 1.41 |
| P2 — fibonacci code + memoization | 95 | 256 | 170.14s | 1.50 |
| P3 — 25× repeated pangram | 512 | — | TIMEOUT (>300s) | — |

### ik_llama.cpp

Not benchmarkable. `llama-bench` hangs on loading the 5.8 GB ternary model (>18 minutes, no output), and this commit has no `llama-server` binary target (only static libraries).

## Speed ratio (openset-llm vs PrismML)

| Prompt | Ratio |
|--------|-------|
| P1 | 1.99× |
| P2 | 1.79× |
| Overall | ~1.8–1.9× |

## Comparison to README claims

The README's headline 4–6× advantage numbers are measured on AVX-512 VNNI+VBMI hardware (Ice Lake, Zen 4/5), where openset-llm reaches 17–36 tok/s. On AVX2-only hardware, the custom ternary matmul kernels still provide a measurable ~1.8× edge over the vanilla PrismML fork, but the full speed-up requires AVX-512. This is consistent with the README's CPU table: AVX2-only CPUs get the 256-bit kernels at ~0.7× of the AVX-512 path's plain decoding speed, and speculative decoding is off by default on non-AVX-512-VNNI CPUs.

## Files

- Full detail: https://gist.github.com/instax-dutta/c07799e630953e32d9aee343c6f4b29c
