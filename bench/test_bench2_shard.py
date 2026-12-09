import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest

HERE = Path(__file__).resolve().parent


class ShardArgumentTest(unittest.TestCase):
    """--shard k/n takes every n-th prompt from the k-th. A k outside 0..n-1 selects nothing (or crashes for n = 0);
    it must be refused before any server starts, not end in BENCH_DONE with nothing measured."""

    def run_bench(self, shard):
        with tempfile.TemporaryDirectory() as d:
            root = Path(d)
            marker = root / 'started'
            (root / 'arms.json').write_text(json.dumps({'a': {'cmd': f'touch {marker}'}}))
            (root / 'prompts.jsonl').write_text(''.join(
                json.dumps({'id': f'p{i}', 'task': 't', 'messages': []}) + '\n' for i in range(4)))
            result = subprocess.run([sys.executable, str(HERE / 'bench2.py'), '--arms', str(root / 'arms.json'),
                                     '--prompts', str(root / 'prompts.jsonl'), '--out', str(root / 'res.jsonl'),
                                     '--shard', shard], cwd=HERE, capture_output=True, text=True, timeout=30)
            return result, marker.exists()

    def test_out_of_range_shards_are_refused(self):
        for shard in ('2/2', '6/6', '7/6', '-1/2', '0/0', '1', 'a/b'):
            with self.subTest(shard=shard):
                result, started = self.run_bench(shard)
                self.assertEqual(result.returncode, 2, result.stderr)
                self.assertIn('--shard', result.stderr)
                self.assertNotIn('BENCH_DONE', result.stderr)
                self.assertFalse(started)


if __name__ == '__main__':
    unittest.main()
