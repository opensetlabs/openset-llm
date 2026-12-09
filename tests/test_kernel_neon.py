from pathlib import Path
import platform
import shutil
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]


class NeonKernel(unittest.TestCase):
    """kernels/ptq1-neon.inc against the scalar reference (tests/kernel_neon.c), bit for bit. Runs on an AArch64
    machine whose compiler targets a CPU with the dot-product extension (every Apple Silicon Mac; on Linux a
    Cortex-A76 / Neoverse N1 or newer with -mcpu=native)."""

    def test_kernels_match_the_scalar_reference(self):
        compiler = shutil.which('cc') or shutil.which('clang') or shutil.which('gcc')
        if platform.machine() not in ('arm64', 'aarch64') or not compiler:
            self.skipTest('needs an AArch64 C compiler')
        with tempfile.TemporaryDirectory() as tmp:
            exe = Path(tmp) / 'kernel-neon'
            build = subprocess.run([compiler, '-O2', '-mcpu=native', '-I', str(ROOT / 'kernels'),
                                    str(ROOT / 'tests/kernel_neon.c'), '-o', str(exe), '-lm'],
                                   capture_output=True, text=True)
            if build.returncode != 0 and 'dot-product extension' in build.stderr:
                self.skipTest('this CPU has no dot-product extension')
            self.assertEqual(build.returncode, 0, build.stderr)
            run = subprocess.run([str(exe)], capture_output=True, text=True, timeout=300)
            self.assertEqual(run.returncode, 0, run.stdout + run.stderr)
            self.assertIn('failures=0', run.stdout)
            self.assertIn('dot=sdot', run.stdout)

    def test_the_kernel_is_on_by_default_on_macos_only(self):
        source = (ROOT / 'kernels/ptq1-neon.inc').read_text()
        apple = source.index('#if defined(__APPLE__)')
        other = source.index('#else', apple)
        self.assertIn('atoi(s) != 0 : 1;', source[apple:other])
        self.assertIn('atoi(s) != 0 : 0;', source[other:source.index('#endif', other)])

    def test_apply_copies_the_kernel(self):
        self.assertIn('kernels/ptq1-neon.inc', (ROOT / 'patches/apply.sh').read_text())


if __name__ == '__main__':
    unittest.main()
