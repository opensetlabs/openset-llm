# CPU mode on a Mac (`./serve --cpu`)

On a Mac with Apple Silicon, `./serve` runs the model on the GPU through Metal. `./serve --cpu` is an opt-in
alternative that keeps the GPU out of it and runs the ternary weights on the CPU with a NEON kernel
(`kernels/ptq1-neon.inc`).

**It is slower than the default.** Use it when you need the GPU for something else, or to compare the two engines.
It is experimental and may be removed.

```sh
./serve --cpu            # CPU, speculative decoding 2 tokens ahead
./serve --cpu --no-spec  # CPU, plain decoding
./serve                  # the default: GPU (Metal), speculation 2 tokens ahead
```

Nothing extra is installed: the engine `./install.sh` builds on a Mac contains both paths.

## What to expect

Measured on an M2 with 16 GB (4 performance + 4 efficiency cores) with the default 27B model, greedy decoding,
2026-12-04. The other models were not measured in CPU mode.

| Mode | Decode tok/s |
|---|---|
| `./serve` (Metal, speculation 2 ahead; 12 prompts × 128 tokens) | 10.37 median |
| `./serve --no-spec` (Metal, plain; 12 prompts × 128 tokens) | 6.83 median |
| `./serve --no-spec` (Metal, plain; the same 6 prompts × 96 tokens as below) | 7.20 median [7.18–7.23] |
| `./serve --cpu` (NEON, speculation 2 ahead; 6 prompts × 96 tokens) | 5.43 median [4.12–6.92] |
| `./serve --cpu --no-spec` (NEON, plain; 6 prompts × 96 tokens) | 3.93 median [2.53–4.71] |
| the fork's own CPU kernel (`GGML_PTQ1_FAST=0`; 4 prompts × 64 tokens) | 2.86–2.90 |

- **Against Metal:** about half the speed. Plain decoding is 45 % slower on the same prompts (3.93 against 7.20),
  and with speculation 5.43 against Metal's 10.37 (different prompt sets).
- **Speculation helps on the CPU too:** 5.43 against 3.93 tok/s, with 56 of 76 drafted tokens accepted on the last
  prompt. So it is on by default, 2 tokens ahead; `--no-spec` turns it off. Six prompts is a small sample.
- **Against the fork's CPU kernel:** about 1.4× faster.
- **Run-to-run spread is wide.** The same build gave 4.8 tok/s at best in `llama-bench` and dipped under 3 when the
  machine was short of memory (see Memory).

Why the CPU is slower here:

- **Memory bandwidth.** The eight CPU cores together read memory at about 62 GB/s on the M2; the GPU reads the same
  weights at about 109 GB/s. Every token reads all 27 billion ternary weights once.
- **Only the performance cores help.** `serve` uses them alone (4 threads on an M2). With all eight cores the engine is
  slower (2.7 against 4.8 tok/s in `llama-bench`), because the efficiency cores hold up the work that is split evenly.
- **Checking drafts is expensive.** A 3-token check costs about 1.9× a single token and a 4-token check about 2.3×
  (400 and 470 ms against 208 ms), so drafting further than 2 ahead is unlikely to pay.

## Memory

- The kernel repacks the weights into a 2-bit layout when the server starts: about 6.3 GiB of RAM, against 5.5 GiB in
  the model file. The repack is redone at every start.
- While it repacks, the original file pages and the new copy are both in memory. The engine then hands the file pages
  back to macOS (`GGML_PTQ1_DROP=0` turns that off).
- On a 16 GB Mac with other applications open, this pushed the machine into swap during our runs and made speeds
  uneven. Close memory-heavy applications before using `--cpu`.

## What is not available

| Option | With `--cpu` on a Mac |
|---|---|
| `--multi` | refused: its batching needs the AVX-512 VBMI kernels |
| `--kv6`, `--kv5` | refused: they need the AVX-512 attention kernel |
| `--kv8` | refused: not measured on ARM |
| `--fl128` | refused: an AVX-512 kernel |
| the X1 draft head | off: its fast path is AVX-512 only |
| `--spec-adapt`, `--spec-depth N` other than 2 | accepted, not measured |

These are the same limits x86 CPUs without AVX-512 have, plus `--kv8`.

## Output

- The kernel computes every 32-weight block sum as an exact integer and matches a scalar reference bit for bit
  (`tests/kernel_neon.c`, run by `tests/test_kernel_neon.py`).
- With speculation on, greedy replies were identical to plain CPU decoding on 6 of 6 prompts.
- Plain CPU replies were identical to plain Metal replies on the same 6 prompts.
- Against the fork's own ARM CPU kernel, 3 of 4 greedy replies were identical; the difference was not traced.
- These are small samples, not a guarantee.

## Switches

| Variable | Effect |
|---|---|
| `GGML_PTQ1_NEON=0` | CPU mode uses the fork's own kernel instead of the NEON kernel |
| `GGML_PTQ1_FAST=0` | the same, on every platform |
| `GGML_PTQ1_DROP=0` | keep the model file's pages in memory after the repack |

## ARM Linux

The kernel is compiled on any AArch64 build whose compiler targets the dot-product extension, but it is **off by
default outside macOS**, because it has not been measured there. `GGML_PTQ1_NEON=1` turns it on. `./install.sh` and
`./serve` still treat ARM Linux as the untuned fallback path.

## How it works

- **Layout:** 2 bits per weight, in panels of 4 rows. A 16-byte unit holds 4 rows × 16 weights, arranged so that
  shifting and masking gives four code vectors that line up with four broadcast activations each.
- **Arithmetic:** activations are quantized to int8 exactly as Q8_0 does, the dot product is `SDOT`, and each
  32-weight block is flushed to float in block order. This is the scheme of the x86 256-bit kernels
  (`kernels/ptq1-avx2.inc`), and it shares their scheduler.
- **Why 2 bits and not the denser x86 layouts:** NEON has no cheap 16-bit multiply-high and no `vpermb`. The base-9
  codec of the 256-bit kernels read 26 GB/s in a standalone test on the M2; plain 2-bit fields read 58 GB/s, close to
  the CPU's 62 GB/s limit, at the cost of 14 % more bytes.
