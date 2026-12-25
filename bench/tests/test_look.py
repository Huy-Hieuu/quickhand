"""The black check of bench/look.py, on images made here."""
import os, struct, sys, tempfile, unittest, zlib

sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
import look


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


if __name__ == "__main__":
    unittest.main()
