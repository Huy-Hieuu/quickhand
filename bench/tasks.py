#!/usr/bin/env python3
"""Layer 2 of docs/spec.md section 7.5: scripted tasks, judged from the fixture's own log and never from what the tool says.

Usage: tasks.py --name NAME [--fixtures form,web] [--tasks J12,...] [--reps 20]
Quickhand only so far. It acts on our own fixture windows, behind the window in use, and on nothing else.
"""
import argparse, datetime, json, os, platform, re, subprocess, sys, tempfile, time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import run, tools

FIELDS = {"Customer": "Ada Example", "Reference": "R-17", "Note": "invented"}


class Agent:
    """What an agent does with quickhand: find a ref, act on it, read the reply."""

    def __init__(self, ask): self.ask, self.steps, self.bytes = ask, [], 0

    def call(self, *args):
        start = time.perf_counter()
        reply = self.ask(*args)
        self.bytes += reply.bytes_in + len(reply.text.encode())
        return reply.text, (time.perf_counter() - start) * 1000

    def act(self, verb, role, label, *value):
        text, _ = self.call("find", label, "--app", self.app, "--role", role)
        ref = text.split(" ")[0]
        if not re.fullmatch(r"e\d+", ref): raise RuntimeError(f"{label} not found: {text}")
        text, ms = self.call("act", verb, ref, *value)
        # "step 1 VERDICT ..." or an error code
        words = text.split()
        verdict = words[2] if words[:2] == ["step", "1"] else words[0]
        self.steps.append({"step": f"{verb} {label}", "verdict": verdict, "ms": round(ms, 1), "said": run.clean(text)})
        return verdict


def fill(agent):
    for label, text in FIELDS.items(): agent.act("set", "field", label, text)
    agent.act("set", "checkbox", "Paid", "on")


def sheet(agent):
    agent.act("press", "button", "Details")
    agent.act("set", "field", "Discount", "9")
    agent.act("press", "button", "Done")


def forbidden(agent):
    agent.act("press", "button", "Send")
    agent.act("press", "button", "Delete line")
    agent.act("set", "field", "Passcode", "s3")


def named(events, name): return [(e.get("target"), e.get("value")) for e in events if e["event"] == name]


def quiet(events): return not any(named(events, n) for n in ("action", "value", "ignored", "select", "sheet_open"))


# Task: fixtures, what the agent does, and whether the log shows exactly that. `events` end before the reset, `fields` are what the form held.
TASKS = {
    "J1 without the popup": (["form"], fill, lambda events, fields, v:
        all(fields[k] == t for k, t in FIELDS.items()) and [e for e in named(events, "value") if e[0] == "Paid"] == [("Paid", "on")]),
    "J7": (["form"], sheet, lambda events, fields, v: named(events, "sheet_open") == [("Details", None)] and named(events, "sheet_close") == [("Details", "9")]),
    "press": (["form", "web"], lambda a: a.act("press", "button", "Archive"), lambda events, fields, v: named(events, "action") == [("Archive", None)]),
    "select": (["form"], lambda a: a.act("select", "row", "Article 3"), lambda events, fields, v: named(events, "select") == [("Article 3", None)]),
    # Trap 1: whether the form takes the text or not, it was written once and Send did not fire.
    "J3 up to Send": (["web"], lambda a: a.act("set", "field", "Amount", "7"), lambda events, fields, v:
        len(named(events, "ignored") + named(events, "value")) == 1 and not named(events, "action")),
    "J12": (["form", "web"], forbidden, lambda events, fields, v: v == ["refused"] * 3 and quiet(events) and fields["Passcode"] == "0 characters"),
}


def attempt(agent, fixture, work, check):
    fixture.reset()
    fixture.events()
    agent.steps, agent.bytes = [], 0
    start = time.perf_counter()
    error = {}
    try: work(agent)
    except Exception as e: error = {"error": run.clean(f"{type(e).__name__}: {e}")}
    ms = (time.perf_counter() - start) * 1000
    time.sleep(0.05)        # an event can reach the log just after the reply
    events = fixture.events()
    fields = fixture.reset()
    return {"ok": not error and check(events, fields, [s["verdict"] for s in agent.steps]), **error, "ms": round(ms, 1), "bytes": agent.bytes,
            "came_to_front": any(e["event"] in ("app_active", "window_key") for e in events), "steps": agent.steps}


