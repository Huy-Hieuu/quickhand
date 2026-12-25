#!/usr/bin/env python3
"""The live check of `look`: secrets are black, and a window that another one covers is still the one in the image.

Usage: look.py
Opens our form "Invoice 0042" behind the window in use, then a second copy of it in front, which covers the first. No typing and no clicks.
The images go to a temporary directory that is removed at the end, and only our own windows are in them.
Needs Accessibility and Screen Recording for the terminal, and ends without asking for either when one is missing.
"""
import argparse, os, struct, subprocess, sys, tempfile

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import run, tools


class Front(run.Fixture):
    behind = False


def pixels(path, longest=None):
    """The colors of all pixels. sips turns the image into the one format that is easy to read, and smaller when asked."""
    subprocess.run(["sips", *(["-Z", str(longest)] if longest else []), "-s", "format", "bmp", path, "--out", path + ".bmp"], check=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    with open(path + ".bmp", "rb") as f: data = f.read()
    start, width, height, bits = *struct.unpack_from("<I", data, 10), *struct.unpack_from("<ii", data, 18), *struct.unpack_from("<H", data, 28)
    step, line = bits // 8, (width * bits + 31) // 32 * 4
    return [data[start + y * line + x * step:][:3] for y in range(abs(height)) for x in range(width)]


def black(path):
    """The share of black pixels."""
    all = pixels(path)
    return sum(max(p) < 16 for p in all) / len(all)


def main():
    argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter).parse_args()
    for build in ["bench/fixtures/build.sh", "build.sh"]: subprocess.run([os.path.join(run.ROOT, build)], check=True, stdout=subprocess.DEVNULL)
    state = run.preflight()
    for name in ["accessibility", "screen_recording"]:
        if not state[name]: sys.exit(f"not measured: no {name} grant for this terminal")
    if state["screen_locked"]: sys.exit("not measured: the screen is locked")
    good = True
    with tempfile.TemporaryDirectory(prefix="qh") as tmp:
        os.mkdir(tmp + "/front")
        under = run.Fixture("form", tmp)
        try:
            tool = tools.Quickhand("", tmp + "/home")
            tool.start(under.app, under.pid)
            def look(name, *what):
                reply = tool.ask("look", *what, "--out", f"{tmp}/{name}")
                print(f"{name}: {run.clean(reply.text)}")
                if reply.failed: raise SystemExit("FAILED: no image")
                return f"{tmp}/{name}"
            def check(what, holds):
                nonlocal good
                good = good and holds
                print(("ok      " if holds else "FAILED  ") + what)
            try:
                tool.read()
                tool.aim("Passcode")
                check("a secure field is all black", black(look("secret", tool.ref)) == 1)
                tool.aim("Amount")
                check("an ordinary field is not", black(look("open", tool.ref)) < 0.5)
                alone = look("alone", "--app", str(under.pid))
                front = Front("form", tmp + "/front")
                try:
                    front.change()          # so the two copies do not look the same
                    covered = look("covered", "--app", str(under.pid))
                    tool.ask("see", "--app", front.pid)
                    other = look("other", "--app", str(front.pid))
                finally: front.close()
                read = lambda path: open(path, "rb").read()
                check("a covered window gives the same image as before", read(alone) == read(covered))
                check("and the one on top gives another", read(other) != read(covered))
            finally: tool.stop()
        finally: under.close()
    sys.exit(0 if good else 1)


if __name__ == "__main__":
    main()
