# Installing and running

The short version is in the [README](../README.md#quick-start). This page has every route: one command, from source,
Docker, Windows (native or WSL2), prebuilt engines, and how to check an install.

Every route installs the default 27B model unless you name another: `./install.sh --model 9b` in a clone,
`OPENSET_LLM_MODEL=9b` in front of the one-line install, or `openset-llm install --model 9b` afterwards
([which models](models.md)). The sizes and memory figures on this page are the 27B's. The Docker image was tried with
the default model only.

## On your machine

**Which path will I get?** (Linux or WSL; no clone needed)

```sh
f=$(grep -m1 '^flags' /proc/cpuinfo); case "$f" in *avx512vbmi*avx512_vnni*|*avx512_vnni*avx512vbmi*) echo "fast path";; *avx512_vnni*) echo "partial fast path (AVX-512 without VBMI)";; *avx2*) echo "256-bit kernels (AVX2)";; *) echo "generic fallback: slow";; esac
```

Inside a clone, `./install.sh --check` says the same and checks your RAM.

**Linux (native build, fastest).** Needs 8 GB RAM, ~15 GB free disk while installing, and git. `install.sh` installs
cmake/ninja/compiler through apt when it can.

```sh
git clone https://github.com/opensetlabs/openset-llm && cd openset-llm && ./install.sh && ./serve
```

**Windows (native, no WSL).** Use PowerShell 5.1+ on 64-bit Windows 10/11. Git, CMake, Ninja, Python 3 and
`curl.exe` must be on `PATH`; the installer downloads the C/C++ toolchain itself. From a clone:

```powershell
powershell -ExecutionPolicy Bypass -File .\install.ps1 -Check
powershell -ExecutionPolicy Bypass -File .\install.ps1 -Model 4b
powershell -ExecutionPolicy Bypass -File .\start.ps1
```

Or install the latest release with `get.ps1` (printed in the [README](../README.md#quick-start)). The API listens
on `http://127.0.0.1:8080/v1`; standard Windows builds do not include the chat web page. Vulkan is built
automatically when the LunarG SDK is found (`-NoVulkan` for CPU-only), and `serve.ps1 -MemoryMode ram|shared|vram`
selects placement. Full prerequisites, commands and limitations: [docs/windows.md](windows.md).

**Docker** (portable build: picks the best kernel for whatever CPU it lands on). Give Docker at least 8 GB of memory.

```sh
git clone https://github.com/opensetlabs/openset-llm && cd openset-llm && docker build -t openset-llm .
docker run --rm -p 127.0.0.1:8080:8080 -v openset-llm-models:/data/models openset-llm   # no authentication: this machine only
```

The first `docker run` downloads the model (~7.3 GB) into the `openset-llm-models` volume; later runs start in ~40 s.

From release 0.3.4 on, each release also publishes this image, so you can skip the clone and the build:

```sh
docker run --rm -p 127.0.0.1:8080:8080 -v openset-llm-models:/data/models ghcr.io/opensetlabs/openset-llm
```

**Windows (WSL2).** WSL2 gets half of your RAM by default, so on a 16 GB PC raise it first. In PowerShell:

```powershell
wsl --install -d Ubuntu-24.04
notepad "$env:USERPROFILE\.wslconfig"     # add the two lines below, save, then run: wsl --shutdown
```

```ini
[wsl2]
memory=10GB
```

Then, in the Ubuntu shell, run the Linux one-liner above. Clone into your Linux home (`~`), not `/mnt/c`: reading the
model through `/mnt/c` is much slower. Most laptop CPUs (Intel 12th gen and newer) have no AVX-512 and get the 256-bit kernels.

**Mac.** Our kernels are x86 only (AVX-512 and AVX2). On Apple Silicon, use PrismML's own build of their fork with Metal
([PrismML-Eng/llama.cpp](https://github.com/PrismML-Eng/llama.cpp)), which is much faster there than any CPU path.
Intel Macs are not supported by `install.sh`.

**Test it** (any of the above):

```sh
curl http://127.0.0.1:8080/v1/chat/completions -H 'Content-Type: application/json' \
  -d '{"messages":[{"role":"user","content":"Write a haiku about cache misses."}]}'
```

Or check the health endpoint, the model list and one reply in one go: `bash scripts/smoke-test.sh` on Linux/macOS,
or `powershell -ExecutionPolicy Bypass -File scripts\smoke-test.ps1` on Windows.
To keep the Linux server running in the background as a systemd service, see [docs/deployment.md](deployment.md).

## In the cloud

- **Any Linux VM or container host** with 8 vCPU / 8 GB: the Linux recipe or the Docker image above (AVX-512 for the
  speeds on this page; AVX2-only hosts such as AMD Zen 2 / Zen 3 instances run on the 256-bit kernels).
- **Prebuilt binaries:** `./install.sh --prebuilt` fetches the engine attached to the latest release instead of
  building it (x86-64 Linux with glibc 2.35 or newer, such as Ubuntu 22.04 or Debian 12; no compiler needed). It
  checks the download against the release's `SHA256SUMS` and refuses an engine built from other patches or kernels
  than your checkout, so use it on a checkout of the latest release tag. Releases from 0.3.3 on carry one.
  `./install.sh --bin-url <tarball>` does the same with a tarball of your own (made by `scripts/package.sh`).
  A tarball runs on the Linux distribution it was built on or a newer one, so build it on the oldest one you want to
  support; `install.sh` checks that it starts before it downloads the model.

