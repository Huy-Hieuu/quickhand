#!/usr/bin/env python3
"""Layer 1 of docs/spec.md section 7.4: every tool, same fixture window, same operations, rounds alternating between tools.

Usage: run.py --name NAME [--read-only] [--tools a,b] [--fixtures form,list] [--reps 200] [--warmup 10] [--cold 20]
              [--tools-dir DIR] [--limit 10] [--budget 60]
--read-only runs read, change and find: no typing, no clicks, no screenshots.
A call that takes longer than --limit seconds is recorded as too slow and that operation is dropped for that tool.
--budget is the total time one tool may spend on one operation of one fixture. After it the tool keeps the repetitions it has.
Completion is judged from the fixture's own log for actions, and from the text the fixture is known to show for reads.
"""
import argparse, ctypes, datetime, json, os, platform, re, signal, subprocess, sys, tempfile, time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import tools

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
TEXT = "ABCDEFGHIJ0123456789"
OPS = {"form": ["read", "change", "find", "press", "type", "value"], "list": ["read", "change", "find"]}
APPS = {"form": "QHForm", "list": "QHList"}
FIND = {"form": "Archive", "list": "Item 12"}


def fixture_binary(app):
    return os.path.join(ROOT, ".build/fixtures", app + ".app", "Contents/MacOS", app)


class Fixture:
    def __init__(self, kind, directory):
        self.app = APPS[kind]
        self.path = os.path.join(directory, kind + ".jsonl")
        open(self.path, "w").close()
        self.offset = 0
        # -g: the window opens behind the person's own, -n: never reuse a running copy.
        subprocess.run(["open", "-g", "-n", os.path.join(ROOT, ".build/fixtures", self.app + ".app"), "--args", "--log", self.path], check=True)
        self.pid = self.wait("ready")["pid"]
        self.count = 0

    def events(self):
        with open(self.path, "rb") as f:
            f.seek(self.offset)
            data = f.read()
        data = data[:data.rfind(b"\n") + 1]
        self.offset += len(data)
        return [json.loads(line) for line in data.splitlines()]

    def wait(self, name, seconds=10):
        found = []
        def ready():
            found.extend(e for e in self.events() if e["event"] == name)
            return found
        tools.until(ready, "fixture event " + name, seconds)
        return found[-1]

    def change(self):
        os.kill(self.pid, signal.SIGUSR1)
        self.count = self.wait("changed")["value"]

    def reset(self):
        """Back to the start state. Returns the field values as they were before."""
        os.kill(self.pid, signal.SIGUSR2)
        return self.wait("reset")["fields"]

    def settle(self):
        """After a call was cut off: wait until the fixture has worked through what it was still asked."""
        os.kill(self.pid, signal.SIGUSR2)
        self.wait("reset", 60)

    def close(self):
        os.kill(self.pid, signal.SIGTERM)


class Usage(ctypes.Structure):
    """rusage_info_v1 from <sys/resource.h>."""
    _fields_ = [("uuid", ctypes.c_uint8 * 16)] + [(n, ctypes.c_uint64) for n in (
        "user", "system", "idle_wakeups", "interrupt_wakeups", "pageins", "wired", "resident", "footprint", "start", "exit",
        "child_user", "child_system", "child_idle_wakeups", "child_interrupt_wakeups", "child_pageins", "child_elapsed")]


class Timebase(ctypes.Structure):
    _fields_ = [("numer", ctypes.c_uint32), ("denom", ctypes.c_uint32)]


libc = ctypes.CDLL(None)
timebase = Timebase()
libc.mach_timebase_info(ctypes.byref(timebase))


def usage(pids):
    """CPU milliseconds, reaped children included, and resident KB of live processes."""
    cpu = resident = 0
    for pid in pids:
        u = Usage()
        if libc.proc_pid_rusage(pid, 1, ctypes.byref(u)) == 0:
            cpu += u.user + u.system + u.child_user + u.child_system
            resident += u.resident
    return cpu * timebase.numer / timebase.denom / 1e6, resident // 1024