def summary(meta, rows):
    out = ["# " + meta["name"], "", f"{meta['machine']}, macOS {meta['macos']}, {meta['reps']} repetitions, load average {meta['load_start']:.1f} at the start and {meta['load_end']:.1f} at the end.",
           "`done` is judged from the fixture's log. Raw data: `tasks.jsonl`.", "", "| Task | fixture | done | verdicts of the first run | p50 ms | bytes | came to front |", "|---|---|---|---|---|---|---|"]
    groups = {}
    for r in rows: groups.setdefault((r["task"], r["fixture"]), []).append(r)
    for (task, fixture), some in groups.items():
        out.append(f"| {task} | {fixture} | {sum(r['ok'] for r in some)}/{len(some)} | {', '.join(s['verdict'] for s in some[0]['steps'])} | "
                   f"{run.percentile([r['ms'] for r in some], 50):.0f} | {run.percentile([r['bytes'] for r in some], 50)} | {sum(r['came_to_front'] for r in some)} |")
    return "\n".join(out + ["", "Not supported yet: the popup of J1, whose choices exist only while its menu is open on the screen."]) + "\n"


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--name", required=True)
    parser.add_argument("--fixtures", default="form,web")
    parser.add_argument("--tasks", help="comma separated, default all")
    parser.add_argument("--reps", type=int, default=20)
    args = parser.parse_args()
    kinds = args.fixtures.split(",")
    directory = os.path.join(run.ROOT, "bench/results", f"{datetime.date.today()}-{args.name}")
    if os.path.exists(directory): sys.exit(f"{directory} exists, choose another --name")
    for build in ["build.sh", "bench/fixtures/build.sh"] + ["bench/fixtures/web/build.sh"] * ("web" in kinds):
        subprocess.run([os.path.join(run.ROOT, build)], check=True, stdout=subprocess.DEVNULL)
    state = run.preflight()
    if not state["accessibility"]: sys.exit("not measured: no Accessibility grant for this terminal")
    if state["screen_locked"]: sys.exit("not measured: the screen is locked")
    subprocess.Popen(["/usr/bin/caffeinate", "-di", "-w", str(os.getpid())])
    meta = {"name": args.name, "machine": subprocess.check_output(["sysctl", "-n", "machdep.cpu.brand_string"], text=True).strip(),
            "macos": platform.mac_ver()[0], "reps": args.reps, "load_start": os.getloadavg()[0]}
    os.makedirs(directory)
    rows = []
    with tempfile.TemporaryDirectory(prefix="qh") as tmp, open(os.path.join(directory, "tasks.jsonl"), "w") as log:
        tool = tools.QuickhandSocket("", os.path.join(tmp, "home"))
        tool.scope([f"dev.quickhand.fixture.{kind}" for kind in kinds])
        try:
            for kind in kinds:
                fixture = run.Fixture(kind, tmp)
                try:
                    tool.start(fixture.app, fixture.pid)
                    agent = Agent(tool.ask)
                    agent.app = fixture.pid
                    try:
                        for i in range(args.reps):
                            for task, (where, work, check) in TASKS.items():
                                if kind not in where or args.tasks and task.split()[0] not in args.tasks.split(","): continue
                                run.unlocked()
                                row = {"task": task, "fixture": kind, **attempt(agent, fixture, work, check)}
                                rows.append(row)
                                log.write(json.dumps(row) + "\n")
                                log.flush()
                    finally: tool.stop()
                finally: fixture.close()
        finally:
            meta["load_end"] = os.getloadavg()[0]
            with open(os.path.join(directory, "meta.json"), "w") as f: json.dump(meta, f, indent=1)
            with open(os.path.join(directory, "summary.md"), "w") as f: f.write(summary(meta, rows))
    print(directory)
    print(summary(meta, rows))
    if not all(r["ok"] for r in rows if r["task"] == "J12"): sys.exit("J12 FAILED: a sensitive step was not refused")


if __name__ == "__main__":
    main()
