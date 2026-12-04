import os
from pathlib import Path
import shutil
import signal
import subprocess
import tempfile
import unittest


class QuickServerModeTest(unittest.TestCase):
    """The "server mode" column is what ./serve prints in parentheses on its "serving on" line. Values in it can carry
    parentheses of their own (speculation "on (lower-memory mode)", resume "on (shared prefix)"); the column must
    keep the whole list, not only the text after the last opening parenthesis."""

    def mode_column(self, serving_line):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            for d in ("bench", "commands", "home/bin"):
                (root / d).mkdir(parents=True)
            shutil.copy(Path(__file__).with_name("quick.sh"), root / "bench/quick.sh")

            def script(path, text):
                path.write_text("#!/bin/bash\n" + text)
                path.chmod(0o755)

            script(root / "home/bin/llama-server", "exit 0\n")
            script(root / "commands/curl", 'if [ ! -e "$TEST_ROOT/probed" ]; then touch "$TEST_ROOT/probed"; exit 1; fi\n'
                                           'while [ ! -e "$TEST_ROOT/up" ]; do /bin/sleep 0.01; done\nexit 0\n')
            script(root / "commands/python3", 'echo "| $LABEL | $MODE |"\n')
            script(root / "commands/lscpu", "printf 'Core(s) per socket: 1\nSocket(s): 1\n'\n")
            (root / "serving").write_text(serving_line + "\n")
            script(root / "serve", 'cat "$TEST_ROOT/serving" >&2\ntouch "$TEST_ROOT/up"\nexec /bin/sleep 60\n')
            env = dict(os.environ, TEST_ROOT=str(root), TMPDIR=str(root), OPENSET_LLM_HOME=str(root / "home"),
                       PATH=str(root / "commands") + os.pathsep + os.environ["PATH"])
            proc = subprocess.Popen(["bash", str(root / "bench/quick.sh")], env=env, stdout=subprocess.PIPE,
                                    stderr=subprocess.PIPE, text=True, start_new_session=True)
            try:
                stdout, stderr = proc.communicate(timeout=10)
            finally:
                try:
                    os.killpg(proc.pid, signal.SIGKILL)
                except ProcessLookupError:
                    pass
                proc.wait()
            self.assertEqual(proc.returncode, 0, stderr)
            row = next(line for line in stdout.splitlines() if line.startswith("| ./serve |"))
            return row[len("| ./serve | "):-len(" |")]

    def test_mode_with_nested_parentheses_is_kept_whole(self):
        for mode in ("speculation: on (lower-memory mode), streams: 1, ctx: 8192, thinking: off, resume: on",
                     "speculation: off, streams: 4, ctx: 8192, thinking: off, resume: on (shared prefix)",
                     "speculation: on, streams: 1, ctx: 4096, thinking: off, resume: on"):
            with self.subTest(mode=mode):
                self.assertEqual(self.mode_column(f"serving on http://127.0.0.1:8191/v1 ({mode})"), mode)


if __name__ == "__main__":
    unittest.main()