def measure(tool, fixture, kind, op):
    """One repetition. The setup is untimed: reset, the baseline of a diff, and the lookup of a ref."""
    fixture.reset()
    label = {"press": "Archive", "type": "Reference", "value": "Reference", "find": FIND[kind]}.get(op)
    if op == "change":
        tool.change()
        fixture.change()
    elif op == "value":
        tool.aim(label)
        tool.type(label, TEXT)
        tool.aim(label)
    elif op in ("press", "type"):
        tool.aim(label)
    fixture.events()
    pids = tool.pids()
    cpu, _ = usage(pids)
    args = {"press": (label,), "find": (label,), "value": (label,), "type": (label, TEXT)}.get(op, ())
    start = time.perf_counter_ns()
    reply = getattr(tool, op)(*args)
    ms = (time.perf_counter_ns() - start) / 1e6
    cpu_after, resident = usage(pids)
    # An action's event can reach the log just after the reply.
    if op == "press": time.sleep(0.05)
    events = fixture.events()
    if op == "press": done = [e.get("target") for e in events if e["event"] == "action"] == [label]
    elif op == "type": done = fixture.reset()["Reference"] == TEXT
    else:
        want = {"read": ["Archive", "Article 1"] if kind == "form" else ["Item 1", "Item 12"],
                "change": [f"Changes: {fixture.count}"], "find": [label], "value": [TEXT]}[op]
        done = all(w in reply.text for w in want)
    ok = done and not reply.failed
    said = {} if ok else {"said": clean(reply.text)}        # a failure has to explain itself
    return {"ms": round(ms, 3), "ok": ok, **said, "bytes_in": reply.bytes_in, "bytes_out": len(reply.text.encode()),
            "images": reply.images, "cpu_ms": round(reply.cpu_ms + cpu_after - cpu, 3), "rss_kb": reply.rss_kb + resident,
            "activated": any(e["event"] in ("app_active", "window_key") for e in events)}


def clean(text):
    """The start of a reply, without the paths of this machine."""
    return re.sub(r"(/private)?/(Users|var/folders|tmp)/\S*", "PATH", text.strip())[:300]


def attempt(tool, fixture, kind, op):
    try:
        return measure(tool, fixture, kind, op)
    except Exception as error:      # a tool that breaks is a result, not the end of the run
        return {"ok": False, "too_slow": isinstance(error, tools.TooSlow), "error": clean(f"{type(error).__name__}: {error}")}


def percentile(values, p):
    values = sorted(values)
    return values[min(len(values) - 1, round(p / 100 * (len(values) - 1)))]


def summary(meta, rows):
    out = ["# " + meta["name"], "", f"{meta['machine']}, macOS {meta['macos']}, {meta['reps']} warm and {meta['cold']} cold repetitions.",
           "Raw data: `ops.jsonl`, one line per repetition.", "Times cover completed repetitions only, and `done` shows how many those are.",
           "Memory is the peak of a one-shot process, plus the resident size of a daemon right after the call."]
    groups = {}
    for r in rows:
        groups.setdefault((r["fixture"], r["op"], r["phase"]), {}).setdefault(f"{r['tool']} ({r['mode']})", []).append(r)
    for (fixture, op, phase), by_tool in groups.items():
        out += ["", f"## {fixture}, {op}, {phase}", "",
                "| Tool | done | p50 ms | p95 ms | min ms | bytes out | bytes in | images | CPU ms | memory MB | came to front |",
                "|---|---|---|---|---|---|---|---|---|---|---|"]
        lines = []
        for tool, all_rows in by_tool.items():
            good = [r for r in all_rows if r["ok"]]
            head = f"| {tool} | {len(good)}/{len(all_rows)} | "
            if not good:
                if any(r.get("too_slow") for r in all_rows): head = f"| {tool} | too slow | "
                lines.append((float("inf"), head + " | ".join(["n/a"] * 8) + f" | {sum(r.get('activated', False) for r in all_rows)} |"))
                continue
            mid = lambda key: percentile([r[key] for r in good], 50)
            ms = [r["ms"] for r in good]
            lines.append((mid("ms"), head + f"{mid('ms'):.1f} | {percentile(ms, 95):.1f} | {min(ms):.1f} | {mid('bytes_out')} | {mid('bytes_in')} | "
                          f"{mid('images')} | {mid('cpu_ms'):.1f} | {max(r['rss_kb'] for r in good) / 1024:.0f} | "
                          f"{sum(r.get('activated', False) for r in all_rows)} |"))
        out += [line for _, line in sorted(lines)]
    out += ["", "## Not measured, and notes", ""] + [f"- {n}" for n in meta["not_measured"] or ["Nothing was left out."]]
    return "\n".join(out) + "\n"


