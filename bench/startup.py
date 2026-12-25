#!/usr/bin/env python3
"""Process start floor: wall time and peak memory of the cheapest call of each tool.

No Accessibility permission is needed: the call asked of each tool reads no UI.
Usage: startup.py OUT.json NAME=CMD...   (CMD is split on spaces)
Rounds alternate between tools to cancel machine drift.
"""
import json, os, resource, subprocess, sys, time

def pct(xs, p):
    xs = sorted(xs)
    return xs[min(len(xs) - 1, int(round(p / 100 * (len(xs) - 1))))]

def once(argv, env):
    before = resource.getrusage(resource.RUSAGE_CHILDREN)
    t = time.perf_counter_ns()
    r = subprocess.run(argv, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, stdin=subprocess.DEVNULL, env=env)
    ms = (time.perf_counter_ns() - t) / 1e6
    after = resource.getrusage(resource.RUSAGE_CHILDREN)
    return ms, after.ru_maxrss, r.returncode

def main():
    out, specs = sys.argv[1], [a.split("=", 1) for a in sys.argv[2:]]
    rounds, warm = int(os.environ.get("ROUNDS", "40")), 3
    env = dict(os.environ)
    data = {name: {"cmd": cmd, "ms": [], "exit": None} for name, cmd in specs}
    for i in range(rounds + warm):
        for name, cmd in specs:
            ms, rss, code = once(cmd.split(" "), env)
            if i >= warm:
                data[name]["ms"].append(round(ms, 2))
                data[name]["exit"] = code
    for name, d in data.items():
        d["p50_ms"], d["p95_ms"], d["min_ms"] = pct(d["ms"], 50), pct(d["ms"], 95), min(d["ms"])
        print(f"{name:28s} p50 {d['p50_ms']:8.1f}  p95 {d['p95_ms']:8.1f}  min {d['min_ms']:8.1f}  exit {d['exit']}")
    json.dump({"rounds": rounds, "warmup_rounds": warm, "tools": data}, open(out, "w"), indent=1)

main()
