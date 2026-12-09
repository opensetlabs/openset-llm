# Which CPUs get the fast path

`./install.sh --check` prints the path your machine will get. The build picks it at compile time (default, `-march=native`)
or at start-up (`--portable`, one binary for all x86-64). A CPU without AVX-512 runs on the 256-bit kernels (AVX2, with
AVX-VNNI where the CPU has it); one without AVX2 still runs, on the fork's own kernel.

| CPU | ISA | Path | Status |
|---|---|---|---|
| Intel Xeon Ice Lake and newer (Sapphire/Emerald/Granite Rapids) | AVX-512 VNNI + VBMI | full | **Ice Lake measured** (8 vCPU cloud VM) |
| AMD EPYC Zen 4 (9004) | AVX-512 VNNI + VBMI | full | **measured** (EPYC 9354P, cloud container with 8 vCPU / 16 GB, 24 prompts, 2026-11-11): `./serve` 21.1 tok/s = 2.77× ik_llama `-rtr`, 5.46× PrismML; plain decode 1.89× ik |
| AMD EPYC Zen 5 (9005) | AVX-512 VNNI + VBMI | full | **measured** (EPYC 9275F, 8 vCPU / 16 GB, 3 boxes, one prompt, 2026-11-06): `./serve` 35–36 tok/s, 3.0× ik_llama `-rtr`, 4.1× PrismML; plain ~22 tok/s |
| AMD Ryzen 7000 / 9000 | AVX-512 VNNI + VBMI | full | same cores as the EPYC rows |
| Intel Xeon Cascade Lake / Cooper Lake | AVX-512 VNNI, no VBMI | partial | this build decodes at 0.67–0.82× the full path (measured on Ice Lake / Zen 4 boxes) |
| Intel Skylake-SP / Skylake-X | AVX-512, no VNNI | 256-bit kernels | starts and gives the same replies (checked with the build for this class on an Ice Lake box); speed not measured on such a CPU |
| Intel Core 12th gen and newer (Alder / Raptor / Meteor / Arrow Lake) | AVX2 + AVX-VNNI | 256-bit kernels, VNNI dot product | not measured on such a CPU; the kernels were checked bit-exact, and the engine gave the same reply, under an emulated Alder Lake |
| Intel Core before 12th gen without AVX-512, AMD Zen 1 to 3 (Ryzen 1000–5000, EPYC 7001–7003) | AVX2 | 256-bit kernels | **measured on Ice Lake server VMs with AVX-512 disabled** ([table](cpus.md#cpus-without-avx-512)): 6.1–7.7 tok/s plain decoding, 3.5× the fork's own kernel on the same box, 0.7× of the AVX-512 path |
| ARM64 Linux (Graviton, Ampere, Raspberry Pi 5) | NEON | fallback: fork's kernel | builds; untested |
| Apple Silicon (macOS, 16 GB+) | GPU: Metal | Metal build; speculation through our multi-token kernel | **M2 measured** (16 GB, 27B model, 12 prompts, 2026-11-28): `./serve` 10.4 tok/s, plain decoding 6.8 ([Mac](install.md#mac)); opt-in CPU mode with a NEON kernel: 5.4 / 3.9 ([mac-cpu-mode.md](mac-cpu-mode.md)) |

## CPUs without AVX-512

A CPU with AVX2 but no AVX-512 gets 256-bit kernels for the ternary weights (AVX2, and AVX-VNNI where the CPU has
it) instead of the fork's own kernel. `./install.sh` and `./install.sh --portable` pick them by themselves.

**Release 0.3.0 also fixed a start-up bug.** In 0.2.0 and earlier, a `--portable` build could not start on a CPU
without AVX-512, and the Docker image and `--bin-url` binaries are made from that build. Found and checked under
emulated Haswell and Alder Lake CPUs.

Thank you to everyone who told us openset-llm was slow on laptops and desktops without AVX-512. This change is for you.

**How to run it.** The commands are the quick start's; on a machine with AVX2 and no AVX-512 they do this:

```sh
./install.sh --check              # prints "Path: AVX2, no AVX-512: the 256-bit kernels ..."
./install.sh                      # builds for this CPU, downloads and prepares the model
./serve                           # plain decoding: the default without AVX-512
./serve --spec                    # speculative decoding on, drafting 2 tokens ahead
./bench/quick.sh --plain --spec   # measures ./serve, ./serve --no-spec and ./serve --spec on this machine
```

To see which kernels a machine will get before cloning anything:

```sh
f=$(grep -m1 '^flags' /proc/cpuinfo); case "$f" in *avx512vbmi*avx512_vnni*|*avx512_vnni*avx512vbmi*) echo "fast path";; *avx512_vnni*) echo "partial fast path (AVX-512 without VBMI)";; *avx2*) echo "256-bit kernels (AVX2)";; *) echo "generic fallback: slow";; esac
```

**Measured on Ice Lake server VMs with AVX-512 disabled (the binary holds no AVX-512 instruction).** The engine was
built for a Haswell-class CPU and run on 4 cloud VMs with 8 vCPU / 8 GB, 3 rounds each, every engine in every
round, same model file.

| Same box, AVX2-only builds, `llama-bench`, 8 threads | plain decoding tok/s (128 tokens) | prompt reading tok/s (512 tokens) |
|---|---|---|
| **openset-llm, 256-bit kernels** | **6.1–7.7** | **14.5–17.8** |
| openset-llm before this change (the fork's own kernel) | 1.7–1.9 | 2.1–2.7 |
| ik_llama.cpp `-rtr` (`13cffc0`) | 3.9–5.0 | 14–21 |
| PrismML llama.cpp (`prism-b12178`, 2026-11-24) | 2.4–3.0 | 3.9–5.1 |
| for reference: openset-llm with AVX-512 on the same box | 8.0–9.7 | 37–49 |

Medians per box, range over the boxes. Plain decoding is 3.5× the fork's own kernel, 1.5× ik_llama.cpp and
2.2× PrismML's current fork on the same box, and 0.7× of our AVX-512 path; prompt reading is 6.7×
the fork's own kernel, level with ik_llama.cpp (0.93×) and 0.38× of the AVX-512 path.

`./serve` on this path decodes at 5.8–7.2 tok/s on the benchmark prompts (plain decoding: speculation is off by default
without AVX-512), 3.5× the same requests on the fork's own kernel. `./serve --spec` turns speculation on and drafts 2
tokens ahead there: 7.2–8.7 tok/s on the benchmark prompts, 1.27× plain decoding [1.01, 1.78]. On a broader set of 128
prompts it is 1.11× overall: 1.19–1.43× on code, JSON, maths and tool calls, and 0.91–0.99× on prose, translation and
summaries, which is why it is not the default.

Replies: greedy replies equal the AVX-512 path's (plain decoding) on 18 of the 24 benchmark prompts at 128 tokens; the other 6
part at a token where the model's two best candidates are within 0.04 nats of each other. The kernels themselves
give bit-identical results on both paths; the rest of the engine runs at 256 bits there, and near-ties can fall
the other way. WikiText-2 perplexity is 7.5689 on this path against 7.5702 on the AVX-512 path (each ± 0.21).
Memory on 8 GB: at the default 4k context the server holds 5.9 GiB after a ~3k-token prompt with 1.5 GiB still available
(the AVX-512 path with plain decoding: 6.2 and 1.2 GiB); with `--spec` 6.5 GiB and 0.9 GiB (the AVX-512 default: 7.2 and
0.2 GiB); at `--ctx 8192` 6.1 GiB and 1.3 GiB after a ~7k-token prompt. One 8 GB box, one run each.

Not measured: a CPU without AVX-512 (AMD Zen 1 to 3, Intel Core); laptop and desktop memory configurations; CPUs
with performance and efficiency cores; the AVX-VNNI kernels at speed (the test VMs do not have AVX-VNNI, so an
emulator ran them, for correctness). If you run it on such a machine, please post the block that
`./bench/quick.sh --plain --spec` prints as a "Measurement on my machine" issue.

**What is next**

- We are making this path faster.
- Measurements on real AVX2-only desktop and laptop chips come next, and we will publish the numbers here.

