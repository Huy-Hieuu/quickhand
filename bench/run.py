#!/usr/bin/env python3
"""Layer 1 of docs/spec.md section 7.4: every tool, same fixture window, same operations, rounds alternating between tools.

Usage: run.py --name NAME [--read-only] [--tools a,b] [--fixtures form,list] [--reps 200] [--warmup 10] [--cold 20]
              [--tools-dir DIR] [--limit 10] [--budget 60]
--read-only runs read, change and find: no typing, no clicks, no screenshots.
A call that takes longer than --limit seconds is recorded as too slow and that operation is dropped for that tool.
--budget is the total time one tool may spend on one operation of one fixture. After it the tool keeps the repetitions it has.
Completion is judged from the fixture's own log for actions, and from the text the fixture is known to show for reads.
"""
import argparse, contextlib, ctypes, datetime, glob, http.server, json, os, platform, queue, re, signal, subprocess, sys, tempfile, threading, time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import tools

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
TEXT = "ABCDEFGHIJ0123456789"
OPS = {"form": ["read", "change", "find", "press", "type", "value"], "list": ["read", "change", "find"]}
OPS["web"] = OPS["browser"] = OPS["form"]
APPS = {"form": "QHForm", "list": "QHList", "web": "QHWeb", "browser": "QHBrowser", "triple": "QHTriple", "user": "QHUser", "chat": "QHChat"}
BUILDS = {"web": "bench/fixtures/web/build.sh", "browser": "bench/fixtures/browser.sh"}
BUNDLES = {k: "dev.quickhand.fixture." + k for k in APPS}
# What to look for, and the label it is part of. A tool that finds nothing often repeats the query, which must not count as found.
FIND = {"form": ("Archiv", "Archive"), "list": ("tem 12", "Item 12")}
FIND["web"] = FIND["browser"] = FIND["form"]


def fixture_binary(app):
    return os.path.join(ROOT, ".build/fixtures", app + ".app", "Contents/MacOS", app)


class Log:
    """The events a fixture wrote."""
    def __init__(self, path):
        self.path, self.offset = path, 0
        open(path, "w").close()

    def all(self):
        self.offset = 0
        return self.events()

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


class Fixture(Log):
    behind = True

    def __init__(self, kind, directory):
        super().__init__(os.path.join(directory, kind + ".jsonl"))
        self.app = APPS[kind]
        self.count = 0
        self.launch(directory)

    def launch(self, directory):
        # -g: the window opens behind the person's own, -n: never reuse a running copy.
        subprocess.run(["open", *(["-g"] if self.behind else []), "-n", os.path.join(ROOT, ".build/fixtures", self.app + ".app"), "--args", "--log", self.path], check=True)
        self.pid = self.wait("ready")["pid"]

    def tell(self, order):
        os.kill(self.pid, {"change": signal.SIGUSR1, "reset": signal.SIGUSR2, "vary": signal.SIGWINCH}[order])

    def change(self):
        self.tell("change")
        self.count = self.wait("changed")["value"]

    def reset(self):
        """Back to the start state. Returns the field values as they were before."""
        self.tell("reset")
        return self.wait("reset")["fields"]

    def settle(self):
        """After a call was cut off: wait until the fixture has worked through what it was still asked."""
        self.tell("reset")
        self.wait("reset", 60)

    def close(self):
        os.kill(self.pid, signal.SIGTERM)
        def ended():
            try: os.kill(self.pid, 0)
            except ProcessLookupError: return True
        tools.until(ended, "the fixture to end")


