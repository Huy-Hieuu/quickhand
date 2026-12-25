#!/usr/bin/env python3
"""An image of one window: the time and the bytes, for every tool that can give one.

Usage: images.py --name NAME [--tools a,b] [--fixtures form] [--reps 50] [--warmup 5] [--tools-dir DIR] [--limit 10] [--budget 60]
Each tool uses the call that gives an image and as little else as it can. Rounds alternate between the tools.
The window is our own form, behind the window in use. No typing and no clicks. The images are looked at for their size and thrown away.
Needs Accessibility and Screen Recording for the terminal, and ends without asking for either when one is missing.
"""
import argparse, os, re, subprocess, sys, tempfile, time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import look, run, tools

SHAPE = 560 / 650       # width to height of the form with its title bar


class File:
    """For a tool that writes a file. Reading the file is not timed, though an agent has to do it as well."""
    def fresh(self):
        self.shots = getattr(self, "shots", 0) + 1
        return os.path.join(self.home, f"shot{self.shots}")


class Quickhand(File, tools.Quickhand):
    mode = "cli, look"
    def start(self, app, pid):
        super().start(app, pid)
        self.read()                 # text first, or there is no image
    def image(self, path): return self.ask("look", "--app", self.pid, "--out", path)


class QuickhandMcp(tools.QuickhandMcp):
    mode = "mcp, look"
    def start(self, app, pid):
        super().start(app, pid)
        self.read()
    def image(self): return self.mcp.call("look", app=str(self.pid))


class AgentDesktopCli(File, tools.AgentDesktopCli):
    mode = "cli, screenshot"
    def image(self, path): return self.cli("screenshot", "--app", self.app, path)


class AgentDesktopMcp(File, tools.AgentDesktopMcp):
    mode = "mcp, screenshot"
    def image(self, path): return self.mcp.call("desktop_screenshot", app=self.app, output_path=path)


class Cua(tools.CuaDriverMcp):
    mode, format = "mcp, no tree, png", "png"
    def image(self): return self.call("get_window_state", pid=self.pid, window_id=self.window, include_accessibility_tree=False, screenshot_format=self.format)


class CuaJpeg(Cua): mode, format = "mcp, no tree, jpeg", "jpeg"


class Peekaboo(File, tools.Peekaboo):
    mode = "see, no elements"
    def image(self, path): return self.do("see", "--no-elements", "--path", path + ".png")


class Axcli(File, tools.Axcli):
    mode = "cli, screenshot"
    def image(self, path): return self.do("screenshot", "-o", path + ".png")


class Agentcursor(tools.Agentcursor):
    mode = "cli, screenshot"
    def image(self): return self.cli("screenshot", "--app", self.pid)       # it chooses the file and names it


class ComputerHarness(File, tools.ComputerHarness):
    mode = "daemon, capture_window"
    def start(self, app, pid):
        super().start(app, pid)
        self.window = int(self.python(f'print(max(list_windows(app={pid}), key=lambda w: w["w"] * w["h"])["window_id"])').text)
    def image(self, path): return self.python(f"print(capture_window(window_id={self.window}, path={path!r}))")


ALL = [Quickhand, QuickhandMcp, AgentDesktopCli, AgentDesktopMcp, Cua, CuaJpeg, Peekaboo, Axcli, Agentcursor, ComputerHarness]


def judge(data):
    """Size in pixels, and whether it can be the form: its shape, and neither empty nor black."""
    with tempfile.TemporaryDirectory(prefix="qh") as tmp:
        path = tmp + "/image"
        with open(path, "wb") as f: f.write(data)
        said = subprocess.run(["sips", "-g", "pixelWidth", "-g", "pixelHeight", path], capture_output=True, text=True).stdout
        size = [int(n) for n in re.findall(r"pixel(?:Width|Height): (\d+)", said)]
        if len(size) != 2: return 0, 0, False
        small = look.pixels(path, 64)
        common = max(small.count(p) for p in set(small)) / len(small)
        return *size, abs(size[0] / size[1] - SHAPE) < 0.08 and common < 0.97 and sum(max(p) < 16 for p in small) < len(small) / 2