def refuse(*_): raise PermissionError("this run is read only")


def bench(adapters, fixture, kind, args, record, not_measured, ops=OPS):
    live = []
    spent, kept, dropped = {}, {}, set()

    def start(tool):
        live.append(tool)       # first, so that an interrupted start is stopped as well
        try:
            tool.start(fixture.app, fixture.pid)
            return True
        except Exception as error:
            not_measured.append(f"{tool.name} ({tool.mode}) on {kind}: did not start, {clean(str(error))}")
            stop(tool)
            fixture.settle()

    def stop(tool):
        live.remove(tool)
        try: tool.stop()
        except Exception: pass      # it may have died, or never have got as far as having something to stop

    def restart(tool):
        stop(tool)
        fixture.settle()
        return start(tool)

    try:
        for tool in adapters:
            if not start(tool): continue
            if tool.note: not_measured.append(f"{tool.name} ({tool.mode}) on {kind}: {clean(tool.note)}")
            missing = [op for op in ops[kind] if not hasattr(tool, op)]
            if missing: not_measured.append(f"{tool.name} ({tool.mode}) on {kind}: cannot do {', '.join(missing)} yet")
        for i in range(args.warmup + args.reps):
            for op in ops[kind]:
                for tool in list(live):
                    key = (tool, op)
                    if key in dropped or not hasattr(tool, op): continue      # quickhand cannot act yet
                    began = time.monotonic()
                    row = attempt(tool, fixture, kind, op)
                    spent[key] = spent.get(key, 0) + time.monotonic() - began
                    if i >= args.warmup or row.get("too_slow"):
                        record(tool, kind, op, "warm", row)
                        kept[key] = kept.get(key, 0) + 1
                    if row.get("too_slow"):
                        dropped.add(key)
                        not_measured.append(f"{tool.name} ({tool.mode}) on {kind}: {op} is {row['error'].split(': ', 1)[1]}, dropped")
                        restart(tool)
                    elif spent[key] > args.budget and i + 1 < args.warmup + args.reps:
                        dropped.add(key)
                        if key not in kept: record(tool, kind, op, "warm", row)
                        not_measured.append(f"{tool.name} ({tool.mode}) on {kind}: {op} used up its {args.budget:g} s after {kept.get(key, 1)} of {args.reps} repetitions")
        for _ in range(args.cold):
            for tool in list(live):
                if not tool.persistent or (tool, "read") in dropped: continue
                stop(tool)
                if not start(tool): continue
                row = attempt(tool, fixture, kind, "read")
                record(tool, kind, "read", "cold", row)
                if row.get("too_slow"):
                    dropped.add((tool, "read"))
                    restart(tool)
    finally:
        for tool in list(live): stop(tool)


