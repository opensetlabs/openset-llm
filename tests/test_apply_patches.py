import contextlib
import importlib.util
import io
import shutil
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path
from unittest import mock

ROOT = Path(__file__).resolve().parents[1]
SPEC = importlib.util.spec_from_file_location("apply_patches", ROOT / "scripts" / "apply_patches.py")
apply_patches = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(apply_patches)


def write(path, text):
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_bytes(text.encode())


class ApplyPatches(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.work = Path(self.temp.name)
        self.repo = self.work / "repo"
        self.llama = self.work / "llama.cpp"
        for name in apply_patches.KERNELS:
            write(self.repo / "kernels" / name, f"kernel {name}\n")
        write(self.repo / "patches" / "0001-ops.patch",
              "diff --git a/ggml/src/ggml-cpu/ops.cpp b/ggml/src/ggml-cpu/ops.cpp\n"
              "--- a/ggml/src/ggml-cpu/ops.cpp\n"
              "+++ b/ggml/src/ggml-cpu/ops.cpp\n"
              "@@ -1 +1 @@\n"
              "-base\n"
              "+patched\n")
        for rel in apply_patches.PATCHED:
            write(self.llama / rel, "base\n")
        write(self.llama / "src/llama-graph.h", "// graph\n#include <cstdint>\n")
        write(self.llama / "src/llama-vocab.cpp", "// vocab\n#include \"llama-vocab.h\"\n")
        write(self.llama / "tools/mtmd/deprecation-warning.cpp", "// warn\n#include <cstdio>\n")
        (self.llama / "ggml" / "src" / "ggml-cpu").mkdir(parents=True, exist_ok=True)

    def git(self, *args):
        if not shutil.which("git"):
            self.skipTest("git is required")
        r = subprocess.run(["git", *args], cwd=self.llama, text=True, capture_output=True)
        self.assertEqual(r.returncode, 0, r.stderr)
        return r

    def init_repo(self):
        self.git("init", "-q")
        self.git("config", "core.autocrlf", "false")
        self.git("add", "-A")

    def run_main(self, *argv):
        out, err = io.StringIO(), io.StringIO()
        with mock.patch.object(apply_patches, "__file__", str(self.repo / "scripts" / "apply_patches.py")):
            with mock.patch.object(apply_patches.sys, "argv", ["apply_patches.py", *argv]):
                with contextlib.redirect_stdout(out), contextlib.redirect_stderr(err):
                    rc = apply_patches.main()
        return rc, out.getvalue(), err.getvalue()

    def test_usage_and_missing_checkout(self):
        rc, _, err = self.run_main()
        self.assertEqual(rc, 2)
        self.assertIn("usage:", err)
        rc, _, err = self.run_main(str(self.work / "missing"))
        self.assertEqual(rc, 2)
        self.assertIn("not a llama.cpp checkout", err)

    def test_main_applies_patch_and_keeps_kernels_in_sync(self):
        self.init_repo()
        write(self.llama / "ggml/src/ggml-cpu/ops.cpp", "dirty\n")
        rc, out, err = self.run_main(str(self.llama))
        self.assertEqual(rc, 0, err)
        self.assertIn("applied: 0001-ops.patch", out)
        self.assertEqual((self.llama / "ggml/src/ggml-cpu/ops.cpp").read_text(), "patched\n")
        for name in apply_patches.KERNELS:
            self.assertEqual((self.llama / "ggml/src/ggml-cpu" / name).read_text(), f"kernel {name}\n")
        self.assertIn("#include <cstdlib>", (self.llama / "src/llama-graph.h").read_text())
        self.assertIn("#include <cstdlib>", (self.llama / "src/llama-vocab.cpp").read_text())
        self.assertIn("#include <cstdlib>", (self.llama / "tools/mtmd/deprecation-warning.cpp").read_text())

    def test_main_is_idempotent(self):
        self.init_repo()
        rc, _, err = self.run_main(str(self.llama))
        self.assertEqual(rc, 0, err)
        first = {rel: (self.llama / rel).read_bytes() for rel in
                 ["ggml/src/ggml-cpu/ops.cpp", "src/llama-graph.h", "src/llama-vocab.cpp",
                  "tools/mtmd/deprecation-warning.cpp"]}
        rc, out, err = self.run_main(str(self.llama))
        self.assertEqual(rc, 0, err)
        self.assertIn("applied: 0001-ops.patch", out)
        for rel, data in first.items():
            self.assertEqual((self.llama / rel).read_bytes(), data, rel)
        graph = (self.llama / "src/llama-graph.h").read_text()
        self.assertEqual(graph.count("#include <cstdlib>"), 1)

    def test_failed_patch_is_reported(self):
        self.init_repo()
        write(self.repo / "patches" / "0002-bad.patch",
              "diff --git a/ggml/src/ggml-cpu/ops.cpp b/ggml/src/ggml-cpu/ops.cpp\n"
              "--- a/ggml/src/ggml-cpu/ops.cpp\n"
              "+++ b/ggml/src/ggml-cpu/ops.cpp\n"
              "@@ -1 +1 @@\n"
              "-does-not-match\n"
              "+bad\n")
        rc, _, err = self.run_main(str(self.llama))
        self.assertNotEqual(rc, 0)
        self.assertIn("failed to apply 0002-bad.patch", err)
        self.assertEqual((self.llama / "ggml/src/ggml-cpu/ops.cpp").read_text(), "patched\n")

    def test_port_windows_tolerates_missing_anchor(self):
        write(self.llama / "src/llama-vocab.cpp", "// no anchor\n")
        buf = io.StringIO()
        with contextlib.redirect_stdout(buf):
            apply_patches.port_windows(self.llama)
        self.assertEqual(buf.getvalue().count("anchor not found"), 1)
        self.assertNotIn("cstdlib", (self.llama / "src/llama-vocab.cpp").read_text())


if __name__ == "__main__":
    unittest.main()
