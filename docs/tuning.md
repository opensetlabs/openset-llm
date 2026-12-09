# Memory, long context, several requests at once, LoRA

Settings and measurements for the 27B model on an 8 GB machine. What the smaller models hold is in
[models.md](models.md).

## Memory budget (8 GB machine)

| What | Size |
|---|---|
| Model file (Bonsai-2-27B PTQ1_0 + grafted MTP head) | ~6.2 GB on disk, mmapped |
| Repacked weights (built once per start, while the server loads) | ~6 GB of anonymous memory; the mmapped originals become reclaimable page cache |
| Server resident set, default settings, **4k context** | RssAnon 6.99 GiB idle, **7.22 GiB after a ~4k-token prompt**; MemAvailable **≥ 0.19 GiB** (2026-11-11) |
| `--ctx 8192` (`serve` switches to plain decoding there on < 12 GB) | RssAnon **6.45 GiB** after an 8k-token prompt; MemAvailable **0.96 GiB** (2026-11-10) |
| Peak RSS during a 512-token prefill | 7.89 GB |

- **Context: 4,096 tokens by default** on purpose: a full 4k context with speculation leaves ~0.2 GB free on an 8 GB
  machine. With `--ctx` above 4096 on a machine (or container limit) under 12 GB, `serve` turns speculation off by
  itself (above 8192 with `--kv8`): there the draft state does not fit next to the KV cache and plain decoding is faster.
  `--ctx 16384` then runs plain decoding with ~0.45 GB free (measured). With 16 GB, speculation stays on to 32k.
- **Longer context on 8 GB (experimental, opt-in):** a smaller attention cache leaves room for more context and
  keeps speculation on further. Pick one flag; none of them is exact, and `--kv6` / `--kv5` need AVX-512 VNNI.

  | `./serve` flag | attention cache vs default | speculation stays on to | plain decoding to | WikiText PPL (default 7.5702) | GSM8K-40 / coding pass@1 (default 39 / 83.1 %) |
  |---|---|---|---|---|---|
  | `--kv8` (int8) | 57 % | 8k | 32k | 7.5678 | – |
  | `--kv6` (6-bit) | 38 % | 12k (10.5–11.0 tok/s at full 12k–14k prompts) | 32k (5.7 tok/s, 0.7 GB free) | 7.5713 | 39 / 83.8 % |
  | `--kv5` (5-bit) | 32 % | 16k (9.0–11.1 tok/s at a full 16k prompt, ~0.1 GB free) | 64k (3.9–4.5 tok/s, ~0.1 GB free) | 7.5729 | 39 / 83.1 % |

  Measured 2026-11-21 on 8 vCPU / 8 GB Ice Lake boxes (the only CPU class tested). A planted-facts recall test scored
  8/8 at 16k, 32k and 64k with both new formats; `--multi` and agent-loop resume give the same replies with them as
  without. `serve` refuses contexts past these limits on machines under 12 GB. At 64k expect about 50 minutes to read
  a full prompt the first time.
- `./serve` turns off llama-server's host prompt cache (`--cache-ram 0`, default 8 GiB) and keeps one context
  checkpoint (`--ctx-checkpoints 1`); the defaults OOM an 8 GB box.
- `install.sh` refuses to run below 8 GB of RAM (or a container memory limit below that), and needs ~15 GB of free disk
  while it prepares the model (6.2 GB after).

## Several requests at once (`--multi`)

`./serve --multi N` serves N requests together: every pass over the ~6 GB of weights produces one token for each of
them. Speculation is off in this mode; `--ctx` is per stream. A system prompt (and tool list) that the streams share is
read once, kept on disk, and loaded by every stream that needs it.

| 8 vCPU / 8 GB, Ice Lake Xeon (2026-11-11) | one stream (`--no-spec`) | `--multi 4`, four short prompts together |
|---|---|---|
| tok/s (one stream: server decode rate; `--multi`: wall clock, prompt reading included) | 9.61 | **21.96 total = 2.28×** one stream |
| context | 4,096 | 2,048 per stream (8,192 total) |
| RAM (RssAnon / MemAvailable) | 6.18 GiB / 1.25 GiB | **6.75 GiB / 0.67 GiB** |

- Each stream's greedy output is byte-identical to the same request alone (12/12).
- With ~800-token prompts the total falls to 7–10 tok/s: a newcomer's prompt is read on its own, and the other streams
  pause for those batches (that keeps outputs identical).
- 8 streams leave < 0.3 GB free on an 8 GB machine, so `serve` warns above 6.
- **Agents that share a system prompt** (measured 2026-11-25 on 8 vCPU / 8 GB Ice Lake boxes; every agent sends a
  1.5k–3.9k-token prompt whose ending changes each step, 1.2k–1.8k tokens of it a shared system prompt + tools): the
  server reads 32 % (4 streams) or 46 % (2 streams) of the prompt tokens instead of all of them, and a step of all
  agents takes 58–71 s instead of 157–177 s with 4 streams (2.5–2.8×), 85 s instead of 168–170 s with 2 (2.0×).
  It costs no memory, and the replies are byte-identical to `--no-resume` and to each request alone (every request
  compared). The gain is the shared part: a stream still reads everything after the system prompt again.
- The single-stream server's exact resume point (one checkpoint per stream, ~150 MiB each) is off with `--multi`; it
  can be tried with `./serve --multi N -- --ctx-checkpoints 1` (experimental; 4 streams with it leave < 0.1 GB free on 8 GB).
- Speculation inside `--multi` is not offered: a first look with 2 streams on 8 GB ran at 0.4–0.7× the speed of
  `--multi 2` without it, with replies that no longer matched the request alone; with 4 streams it ran out of memory.
- One user wanting the fastest single reply: plain `./serve`. Several users, agents or best-of-N
  sampling: `--multi`.

## LoRA adapters (experimental)

GGUF LoRA adapters made for Qwen3.8-27B load through llama-server's own flag, passed after `--`:

    ./serve -- --lora Qwen3.8-27B-opencode-lora-F16.gguf

The adapter is applied at run time next to the ternary weights, which stay as they are. Tested with the OpenCode
adapter ([harness-hub/Qwen3.8-27B-opencode-adapted-GGUF](https://huggingface.co/harness-hub/Qwen3.8-27B-opencode-adapted-GGUF),
319 MB) on one 8 vCPU / 8 GB Ice Lake box, 6 prompts × 128 tokens:

| | decode tok/s, median | free memory |
|---|---|---|
| `./serve` | 14.7 | 0.24 GB |
| `./serve` + adapter | 8.4 | none left (the box was out of memory) |
| `./serve --no-spec` | 8.0 | 1.25 GB |
| `./serve --no-spec` + adapter | 6.5 | 0.93 GB |

The adapter loads, changes the output and tool calls stay well-formed; speculative decoding still accepts drafts at the
same rate. On 8 GB use `--no-spec` with an adapter, or a machine with more memory. Not measured: whether an adapter
trained on the full-precision model improves this ternary build on any task.

Requests with an active adapter do not read or write the shared prefix states on disk, which belong to the base model.
Prompt reuse and checkpoints in memory still work.