def measure(tool, fixture, kind, op):
    """One repetition. A change before each, so that no tool can answer with the image from before."""
    fixture.reset()
    fixture.change()
    fixture.events()
    pids = tool.pids()
    (cpu, _), (app_cpu, _) = run.usage(pids), run.usage([fixture.pid])
    path = tool.fresh() if isinstance(tool, File) else None
    start = time.perf_counter_ns()
    reply = tool.image(path) if path else tool.image()
    ms = (time.perf_counter_ns() - start) / 1e6
    (cpu_after, resident), (app_cpu_after, _) = run.usage(pids), run.usage([fixture.pid])
    events, data = fixture.events(), reply.image
    if data is None:
        named = tools.first(r"(?m)^/\S+\.jpg$", reply.text)
        for file in filter(None, [path, path and path + ".png", named]):
            if os.path.exists(file):
                with open(file, "rb") as f: data = f.read()
                os.unlink(file)
    width, height, shows = judge(data) if data else (0, 0, False)
    ok = shows and not reply.failed
    return {"ms": round(ms, 3), "ok": ok, **({} if ok else {"said": run.clean(reply.text)}), "image_bytes": len(data or b""), "width": width, "height": height,
            "bytes_in": reply.bytes_in, "bytes_out": len(reply.text.encode()), "cpu_ms": round(reply.cpu_ms + cpu_after - cpu, 3), "rss_kb": reply.rss_kb + resident,
            "app_cpu_ms": round(app_cpu_after - app_cpu, 3), "activated": any(e["event"] in ("app_active", "window_key") for e in events)}


def summary(meta, rows):
    out = ["# " + meta["name"], "", run.conditions(meta), "Raw data: `images.jsonl`.", "Times cover completed repetitions only: an image in the shape of the window that is not empty.",
           "quickhand looks for secret fields before and after each image and paints them black. That is in its time.", "A tool that writes a file still leaves the reading of it to the agent, and that is not in its time."]
    groups = {}
    for r in rows: groups.setdefault(r["fixture"], {}).setdefault(f"{r['tool']} ({r['mode']})", []).append(r)
    for fixture, by_tool in groups.items():
        out += ["", f"## {fixture}", "", "| Tool | done | p50 ms | p95 ms | min ms | image bytes | pixels | text out | bytes in | CPU ms | app CPU ms | came to front |", "|---|---|---|---|---|---|---|---|---|---|---|---|"]
        lines = []
        for tool, some in by_tool.items():
            good = [r for r in some if r["ok"]]
            front = sum(r.get("activated", False) for r in some)
            if not good:
                lines.append((float("inf"), f"| {tool} | 0/{len(some)} | " + " | ".join(["n/a"] * 9) + f" | {front} |"))
                continue
            mid, ms = lambda key: run.percentile([r[key] for r in good], 50), [r["ms"] for r in good]
            lines.append((mid("ms"), f"| {tool} | {len(good)}/{len(some)} | {mid('ms'):.1f} | {run.percentile(ms, 95):.1f} | {min(ms):.1f} | {mid('image_bytes')} | {mid('width')}x{mid('height')} | "
                          f"{mid('bytes_out')} | {mid('bytes_in')} | {mid('cpu_ms'):.1f} | {mid('app_cpu_ms'):.1f} | {front} |"))
        out += [line for _, line in sorted(lines)]
    return "\n".join(out + ["", "## Not measured, and notes", ""] + [f"- {n}" for n in meta["not_measured"] or ["Nothing was left out."]]) + "\n"


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--name", required=True)
    parser.add_argument("--tools", help="comma separated tool names, default all")
    parser.add_argument("--fixtures", default="form", choices=["form"])
    parser.add_argument("--reps", type=int, default=50)
    parser.add_argument("--warmup", type=int, default=5)
    parser.add_argument("--tools-dir", default=os.path.join(run.ROOT, ".build/tools"))
    parser.add_argument("--limit", type=float, default=10)
    parser.add_argument("--budget", type=float, default=60)
    args = parser.parse_args()
    args.cold = 0
    tools.limit = args.limit
    directory, meta = run.prepare(args, [args.fixtures], app=True)
    # Checked before any tool starts: some of them would ask the person for it.
    if not meta["preflight"]["screen_recording"]: sys.exit("not measured: no Screen Recording grant for this terminal")
    rows = []
    with run.saved(directory, meta, "images.jsonl", rows, summary) as record, tempfile.TemporaryDirectory(prefix="qh") as tmp:
        adapters = []
        for i, cls in enumerate(ALL):
            if args.tools and cls.name not in args.tools.split(","): continue
            tool = cls(args.tools_dir, os.path.join(tmp, f"home{i}"))
            if os.path.exists(tool.bin): adapters.append(tool)
            else: meta["not_measured"].append(f"{cls.name} ({cls.mode}): not installed")
        if not args.tools: meta["not_measured"].append("axmd: it has no call for an image")
        meta["tools"] = [{"tool": t.name, "mode": t.mode, "version": t.version()} for t in adapters]
        fixture = run.open_fixture(args.fixtures, tmp)
        try:
            run.bench(adapters, fixture, args.fixtures, args, lambda tool, kind, op, phase, row: record({"tool": tool.name, "mode": tool.mode, "fixture": kind, **row}),
                      meta["not_measured"], {args.fixtures: ["image"]}, measure)
        finally: fixture.close()


if __name__ == "__main__":
    main()
