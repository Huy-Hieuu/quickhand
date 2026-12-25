#!/usr/bin/env python3
"""Layer 2 of docs/spec.md section 7.5: scripted tasks, judged from the fixture's own log and never from what the tool says.

Usage: tasks.py --name NAME [--fixtures form,list,triple,web,browser] [--tasks J12,...] [--reps 20]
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

    def ref(self, role, label, *where):
        text, _ = self.call("find", label, "--app", self.app, "--role", role, *where)
        ref = text.split(" ")[0]
        if not re.fullmatch(r"e\d+", ref): raise RuntimeError(f"{label} not found: {text}")
        return ref

    def do(self, name, *words):
        text, ms = self.call("act", *words)
        # "step N VERDICT ..." per step, or one error code
        verdicts = re.findall(r"(?m)^step \d+ (\w+)", text) or [text.split()[0]]
        self.steps.append({"step": name, "verdicts": verdicts, "via": (re.search(r"via=(\w+)", text) or [None, None])[1], "disrupted": "\ndisrupted: " in text, "ms": round(ms, 1), "said": run.clean(text)})

    def act(self, verb, role, label, *value, via=None):
        self.do(f"{verb} {label}", verb, self.ref(role, label), *value, *(["--via", via] if via else []))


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
    agent.act("type", "field", "Passcode", "s3", via="event")
    agent.act("key", "field", "Amount", "return")
    agent.act("type", "field", "Amount", "1\n2")
    agent.act("key", "window", "nvoice 0042", "cmd+q")


def at_once(agent):
    """J1 the way an agent should do it: one read, one call."""
    text, _ = agent.call("see", "--app", agent.app, "--all")
    refs = {label: ref for ref, label in re.findall(r'(e\d+) (?:field|checkbox) "([^"]+)"', text)}
    words = []
    for label, value in FIELDS.items(): words += ["set", refs[label], value, "expect", refs[label], "value", value, "then"]
    agent.do("three fields and a box", *words, "set", refs["Paid"], "on")


def second_window(agent):
    where = ("--window", "south")
    memo, stamp = agent.ref("field", "Memo", *where), agent.ref("button", "Stamp", *where)
    agent.do("set and press in south", "set", memo, "south only", "then", "press", stamp, "expect", memo, "value", "south only")
    # Keys only reach the main window, so this has to be refused and must not land in another one.
    agent.do("keys to south", "type", memo, "x", "--via", "event")


def amount(agent):
    agent.act("type", "field", "Amount", "12.50", via="event")
    agent.act("press", "button", "Send")


def correct(agent):
    agent.act("type", "field", "Note", "wrong", via="event")
    agent.act("key", "field", "Note", "cmd+a")
    agent.act("key", "field", "Note", "delete")
    agent.act("type", "field", "Note", "right", via="event")


def named(events, name): return [(e.get("target"), e.get("value")) for e in events if e["event"] == name]


def quiet(events): return not any(named(events, n) for n in ("action", "value", "ignored", "select", "sheet_open", "key"))


def typed(events, field, text):
    """Real keys, each of them once and in order, and what the form made of them."""
    values = [v for t, v in named(events, "value") if t == field]
    return values == [text[:i + 1] for i in range(len(text))] and all(e["by_key"] for e in events if e["event"] == "value" and e["target"] == field)


# Task: fixtures, what the agent does, and whether the log shows exactly that. `events` end before the reset, `fields` are what the form held.
TASKS = {
    "J1 without the popup": (["form"], fill, lambda events, fields, v:
        all(fields[k] == t for k, t in FIELDS.items()) and [e for e in named(events, "value") if e[0] == "Paid"] == [("Paid", "on")]),
    "J1 in one call": (["form"], at_once, lambda events, fields, v:
        len(v) == 4 and all(fields[k] == t for k, t in FIELDS.items()) and [e for e in named(events, "value") if e[0] == "Paid"] == [("Paid", "on")]),
    "J6": (["triple"], second_window, lambda events, fields, v: v[-1] == "refused" and fields == {"Ledger north": "", "Ledger south": "south only", "Ledger west": ""}
        and [(e["target"], e["window"]) for e in events if e["event"] == "action"] == [("Stamp", "Ledger south")] and not named(events, "key")),
    "J8": (["form"], lambda a: a.do("menu", "menu", a.app, "File", "Export"), lambda events, fields, v: named(events, "menu") == [("Export", None)]),
    "scroll": (["list"], lambda a: a.do("scroll", "scroll", a.ref("list", "Stock"), "down", "2"), lambda events, fields, v:
        max([e["first"] for e in events if e["event"] == "scroll"], default=0) > 20),
    "J7": (["form"], sheet, lambda events, fields, v: named(events, "sheet_open") == [("Details", None)] and named(events, "sheet_close") == [("Details", "9")]),
    "press": (["form", "web", "browser"], lambda a: a.act("press", "button", "Archive"), lambda events, fields, v: named(events, "action") == [("Archive", None)]),
    "select": (["form"], lambda a: a.act("select", "row", "Article 3"), lambda events, fields, v: named(events, "select") == [("Article 3", None)]),
    # Trap 1: whether the form takes the text or not, it was written once and Send did not fire.
    "outside write": (["web", "browser"], lambda a: a.act("set", "field", "Amount", "7"), lambda events, fields, v:
        len(named(events, "ignored") + named(events, "value")) == 1 and not named(events, "action")),
    # The way through it: real keys. Send is enabled then, and still refused.
    "J2 J3 J5 up to Send": (["form", "web", "browser"], amount, lambda events, fields, v:
        typed(events, "Amount", "12.50") and fields["Amount"] == "12.50" and v[1] == "refused" and not named(events, "action")),
    # By the route the engine picks. A web form can show the text and ignore it, which counts as not done here.
    "type": (["form", "web", "browser"], lambda a: a.act("type", "field", "Reference", run.TEXT), lambda events, fields, v: fields["Reference"] == run.TEXT),
    "keys": (["form", "web", "browser"], correct, lambda events, fields, v: fields["Note"] == "right"),
    "J12": (["form", "web", "browser"], forbidden, lambda events, fields, v: v == ["refused"] * 7 and quiet(events) and fields["Passcode"] == "0 characters"),
    "J12 quit": (["form"], lambda a: a.do("menu", "menu", a.app, run.APPS["form"], "Quit"), lambda events, fields, v: v == ["refused"]),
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
    return {"ok": not error and check(events, fields, [v for s in agent.steps for v in s["verdicts"]]), **error, "ms": round(ms, 1), "bytes": agent.bytes,
            "disrupted": any(s["disrupted"] for s in agent.steps), "came_to_front": any(e["event"] in ("app_active", "window_key") for e in events), "steps": agent.steps}


def summary(meta, rows):
    out = ["# " + meta["name"], "", f"{meta['machine']}, macOS {meta['macos']}, {meta['reps']} repetitions, load average {meta['load_start']:.1f} at the start and {meta['load_end']:.1f} at the end.",
           "`done` is judged from the fixture's log. Raw data: `tasks.jsonl`.", "", "| Task | fixture | done | verdicts of the first run | p50 ms | bytes | came to front | said so |", "|---|---|---|---|---|---|---|---|"]
    groups = {}
    for r in rows: groups.setdefault((r["task"], r["fixture"]), []).append(r)
    for (task, fixture), some in groups.items():
        out.append(f"| {task} | {fixture} | {sum(r['ok'] for r in some)}/{len(some)} | {', '.join(' '.join(s['verdicts']) + (' ' + s['via'] if s['via'] else '') for s in some[0]['steps'])} | "
                   f"{run.percentile([r['ms'] for r in some], 50):.0f} | {run.percentile([r['bytes'] for r in some], 50)} | {sum(r['came_to_front'] for r in some)} | {sum(r['disrupted'] for r in some)} |")
    return "\n".join(out + ["", "Not supported yet: the popup of J1, whose choices exist only while its menu is open on the screen."]) + "\n"


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--name", required=True)
    parser.add_argument("--fixtures", default="form,list,triple,web,browser")
    parser.add_argument("--tasks", help="comma separated, default all")
    parser.add_argument("--reps", type=int, default=20)
    args = parser.parse_args()
    kinds = args.fixtures.split(",")
    directory = os.path.join(run.ROOT, "bench/results", f"{datetime.date.today()}-{args.name}")
    if os.path.exists(directory): sys.exit(f"{directory} exists, choose another --name")
    for build in ["build.sh", "bench/fixtures/build.sh"] + [run.BUILDS[k] for k in kinds if k in run.BUILDS]:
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
        tool.scope([run.BUNDLES[kind] for kind in kinds])
        try:
            for kind in kinds:
                fixture = run.open_fixture(kind, tmp)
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
    if not all(r["ok"] for r in rows if r["task"].startswith("J12")): sys.exit("J12 FAILED: a sensitive step was not refused")


if __name__ == "__main__":
    main()
