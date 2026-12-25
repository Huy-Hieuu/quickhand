"""The black check of bench/look.py, on images made here."""
import os, struct, sys, tempfile, unittest, zlib

sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
import images, look, run, tools
from test_run import FakeFixture, FakeTool


def png(path, rows):
    chunk = lambda kind, data: struct.pack(">I", len(data)) + kind + data + struct.pack(">I", zlib.crc32(kind + data))
    raw = b"".join(b"\0" + b"".join(bytes(p) for p in row) for row in rows)
    with open(path, "wb") as f:
        f.write(b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", len(rows[0]), len(rows), 8, 2, 0, 0, 0)) + chunk(b"IDAT", zlib.compress(raw)) + chunk(b"IEND", b""))


class Look(unittest.TestCase):
    def test_black(self):
        with tempfile.TemporaryDirectory() as tmp:
            for name, rows, share in [("all", [[(0, 0, 0)] * 5] * 3, 1), ("none", [[(255, 255, 255)] * 5] * 3, 0), ("some", [[(0, 0, 0)] * 5, [(200, 0, 0)] * 5], 0.5)]:
                png(f"{tmp}/{name}", rows)
                self.assertEqual(look.black(f"{tmp}/{name}"), share)

    def test_images(self):
        """Only an image in the shape of the window that shows something counts, from a file or from the reply."""
        fixture, rows, skipped = FakeFixture(), [], []
        shapes = {"good": (56, 65), "wide": (65, 30), "empty": (56, 65), "none": None}
        class Fake(images.File, FakeTool):
            def __init__(self, mode, inside=False): super().__init__(fixture, mode); self.home, self.inside = tmp, inside
            def image(self, path):
                shape = shapes[self.mode]
                if shape: png(path, [[(255, 255, 255) if self.mode == "empty" or (x + y) % 9 else (0, 90, 200) for x in range(shape[0])] for y in range(shape[1])])
                reply = self.reply("ok")
                if self.inside:
                    with open(path, "rb") as f: reply.image = f.read()
                return reply
        with tempfile.TemporaryDirectory() as tmp:
            for tool in [Fake("good"), Fake("good", True), Fake("wide"), Fake("empty"), Fake("none")]:
                rows.append({"tool": "fake", "mode": f"{tool.mode} {tool.inside}", "fixture": "form", **run.attempt(tool, fixture, "form", "image", images.measure)})
        self.assertEqual([r["ok"] for r in rows], [True, True, False, False, False], rows)
        self.assertEqual((rows[0]["width"], rows[0]["height"]), (56, 65))
        text = images.summary({"name": "t", "machine": "m", "macos": "0", "reps": 1, "load_start": 1, "load_end": 2, "not_measured": []}, rows)
        self.assertIn("| fake (wide False) | 0/1 | n/a", text)
        self.assertEqual({line.count("|") for line in text.splitlines() if line.startswith("|")}, {13})


if __name__ == "__main__":
    unittest.main()
