# Native Windows

`openset-llm` runs on 64-bit Windows without WSL. The PowerShell scripts build the same engine and kernels as the
Linux installer, download the model, and install a native `llama-server.exe`.

Requirements:

- 64-bit Windows 10 or 11, PowerShell 5.1 or newer.
- A 64-bit Intel/AMD CPU. The 256-bit AVX2 kernels are the fast path; older CPUs still build but are slower.
- Git, CMake, Ninja, Python 3 and `curl.exe` on `PATH` (`curl.exe` ships with Windows 10 1803+).
- A working GPU driver with Vulkan if you want to use the GPU (`shared` or `vram` memory modes).
- Disk space for the model plus about 2 GB for the engine and build tools. The default 27B model needs 8 GB of RAM
  ([model table](models.md)).

`install.ps1` downloads the LLVM-MinGW toolchain into `C:\openset-llm\toolchain` when no compiler is configured.
Everything it writes stays under `OPENSET_LLM_HOME` (default `C:\openset-llm`).

## Install

From a clone:

```powershell
git clone https://github.com/opensetlabs/openset-llm
cd openset-llm
powershell -ExecutionPolicy Bypass -File .\install.ps1 -Check   # optional: CPU, RAM, Vulkan SDK
powershell -ExecutionPolicy Bypass -File .\install.ps1 -Model 4b
powershell -ExecutionPolicy Bypass -File .\start.ps1
```

`-Model` accepts `27b` (default), `27b-2.5`, `9b`, `4b` or `2b`. The installer downloads the GGUF from Hugging
Face, verifies its checksum when one is known, and downloads the matching MTP head for speculative decoding when
available (use `-NoMtp` to skip the head). Speculation is off by default on Windows; enable it with `--spec` on
`start.ps1`/`serve.ps1`.

### One command with `get.ps1`

`get.ps1` downloads the latest release sources, runs the installer, keeps the scripts under
`%LOCALAPPDATA%\openset-llm\app` and writes `openset-llm.cmd` to `%LOCALAPPDATA%\openset-llm\bin`:

```powershell
Invoke-WebRequest https://raw.githubusercontent.com/opensetlabs/openset-llm/main/get.ps1 -OutFile "$env:TEMP\get.ps1"
powershell -ExecutionPolicy Bypass -File "$env:TEMP\get.ps1"
& "$env:LOCALAPPDATA\openset-llm\bin\openset-llm.cmd"
```

Add `%LOCALAPPDATA%\openset-llm\bin` to `PATH` to use `openset-llm` from any terminal:

```powershell
openset-llm                              # start the server (any serve.ps1 option works)
openset-llm serve -Model 4b -Port 9000  # server only
openset-llm install -Model 9b           # add a model and make it the default
openset-llm check                       # what this machine will get
openset-llm update                      # move scripts to the latest release; models and engine stay
openset-llm version
```

## Run

`start.ps1` installs the engine/model if they are missing, then runs `serve.ps1` and waits in the foreground.
Ctrl+C stops the server.

```powershell
powershell -ExecutionPolicy Bypass -File .\start.ps1
powershell -ExecutionPolicy Bypass -File .\start.ps1 -Model 4b -MemoryMode shared -Port 9000
powershell -ExecutionPolicy Bypass -File .\start.ps1 -MemoryMode vram
```

`serve.ps1` starts only the server and accepts the same options:

- `-MemoryMode ram|shared|vram` (default `ram`): see memory modes below.
- `-NgL N`, `-VramMb M`, `-Ctx N`, `-Multi N`, `--spec`, `-NoSpec`, `-SpecDepth N`, `-NoWebui`, `-- <extra llama-server flags>`.
- `-Model 27b|27b-2.5|9b|4b|2b`.

The server listens on `http://127.0.0.1:8080`; the OpenAI-compatible API is at `/v1`. Standard Windows builds
set `LLAMA_BUILD_UI=OFF` because the prebuilt web UI does not match the pinned fork, so the root page has no chat
interface. Use the API: `start.ps1` prints the URL and does not open a browser, or connect any OpenAI-compatible
client. `-Webui` is only useful with a custom engine that actually includes a UI; `start.ps1` then probes the
root page before opening the browser.

```powershell
powershell -ExecutionPolicy Bypass -File .\scripts\smoke-test.ps1 -BaseUrl http://127.0.0.1:8080
```

The smoke test checks `/health`, `/v1/models` and one short `/v1/chat/completions` request.

## Memory modes

The mode is chosen when the server starts and is passed to `llama-server.exe` with `--fit off` so the engine never
silently changes the plan.

| Mode | Placement |
|---|---|
| `ram` | CPU/RAM only (`-dev none -ngl 0`); no GPU offload |
| `shared` | Vulkan GPU + RAM; as many trailing layers as fit in VRAM, the rest stay in RAM |
| `vram` | Vulkan GPU only; every layer, KV cache, recurrent state and MTP head on the GPU. Fails clearly if it does not fit |

`shared` and `vram` need an engine built with Vulkan. `install.ps1` builds it automatically when a Vulkan SDK with
`Bin\glslc.exe`, `Include\vulkan\vulkan.h` and `Include\spirv\unified1\spirv.hpp` is found through `VULKAN_SDK` or
under `C:\VulkanSDK`. Use `-Vulkan` to require the backend and `-NoVulkan` for a CPU-only engine. A GPU driver that
provides Vulkan is still required at run time.

Both GPU modes reject `--multi` above 1 and ignore KV quantization/adaptation flags with a note. Vulkan is optional:
on small or old GPUs CPU-only `ram` can be faster; measure before choosing. On one Windows test machine (Core
i5-4570, 16 GB RAM, Radeon RX550 4 GB) generation was faster in `ram` than with full Vulkan GPU offload:
2B 15 vs 9 tok/s and 4B 12 vs 5 tok/s. Prompt processing was similar or noisy (2B 62 vs 67 tok/s, 4B 29 vs 27
tok/s for 256 tokens). That is why `ram` is the default. The engine build is cached in `bin\.stamp`; changing the
patches or installer triggers a rebuild, and the build log is written under
`C:\openset-llm\logs`.

## Files and settings

- Engine, models, toolchain, sources and logs: `C:\openset-llm` (`OPENSET_LLM_HOME` overrides it).
  `models\default` records the model `serve.ps1` uses when `-Model` is omitted.
- `get.ps1` scripts: `%LOCALAPPDATA%\openset-llm\app`; launchers: `%LOCALAPPDATA%\openset-llm\bin`
  (`OPENSET_LLM_APP`, `OPENSET_LLM_BIN_DIR`).
- `OPENSET_LLM_MODEL`, `OPENSET_LLM_VERSION`, `OPENSET_LLM_TOOLCHAIN`, `VULKAN_SDK`, `HF_TOKEN` and `HF_ENDPOINT`
  are read when set.

## Windows limitations

- The embedded chat web UI is not built (see above); the OpenAI-compatible API and `llama-server` endpoints work.
- GPU memory planning for `shared`/`vram` and CPU-only server startup are implemented; Vulkan performance varies by
  driver and GPU, so use the CPU path if the GPU is slower.
- For systemd-style background service management on Windows, use WSL2 as described in
  [deployment.md](deployment.md); the native scripts are foreground processes stopped with Ctrl+C.
