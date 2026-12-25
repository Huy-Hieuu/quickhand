"""The verdict of X2, from rows as bench/notify gives them."""
import os, sys, unittest

sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
import changes

ROW = {"fixture": "form", "kind": "text", "changed": True, "heard": 1, "same": True, "late": False, "stopped": "", "quick_ms": 5, "full_ms": 20, "quick_trips": 20, "full_trips": 91}


class Changes(unittest.TestCase):
    def test_verdict(self):
        good = [ROW] * 99 + [{**ROW, "heard": 0, "same": False}]
        self.assertIn("| form | text | 100 | 1 | 1 | 0 | 20 | 91 | 5.0 | 20.0 |", changes.verdict(good))
        self.assertEqual(changes.verdict(good)[-1], "X2: at most 1 percent wrong on every fixture")
        bad = good + [{**ROW, "fixture": "web", "same": False}, {**ROW, "changed": False, "same": False}]
        self.assertIn("more than 1 percent wrong on web,", changes.verdict(bad)[-1])
        self.assertEqual(changes.verdict([])[-1], "X2: nothing was measured")


if __name__ == "__main__":
    unittest.main()
