import os
from pathlib import Path
import shutil
import signal
import subprocess
import tempfile
import unittest


class QuickReadinessTest(unittest.TestCase):
    """quick.sh waits 300 s for its server's /health. A server that is still alive but never answers must end the
    run with a message, not fall through to the measurement (which then fails with a Python traceback)."""

    def test_server_that_never_answers_stops_the_run(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            for d in ("bench", "commands", "home/bin"):
                (root / d).mkdir(parents=True)
            shutil.copy(Path(__file__).with_name("quick.sh"), root / "bench/quick.sh")

            def script(path, text):
                path.write_text("#!/bin/bash\n" + text)
                path.chmod(0o755)

            script(root / "home/bin/llama-server", "exit 0\n")
            script(root / "commands/curl", "exit 7\n")                   # nothing answers on the port
            script(root / "commands/seq", "echo 1; echo 2; echo 3\n")    # three polls stand in for 300
            script(root / "commands/sleep", "exit 0\n")
            script(root / "commands/python3", 'touch "$TEST_ROOT/measured"\n')
            script(root / "serve", 'echo "loading..."\nexec /bin/sleep 60\n')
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
            self.assertNotEqual(proc.returncode, 0)
            self.assertIn("did not answer on port 8191", stderr)
            self.assertFalse((root / "measured").exists(), "measured a server that never became ready")
            self.assertNotIn("openset-llm quick check", stdout)


if __name__ == "__main__":
    unittest.main()