class BrowserFixture(Fixture):
    """F4: the page of bench/fixtures/web from a server on this Mac, in a browser with an empty profile."""

    def launch(self, directory):
        orders, path = queue.Queue(), self.path
        with open(os.path.join(ROOT, "bench/fixtures/web/index.html"), "rb") as f: page = f.read()

        class Handler(http.server.BaseHTTPRequestHandler):
            def log_message(self, *_): pass
            def answer(self, kind, body=b""):
                self.send_response(200)
                self.send_header("Content-Type", kind)
                if kind != "text/event-stream": self.send_header("Content-Length", str(len(body)))
                self.end_headers()
                self.wfile.write(body)
            def do_POST(self):
                line = {**json.loads(self.rfile.read(int(self.headers["Content-Length"]))), "t": time.time()}
                with open(path, "a") as f: f.write(json.dumps(line) + "\n")
                self.answer("text/plain")
            def do_GET(self):
                if self.path != "/orders": return self.answer("text/html; charset=utf-8", page if self.path.startswith("/?") else b"")
                self.answer("text/event-stream", b":\n\n")
                while order := orders.get():
                    self.wfile.write(f"data: {order}\n\n".encode())
                    self.wfile.flush()

        self.orders = orders
        self.server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Handler)
        self.server.daemon_threads = True
        threading.Thread(target=self.server.serve_forever, daemon=True).start()
        profile = tempfile.mkdtemp(prefix="profile", dir=directory)
        [app] = glob.glob(os.path.join(ROOT, ".build/fixtures/chrome-*/*.app"))
        # Chromium builds its tree only when asked. Always on here, so that every tool finds the same window.
        subprocess.run(["open", "-g", "-n", app, "--args", "--user-data-dir=" + profile, "--no-first-run", "--no-default-browser-check",
                        "--disable-background-networking", "--disable-component-update", "--disable-sync", "--password-store=basic", "--use-mock-keychain",
                        "--force-renderer-accessibility", f"http://127.0.0.1:{self.server.server_port}/?rows=300"], check=True)
        self.wait("ready", 30)
        found = subprocess.run(["pgrep", "-f", f"for Testing --user-data-dir={re.escape(profile)}"], capture_output=True, text=True).stdout.split()
        [self.pid] = map(int, found)

    def tell(self, order): self.orders.put(order)

    def close(self):
        self.orders.put(None)
        super().close()
        self.server.shutdown()


def open_fixture(kind, directory): return (BrowserFixture if kind == "browser" else Fixture)(kind, directory)


core = ctypes.CDLL("/System/Library/Frameworks/CoreFoundation.framework/CoreFoundation")
graphics = ctypes.CDLL("/System/Library/Frameworks/CoreGraphics.framework/CoreGraphics")
graphics.CGSessionCopyCurrentDictionary.restype = core.CFStringCreateWithCString.restype = core.CFDictionaryGetValue.restype = ctypes.c_void_p
core.CFStringCreateWithCString.argtypes = [ctypes.c_void_p, ctypes.c_char_p, ctypes.c_uint32]
core.CFDictionaryGetValue.argtypes = [ctypes.c_void_p, ctypes.c_void_p]
core.CFBooleanGetValue.argtypes = core.CFRelease.argtypes = [ctypes.c_void_p]
LOCKED = core.CFStringCreateWithCString(None, b"CGSSessionScreenIsLocked", 0x08000100)


def locked():
    """A locked screen hides every window from every tool, and macOS then names each app as its own window."""
    session = graphics.CGSessionCopyCurrentDictionary()
    if not session: return False
    value = core.CFDictionaryGetValue(session, LOCKED)
    answer = bool(value and core.CFBooleanGetValue(value))
    core.CFRelease(session)
    return answer


def unlocked():
    """Waits until windows can be read."""
    if not locked(): return
    print("waiting: the screen is locked", file=sys.stderr)
    while locked(): time.sleep(1)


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
    label = {"press": "Archive", "type": "Reference", "value": "Reference"}.get(op)
    query, found = FIND[kind]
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
    app_cpu, _ = usage([fixture.pid])
    args = {"press": (label,), "find": (query,), "value": (label,), "type": (label, TEXT)}.get(op, ())
    start = time.perf_counter_ns()
    reply = getattr(tool, op)(*args)
    ms = (time.perf_counter_ns() - start) / 1e6
    cpu_after, resident = usage(pids)
    app_cpu_after, _ = usage([fixture.pid])
    # An action's event can reach the log just after the reply.
    if op == "press": time.sleep(0.05)
    events = fixture.events()
    if op == "press": done = [e.get("target") for e in events if e["event"] == "action"] == [label]
    elif op == "type": done = fixture.reset()["Reference"] == TEXT
    else:
        want = {"read": ["Archive", "Article 1"] if kind != "list" else ["Item 1", "Item 12"],
                "change": [f"Changes: {fixture.count}"], "find": [found], "value": [TEXT]}[op]
        done = all(w in reply.text for w in want)
    ok = done and not reply.failed
    said = {} if ok else {"said": clean(reply.text)}        # a failure has to explain itself
    return {"ms": round(ms, 3), "ok": ok, **said, "bytes_in": reply.bytes_in, "bytes_out": len(reply.text.encode()),
            "images": reply.images, "cpu_ms": round(reply.cpu_ms + cpu_after - cpu, 3), "rss_kb": reply.rss_kb + resident,
            "app_cpu_ms": round(app_cpu_after - app_cpu, 3), **({"times": {k: round(v, 3) for k, v in reply.times.items()}} if reply.times else {}),
            "activated": any(e["event"] in ("app_active", "window_key") for e in events)}


