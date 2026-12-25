#!/usr/bin/env python3
"""Apply openset-llm's kernels and patches to a pinned PrismML llama.cpp checkout on any OS.

Usage: python scripts/apply_patches.py <llama.cpp checkout>
Idempotent: resets the patched files before copying kernels and applying the patches.
"""
import pathlib
import subprocess
import sys

KERNELS = [
    "ptq1-win.h",
    "ptq1-common.h",
    "ptq1-drop.h",
    "ptq1-fast.inc",
    "ptq1-panel.inc",
    "ptq1-vbmi.inc",
    "ptq1-avx2.inc",
    "x1-q4k.inc",
    "attn-fast.inc",
    "kvq.h",
]
PATCHED = [
    "ggml/src/ggml-cpu/ggml-cpu.c",
    "ggml/src/ggml-cpu/ops.cpp",
    "src/models/qwen35.cpp",
    "src/llama-context.cpp",
    "tools/server/server-context.cpp",
    "common/chat.h",
    "common/common.h",
    "common/arg.cpp",
    "ggml/include/ggml.h",
    "ggml/src/ggml.c",
]


def run(args: list[str], cwd: pathlib.Path | None = None) -> subprocess.CompletedProcess:
    return subprocess.run(args, cwd=cwd, text=True, capture_output=True)


def port_windows(src: pathlib.Path) -> None:
    """Small source fixes the fork needs on Windows toolchains (idempotent)."""
    for rel, needle, include in [
        ("src/llama-graph.h", "#include <cstdint>\n", "#include <cstdlib>\n"),
        ("src/llama-vocab.cpp", "#include \"llama-vocab.h\"\n", "#include <cstdlib>\n"),
        ("tools/mtmd/deprecation-warning.cpp", "#include <cstdio>\n", "#include <cstdlib>\n"),
    ]:
        p = src / rel
        s = p.read_text(encoding="utf-8")
        if include not in s:
            if needle not in s:
                print(f"warning: {rel}: anchor not found for {include.strip()}")
                continue
            s = s.replace(needle, needle + include, 1)
            p.write_text(s, encoding="utf-8")


def main() -> int:
    if len(sys.argv) != 2:
        print("usage: apply_patches.py <llama.cpp checkout>", file=sys.stderr)
        return 2
    repo = pathlib.Path(__file__).resolve().parent.parent
    src = pathlib.Path(sys.argv[1]).resolve()
    cpu = src / "ggml" / "src" / "ggml-cpu"
    if not cpu.is_dir():
        print(f"not a llama.cpp checkout: {src}", file=sys.stderr)
        return 2
    for name in KERNELS:
        data = (repo / "kernels" / name).read_bytes()
        (cpu / name).write_bytes(data)
    r = run(["git", "-C", str(src), "checkout", "-q", "--", *PATCHED])
    if r.returncode != 0:
        print(r.stderr.strip(), file=sys.stderr)
        return r.returncode
    for patch in sorted((repo / "patches").glob("0*.patch")):
        r = run(["git", "-C", str(src), "apply", str(patch)])
        if r.returncode != 0:
            print(f"failed to apply {patch.name}: {r.stderr.strip()}", file=sys.stderr)
            return r.returncode
        print(f"applied: {patch.name}")
    port_windows(src)
    return 0


if __name__ == "__main__":
    sys.exit(main())
