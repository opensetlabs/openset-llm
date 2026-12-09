import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]


class SmokeTestTimer(unittest.TestCase):
    """scripts/smoke-test.sh times the completion with `date +%s%3N`. Where `date` has no %N (macOS, BusyBox) the
    output is not a number, and Bash arithmetic on it printed "value too great for base" in place of the third OK."""

    def run_smoke(self, date_output):
        with tempfile.TemporaryDirectory() as tmp:
            tools = Path(tmp)
            for name in ('bash', 'grep', 'sed'):
                (tools / name).symlink_to(shutil.which(name))
            def executable(name, content):
                (tools / name).write_text(content)
                (tools / name).chmod(0o755)
            executable('curl', '#!/bin/sh\ncase "$*" in\n'
                               '  */v1/models*) echo \'{"data":[{"id":"openset-llm"}]}\' ;;\n'
                               '  */v1/chat/completions*) echo \'{"choices":[{"message":{"content":"ready"}}]}\' ;;\n'
                               'esac\nexit 0\n')
            executable('date', f'#!/bin/sh\necho "{date_output}"\n')
            return subprocess.run(['bash', str(ROOT / 'scripts/smoke-test.sh')], env={'PATH': str(tools)},
                                  capture_output=True, text=True, timeout=10)

    def test_date_without_nanoseconds_still_passes(self):
        result = self.run_smoke('17330000003N')   # what BSD date prints for +%s%3N
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stderr, '')
        self.assertEqual(result.stdout.count('    OK\n'), 3, result.stdout)
        self.assertIn('All smoke checks passed', result.stdout)

    def test_gnu_date_reports_the_elapsed_time(self):
        result = self.run_smoke('1733000000123')
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stderr, '')
        self.assertIn('    OK (0 ms)', result.stdout)


if __name__ == '__main__':
    unittest.main()