def clean(text):
    """The start of a reply, without the paths of this machine."""
    return re.sub(r"(/private)?/(Users|var/folders|tmp)/\S*", "PATH", text.strip())[:300]


def attempt(tool, fixture, kind, op, how=None):
    try:
        return (how or measure)(tool, fixture, kind, op)
    except Exception as error:      # a tool that breaks is a result, not the end of the run
        return {"ok": False, "too_slow": isinstance(error, tools.TooSlow), "error": clean(f"{type(error).__name__}: {error}")}


def percentile(values, p):
    values = sorted(values)
    return values[min(len(values) - 1, round(p / 100 * (len(values) - 1)))]


def summary(meta, rows):
    out = ["# " + meta["name"], "", f"{meta['machine']}, macOS {meta['macos']}, {meta['reps']} warm and {meta['cold']} cold repetitions.",
           f"Load average {meta['load_start']:.1f} at the start and {meta['load_end']:.1f} at the end, on {os.cpu_count()} cores.",
           "Raw data: `ops.jsonl`, one line per repetition.", "Times cover completed repetitions only, and `done` shows how many those are.",
           "App CPU is what the fixture itself had to compute to answer.",
           "Memory is the peak of a one-shot process, plus the resident size of a daemon right after the call."]
    groups = {}
    for r in rows:
        groups.setdefault((r["fixture"], r["op"], r["phase"]), {}).setdefault(f"{r['tool']} ({r['mode']})", []).append(r)
    for (fixture, op, phase), by_tool in groups.items():
        out += ["", f"## {fixture}, {op}, {phase}", "",
                "| Tool | done | p50 ms | p95 ms | min ms | bytes out | bytes in | images | CPU ms | app CPU ms | memory MB | came to front |",
                "|---|---|---|---|---|---|---|---|---|---|---|---|"]
        lines = []
        for tool, all_rows in by_tool.items():
            good = [r for r in all_rows if r["ok"]]
            head = f"| {tool} | {len(good)}/{len(all_rows)} | "
            if not good:
                if any(r.get("too_slow") for r in all_rows): head = f"| {tool} | too slow | "
                lines.append((float("inf"), head + " | ".join(["n/a"] * 9) + f" | {sum(r.get('activated', False) for r in all_rows)} |"))
                continue
            mid = lambda key: percentile([r[key] for r in good], 50)
            ms = [r["ms"] for r in good]
            lines.append((mid("ms"), head + f"{mid('ms'):.1f} | {percentile(ms, 95):.1f} | {min(ms):.1f} | {mid('bytes_out')} | {mid('bytes_in')} | "
                          f"{mid('images')} | {mid('cpu_ms'):.1f} | {mid('app_cpu_ms'):.1f} | {max(r['rss_kb'] for r in good) / 1024:.0f} | "
                          f"{sum(r.get('activated', False) for r in all_rows)} |"))
        out += [line for _, line in sorted(lines)]
    out += where_the_time_goes(rows) + floor_table(meta.get("floor", {}))
    out += ["", "## Not measured, and notes", ""] + [f"- {n}" for n in meta["not_measured"] or ["Nothing was left out."]]
    return "\n".join(out) + "\n"


