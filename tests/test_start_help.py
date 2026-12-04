import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]


class StartHelp(unittest.TestCase):
    """`./start ... --help` prints the usage. Before anything is installed, a --help that is not the first argument
    must not fall through to the first-run install (a multi-GB model download)."""

    def run_start(self, *options):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            app, prefix = root / 'app', root / 'prefix'
            app.mkdir()
            shutil.copyfile(ROOT / 'start', app / 'start')
            for name, body in (('install.sh', 'echo installed >> "$MARKS"\n'), ('serve', 'echo "serve $*" >> "$MARKS"\n')):
                (app / name).write_text('#!/bin/sh\n' + body)
                (app / name).chmod(0o755)
            env = {**os.environ, 'OPENSET_LLM_HOME': str(prefix), 'MARKS': str(root / 'marks')}
            result = subprocess.run(['bash', str(app / 'start'), *options], env=env,
                                    text=True, capture_output=True, timeout=10)
            marks = root / 'marks'
            return result, marks.read_text() if marks.exists() else ''

    def test_help_after_other_options_prints_usage_without_installing(self):
        for options in (('--help',), ('-h',), ('--port', '9000', '--help'), ('--no-webui', '-h')):
            with self.subTest(options=options):
                result, marks = self.run_start(*options)
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertIn('start: one command', result.stdout)
                self.assertNotIn('First run', result.stdout)
                self.assertEqual(marks, '')

    def test_help_among_llama_server_flags_is_passed_on(self):
        result, marks = self.run_start('--no-webui', '--', '--help')
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn('installed', marks)
        self.assertIn('serve --no-webui -- --help', marks)


if __name__ == '__main__':
    unittest.main()
