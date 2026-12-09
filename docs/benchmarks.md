# Benchmarks

Every table behind the numbers in the [README](../README.md): the 27B model against other engines, long context, agent
loops, quality, and plain decoding. The other models that ship are measured in [models.md](models.md). How to rerun
them: [bench/README.md](../bench/README.md).

## The 27B model against other engines

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="speed-dark.svg">
  <img src="speed.svg" width="860" alt="Bar chart of generation speed on an 8 vCPU / 8 GB Ice Lake box: this engine 17 to 19.7 tokens per second, this engine with plain decoding 9 to 10, ik_llama.cpp 4 to 4.6, PrismML's llama.cpp fork 2.7 to 3.2.">
</picture>

**17–20 tok/s decode for one user on an 8 vCPU / 8 GB Ice Lake box: 4.2–4.3× ik_llama.cpp and 5.9–6.1× PrismML's
llama.cpp fork on the same CPU**, each engine in its fastest setting: our release default (`./serve`, with speculative
decoding) against ik_llama.cpp with run-time repack (`-rtr`) and PrismML's fork, all as llama-server, same model file,
same prompts, thinking off in every engine. 24 prompts × 256 tokens on each of 2 fresh cloud boxes, greedy, ratios paired
per prompt on the same box, pooled median [95 % bootstrap CI]. We ran it twice, on different boxes: the absolute speed
moves with the box (cloud hosts differ), the ratios do not.

| 8 vCPU / 8 GB, Ice Lake Xeon (cloud VM), 48 paired prompts, run of 2026-11-11 | decode tok/s, median [95% CI] | openset-llm default ÷ this row |
|---|---|---|
| **openset-llm `./serve`** (default: speculative decoding on) | **19.67 [18.53, 20.96]** | — |
| openset-llm `./serve --no-spec` (plain decoding) | 10.01 [9.76, 10.65] | 1.92× [1.82, 2.07] |
| ik_llama.cpp `-rtr --jinja` (HEAD `c260cbd`) | 4.58 [4.56, 4.63] | **4.33× [4.10, 4.60]** |
| PrismML llama.cpp `--jinja` (HEAD `6447906`) | 3.16 [2.57, 3.77] | **6.10× [5.82, 6.51]** |

| Same benchmark, two other boxes, run of 2026-11-12 | decode tok/s, median [95% CI] | openset-llm default ÷ this row |
|---|---|---|
| **openset-llm `./serve`** | **16.99 [16.31, 18.39]** | — |
| openset-llm `./serve --no-spec` | 9.03 [8.44, 9.73] | 1.94× [1.80, 2.06] |
| ik_llama.cpp `-rtr --jinja` | 4.01 [3.90, 4.36] | **4.17× [3.76, 4.53]** |
| PrismML llama.cpp `--jinja` | 2.72 [2.49, 3.10] | **5.85× [5.51, 6.73]** |

| AMD EPYC 9354P (Zen 4), cloud container with 8 vCPU / 16 GB, 24 paired prompts, one box | decode tok/s | openset-llm default ÷ this row |
|---|---|---|
| **openset-llm `./serve`** | **21.10 [19.40, 23.14]** | — |
| ik_llama.cpp `-rtr --jinja` | 7.74 [7.59, 7.96] | **2.77× [2.56, 3.11]** |
| PrismML llama.cpp `--jinja` | 3.83 [3.73, 3.88] | **5.46× [5.06, 6.23]** |

**Long context** (one WikiText document per length, 128-token answer, same text for every engine; decode tok/s after
the prompt, median over rounds). "Earlier build" in the tables below is this engine before its attention kernel and
agent-loop resume were added; it was never published and is shown only to isolate what those two parts add:

| context | openset-llm `./serve` | earlier build `./serve` | ik_llama.cpp `-rtr` | PrismML | prompt reading, openset-llm / ik |
|---|---|---|---|---|---|
| 4k, Ice Lake 8 GB (3 rounds) | **15.8** | 10.2 | 4.37 | 2.55 | 47.8 / 22.9 tok/s |
| 16k, Ice Lake 8 GB (3 rounds; speculation off on < 12 GB) | **7.98** | 7.24 (`--no-spec`) | 3.65 | – | 41.6 / 20.3 |
| 4k, Zen 4 16 GB (3 rounds) | **16.5** | 13.2 | 7.14 | 3.70 | 40.9 / 26.2 |
| 16k, Zen 4 (3 rounds; 2 for ik_llama.cpp) | **13.4** | 2.80 (10.3 with `--no-spec`) | 5.16 | – | 34.5 / 22.6 |
| 32k, Zen 4 (1 round) | **11.3** | 1.68 | 3.88 | – | 30.0 / 22.4 |

Every engine found all 5 facts planted in the document at every length it ran.

**Agent loops:** seconds per agent step on a recorded 11-request coding-agent session (the client rewrites the end of
its prompt every step), 16k context, 64-token answers; steps 0–5 paired on the same box (earlier build on Ice Lake: `--no-spec`; PrismML on Zen 4: steps 0–1):