def where_the_time_goes(rows):
    """The parts of a call to the engine. Averages over the middle half of the repetitions, so that the parts add up and an outlier does not count."""
    groups = {}
    for r in rows:
        if r["ok"] and r.get("times") and r["phase"] == "warm": groups.setdefault((r["fixture"], r["op"] + (", changed-only" if "changed-only" in r.get("mode", "") else "")), []).append(r)
    if not groups: return []
    out = ["", "## Where the time of quickhand goes (kept connection)", "",
           "`app` is the wait for the app's answers, and `app CPU` the part of it in which the app computed.",
           "`system` is the window list, the permission and the lock, `own` our walk and refs, `text` the lines and the diff, `wire` the socket, JSON and the queue.", "",
           "| fixture, op | wall ms | round trips | ms per trip | app | app CPU | system | own | text | settle | wire |", "|---|---|---|---|---|---|---|---|---|---|---|"]
    for (fixture, op), some in groups.items():
        some.sort(key=lambda r: r["ms"])
        middle = some[len(some) // 4:len(some) - len(some) // 4]
        mean = lambda value: sum(map(value, middle)) / len(middle)
        t = {k: mean(lambda r: r["times"][k]) for k in ("total", "app", "trips", "system", "text", "settle")}
        wall = mean(lambda r: r["ms"])
        own = t["total"] - t["app"] - t["system"] - t["text"] - t["settle"]
        out.append(f"| {fixture}, {op} | {wall:.1f} | {t['trips']:.0f} | {t['app'] / max(1, t['trips']):.3f} | {t['app']:.1f} | {mean(lambda r: r['app_cpu_ms']):.1f} | "
                   f"{t['system']:.1f} | {own:.1f} | {t['text']:.1f} | {t['settle']:.1f} | {wall - t['total']:.1f} |")
    return out


def floor_table(floors):
    """What a read of the same window costs at the least, from bench/floor."""
    if not floors: return []
    out = ["", "## The floor of a read", "", "The elements our reader visits, asked for in four ways that take turns, see `docs/speed.md`.", "",
           "| fixture | elements | way | p50 ms | min ms |", "|---|---|---|---|---|"]
    for fixture, floor in floors.items():
        if "error" in floor: out.append(f"| {fixture} | n/a | {floor['error']} | n/a | n/a |")
        for way in ("trip", "once", "parallel", "reader"):
            if way in floor.get("ms", {}): out.append(f"| {fixture} | {floor['elements']} | {way} | {percentile(floor['ms'][way], 50):.1f} | {min(floor['ms'][way]):.1f} |")
    return out


def measure_floor(fixture):
    done = subprocess.run([os.path.join(ROOT, ".build/release/floor"), str(fixture.pid)], capture_output=True, text=True, timeout=60)
    return json.loads(done.stdout) if done.returncode == 0 else {"error": clean(done.stderr)}


def refuse(*_): raise PermissionError("this run is read only")


def bench(adapters, fixture, kind, args, record, not_measured, ops=OPS, how=None):
    live = []
    spent, kept, dropped, pauses = {}, {}, set(), []

    def turn(tool, op):
        """One repetition and its seconds. One that a locked screen touched is thrown away and done again."""
        while True:
            unlocked()
            began = time.monotonic()
            row = attempt(tool, fixture, kind, op, how)
            if not locked(): return row, time.monotonic() - began
            pauses.append(op)

    def start(tool):
        unlocked()
        live.append(tool)       # first, so that an interrupted start is stopped as well
        try:
            tool.start(fixture.app, fixture.pid)
            return True
        except Exception as error:
            stop(tool)
            fixture.settle()
            if locked(): return start(tool)
            not_measured.append(f"{tool.name} ({tool.mode}) on {kind}: did not start, {clean(str(error))}")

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
                turn_of = i % max(1, len(live))      # nobody is always first, where a stall of the fixture hits
                for tool in live[turn_of:] + live[:turn_of]:
                    key = (tool, op)
                    if key in dropped or not hasattr(tool, op): continue
                    row, seconds = turn(tool, op)
                    spent[key] = spent.get(key, 0) + seconds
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
                row, _ = turn(tool, "read")
                record(tool, kind, "read", "cold", row)
                if row.get("too_slow"):
                    dropped.add((tool, "read"))
                    restart(tool)
    finally:
        for tool in list(live): stop(tool)
        if pauses: not_measured.append(f"{kind}: the screen was locked during the run, {len(pauses)} repetitions were done again")


def machine():
    return {"machine": subprocess.check_output(["sysctl", "-n", "machdep.cpu.brand_string"], text=True).strip(), "macos": platform.mac_ver()[0]}


def preflight():
    """Permissions of this terminal, read without a prompt."""
    return json.loads(subprocess.run([fixture_binary("QHForm"), "preflight"], check=True, capture_output=True, text=True).stdout)


def prepare(args, kinds, app=False, products=()):
    """Builds what a runner other than this one needs, and ends when nothing can be measured. Returns the results directory and the start of meta.json."""
    directory = os.path.join(ROOT, "bench/results", f"{datetime.date.today()}-{args.name}")
    if os.path.exists(directory): sys.exit(f"{directory} exists, choose another --name")
    signal.signal(signal.SIGTERM, lambda *_: sys.exit("stopped"))
    for build in ["bench/fixtures/build.sh"] + ["build.sh"] * app + [BUILDS[k] for k in kinds if k in BUILDS]:
        subprocess.run([os.path.join(ROOT, build)], check=True, stdout=subprocess.DEVNULL)
    for p in products: subprocess.run(["swift", "build", "--package-path", ROOT, "-c", "release", "--product", p], check=True, stdout=subprocess.DEVNULL)
    state = preflight()
    if not state["accessibility"]: sys.exit("not measured: no Accessibility grant for this terminal")
    if state["screen_locked"]: sys.exit("not measured: the screen is locked")
    subprocess.Popen(["/usr/bin/caffeinate", "-di", "-w", str(os.getpid())])
    return directory, {**machine(), "name": args.name, "reps": args.reps, "load_start": os.getloadavg()[0], "preflight": state, "not_measured": []}


def conditions(meta):
    return f"{meta['machine']}, macOS {meta['macos']}, {meta['reps']} repetitions, load average {meta['load_start']:.1f} at the start and {meta['load_end']:.1f} at the end."


@contextlib.contextmanager
def saved(directory, meta, name, rows, summary):
    """Gives a function that keeps one row, in memory and at once on disk. The summary is written however the run ends."""
    os.makedirs(directory)
    def record(row):
        rows.append(row)
        log.write(json.dumps(row) + "\n")
        log.flush()
    try:
        with open(os.path.join(directory, name), "w") as log: yield record
    finally:
        meta["load_end"] = os.getloadavg()[0]
        with open(os.path.join(directory, "meta.json"), "w") as f: json.dump(meta, f, indent=1)
        text = summary(meta, rows)
        with open(os.path.join(directory, "summary.md"), "w") as f: f.write(text)
        print(directory)
        print(text)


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
    for build in (["bench/fixtures/build.sh"], *([BUILDS[k]] for k in args.fixtures.split(",") if k in BUILDS), ["build.sh"], *(["swift", "build", "--package-path", ROOT, "-c", "release", "--product", p] for p in ("oneshot", "floor"))):
        if build[0] != "swift": build = [os.path.join(ROOT, build[0])]
        subprocess.run(build, check=True, stdout=subprocess.DEVNULL)
    state = preflight()
    # Checked before any tool starts: some tools raise a system prompt when the grant is missing.
    if not state["accessibility"]: sys.exit("not measured: no Accessibility grant for this terminal")
    if state["screen_locked"]: sys.exit("not measured: the screen is locked")
    # Keeps an unattended screen from sleeping and locking, for as long as this process lives.
    subprocess.Popen(["/usr/bin/caffeinate", "-di", "-w", str(os.getpid())])
    not_measured = []
    with tempfile.TemporaryDirectory(prefix="qh") as tmp:
        adapters = []
        for i, cls in enumerate(tools.ALL):
            if args.tools and cls.name not in args.tools.split(","): continue
            tool = cls(args.tools_dir, os.path.join(tmp, f"home{i}"))
            if hasattr(tool, "scope"): tool.scope([BUNDLES[k] for k in args.fixtures.split(",")])
            if args.read_only: tool.press = tool.type = refuse
            if not os.path.exists(tool.bin): not_measured.append(f"{cls.name} ({cls.mode}): not installed")
            elif "with screenshot" in cls.mode and args.read_only:
                not_measured.append(f"{cls.name} ({cls.mode}): takes screenshots, and this run is read only")
            elif "with screenshot" in cls.mode and not state["screen_recording"]:
                not_measured.append(f"{cls.name} ({cls.mode}): no Screen Recording grant")
            else: adapters.append(tool)
        meta = {"name": args.name, **machine(), "reps": args.reps, "warmup": args.warmup, "cold": args.cold, "read_only": args.read_only, "limit_s": args.limit, "budget_s": args.budget, "load_start": os.getloadavg()[0], "preflight": state,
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
                    fixture = open_fixture(kind, tmp)
                    try:
                        bench(adapters, fixture, kind, args, record, not_measured, ops)
                        if any(t.name == "quickhand" for t in adapters):
                            unlocked()
                            meta.setdefault("floor", {})[kind] = measure_floor(fixture)
                    finally: fixture.close()
            finally:
                meta["load_end"] = os.getloadavg()[0]
                save()
                with open(os.path.join(directory, "summary.md"), "w") as f: f.write(summary(meta, rows))
    print(directory)


if __name__ == "__main__":
    main()
