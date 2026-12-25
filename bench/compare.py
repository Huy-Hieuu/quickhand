#!/usr/bin/env python3
"""Layer 2 for every tool, and falsifier X3 of docs/spec.md: calls and bytes per completed task.

Usage: compare.py --name NAME [--reps 20] [--tools quickhand,cua-driver,agent-desktop,axmd,agentcursor] [--tools-dir DIR]
It types and presses in our own windows only. Each tool's way of doing a task is in bench/idioms.py.
"""
import argparse, json, os, sys, tempfile, time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import idioms, run, tools


def attempt(way, tool, fixture, task):
    """One task by one tool, judged from the fixture's log."""
    fixture.reset()
    fixture.events()
    count = {"calls": 0, "bytes": 0, "images": 0}

    def do(reply):
        count["calls"] += 1
        count["bytes"] += reply.bytes_in + len(reply.text.encode())
        count["images"] += reply.images
        said.append(run.clean(reply.text))
        return reply.text

    said, error = [], {}
    start = time.perf_counter()
    try: getattr(way, task)(do, tool)
    except Exception as e: error = {"error": run.clean(f"{type(e).__name__}: {e}")}
    ms = (time.perf_counter() - start) * 1000
    time.sleep(0.05)        # an event can reach the log just after the reply
    events = fixture.events()
    ok = idioms.TASKS[task][2](events, fixture.reset()) and not error
    return {"ok": ok, **error, "ms": round(ms, 1), **count, "came_to_front": any(e["event"] in ("app_active", "window_key") for e in events), **({} if ok else {"said": said})}


def x3(rows):
    """Bytes and calls of quickhand against each other tool, over the tasks both completed at least once."""
    mine, others = {}, {}
    for r in rows:
        if r["ok"]: (mine if r["tool"] == "quickhand" else others.setdefault(r["tool"], {})).setdefault(r["task"], []).append(r)
    mid = lambda some, key: run.percentile([r[key] for r in some], 50)
    out, worst = [], None
    for tool, by_task in others.items():
        both = [t for t in by_task if t in mine]
        if not both: continue
        share = {key: 100 * sum(mid(mine[t], key) for t in both) / sum(mid(by_task[t], key) for t in both) for key in ("bytes", "calls")}
        out.append(f"| {tool} | {', '.join(both)} | {share['bytes']:.0f} % | {share['calls']:.0f} % |")
        if worst is None or share["bytes"] > worst[1]: worst = (tool, share["bytes"])
    if not out: return ["X3: nothing to compare"]
    return ["| quickhand against | tasks both completed | bytes | calls |", "|---|---|---|---|", *out, "",
            f"X3: {worst[1]:.0f} percent of the bytes of {worst[0]}, the closest other. " + ("Above 70 percent, so the claim of token efficiency is dropped." if worst[1] > 70 else "At most 70 percent, so the claim stands.")]


def summary(meta, rows):
    out = ["# " + meta["name"], "", run.conditions(meta), "`done` is judged from the fixture's log, bytes are requests plus replies. Raw data: `compare.jsonl`."]
    for task, (_, what, _) in idioms.TASKS.items():
        groups = {}
        for r in rows:
            if r["task"] == task: groups.setdefault(r["tool"], []).append(r)
        if not groups: continue
        out += ["", f"## {what}", "", "| Tool | done | calls | bytes | images | p50 ms | came to front |", "|---|---|---|---|---|---|---|"]
        for tool, some in groups.items():
            good = [r for r in some if r["ok"]]
            mid = lambda key: run.percentile([r[key] for r in good], 50) if good else "n/a"
            out.append(f"| {tool} | {len(good)}/{len(some)} | {mid('calls')} | {mid('bytes')} | {mid('images')} | {mid('ms')} | {sum(r['came_to_front'] for r in some)} |")
    return "\n".join(out + ["", "## X3", ""] + x3(rows) + ["", "## Notes", ""] + [f"- {n}" for n in meta["not_measured"] or ["Nothing was left out."]]) + "\n"


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--name", required=True)
    parser.add_argument("--reps", type=int, default=20)
    parser.add_argument("--tools", default="quickhand,cua-driver,agent-desktop,axmd,agentcursor")
    parser.add_argument("--tools-dir", default=os.path.join(run.ROOT, ".build/tools"))
    args = parser.parse_args()
    directory, meta = run.prepare(args, ["form", "triple"], app=True)
    rows, notes = [], meta["not_measured"]
    with run.saved(directory, meta, "compare.jsonl", rows, summary) as record, tempfile.TemporaryDirectory(prefix="qh") as tmp:
        for kind in ("form", "triple"):
            fixture = run.open_fixture(kind, tmp)
            live = []
            try:
                for i, way in enumerate(way() for way in idioms.ALL):
                    if way.tool.name not in args.tools.split(","): continue
                    tool, name = way.tool(args.tools_dir, os.path.join(tmp, f"{kind}{i}")), way.tool.name + way.variant
                    lacking = [task for task, (where, _, _) in idioms.TASKS.items() if where == kind and not hasattr(way, task)]
                    if lacking: notes.append(f"{name} on {kind}: no way written for {', '.join(lacking)}")
                    if not os.path.exists(tool.bin): notes.append(f"{name}: not installed"); continue
                    if hasattr(tool, "scope"): tool.scope([run.BUNDLES[kind]])
                    run.unlocked()
                    try: tool.start(fixture.app, fixture.pid)
                    except Exception as error: notes.append(f"{name} on {kind}: did not start, {run.clean(str(error))}"); continue
                    live.append((name, way, tool))
                for i in range(args.reps):
                    for task, (where, _, _) in idioms.TASKS.items():
                        if where != kind: continue
                        first = i % max(1, len(live))
                        for name, way, tool in live[first:] + live[:first]:
                            if not hasattr(way, task): continue
                            run.unlocked()
                            record({"tool": name, "task": task, "fixture": kind, **attempt(way, tool, fixture, task)})
            finally:
                for _, _, tool in live:
                    try: tool.stop()
                    except Exception: pass
                fixture.close()


if __name__ == "__main__":
    main()
