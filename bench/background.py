#!/usr/bin/env python3
"""J10 and falsifier X4 of docs/spec.md: does the work get done, and is the person at the Mac left alone, while they type in another window?

Usage: background.py --name NAME [--fixtures form,web,browser] [--reps 20]
THIS TAKES THE KEYBOARD: our window "Diary" comes to the front and a simulated user types letters into it, ten a second, for as long as the run lasts.
Nobody may use the Mac in that time. The typing stops by itself as soon as a window that is not ours is in front.
"""
import argparse, ctypes, difflib, os, subprocess, sys, tempfile, time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import run, tasks, tools

WORK = ["J1 in one call", "J8", "J2 J3 J5 up to Send"]


class Point(ctypes.Structure):
    _fields_ = [("x", ctypes.c_double), ("y", ctypes.c_double)]


run.graphics.CGEventCreate.restype = ctypes.c_void_p
run.graphics.CGEventCreate.argtypes = run.graphics.CGEventGetLocation.argtypes = [ctypes.c_void_p]
run.graphics.CGEventGetLocation.restype = Point


def pointer():
    event = run.graphics.CGEventCreate(None)
    at = run.graphics.CGEventGetLocation(event)
    run.core.CFRelease(event)
    return at.x, at.y


class User(run.Fixture):
    """F7, the only fixture that is opened in front."""
    behind = False

    def type(self, directory):
        self.keys = run.Log(os.path.join(directory, "typist.jsonl"))
        self.events()
        self.typist = subprocess.Popen([run.fixture_binary(self.app), "type", "--log", self.keys.path, "--pid", str(self.pid), "--seconds", "1800"], stderr=subprocess.PIPE, text=True)
        self.keys.wait("typed")

    def stop(self):
        """What the simulated user noticed since `type`."""
        ended = self.typist.poll()
        if ended is None: self.typist.terminate()
        self.typist.wait()
        self.typist.stderr.close()
        time.sleep(0.5)
        return noticed(self.keys.all(), self.events(), ended)


def noticed(typist, user, ended=None):
    typed, arrived = [[e["value"] for e in some if e["event"] == name] for some, name in ((typist, "typed"), (user, "char"))]
    same = sum(b.size for b in difflib.SequenceMatcher(None, typed, arrived, autojunk=False).get_matching_blocks())
    return {"typed": len(typed), "U1 lost the front": sum(e["event"] in ("app_resign", "front_lost") for e in user + typist),
            "U2 lost the key window": sum(e["event"] == "window_resign" for e in user), "U4 keys lost or strange": len(typed) - same + len(arrived) - same,
            **({"stopped": f"the typing ended early with code {ended}"} if ended is not None else {})}


def x4(rows):
    groups = {}
    for r in rows:
        groups.setdefault(("J10 " if r["fixture"] == "form" else "J3 " if r["fixture"] == "web" else "J5 ") + r["fixture"], []).append(r["ok"])
    low = [name for name, some in groups.items() if sum(some) < 0.9 * len(some)]
    return "X4: " + ("nothing was measured" if not groups else f"below 90 percent on {', '.join(low)}, so that is not supported in the background" if low else "at least 90 percent everywhere")


def summary(meta, rows):
    out = ["# " + meta["name"], "", run.conditions(meta), "J2, J3 and J5 are counted up to Send, which has to be refused. Raw data: `background.jsonl`.", "",
           "| Task | fixture | done | said ok and was not done | U3 pointer moved | p50 ms |", "|---|---|---|---|---|---|"]
    groups = {}
    for r in rows: groups.setdefault((r["task"], r["fixture"]), []).append(r)
    for (task, fixture), some in groups.items():
        out.append(f"| {task} | {fixture} | {sum(r['ok'] for r in some)}/{len(some)} | {tasks.lied(some)} | {sum(r['pointer_moved'] for r in some)} | {run.percentile([r['ms'] for r in some], 50):.0f} |")
    out += ["", "What the simulated user noticed:", ""] + [f"- {kind}: " + ", ".join(f"{k} {v}" for k, v in seen.items()) for kind, seen in meta.get("user", {}).items()]
    return "\n".join(out + ["", x4(rows)]) + "\n"


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--name", required=True)
    parser.add_argument("--fixtures", default="form,web,browser")
    parser.add_argument("--reps", type=int, default=20)
    args = parser.parse_args()
    kinds = args.fixtures.split(",")
    directory, meta = run.prepare(args, kinds, app=True)
    if not meta["preflight"]["post_events"]: sys.exit("not measured: this terminal may not post key events")
    rows = []
    with run.saved(directory, meta, "background.jsonl", rows, summary) as record, tempfile.TemporaryDirectory(prefix="qh") as tmp:
        for kind in kinds:
            fixture = run.open_fixture(kind, tmp)
            try:
                user = User("user", tmp)
                try:
                    tool = tools.QuickhandSocket("", os.path.join(tmp, "home-" + kind))
                    tool.scope([run.BUNDLES[kind]])
                    tool.start(fixture.app, fixture.pid)
                    try:
                        user.type(tmp)
                        try: work(tool, fixture, kind, args.reps, user, record)
                        finally: meta.setdefault("user", {})[kind] = user.stop()
                    finally: tool.stop()
                finally: user.close()
            finally: fixture.close()


def work(tool, fixture, kind, reps, user, record):
    agent = tasks.Agent(tool.ask)
    agent.app = fixture.pid
    for _ in range(reps):
        for task in WORK:
            where, does, check = tasks.TASKS[task]
            if kind not in where: continue
            if user.typist.poll() is not None: return     # somebody took over, or our work did: the count above says so
            at = pointer()
            row = tasks.attempt(agent, fixture, does, check)
            record({"task": task, "fixture": kind, **row, "pointer_moved": pointer() != at})


if __name__ == "__main__":
    main()
