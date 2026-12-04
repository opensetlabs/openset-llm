import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest


class QuickOptionValuesTest(unittest.TestCase):
    """--prompts, --tokens, --port and --threads take a positive number. A missing value, 0 or a word must be refused
    before anything starts (they used to end in "unbound variable" or a ZeroDivisionError traceback from Python)."""

    def run_quick(self, *args):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            for d in ("bench", "commands", "home/bin"):
                (root / d).mkdir(parents=True)
            shutil.copy(Path(__file__).with_name("quick.sh"), root / "bench/quick.sh")
            for name, text in (("home/bin/llama-server", "exit 0\n"), ("commands/curl", "exit 7\n"),
                               ("serve", 'touch "$TEST_ROOT/started"\nexit 1\n')):
                (root / name).write_text("#!/bin/bash\n" + text)
                (root / name).chmod(0o755)
            env = dict(os.environ, TEST_ROOT=str(root), TMPDIR=str(root), OPENSET_LLM_HOME=str(root / "home"),
                       PATH=str(root / "commands") + os.pathsep + os.environ["PATH"])
            result = subprocess.run(["bash", str(root / "bench/quick.sh"), *args], env=env, capture_output=True,
                                    text=True, timeout=10)
            return result, (root / "started").exists()

    def test_bad_values_are_refused_before_a_server_starts(self):
        for option in ("--prompts", "--tokens", "--port", "--threads"):
            for value in ([], ["0"], ["000"], ["six"], ["-1"], ["2.5"]):
                with self.subTest(option=option, value=value):
                    result, started = self.run_quick(option, *value)
                    self.assertEqual(result.returncode, 2, result.stderr)
                    self.assertIn(f"{option} takes a positive number", result.stderr)
                    self.assertNotIn("unbound variable", result.stderr)
                    self.assertFalse(started)

    def test_good_values_reach_the_server_start(self):
        result, started = self.run_quick("--prompts", "3", "--tokens", "064", "--port", "8192", "--threads", "4")
        self.assertNotIn("takes a positive number", result.stderr)
        self.assertTrue(started, result.stderr)


if __name__ == "__main__":
    unittest.main()