| per step, wall clock | openset-llm `./serve` | earlier build | ik_llama.cpp `-rtr` | PrismML |
|---|---|---|---|---|
| Ice Lake 8 GB | **55 s** | 155 s (2.8×) | 314 s (**5.8×**) | 1,230 s (23×) |
| Zen 4 16 GB | **63 s** | 184 s (2.9×) | 274 s (**4.4×**) | 716 s (9.0×) |

Over the whole session openset-llm averages 58–59 s per step against 228–261 s with `--no-resume` (3.9–4.5×), with the same
replies (11/11). It re-reads 19,101 prompt tokens over steps 1–10 instead of 96,386.

**Quality.** No measurable loss from the speed-ups: GSM8K-40 39/40 and coding pass@1 83.1 % (160 HumanEval + MBPP problems),
against 39/40 and 83.8 % for the earlier build (p = 1.0). WikiText-2 perplexity: 7.5702 vs 7.5699 (each ± 0.21, the estimate's own uncertainty).
How the ternary model compares with the full-precision one is on [PrismML's model card](https://huggingface.co/prism-ml/Ternary-Bonsai-2-27B-gguf).
Both rivals were run without speculative decoding, which is how they ship for this model: its file has no draft head
until one is grafted on, as our installer does. The tables compare what a user of each engine gets.

**Mainline llama.cpp v1.0.0** (`b1b770d`), which has speculative decoding built in, was spot-checked on the same
8 vCPU / 8 GB Ice Lake box class on 2026-11-15 (one box, one or two prompts per setting: a "does it run" check, not the
benchmark above). It reads a different packing of this model, 7.63 GB against the 5.95 GB file this engine runs, and that
does not fit comfortably in 8 GB:

| llama.cpp v1.0.0, 8 vCPU / 8 GB, `-c 2048 -np 1` | decode tok/s |
|---|---|
| plain decoding, short prompt | 3.06 |
| plain decoding, long prompt (1,355 tokens) or the default 4 slots | pages from disk; did not finish within minutes |
| its speculative decoding (`--spec-type draft-mtp`, 1.37 GB draft head) | 0.17 (76 % of drafts accepted; model + head exceed RAM) |

With more memory it will do better; we have not measured that.

**A different model in the same 8 GB: Inkling 2 Mini.** Thinking Machines' 26.4B model, in Unsloth's 1-bit GGUF
(`UD-IQ1_S`, 7.76 GB) on Unsloth's llama.cpp build (`b12588`), CPU only, on the same 8 vCPU / 8 GB Ice Lake box, back to
back with this engine (2026-11-21; one box, the 24 prompts above, 256 tokens, greedy). This compares two models as
well as two engines:

| same box, 24 prompts | decode tok/s, median [min–max] | GSM8K-40 | coding pass@1 (160 problems) | tokens per coding answer, median |
|---|---|---|---|---|
| **openset-llm `./serve`** | **20.07 [13.19–23.25]** | 39/40 | 83.1 % | 176 |
| Inkling 2 Mini `UD-IQ1_S`, the fastest CPU setting we found | 7.40 [6.42–8.59] | 39/40 | 80.0 % | 1,054 |

openset-llm decodes **2.8×** faster per prompt (2.80× [1.60–3.56]). Answer quality on these two small sets is level:
the coding difference is not statistically significant (p = 0.38). Inkling always reasons before it answers (we found
no way to switch that off), so its quality row is with its guide's sampling and a 3,072-token cap, one sample per
problem, and it spends about six times the tokens per answer. Its fastest setting needs `-t 8 --cache-ram 0
--ctx-checkpoints 1`; as its guide's command runs on a CPU it does 4.1 tok/s. The 1-bit file only just fits (it reads
about 0.5 MB from disk per token); its larger files page on 8 GB (the recommended 4-bit file: 1.2 tok/s), and with
enough memory for them it will do better: we have not measured that.

<details><summary>Plain decoding and prompt reading, every engine without speculation (same boxes)</summary>

| ratios | openset-llm `--no-spec` / ik_llama `-rtr` | openset-llm / PrismML |
|---|---|---|
| decode, llama-server, the prompts above, Ice Lake (48 paired) | 2.20× [2.15, 2.30] | — |
| decode, llama-server, Zen 4 (24 paired) | 1.89× [1.86, 1.97] | — |
| decode, llama-bench tg128, Ice Lake (3 rounds × 2 boxes) | 2.25× [2.15, 2.35] | 3.30× [2.85, 3.80] |
| prompt, llama-bench pp512, Ice Lake | 2.16× [1.87, 2.19] | 8.40× [7.49, 9.09] |
| decode tg128 / prompt pp512, Zen 4 (3 rounds) | 1.81× / 1.36× | 3.69× / 7.01× |

tg128 box medians, Ice Lake: openset-llm 9.6–10.8, ik_llama `-rtr 1` 4.4–4.7, PrismML 2.6–3.8 tok/s; pp512: 44–49, 22.5–23.4,
5.4–5.8. Draft acceptance on these prompts: 0.75.
</details>

- ik's greedy outputs differ from ours (different arithmetic after its repack), but its WikiText-2 perplexity is 7.5681 vs
  our 7.5702: both are correct (2026-10-27, earlier HEADs).
- `--multi 4`: each stream's greedy output is byte-identical to the same request alone.

