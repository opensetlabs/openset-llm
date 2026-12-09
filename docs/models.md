# Models

openset-llm runs PrismML's ternary Bonsai models in their `PTQ1_0` packing, the format this engine's kernels are
written for. Release 0.3.8 can install five of them. This page has, for each: what is downloaded, how much memory it
needs, how fast it is, how good its answers are on two small test sets, and what we did not measure.

```sh
./install.sh --model 9b          # in a clone        (openset-llm install --model 9b with the one-line install)
./serve                          # starts the model installed last with --model
./serve --model 27b              # or any other installed model, for this run
```

Each model has its own folder under `~/.openset-llm/models`, so installing one never removes another, and the
default only changes once the new model is complete. A download that fails or is interrupted leaves the model you
were using in place.

## The five models

| `--model` | Model (PrismML) | Based on | Download | Kept on disk | RAM floor | Speculative decoding |
|---|---|---|---|---|---|---|
| `27b` (default) | [Ternary-Bonsai-2-27B](https://huggingface.co/prism-ml/Ternary-Bonsai-2-27B-gguf) | Qwen3.8-27B | 7.3 GB | 6.2 GB | 8 GB | yes (head from unsloth's file, attached at install) |
| `27b-2.5` | [Ternary-Bonsai-2.5-27B](https://huggingface.co/prism-ml/Ternary-Bonsai-2.5-27B-GGUF) | Qwen3.8-27B | 6.2 GB | 6.2 GB | 8 GB | yes (head already in the file) |
| `9b` | [Ternary-Bonsai-2-9B](https://huggingface.co/prism-ml/Ternary-Bonsai-2-9B-gguf) | Qwen3.5-9B | 4.7 GB | 2.3 GB | 4 GB | yes (head from PrismML's own file, attached at install) |
| `4b` | [Ternary-Bonsai-2-4B](https://huggingface.co/prism-ml/Ternary-Bonsai-2-4B-gguf) | Qwen3.5-4B | 2.2 GB | 1.1 GB | 4 GB | yes (as the 9B) |
| `2b` | [Ternary-Bonsai-2-2B](https://huggingface.co/prism-ml/Ternary-Bonsai-2-2B-gguf) | Qwen3.5-2B | 0.4 GB | 0.4 GB | 2 GB | no: no head is published for it, so it runs plain decoding |

The four models added in 0.3.8 are downloaded from a pinned Hugging Face revision and checked against a SHA-256
recorded in `install.sh`; a file that does not match is refused. All weights are Apache 2.0 and are not
redistributed here ([NOTICE](../NOTICE)).

## Speed

One user, default settings (`./serve --model ID`, 4k context), the 24 benchmark prompts × 256 tokens, greedy, every
arm interleaved on the same box. Median decode tokens per second [min–max over the prompts]. All boxes are 8 vCPU /
8 GB cloud VMs of one type, measured on 2026-12-09. That VM type lands on two kinds of host, an Ice Lake-class one
and a newer, faster one; they are never pooled, and every row says which it is.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="models-dark.svg">
  <img src="models.svg" width="860" alt="Bar chart of generation speed by model on 8 vCPU / 8 GB machines: 27B 15 to 18 tokens per second, Bonsai 2.5 27B 16 to 19, 9B 41 to 44, 4B 56 to 65, 2B 74 to 106.">
</picture>

| `--model` | Ice Lake-class box: `./serve` | plain decoding (`--no-spec`) | newer-host box: `./serve` | plain decoding |
|---|---|---|---|---|
| `27b` | 15.32 [10.35–18.47] | 8.44 [7.62–8.81] | 18.04 [12.27–22.37] | 10.09 [9.62–10.41] |
| `27b-2.5` | 15.90 [10.07–17.30] | – | 18.77 [12.68–20.71] | 10.04 [9.47–10.35] |
| `9b` | **40.69 [27.81–45.11]** and 40.87 [28.78–44.57] (two boxes) | 24.72 and 23.94 | **43.78 [31.27–48.21]** | 29.46 [27.98–30.66] |
| `4b` | 56.17 [39.58–61.78] | 36.34 [30.94–38.67] | 65.27 [47.71–72.25] | 43.45 [37.45–47.58] |
| `2b` | – (no head) | 73.75 [59.06–81.82] | – (no head) | 106.26 [96.62–119.97] |

Four boxes. The two 27B models were run back to back on the same box in each column, and so were the 9B, 4B and
2B on one Ice Lake-class box; the newer-host 4B and 2B rows are from the box that ran the 9B there. Speed depends
on the text: the min–max range is over the 24 prompts.

The default model's 15–18 tok/s on these boxes is below the 17–20 of the [published benchmark](benchmarks.md),
which ran on other boxes a month earlier. Nothing changed in the engine or in that model's path:
on one box, the 0.3.7 release and this one gave byte-identical replies to 8 of 8 prompts at the same speed (20.8
and 20.9 tok/s on those prompts). Cloud hosts differ from box to box and from day to day, which is why every
comparison on this page is made on the same box.

Speculative decoding drafts with the model's own multi-token-prediction head and the full model checks every
drafted token. Paired per prompt on the same box, it makes the 9B model
1.49–1.73× as fast as plain decoding (three boxes), the 4B 1.50–1.55× (two boxes) and the 27B models 1.82–1.89×
(two boxes), with 75–83 % of the drafted tokens accepted. Greedy replies equal plain decoding's on 17 to 19 of the 24
prompts with every model; speculation can change a reply where two candidate tokens are nearly tied
([Limits](../README.md#limits)).

### The 9B model against other engines

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="speed-9b-dark.svg">
  <img src="speed-9b.svg" width="860" alt="Bar chart of generation speed with the 9B model on 8 vCPU / 8 GB machines: this engine 41 to 44 tokens per second, this engine with plain decoding 25 to 29, llama.cpp with the 4-bit build and its speculative decoding 12 to 14, ik_llama.cpp 13 to 14, llama.cpp with the 4-bit build and plain decoding 8.">
</picture>

Same boxes, same prompts, every engine as llama-server with thinking off. ik_llama.cpp runs the same ternary file.
Mainline llama.cpp cannot use this engine's kernels for it, so it is shown the way most people run this model
today: the stock 4-bit build of the same base model (`Qwen3.5-9B-Q4_K_M.gguf`, 5.9 GB), with and without its own
speculative decoding. That row compares two packings of one base model as well as two engines.

| 24 prompts × 256 tokens, decode tok/s, median [min–max] | Ice Lake-class box | this engine ÷ row | newer-host box | this engine ÷ row |
|---|---|---|---|---|
| **openset-llm `./serve --model 9b`** | **40.69 [27.81–45.11]** | – | **43.78 [31.27–48.21]** | – |
| openset-llm `./serve --model 9b --no-spec` | 24.72 [21.26–26.64] | 1.62× | 29.46 [27.98–30.66] | 1.49× |
| ik_llama.cpp `-rtr --jinja` (`c260cbd`), the same ternary file | 12.98 [12.42–13.62] | **3.13×** [2.07–3.60] | 14.00 [13.23–14.76] | **3.14×** [2.13–3.53] |
| llama.cpp v1.1.0 (`1715275`), `Qwen3.5-9B-Q4_K_M`, with its speculative decoding (`--spec-type draft-mtp`) | 12.35 [8.42–13.59] | **3.32×** [2.79–3.65] | 14.33 [9.30–15.03] | **3.10×** [2.85–3.39] |
| llama.cpp v1.1.0, `Qwen3.5-9B-Q4_K_M`, plain decoding | 7.89 [7.38–8.72] | **5.26×** [3.45–5.77] | 8.37 [8.06–8.70] | **5.22×** [3.71–5.83] |

Ratios are paired per prompt on the same box: median [min–max]. One box per column, 24 prompts each, one
repetition. Without speculation this engine decodes 1.91× / 2.10× as fast as ik_llama.cpp on the same file, and
reads prompts at 118 / 141 tok/s against 62 / 79. Server memory on these runs: this engine 2.54 GiB (2.17 with
plain decoding), ik_llama.cpp 2.27 GiB, llama.cpp with the 4-bit file 3.20 GiB (3.54 with its speculation).

## Memory

The server's own memory (`RssAnon`, peak over the benchmark above) and the least memory the 8 GB box had left
(`MemAvailable`), at the default 4k context.

| `--model` | server memory, `./serve` | with `--no-spec` | least memory left on the 8 GB box (`./serve`) |
|---|---|---|---|
| `27b` | 7.17 GiB | 6.20 GiB | 0.24 GiB |
| `27b-2.5` | 6.93 GiB | 6.20 GiB | 0.48 GiB |
| `9b` | 2.54 GiB | 2.17 GiB | 4.81 GiB |
| `4b` | 1.71 GiB | 1.38 GiB | 5.65 GiB |
| `2b` | – | 0.62 GiB | 6.73 GiB |

**Smaller machines.** We do not have machines with less than 8 GB, so the small models were run on an 8 GB box
inside a memory limit (a cgroup with `memory.max` set and swap off), which is what a container limit does. 8 prompts
× 200 tokens each time, and nothing was killed in any run:

| memory limit | `9b` (two boxes) | `4b` | `2b` |
|---|---|---|---|
| 4 GB | 37.4 and 44.6 tok/s | 53.1 tok/s | 61.1 tok/s |
| 3 GB | 38.7 and 44.2 tok/s; the limit is reached, so the system drops file cache | – | – |
| 2 GB | – | 47.3 tok/s (11 % slower: the limit is reached) | 66.0 tok/s (peak use 1.1 GB) |

From this the installer's floors: 8 GB for the 27B models, 4 GB for `9b` and `4b`, 2 GB for `2b`. A real 4 GB or
2 GB machine also runs an operating system in that memory and was not tested.

## Long context

The default context is 4,096 tokens for every model (`--ctx N` changes it). With a 27B model on a machine under
12 GB, `serve` switches to plain decoding above 4k, because the draft state does not fit next to the attention cache
([tuning.md](tuning.md)). The small models have room: on 8 GB they keep speculative decoding on at any `--ctx` up to
the 32,768 we measured.

One WikiText document per length with five facts planted in it, 128-token answer, 8 vCPU / 8 GB, one run per cell:

| full prompt of | `9b`: decode tok/s, `./serve` / `--no-spec` | prompt reading | memory left | `4b`: decode tok/s, `./serve` / `--no-spec` | `2b`: decode tok/s (plain) |
|---|---|---|---|---|---|
| 4k | 29.1 / 21.2 (30.1 / 26.1) | 124 (143) tok/s | 4.9 GiB | 37.2 / 32.2 | 67.4 |
| 8k | 26.0 / 20.5 (29.3 / 25.8) | 114 (134) | 4.7 GiB | – | – |
| 16k | 20.9 / 17.6 (22.7 / 20.5) | 101 (123) | 4.4 GiB | 24.5 / 23.7 | 54.9 |
| 32k | 16.9 / 13.5 (16.2 / 15.3) | 83 (98) | 3.7 GiB | 17.7 / 16.8 | 35.6 |

9B: the Ice Lake-class box, with the newer-host box in brackets; 4B and 2B: one Ice Lake-class box. Speculation was
faster than plain decoding in every cell. Reading a full 32k prompt takes about 6.5 minutes with the 9B model, 5 with
the 4B and 2 with the 2B. Facts found: 5 of 5 everywhere, except 4 of 5 for the 9B at 8k (with and without
speculation, on both boxes) and for the 2B at 16k.

## Quality

Two small test sets, the ones used on the benchmark page: 40 GSM8K problems and 160 coding problems (HumanEval and
MBPP, pass@1), greedy, thinking off, default settings. They are small: differences of a few problems are noise, and
neither set says how a model does on your task.

| `--model` | GSM8K-40 | coding pass@1 (160 problems) | WikiText-2 perplexity (32 × 512 tokens) |
|---|---|---|---|
| `27b` | 39 / 40 | 83.1 % (133) | 7.57 ± 0.21 |
| `27b-2.5` | 38 / 40 | 84.4 % (135) | 9.64 ± 0.32 |
| `9b` | 36 / 40 | 72.5 % (116) | 14.14 ± 0.49 |
| `4b` | 37 / 40 | 63.8 % (102) | 14.45 ± 0.49 |
| `2b` | 31 / 40 | 42.5 % (68) | 20.10 ± 0.71 |

**What you give up with a smaller model.** Against the default 27B on the same 160 coding problems, the 9B model
solves 116 where the 27B solves 133: 25 problems only the 27B solved, 8 only the 9B (p = 0.005, exact McNemar
test). That gap is real, not noise. On GSM8K-40 the 9B is 3 problems behind (36 against 39; p = 0.25, too few
problems to tell). The 4B is a further step down on coding (102; against the 9B p = 0.013) and level with the 9B
on GSM8K-40; the 2B is well behind on both (68 and 31). The 9B gave the same 200 answers on two boxes.

Perplexity is shown because we measure it for every model file, not to rank the models: the 27B and the smaller
models come from different base models. As a check that the engine is not what costs the small models quality,
the three small files were also run through ik_llama.cpp, which has its own arithmetic, on one box: 14.14, 14.45 and
20.09 there against 14.14, 14.45 and 20.10 here.

**Bonsai 2.5 against Bonsai 2 (both 27B).** On the two task sets they are level: 135 against 133 coding problems
(p = 0.75) and 38 against 39 on GSM8K-40. Speed is the same on the same box (paired ratio 0.97 and 1.00 on two boxes), the server holds 0.24 GiB less, and the install is lighter: one 6.2 GB file with the draft head
already in it, nothing to attach. Two things keep it from being the default. Its WikiText-2 perplexity is clearly
worse, 9.64 against 7.57, on the same engine, settings and text; we measured that twice, on different boxes, and do
not have an explanation for it. The task scores do not show it. And under `--multi`
its streams are not always byte-identical to the same request alone (7 of 8 in this check).

How each ternary model compares with its full-precision original is on PrismML's model cards; we did not measure
that.

## Which one

- **`27b`**: the best answers here, and the default. Needs an 8 GB machine to itself.
- **`9b`**: 2.4–2.7× the 27B's speed on the same box, in a third of the memory, and the first choice when the 27B does not fit or
  is too slow for the job: extraction, routing, tool calls, agents that take many short steps, long documents (it
  keeps speculation on to 32k on 8 GB). Expect weaker code and reasoning than the 27B, as measured above.
- **`4b`** and **`2b`**: faster and smaller again (56–65 and 74–106 tokens per second on these boxes), for
  simple, high-volume work or very small machines. Their answers are measurably weaker; test them on your task first.
- **`27b-2.5`**: PrismML's newer 27B. Level with `27b` on our task sets and in speed, a little lighter in memory and
  simpler to install; see the two caveats above before you make it your default.

## CPUs without AVX-512

On a CPU with AVX2 and no AVX-512 the small models run on the same 256-bit kernels as the 27B
([cpus.md](cpus.md#cpus-without-avx-512)). Measured the same way as there: the release's prebuilt engine with only
its AVX2 kernel library present (it holds no AVX-512 instruction), on one Ice Lake-class 8 vCPU / 8 GB box, 24
prompts × 128 tokens:

| `--model` | plain decoding, AVX2 kernels (the default there) | of the AVX-512 path on the same box | `--spec` (drafts 2 tokens ahead) | prompt reading, AVX2 / AVX-512 |
|---|---|---|---|---|
| `9b` | 19.3 tok/s [18.0–19.9] | 0.80× | 22.3 tok/s, 1.16× plain [0.92–1.33] | 42 / 110 tok/s |
| `4b` | 28.9 tok/s [26.0–31.2] | 0.80× | 31.7 tok/s, 1.10× plain [0.88–1.36] | 74 / 166 tok/s |
| `2b` | 61.3 tok/s [55.6–68.0] | 0.83× | – (no head) | 182 / 438 tok/s |

Greedy replies equal the AVX-512 path's on 22, 16 and 19 of the 24 prompts. This is a server CPU with AVX-512
switched off, not a laptop: no CPU without AVX-512 was measured, with any model.

## What works with which model

Everything `./serve` offers was built and measured with the default 27B model. What was run with the others:

| | `27b` | `27b-2.5` | `9b` | `4b` | `2b` |
|---|---|---|---|---|---|
| Built from source, smoke test (`scripts/smoke-test.sh`) | 3 / 3 | 3 / 3 | 3 / 3 | 3 / 3 | 3 / 3 |
| One-line install with the prebuilt engine | smoke test 3 / 3 | installed, not started | smoke test 3 / 3 | installed and benchmarked | installed and benchmarked |
| Speculative decoding | yes | yes | yes | yes | no head |
| `--multi 4`: streams identical to the same request alone (8 requests, 96 tokens) | 8 / 8 | 7 / 8 | 8 / 8 | 6 / 8 | 7 / 8 |
| `--think` | yes | not run | starts and answers | not run | not run |
| `--kv8` / `--kv6` / `--kv5` | measured ([tuning.md](tuning.md)) | not run | start and answer at the default speed; quality not measured | not run | not run |
| Tool call through the OpenAI SDK | not run this time | not run | yes ([integrations.md](integrations.md)) | not run | not run |

So the guarantee that a `--multi` stream is byte-identical to the same request alone holds for the default model
only: with `27b-2.5`, `4b` and `2b` one or two of eight streams differed, and for `9b` eight requests are a check,
not a proof. Agent-loop resume is on by default with every model and was in use in all of the runs above; its
byte-identity and its speed-up on agent sessions were measured with the default model only. LoRA adapters made for
a base model were tried with the 27B only.

## Models that are not offered

Checked on Hugging Face on 2026-12-09. This engine's kernels read the `PTQ1_0` packing; a model without such a file
would run on the fork's own, much slower path, so it is not offered:

- PrismML's first ternary generation (`Ternary-Bonsai-1.7B`, `-4B`, `-8B`, `-27B`) and
  `Ternary-Bonsai-2-27B-gguf-dev`: `Q2_0` / `PQ2_0` / `F16` files only.
- PrismML's 1-bit `Bonsai` models: a different format.
- The `PTQ1_0` file of Bonsai 2.5 without a head: the `27b-2.5` option uses the one with the head built in.
- The vision projector files (`mmproj`) that come with the Bonsai 2 models: image input was not tried.
- Models from other makers ([#156](https://github.com/opensetlabs/openset-llm/issues/156)): the kernels are
  written for ternary weights, so another kind of model needs kernels of its own.

## Not measured

- Any model on a machine with less than 8 GB (only memory limits on an 8 GB box), on a CPU without AVX-512 (only an
  AVX-512 server CPU with those instructions left out), on AMD, or with more than 8 cores. The 27B's numbers on
  AMD Zen 4 and Zen 5 are on the [benchmark page](benchmarks.md); the new models were not run there.
- The new models in the Docker image.
- Long agent sessions, `--multi` throughput and compact attention caches with the new models (see the table above).
- Quality beyond the two small sets, and any comparison with the full-precision originals.
- Repeated runs: every speed row is one pass over the 24 prompts on one box, so small differences between rows
  on different boxes mean little. Ratios are always taken on the same box.
