# Windows port

openset-llm ships Linux-only. This port makes the engine build and run on
native Windows (x86-64), using the same CPU kernels (AVX-512 where the CPU
has it, the 256-bit AVX2 / AVX-VNNI kernels where it does not) and the same
OpenAI-compatible server.

## What changed

The engine is a patch set on PrismML's llama.cpp fork plus the kernel sources
in `kernels/`. On Linux the kernels include `<pthread.h>` and use
`aligned_alloc`. On Windows those need adaptation because the fork's
`ggml-cpu.c` defines its own `pthread_t` / `pthread_create` / `pthread_join`
shim (Win32 HANDLE threads), so `<pthread.h>` cannot be included in the same
translation unit.

The kernel changes are all guarded by `#if defined(_WIN32)` and are inert on
Linux:

- `kernels/ptq1-avx2.inc` — the M = 1 ternary matmul kernel. The kernels only
  need a mutex, so on Windows a zero-initializable `SRWLOCK` is used as the
  `pthread_mutex_t` shim (`AcquireSRWLockExclusive` / `ReleaseSRWLockExclusive`).
  Aligned heap buffers use `ptq1_win_aligned_alloc` / `ptq1_win_aligned_free`,
  which are `aligned_alloc` / `free` on Linux and `_aligned_malloc` /
  `_aligned_free` on Windows.
- `kernels/attn-fast.inc` — the attention kernel. Same aligned allocation/free
  pair. Fast attention is disabled on builds without AVX-512 so the scalar
  fallback is not reached through this kernel.
- `tests/kernel_avx2.c` — uses the same allocation/free pair and one set of
  F16C conversion helpers across compilers.

No Linux code path is affected: the guards compile to the original Linux
branches unchanged.

## Building

Requirements:

- llvm-mingw (clang + winpthreads), e.g. the UCRT toolchain. The build uses
  `clang` / `clang++` with `-march=native` (via `GGML_NATIVE=ON`), so the
  kernel variant is picked for the host CPU.
- CMake (>= 3.16) and Ninja.
- git (to apply the patches).

Then, from the repo root:

```powershell
# clang.exe/clang++.exe on PATH (llvm-mingw or equivalent)
powershell -ExecutionPolicy Bypass -File scripts\build-win.ps1
# or: -MinGW <llvm-mingw root>
```

The script copies `kernels/*` into the fork's `ggml/src/ggml-cpu/`, applies the
10 patches in `patches/`, and builds with CMake + Ninja. The output is
`prism-llama\build\bin\llama-server.exe`.

Note: `_WIN32_WINNT=0x0A00` (Windows 10) is set in the C/CXX flags because
cpp-httplib (used by llama-server) requires it.

## Running

The model preparation (download + MTP graft) is the same as on Linux — see
`install.sh` and `scripts/graft_mtp.py`. The `graft_mtp.py` script is pure
Python (needs numpy + pyyaml) and is cross-platform.

Start the server (analogous to `./serve`):

```powershell
$env:GGML_PTQ1_AVX2 = "1"
llama-server.exe -m model.gguf -t 8 -c 4096 -ub 256 -np 1 `
    --cache-ram 0 --ctx-checkpoints 1 --reasoning off `
    --host 127.0.0.1 --port 8080 --alias openset-llm `
    --spec-type draft-mtp --spec-draft-n-max 2
```

The OpenAI-compatible API is at `http://127.0.0.1:8080/v1`, the same as on
Linux.

## Measured on this port

- Intel Core Ultra 5 225H (Meteor Lake, AVX2 + AVX-VNNI, no AVX-512), 14 cores
  (6 P + 8 E), 31.5 GB RAM, Windows 11.
- With `-t 8`, speculative decoding (depth 2) and the `fl128` fast variant:
  **10–13 tok/s** decode on code prompts, ~5.8 tok/s on prose.
- The kernel prefetch constant `PTQ1A_PF` (default 1024) was tuned to **2048**
  for this CPU class (higher memory latency than the project's Ice Lake test
  boxes); the optimum is CPU-dependent and should be re-measured per machine.

## Limitations

- The `ptq1-drop.h` page-release optimization (Linux `madvise`) is a no-op on
  Windows; the source model pages stay mapped after the repack. With enough
  RAM this is not a problem.
- Speculative-decoding fusions that are AVX-512-only (patch 0003 / X1) are
  compiled out on an AVX2 build, as on Linux.