def preflight():
    """Permissions of this terminal, read without a prompt."""
    return json.loads(subprocess.run([fixture_binary("QHForm"), "preflight"], check=True, capture_output=True, text=True).stdout)


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--tools-dir", default=os.path.join(ROOT, ".build/tools"), help="where bench/get_tools.sh put them")
    parser.add_argument("--read-only", action="store_true")
    parser.add_argument("--limit", type=float, default=10)
    parser.add_argument("--budget", type=float, default=60)
    parser.add_argument("--name", required=True)
    parser.add_argument("--tools", help="comma separated tool names, default all")
    parser.add_argument("--fixtures", default="form,list")
    parser.add_argument("--reps", type=int, default=200)
    parser.add_argument("--warmup", type=int, default=10)
    parser.add_argument("--cold", type=int, default=20)
    args = parser.parse_args()
    tools.limit = args.limit
    ops = {kind: [op for op in names if op in ("read", "change", "find") or not args.read_only] for kind, names in OPS.items()}
    directory = os.path.join(ROOT, "bench/results", f"{datetime.date.today()}-{args.name}")
    if os.path.exists(directory): sys.exit(f"{directory} exists, choose another --name")
    # A plain kill ends the run the way Ctrl-C does: the tools stop and the summary is written.
    signal.signal(signal.SIGTERM, lambda *_: sys.exit("stopped"))
    for build in (["bench/fixtures/build.sh"], ["build.sh"], ["swift", "build", "--package-path", ROOT, "-c", "release", "--product", "oneshot"]):
        if build[0] != "swift": build = [os.path.join(ROOT, build[0])]
        subprocess.run(build, check=True, stdout=subprocess.DEVNULL)
    state = preflight()
    # Checked before any tool starts: some tools raise a system prompt when the grant is missing.
    if not state["accessibility"]: sys.exit("not measured: no Accessibility grant for this terminal")
    if state["screen_locked"]: sys.exit("not measured: the screen is locked")
    not_measured = []
    with tempfile.TemporaryDirectory(prefix="qh") as tmp:
        adapters = []
        for i, cls in enumerate(tools.ALL):
            if args.tools and cls.name not in args.tools.split(","): continue
            tool = cls(args.tools_dir, os.path.join(tmp, f"home{i}"))
            if args.read_only: tool.press = tool.type = refuse
            if not os.path.exists(tool.bin): not_measured.append(f"{cls.name} ({cls.mode}): not installed")
            elif "with screenshot" in cls.mode and args.read_only:
                not_measured.append(f"{cls.name} ({cls.mode}): takes screenshots, and this run is read only")
            elif "with screenshot" in cls.mode and not state["screen_recording"]:
                not_measured.append(f"{cls.name} ({cls.mode}): no Screen Recording grant")
            else: adapters.append(tool)
        meta = {"name": args.name, "machine": subprocess.check_output(["sysctl", "-n", "machdep.cpu.brand_string"], text=True).strip(),
                "macos": platform.mac_ver()[0], "reps": args.reps, "warmup": args.warmup, "cold": args.cold, "read_only": args.read_only, "limit_s": args.limit, "budget_s": args.budget, "preflight": state,
                "tools": [{"tool": t.name, "mode": t.mode, "version": t.version()} for t in adapters], "not_measured": not_measured}
        os.makedirs(directory)
        def save():
            with open(os.path.join(directory, "meta.json"), "w") as f: json.dump(meta, f, indent=1)
        save()
        rows = []
        with open(os.path.join(directory, "ops.jsonl"), "w") as log:
            def record(tool, kind, op, phase, row):
                rows.append({"tool": tool.name, "mode": tool.mode, "fixture": kind, "op": op, "phase": phase, **row})
                log.write(json.dumps(rows[-1]) + "\n")
                log.flush()     # a killed run keeps every row it had
            try:
                for kind in args.fixtures.split(","):
                    fixture = Fixture(kind, tmp)
                    try: bench(adapters, fixture, kind, args, record, not_measured, ops)
                    finally: fixture.close()
            finally:
                save()
                with open(os.path.join(directory, "summary.md"), "w") as f: f.write(summary(meta, rows))
    print(directory)


if __name__ == "__main__":
    main()
