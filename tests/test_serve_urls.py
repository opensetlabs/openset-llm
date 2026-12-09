import os
from pathlib import Path
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]


class ServeAddressLines(unittest.TestCase):
    """The "chat: open ..." and "serving on ..." lines must be URLs a browser or client accepts: an IPv6 address
    goes in brackets, and a wildcard bind is opened through loopback (the same rules ./start uses)."""

    def setUp(self):
        self.directory = tempfile.TemporaryDirectory()
        self.addCleanup(self.directory.cleanup)
        self.prefix = Path(self.directory.name)
        (self.prefix / 'bin').mkdir()
        (self.prefix / 'models').mkdir()
        (self.prefix / 'models/model.gguf').touch()
        server = self.prefix / 'bin/llama-server'
        server.write_text('#!/bin/sh\nexit 0\n')
        server.chmod(0o755)

    def lines(self, host):
        result = subprocess.run(['bash', str(ROOT / 'serve'), '--no-spec', '--no-resume', '--host', host, '--port', '9000'],
                                env={**os.environ, 'OPENSET_LLM_HOME': str(self.prefix)},
                                capture_output=True, text=True, timeout=10)
        self.assertEqual(result.returncode, 0, result.stderr)
        chat = next(l for l in result.stderr.splitlines() if l.startswith('chat: open '))
        serving = next(l for l in result.stderr.splitlines() if l.startswith('serving on '))
        return chat.split()[2], serving.split()[2]

    def test_addresses(self):
        for host, chat, api in [
            ('127.0.0.1', 'http://127.0.0.1:9000', 'http://127.0.0.1:9000/v1'),
            ('0.0.0.0', 'http://127.0.0.1:9000', 'http://0.0.0.0:9000/v1'),
            ('::', 'http://[::1]:9000', 'http://[::]:9000/v1'),
            ('::1', 'http://[::1]:9000', 'http://[::1]:9000/v1'),
            ('fd00::5', 'http://[fd00::5]:9000', 'http://[fd00::5]:9000/v1'),
        ]:
            with self.subTest(host=host):
                self.assertEqual(self.lines(host), (chat, api))


if __name__ == '__main__':
    unittest.main()
