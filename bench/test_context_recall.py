import contextlib
import io
import unittest
from unittest.mock import patch

import analyze


def fill(recall):
    return {"_box": "e2", "round": 0, "ctx": "8192", "ctx_n": 8192, "arm": "ours", "mode": "fill", "status": "ok",
            "decode_tok_s": 12.0, "prefill_tok_s": 30.0, "sha256": "reply", "recall": recall}


class ContextRecallTotalTest(unittest.TestCase):
    """The recall column counts the needles found out of the needles asked for. ctxrun.py grades one entry per key
    group of the prompt file, so the total is the length of each row's recall list, not 5 per row."""

    def recall_cell(self, rows):
        output = io.StringIO()
        with patch.object(analyze, "load", return_value=rows), \
             patch.object(analyze, "OUT", {}), patch.object(analyze, "REG", []), \
             contextlib.redirect_stdout(output):
            analyze.ctx()
        line = next(l for l in output.getvalue().splitlines() if l.startswith("| Ice Lake | 8k | ours |"))
        return line.rstrip(" |").rsplit("| ", 1)[1]

    def test_total_follows_the_number_of_keys(self):
        self.assertEqual(self.recall_cell([fill([1, 0, 1])]), "2/3")
        self.assertEqual(self.recall_cell([fill([1, 1, 0, 1, 1, 1, 1]), fill([1, 1, 1, 1, 1, 1, 1])]), "13/14")

    def test_five_keys_read_as_before(self):
        self.assertEqual(self.recall_cell([fill([1] * 5), fill([1, 1, 1, 0, 1])]), "9/10")


if __name__ == "__main__":
    unittest.main()
