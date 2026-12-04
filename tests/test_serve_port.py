import json
import os
from pathlib import Path
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]


class ServePortRange(unittest.TestCase):
    """A TCP port is 16 bits: serve must refuse a larger --port with a plain message instead of starting the engine
    with it (and printing an address nothing listens on)."""

    def setUp(self):
        self.directory = tempfile.TemporaryDirectory()
        self.addCleanup(self.directory.cleanup)
        self.prefix = Path(self.directory.name)
        (self.prefix / 'bin').mkdir()
        (self.prefix / 'models').mkdir()
        (self.prefix / 'models/model.gguf').touch()
        server = self.prefix / 'bin/llama-server'
        server.write_text('#!/usr/bin/env python3\nimport json, sys\nprint(json.dumps(sys.argv[1:]))\n')
        server.chmod(0o755)

    def serve(self, port):
        return subprocess.run(['bash', str(ROOT / 'serve'), '--no-spec', '--no-resume', '--port', port],
                              env={**os.environ, 'OPENSET_LLM_HOME': str(self.prefix)},
                              capture_output=True, text=True, timeout=10)

    def test_ports_past_65535_are_refused(self):
        for port in ('65536', '70000', '99999', '2147483647'):
            with self.subTest(port=port):
                result = self.serve(port)
                self.assertEqual(result.returncode, 2, result.stderr)
                self.assertIn('65535', result.stderr)
                self.assertEqual(result.stdout, '')

    def test_valid_ports_reach_the_server(self):
        for port, expected in (('1', '1'), ('8080', '8080'), ('065535', '65535'), ('0', '0')):
            with self.subTest(port=port):
                result = self.serve(port)
                self.assertEqual(result.returncode, 0, result.stderr)
                argv = json.loads(result.stdout)
                self.assertEqual(argv[argv.index('--port') + 1], expected)


if __name__ == '__main__':
    unittest.main()
