# Use it from your tools

The server speaks the OpenAI API at `http://127.0.0.1:8080/v1`. It checks no API key, so give clients that insist on
one any value. `/v1/models` lists the model the server was started with under the name `openset-llm`; use that name
in requests. Start it with `openset-llm serve` (one-line install) or `./serve` (clone); add `--no-webui` for the API
alone.

Everything on this page was run on 2026-12-09 against this release, on an 8 vCPU / 8 GB cloud machine installed with
the one-line installer, with the 9B model unless a row says otherwise. What is listed under "Not tried" was not.

## curl

```sh
curl http://127.0.0.1:8080/v1/chat/completions -H 'Content-Type: application/json' \
  -d '{"messages":[{"role":"user","content":"Write a haiku about cache misses."}]}'
```

`bash scripts/smoke-test.sh` checks the health endpoint, the model list and one reply in one go.

## OpenAI Python SDK

```python
from openai import OpenAI   # pip install openai
client = OpenAI(base_url="http://127.0.0.1:8080/v1", api_key="unused")
reply = client.chat.completions.create(model="openset-llm",
    messages=[{"role": "user", "content": "Write a haiku about cache misses."}])
print(reply.choices[0].message.content)
```

Streaming:

```python
for chunk in client.chat.completions.create(model="openset-llm", stream=True,
        messages=[{"role": "user", "content": "Count from one to ten in words."}]):
    if chunk.choices and chunk.choices[0].delta.content:
        print(chunk.choices[0].delta.content, end="", flush=True)
```

Tool calls (function calling) come back in the standard `tool_calls` field:

```python
tools = [{"type": "function", "function": {"name": "get_weather", "description": "Current weather for a city",
          "parameters": {"type": "object", "properties": {"city": {"type": "string"}}, "required": ["city"]}}}]
r = client.chat.completions.create(model="openset-llm", tools=tools,
    messages=[{"role": "user", "content": "What is the weather in Lisbon right now?"}])
call = r.choices[0].message.tool_calls[0].function
print(call.name, call.arguments)   # the run printed: get_weather with {"city": "Lisbon"}
```

## A coding agent (aider)

A coding agent sends the file it edits and its own instructions, so give the server more than the default 4k of
context. On an 8 GB machine the 9B model keeps speculative decoding on at 16k; the 27B model runs 8k with plain
decoding there (see [tuning.md](tuning.md)).

```sh
pip install aider-chat
openset-llm serve --no-webui --ctx 16384          # in another terminal; add --model 27b --ctx 8192 for the 27B
export OPENAI_API_BASE=http://127.0.0.1:8080/v1 OPENAI_API_KEY=unused
aider --model openai/openset-llm --edit-format whole --no-show-model-warnings stats.py
```

What was run: aider 0.86.2 was asked, in one message (`--message "..." --yes-always --no-git --no-stream` added to
the command above), to add a `median()` function to a two-line `stats.py`. With
the 9B model at `--ctx 16384` the edit was applied in 13 s and the function was correct; with the 27B model at
`--ctx 8192` in 35 s, also correct. One small edit each: this shows the wiring works, it is not a measure of
how well either model does agentic coding.

## Open WebUI

Open WebUI runs as its own server and uses openset-llm as its OpenAI connection:

```sh
pip install open-webui
openset-llm serve --no-webui          # in another terminal
OPENAI_API_BASE_URL=http://127.0.0.1:8080/v1 OPENAI_API_KEY=unused ENABLE_OLLAMA_API=False \
  WEBUI_AUTH=False open-webui serve --port 3000     # then open http://127.0.0.1:3000
```

What was run: Open WebUI 0.14.0 started, listed `openset-llm` as its only model and answered a chat request sent
through its own API (`/api/chat/completions`), with the 9B model behind it. We did not click through the browser
page. Two things to know on a small machine: `pip install open-webui` pulls in PyTorch, and its default wheels
carry several GB of GPU libraries, so install the CPU wheels first
(`pip install torch --index-url https://download.pytorch.org/whl/cpu`); and Open WebUI needs memory of its own.
With the 9B model the two together used 3.5 GB of the 8 GB machine. A 27B model leaves about 0.2 GB free on 8 GB, so
we did not try Open WebUI next to it there: use a machine with more memory, or the built-in chat page. `WEBUI_AUTH=False` turns Open WebUI's login off, which
is only for a machine nobody else can reach.

## Not tried

Other agents and gateways that speak the OpenAI API (Continue, Cline, OpenCode, LiteLLM and others) should work the
same way: point their base URL at `http://127.0.0.1:8080/v1` and give any key. We have not run them against this
release. Community guides for some of them are in review:
[#15](https://github.com/opensetlabs/openset-llm/pull/15), [#28](https://github.com/opensetlabs/openset-llm/pull/28).

The server has no authentication. Keep it on `127.0.0.1`, or put it behind a proxy that adds it, before exposing it
to a network.
