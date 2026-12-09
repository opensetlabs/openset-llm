import contextlib
import io
import json
import os
import sys
import tempfile
import unittest
from unittest import mock

import evaluate

PROBLEM = {'id': 'p1', 'entry_point': 'answer', 'src_prompt': 'def answer():\n', 'test': 'assert answer() == 42'}


class EvaluateRepsTest(unittest.TestCase):
    """evaluate.py grades outputs/<arm>/<id>.r0.txt (its docstring). Its rows carry no rep, so the reply of another
    rep (bench2.py --rep 1 writes <id>.r1.txt next to it) must not be graded as a second row for the same prompt."""

    def test_only_the_first_rep_is_graded(self):
        with tempfile.TemporaryDirectory() as d:
            problems = os.path.join(d, 'problems.jsonl')
            with open(problems, 'w') as f:
                f.write(json.dumps(PROBLEM) + '\n')
            arm = os.path.join(d, 'outputs', 'new')
            os.makedirs(arm)
            with open(os.path.join(arm, 'p1.r0.txt'), 'w') as f:
                f.write('def answer():\n    return 42\n')
            with open(os.path.join(arm, 'p1.r1.txt'), 'w') as f:
                f.write('def answer():\n    return 0\n')
            out = io.StringIO()
            with mock.patch.object(sys, 'argv', ['evaluate.py', problems, d]), contextlib.redirect_stdout(out):
                evaluate.main()
        rows = [json.loads(line) for line in out.getvalue().splitlines()]
        self.assertEqual([(r['arm'], r['prompt_id'], r['pass']) for r in rows], [('new', 'p1', True)])


if __name__ == '__main__':
    unittest.main()
